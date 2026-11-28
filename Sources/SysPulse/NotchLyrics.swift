import Foundation
import SysPulseCore

actor NotchLyrics {
    static let shared = NotchLyrics()
    private let cache = LRUCache<MusicRecordingKey, SongLyrics>(capacity: 16)
    private enum WordTiming { case found(SongLyrics), unavailable }
    private let wordCache = LRUCache<MusicRecordingKey, WordTiming>(capacity: 16)
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    func wordTiming(_ track: NowPlayingTrack) async throws -> SongLyrics? {
        let key = MusicRecordingKey(track)
        if let cached = wordCache.get(key) {
            if case let .found(lyrics) = cached { return lyrics }
            return nil
        }
        let words = try await DesktopMusicCatalog.shared.wordTimedLyrics(for: track)
        try Task.checkCancellation()
        wordCache.set(key, value: words.map(WordTiming.found) ?? .unavailable)
        return words
    }

    func timeline(_ lyrics: SongLyrics, for track: NowPlayingTrack) async -> PlayerLyricTimeline? {
        guard let recording = try? await DesktopMusicCatalog.shared.recording(for: track), recording.duration > 0 else { return nil }
        return PlayerLyricTimeline(lyrics: lyrics, duration: recording.duration)
    }

    func lookup(_ track: NowPlayingTrack) async throws -> SongLyrics? {
        let key = MusicRecordingKey(track)
        if let hit = cache.get(key) { return hit }
        if track.source.usesAccessibility {
            if let lyrics = try? await DesktopMusicCatalog.shared.lyrics(for: track) {
                try Task.checkCancellation()
                cache.set(key, value: lyrics)
                return lyrics
            }
            try Task.checkCancellation()
        }
        guard !track.artist.isEmpty, var url = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        url.queryItems = [.init(name: "track_name", value: track.title), .init(name: "artist_name", value: track.artist)]
        guard let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint)
        request.setValue("SysPulse (macOS)", forHTTPHeaderField: "User-Agent")
        let data = try await DesktopMusicCatalog.data(for: request, in: session, limit: 512 * 1024)
        let entries = try JSONDecoder().decode([LyricsRecording].self, from: data)
        let lyrics = LyricsRecording.match(entries, track: track)
        if let lyrics { cache.set(key, value: lyrics) }
        return lyrics
    }
}
