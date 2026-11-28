import Foundation
import SysPulseCore

actor NotchLyrics {
    static let shared = NotchLyrics()
    private let cache = LRUCache<String, SongLyrics>(capacity: 16)
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    func lookup(_ track: NowPlayingTrack) async throws -> SongLyrics? {
        if let hit = cache.get(track.trackID) { return hit }
        guard !track.artist.isEmpty, var url = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        url.queryItems = [.init(name: "track_name", value: track.title), .init(name: "artist_name", value: track.artist)]
        guard let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint)
        request.setValue("SysPulse (macOS)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        let limit = 512 * 1024
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        try Task.checkCancellation()
        let entries = try JSONDecoder().decode([LyricsRecording].self, from: data)
        let lyrics = LyricsRecording.match(entries, track: track)
        if let lyrics { cache.set(track.trackID, value: lyrics) }
        return lyrics
    }
}
