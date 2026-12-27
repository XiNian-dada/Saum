import Foundation
import SaumCore

actor NotchLyrics {
    static let shared = NotchLyrics()
    private static let maxCachedLyricBytes = 512 * 1_024
    private static let maxCacheBytes = 8 * 1_024 * 1_024
    private let cache = LRUCache<MusicRecordingKey, SongLyrics>(capacity: 16)
    private enum WordTiming { case found(SongLyrics), unavailable }
    private let wordCache = LRUCache<MusicRecordingKey, WordTiming>(capacity: 16)
    private var cacheBytes = 0
    private var wordCacheBytes = 0
    private var cacheByteEstimates: [MusicRecordingKey: Int] = [:]
    private var wordCacheByteEstimates: [MusicRecordingKey: Int] = [:]
    private var cacheOrder: [MusicRecordingKey] = []
    private var wordCacheOrder: [MusicRecordingKey] = []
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
            touch(key, in: &wordCacheOrder)
            if case let .found(lyrics) = cached { return lyrics }
            return nil
        }
        let words = try await DesktopMusicCatalog.shared.wordTimedLyrics(for: track)
        try Task.checkCancellation()
        let value = words.map(WordTiming.found) ?? .unavailable
        cacheWordTiming(value, for: key)
        return words
    }

    func timeline(_ lyrics: SongLyrics, for track: NowPlayingTrack) async -> PlayerLyricTimeline? {
        guard let recording = try? await DesktopMusicCatalog.shared.recording(for: track), recording.duration > 0 else { return nil }
        return PlayerLyricTimeline(lyrics: lyrics, duration: recording.duration)
    }

    func lookup(_ track: NowPlayingTrack) async throws -> SongLyrics? {
        let key = MusicRecordingKey(track)
        if let hit = cache.get(key) {
            touch(key, in: &cacheOrder)
            return hit
        }
        if track.source.usesAccessibility {
            if let lyrics = try? await DesktopMusicCatalog.shared.lyrics(for: track) {
                try Task.checkCancellation()
                cacheLyrics(lyrics, for: key)
                return lyrics
            }
            try Task.checkCancellation()
        }
        guard !track.artist.isEmpty, var url = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        url.queryItems = [.init(name: "track_name", value: track.title), .init(name: "artist_name", value: track.artist)]
        guard let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint)
        request.setValue("Saum (macOS)", forHTTPHeaderField: "User-Agent")
        let data = try await DesktopMusicCatalog.data(for: request, in: session, limit: 512 * 1024)
        let entries = try JSONDecoder().decode([LyricsRecording].self, from: data)
        let lyrics = LyricsRecording.match(entries, track: track)
        if let lyrics { cacheLyrics(lyrics, for: key) }
        return lyrics
    }

    func clearCaches() {
        cache.removeAll(keepingCapacity: false)
        wordCache.removeAll(keepingCapacity: false)
        cacheBytes = 0
        wordCacheBytes = 0
        cacheByteEstimates.removeAll(keepingCapacity: false)
        wordCacheByteEstimates.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
        wordCacheOrder.removeAll(keepingCapacity: false)
    }

    private func lyricBytes(_ lyrics: SongLyrics) -> Int {
        lyrics.plain.utf8.count + lyrics.lines.reduce(0) { total, line in
            total + line.text.utf8.count + line.words.reduce(0) { $0 + $1.text.utf8.count }
        }
    }

    private func cacheLyrics(_ lyrics: SongLyrics, for key: MusicRecordingKey) {
        let bytes = lyricBytes(lyrics)
        guard bytes <= Self.maxCachedLyricBytes else { return }
        let replacing = cacheByteEstimates[key] != nil
        if let previous = cacheByteEstimates.removeValue(forKey: key) {
            cacheBytes = max(0, cacheBytes - previous)
        }
        remove(key, from: &cacheOrder)
        if cacheBytes + bytes > Self.maxCacheBytes {
            cache.removeAll(keepingCapacity: true)
            cacheBytes = 0
            cacheByteEstimates.removeAll(keepingCapacity: true)
            cacheOrder.removeAll(keepingCapacity: true)
        } else if !replacing, cache.count >= cache.capacity {
            guard let evicted = cacheOrder.first else {
                cache.removeAll(keepingCapacity: true)
                cacheBytes = 0
                cacheByteEstimates.removeAll(keepingCapacity: true)
                cacheOrder.removeAll(keepingCapacity: true)
                cache.set(key, value: lyrics)
                cacheByteEstimates[key] = bytes
                cacheOrder.append(key)
                cacheBytes = bytes
                return
            }
            cacheOrder.removeFirst()
            cacheBytes = max(0, cacheBytes - (cacheByteEstimates.removeValue(forKey: evicted) ?? 0))
        }
        cache.set(key, value: lyrics)
        cacheByteEstimates[key] = bytes
        cacheOrder.append(key)
        cacheBytes += bytes
    }

    private func cacheWordTiming(_ value: WordTiming, for key: MusicRecordingKey) {
        let bytes: Int = switch value {
        case .found(let lyrics): lyricBytes(lyrics)
        case .unavailable: 0
        }
        guard bytes <= Self.maxCachedLyricBytes else { return }
        let replacing = wordCacheByteEstimates[key] != nil
        if let previous = wordCacheByteEstimates.removeValue(forKey: key) {
            wordCacheBytes = max(0, wordCacheBytes - previous)
        }
        remove(key, from: &wordCacheOrder)
        if wordCacheBytes + bytes > Self.maxCacheBytes {
            wordCache.removeAll(keepingCapacity: true)
            wordCacheBytes = 0
            wordCacheByteEstimates.removeAll(keepingCapacity: true)
            wordCacheOrder.removeAll(keepingCapacity: true)
        } else if !replacing, wordCache.count >= wordCache.capacity {
            guard let evicted = wordCacheOrder.first else {
                wordCache.removeAll(keepingCapacity: true)
                wordCacheBytes = 0
                wordCacheByteEstimates.removeAll(keepingCapacity: true)
                wordCacheOrder.removeAll(keepingCapacity: true)
                wordCache.set(key, value: value)
                wordCacheByteEstimates[key] = bytes
                wordCacheOrder.append(key)
                wordCacheBytes = bytes
                return
            }
            wordCacheOrder.removeFirst()
            wordCacheBytes = max(0, wordCacheBytes - (wordCacheByteEstimates.removeValue(forKey: evicted) ?? 0))
        }
        wordCache.set(key, value: value)
        wordCacheByteEstimates[key] = bytes
        wordCacheOrder.append(key)
        wordCacheBytes += bytes
    }

    private func touch(_ key: MusicRecordingKey, in order: inout [MusicRecordingKey]) {
        remove(key, from: &order)
        order.append(key)
    }

    private func remove(_ key: MusicRecordingKey, from order: inout [MusicRecordingKey]) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
    }
}
