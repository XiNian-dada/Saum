import Foundation
import SaumCore

/// A known duration distinguishes editions of a song; recheck a provisional match when it arrives.
struct MusicRecordingKey: Hashable, Sendable {
    let id: String
    let album: String
    let duration: TimeInterval

    init(_ track: NowPlayingTrack) {
        id = track.trackID
        duration = track.usesLyricClock ? 0 : track.duration
        album = track.source.usesAccessibility ? "" : track.album
    }
}

/// Only an exact title/artist recording may supply another app's album art or lyrics.
actor DesktopMusicCatalog {
    static let shared = DesktopMusicCatalog()
    struct Recording: Sendable {
        let id: String
        let album: String
        let duration: TimeInterval
        let artwork: URL?
        var qqSongID: Int? = nil
    }
    private struct QQSmartbox: Decodable {
        struct Payload: Decodable { let song: Songs? }
        struct Songs: Decodable { let itemlist: [Item]? }
        struct Item: Decodable { let mid: String, name: String, singer: String }
        let data: Payload?
    }
    private struct QQSongDetailResponse: Decodable {
        struct Block: Decodable { let data: DetailData? }
        struct DetailData: Decodable { let track_info: TrackInfo? }
        struct Singer: Decodable { let name: String }
        struct Album: Decodable { let mid: String, name: String }
        struct TrackInfo: Decodable {
            let mid: String, name: String
            let id: Int?
            let interval: Double
            let singer: [Singer]
            let album: Album
        }
        let songinfo: Block?
    }
    private struct QQSearch: Decodable {
        struct Payload: Decodable { let song: Songs }
        struct Songs: Decodable { let list: [Song] }
        struct Artist: Decodable { let name: String }
        struct Song: Decodable {
            let songid: Int?
            let songname: String, songmid: String, albummid: String, albumname: String
            let singer: [Artist]
            let interval: Double
        }
        let data: Payload
    }
    private struct NetEaseSong: Decodable {
        struct Artist: Decodable { let name: String }
        struct Album: Decodable {
            let name: String
            let picUrl: URL?
        }
        let id: Int, name: String, artists: [Artist], album: Album
        let duration: Double
    }
    private struct NetEaseSearch: Decodable {
        struct Payload: Decodable { let songs: [NetEaseSong]? }
        let result: Payload
    }
    private struct NetEaseDetail: Decodable { let songs: [NetEaseSong] }
    private struct QQLyrics: Decodable {
        let code: Int
        let lyric: String?
    }
    private struct NetEaseLyrics: Decodable {
        struct LRC: Decodable { let lyric: String? }
        let lrc: LRC?
    }

    private let cache = LRUCache<MusicRecordingKey, Recording>(capacity: 24)
    private let qqMidCache = LRUCache<MusicRecordingKey, String>(capacity: 32)
    private var inFlightRecordings: [MusicRecordingKey: Task<Recording?, Error>] = [:]
    private var inFlightQQMids: [MusicRecordingKey: Task<String?, Error>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 7
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    func recording(for track: NowPlayingTrack) async throws -> Recording? {
        guard track.source.usesAccessibility, !track.artist.isEmpty else { return nil }
        let key = MusicRecordingKey(track)
        if let hit = cache.get(key) { return hit }
        if let existing = inFlightRecordings[key] {
            return try await existing.value
        }
        let task = Task<Recording?, Error> { [track] in
            try await self.resolveRecording(for: track, key: key)
        }
        inFlightRecordings[key] = task
        defer { inFlightRecordings[key] = nil }
        let result = try await task.value
        if let result {
            cache.set(key, value: result)
            if track.source == .qqMusic { qqMidCache.set(key, value: result.id) }
        }
        return result
    }

    func lyrics(for track: NowPlayingTrack) async throws -> SongLyrics? {
        guard track.source.usesAccessibility, !track.artist.isEmpty else { return nil }
        guard let record = try await recording(for: track) else { return nil }
        let songID = record.id
        let text: String?
        switch track.source {
        case .qqMusic:
            let reply: QQLyrics = try await fetch(
                "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg",
                ["songmid": songID, "format": "json", "nobase64": "1"],
                referer: "https://y.qq.com/"
            )
            text = reply.code == 0 ? reply.lyric : nil
        case .netEase:
            let reply: NetEaseLyrics = try await fetch(
                "https://music.163.com/api/song/lyric",
                ["id": songID, "lv": "-1"],
                referer: "https://music.163.com/"
            )
            text = reply.lrc?.lyric
        default:
            return nil
        }
        return SongLyrics(synced: text, plain: nil)
    }

    /// Use the recording's QQ word timings when available, then try the AMLL transcription.
    private func qqWordLyrics(id: Int) async throws -> SongLyrics? {
        struct Response: Decodable {
            struct Block: Decodable { let code: Int, data: Payload? }
            struct Payload: Decodable { let songID: Int, lyric: String? }
            let lyric: Block?
        }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "lyric": ["module": "music.musichallSong.PlayLyricInfo", "method": "GetPlayLyricInfo",
                      "param": ["songID": id, "qrc": 1, "qrc_t": 0, "lrc_t": 0, "ct": 19, "cv": 2111]]
        ]
        var request = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let data = try await Self.data(for: request, in: session, limit: 384 * 1024)
        let reply = try JSONDecoder().decode(Response.self, from: data).lyric
        guard reply?.code == 0, let info = reply?.data, info.songID == id, let hex = info.lyric,
              let xml = QQLyricPayload.decode(hex) else { return nil }
        return SongLyrics(qqXML: xml)
    }

    func wordTimedLyrics(for track: NowPlayingTrack) async throws -> SongLyrics? {
        guard track.source.usesAccessibility,
              let record = try await recording(for: track), record.duration > 0, (track.duration == 0 || abs(record.duration - track.duration) <= 4),
              !record.id.isEmpty, record.id.utf8.count <= 32,
              record.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        try Task.checkCancellation()
        if let id = record.qqSongID, id > 0 {
            if let local = QQLocalMusicCatalog.lyrics(id: id), let last = local.lines.last?.vocalEnd,
               last <= record.duration + 4 { return local }
            if let online = try? await qqWordLyrics(id: id), let last = online.lines.last?.vocalEnd,
               last <= record.duration + 4 { return online }
        }
        try Task.checkCancellation()
        let folder = track.source == .qqMusic ? "qq-lyrics" : "ncm-lyrics"
        let url = URL(string: "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/")!
            .appendingPathComponent(folder).appendingPathComponent(record.id + ".yrc")
        let request = URLRequest(url: url, timeoutInterval: 3)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let limit = 256 * 1024
        guard response.expectedContentLength <= limit else { return nil }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { return nil }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard let text = String(data: data, encoding: .utf8),
              let lyrics = SongLyrics(wordTimed: text),
              let last = lyrics.lines.last, (last.vocalEnd ?? last.time) <= record.duration + 4 else { return nil }
        return lyrics
    }

    private func resolveFastQQMid(for track: NowPlayingTrack, key: MusicRecordingKey) async throws -> String? {
        if let hit = qqMidCache.get(key) { return hit }
        if let existing = inFlightQQMids[key] {
            return try await existing.value
        }
        let task = Task<String?, Error> { [track] in
            let query = track.title + " " + track.artist
            let response: QQSmartbox = try await self.fetch(
                "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg",
                ["format": "json", "key": query],
                referer: "https://y.qq.com/"
            )
            let items = response.data?.song?.itemlist ?? []
            guard !items.isEmpty else { return nil }
            let probe = NowPlayingTrack(
                source: track.source, trackID: track.trackID,
                title: track.title, artist: track.artist, album: "",
                duration: 0, elapsedAtSnapshot: 0, isPlaying: track.isPlaying
            )
            let candidates = items.map { item -> (title: String, artists: [String], duration: Double, album: String) in
                let singers = item.singer.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
                return (item.name, singers.isEmpty ? [item.singer] : singers, 0, "")
            }
            guard let index = DesktopPlayerMetadata.recordingIndex(for: probe, candidates: candidates) else { return nil }
            let mid = items[index].mid
            return mid.isEmpty ? nil : mid
        }
        inFlightQQMids[key] = task
        defer { inFlightQQMids[key] = nil }
        let mid = try await task.value
        if let mid { qqMidCache.set(key, value: mid) }
        return mid
    }

    private func resolveQQDetail(mid: String, track: NowPlayingTrack) async throws -> Recording? {
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return nil }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "songinfo": [
                "method": "get_song_detail_yqq",
                "module": "music.pf_song_detail_svr",
                "param": ["song_mid": mid]
            ]
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let data = try await Self.data(for: request, in: session, limit: 256 * 1024)
        let reply = try JSONDecoder().decode(QQSongDetailResponse.self, from: data)
        guard let info = reply.songinfo?.data?.track_info, !info.mid.isEmpty else { return nil }
        let candidates = [(info.name, info.singer.map(\.name), info.interval, info.album.name)]
        guard DesktopPlayerMetadata.recordingIndex(for: track, candidates: candidates) != nil else { return nil }
        return Recording(id: info.mid, album: info.album.name, duration: info.interval, artwork: Self.qqArtworkURL(albumMID: info.album.mid), qqSongID: info.id)
    }

    private func resolveRecording(for track: NowPlayingTrack, key: MusicRecordingKey) async throws -> Recording? {
        let query = track.title + " " + track.artist
        switch track.source {
        case .qqMusic:
            if let local = QQLocalMusicCatalog.recording(for: track) { return local }
            // Primary fast path: smartbox (~210ms) + get_song_detail_yqq (~300ms), ~7x faster than legacy client_search_cp.
            if let fastMid = try? await resolveFastQQMid(for: track, key: key),
               let verified = try? await resolveQQDetail(mid: fastMid, track: track) {
                return verified
            }
            // Fallback for niche/live editions outside smartbox top suggestions.
            let response: QQSearch = try await fetch(
                "https://c.y.qq.com/soso/fcgi-bin/client_search_cp",
                ["format": "json", "w": query, "p": "1", "n": "10"],
                referer: "https://y.qq.com/"
            )
            let songs = response.data.song.list
            guard let index = DesktopPlayerMetadata.recordingIndex(for: track, candidates: songs.map {
                ($0.songname, $0.singer.map(\.name), $0.interval, $0.albumname)
            }) else { return nil }
            let song = songs[index]
            guard !song.songmid.isEmpty else { return nil }
            return Recording(id: song.songmid, album: song.albumname, duration: song.interval, artwork: Self.qqArtworkURL(albumMID: song.albummid), qqSongID: song.songid)

        case .netEase:
            let response: NetEaseSearch = try await fetch(
                "https://music.163.com/api/search/get/web",
                ["s": query, "type": "1", "limit": "10"],
                referer: "https://music.163.com/"
            )
            let songs = response.result.songs ?? []
            guard let index = DesktopPlayerMetadata.recordingIndex(for: track, candidates: songs.map {
                ($0.name, $0.artists.map(\.name), $0.duration / 1000, $0.album.name)
            }) else { return nil }
            let song = songs[index]
            var image = song.album.picUrl
            if image == nil {
                let detail: NetEaseDetail = try await fetch(
                    "https://music.163.com/api/song/detail",
                    ["id": "\(song.id)", "ids": "[\(song.id)]"],
                    referer: "https://music.163.com/"
                )
                image = detail.songs.first(where: { $0.id == song.id })?.album.picUrl
            }
            let allowed = image?.host?.hasSuffix(".music.126.net") == true
            var url = image.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            url?.scheme = "https"
            url?.queryItems = [.init(name: "param", value: "300y300")]
            return Recording(id: "\(song.id)", album: song.album.name, duration: song.duration / 1000, artwork: allowed ? url?.url : nil)

        default:
            return nil
        }
    }

    static func qqArtworkURL(albumMID mid: String) -> URL? {
        let validMID = !mid.isEmpty && mid.count <= 32
            && mid.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        return validMID ? URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(mid).jpg") : nil
    }

    private func fetch<T: Decodable>(_ endpoint: String, _ parameters: [String: String], referer: String? = nil) async throws -> T {
        var components = URLComponents(string: endpoint)
        components?.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        let data = try await Self.data(for: request, in: session, limit: 384 * 1024)
        return try JSONDecoder().decode(T.self, from: data)
    }

    nonisolated static func data(for request: URLRequest, in session: URLSession, limit: Int) async throws -> Data {
        do {
            return try await BoundedHTTPFetcher.fetch(
                request,
                in: session,
                limit: limit,
                acceptableStatusCodes: 200...200
            )
        } catch let error as BoundedHTTPFetchError {
            switch error {
            case .contentLengthExceedsLimit, .responseExceedsLimit:
                throw URLError(.dataLengthExceedsMaximum)
            case .unacceptableStatus, .invalidResponse, .disallowedRedirect:
                throw URLError(.badServerResponse)
            }
        }
    }
}
