import Foundation
import SaumCore

actor NotchLyrics {
    static let shared = NotchLyrics()
    private static let maxCachedLyricBytes = 512 * 1_024
    private static let maxCacheBytes = 8 * 1_024 * 1_024
    private static let maxEntriesPerKind = 16

    private struct CacheKey: Hashable {
        enum Kind { case lyrics, wordTiming }
        let recording: MusicRecordingKey
        let kind: Kind
    }

    private struct CacheEntry {
        let lyrics: SongLyrics?
        let bytes: Int
    }

    private var epoch: UInt64 = 0
    private var totalCacheBytes = 0
    private var cache: [CacheKey: CacheEntry] = [:]
    private var cacheOrder: [CacheKey] = []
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
        let key = CacheKey(recording: MusicRecordingKey(track), kind: .wordTiming)
        if let cached = cachedEntry(for: key) { return cached.lyrics }
        let requestEpoch = epoch
        let words = try await DesktopMusicCatalog.shared.wordTimedLyrics(for: track)
        try Task.checkCancellation()
        guard requestEpoch == epoch else { return nil }
        cacheLyrics(words, for: key)
        return words
    }

    func timeline(_ lyrics: SongLyrics, for track: NowPlayingTrack) async -> PlayerLyricTimeline? {
        let requestEpoch = epoch
        guard let recording = try? await DesktopMusicCatalog.shared.recording(for: track),
              requestEpoch == epoch, !Task.isCancelled, recording.duration > 0 else { return nil }
        return PlayerLyricTimeline(lyrics: lyrics, duration: recording.duration)
    }

    func lookup(_ track: NowPlayingTrack) async throws -> SongLyrics? {
        let key = CacheKey(recording: MusicRecordingKey(track), kind: .lyrics)
        if let hit = cachedEntry(for: key) { return hit.lyrics }
        let requestEpoch = epoch
        if track.source.usesAccessibility {
            let desktopLyrics = try? await DesktopMusicCatalog.shared.lyrics(for: track)
            try Task.checkCancellation()
            guard requestEpoch == epoch else { return nil }
            if let lyrics = desktopLyrics {
                cacheLyrics(lyrics, for: key)
                return lyrics
            }
        }
        guard !track.artist.isEmpty, var url = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        url.queryItems = [.init(name: "track_name", value: track.title), .init(name: "artist_name", value: track.artist)]
        guard let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint)
        request.setValue("Saum (macOS)", forHTTPHeaderField: "User-Agent")
        let data = try await DesktopMusicCatalog.data(for: request, in: session, limit: 512 * 1024)
        try Task.checkCancellation()
        guard requestEpoch == epoch else { return nil }
        let entries = try JSONDecoder().decode([LyricsRecording].self, from: data)
        let lyrics = LyricsRecording.match(entries, track: track)
        if let lyrics { cacheLyrics(lyrics, for: key) }
        return lyrics
    }

    func clearCaches() {
        epoch &+= 1
        totalCacheBytes = 0
        cache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
    }

    private func lyricBytes(_ lyrics: SongLyrics) -> Int {
        lyrics.plain.utf8.count + lyrics.lines.reduce(0) { total, line in
            total + line.text.utf8.count + line.words.reduce(0) { $0 + $1.text.utf8.count }
        }
    }

    private func cachedEntry(for key: CacheKey) -> CacheEntry? {
        guard let entry = cache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        return entry
    }

    private func cacheLyrics(_ lyrics: SongLyrics?, for key: CacheKey) {
        let bytes = lyrics.map(lyricBytes) ?? 0
        guard bytes <= Self.maxCachedLyricBytes else { return }
        removeCacheEntry(for: key)
        let sameKind = cacheOrder.filter { $0.kind == key.kind }
        if sameKind.count >= Self.maxEntriesPerKind, let oldest = sameKind.first {
            removeCacheEntry(for: oldest)
        }
        while totalCacheBytes + bytes > Self.maxCacheBytes, let oldest = cacheOrder.first {
            removeCacheEntry(for: oldest)
        }
        cache[key] = CacheEntry(lyrics: lyrics, bytes: bytes)
        cacheOrder.append(key)
        totalCacheBytes += bytes
    }

    private func removeCacheEntry(for key: CacheKey) {
        guard let entry = cache.removeValue(forKey: key) else { return }
        cacheOrder.removeAll { $0 == key }
        totalCacheBytes -= entry.bytes
    }
}
