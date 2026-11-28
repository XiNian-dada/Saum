import Foundation
import SysPulseCore

/// AX clients supply no album of their own. An album filled in by the catalog must not restart a lookup.
struct MusicRecordingKey: Hashable, Sendable {
    let id: String
    let duration: TimeInterval
    let album: String

    init(_ track: NowPlayingTrack) {
        id = track.trackID
        duration = track.duration
        album = track.source.usesAccessibility ? "" : track.album
    }
}

/// Only an exact title/artist recording may supply another app's album art or lyrics.
actor DesktopMusicCatalog {
    static let shared = DesktopMusicCatalog()
    struct Recording: Sendable {
        let id: String
        let album: String
        let artwork: URL?
    }
    private struct QQSearch: Decodable {
        struct Payload: Decodable { let song: Songs }
        struct Songs: Decodable { let list: [Song] }
        struct Artist: Decodable { let name: String }
        struct Song: Decodable {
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
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    func recording(for track: NowPlayingTrack) async throws -> Recording? {
        guard track.source.usesAccessibility, !track.artist.isEmpty else { return nil }
        let key = MusicRecordingKey(track)
        if let hit = cache.get(key) { return hit }
        let query = track.title + " " + track.artist
        let result: Recording?
        switch track.source {
        case .qqMusic:
            let response: QQSearch = try await fetch("https://c.y.qq.com/soso/fcgi-bin/client_search_cp", ["format": "json", "w": query, "p": "1", "n": "10"])
            let songs = response.data.song.list
            guard let index = DesktopPlayerMetadata.recordingIndex(for: track, candidates: songs.map {
                ($0.songname, $0.singer.map(\.name), $0.interval, $0.albumname)
            }) else { return nil }
            let song = songs[index]
            guard !song.songmid.isEmpty else { return nil }
            let mid = song.albummid
            let validMID = !mid.isEmpty && mid.count <= 32 && mid.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
            result = Recording(id: song.songmid, album: song.albumname,
                               artwork: validMID ? URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(mid).jpg") : nil)
        case .netEase:
            let response: NetEaseSearch = try await fetch("https://music.163.com/api/search/get/web", ["s": query, "type": "1", "limit": "10"])
            let songs = response.result.songs ?? []
            guard let index = DesktopPlayerMetadata.recordingIndex(for: track, candidates: songs.map {
                ($0.name, $0.artists.map(\.name), $0.duration / 1000, $0.album.name)
            }) else { return nil }
            let song = songs[index]
            var image = song.album.picUrl
            if image == nil {
                let detail: NetEaseDetail = try await fetch("https://music.163.com/api/song/detail", ["id": "\(song.id)", "ids": "[\(song.id)]"])
                image = detail.songs.first(where: { $0.id == song.id })?.album.picUrl
            }
            let allowed = image?.host?.hasSuffix(".music.126.net") == true
            var url = image.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            url?.scheme = "https"
            url?.queryItems = [.init(name: "param", value: "300y300")]
            result = Recording(id: "\(song.id)", album: song.album.name, artwork: allowed ? url?.url : nil)
        default: return nil
        }
        if let result { cache.set(key, value: result) }
        return result
    }

    func lyrics(for track: NowPlayingTrack) async throws -> SongLyrics? {
        guard let recording = try await recording(for: track) else { return nil }
        let text: String?
        switch track.source {
        case .qqMusic:
            let reply: QQLyrics = try await fetch("https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg", ["songmid": recording.id, "format": "json", "nobase64": "1"], referer: "https://y.qq.com/")
            text = reply.code == 0 ? reply.lyric : nil
        case .netEase:
            let reply: NetEaseLyrics = try await fetch("https://music.163.com/api/song/lyric", ["id": recording.id, "lv": "-1"])
            text = reply.lrc?.lyric
        default: return nil
        }
        return SongLyrics(synced: text, plain: nil)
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
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }
}
