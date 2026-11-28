import Foundation

public struct SongLyrics: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public let time: TimeInterval
        public let text: String
    }

    public let lines: [Line]
    public let plain: String

    public init?(synced: String?, plain: String?) {
        var timed: [Line] = []
        var offset: TimeInterval = 0
        for row in (synced ?? "").split(whereSeparator: \.isNewline).prefix(2000) {
            var remainder = row[...]
            var times: [Double] = []
            while remainder.first == "[", let end = remainder.firstIndex(of: "]") {
                let tag = remainder[remainder.index(after: remainder.startIndex)..<end]
                remainder = remainder[remainder.index(after: end)...]
                if tag.hasPrefix("offset:"), let ms = Double(tag.dropFirst(7)), ms.isFinite {
                    offset = ms / 1000
                } else {
                    let parts = tag.split(separator: ":")
                    if parts.count == 2, let m = Int(parts[0]), (0...1440).contains(m),
                       let s = Double(parts[1]), (0..<60).contains(s) { times.append(Double(m * 60) + s) }
                }
            }
            let text = remainder.trimmingCharacters(in: .whitespaces)
            for time in times { timed.append(Line(time: time, text: text)) }
        }
        lines = timed.sorted { $0.time < $1.time }.map { Line(time: max(0, $0.time - offset), text: $0.text) }
        let supplied = plain?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.plain = supplied.isEmpty ? lines.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") : supplied
        if self.plain.isEmpty { return nil }
    }

    public struct Frame: Sendable, Equatable {
        public let activeIndex: Int?
        public let previousText: String?
        public let activeText: String?
        public let nextText: String?
        public let nextTime: TimeInterval?
        public let lineStart: TimeInterval
        public let lineEnd: TimeInterval
        public let isInterlude: Bool
        public let activeProgress: Double
        public let nextWakeTime: TimeInterval?

        public var sweepDuration: TimeInterval {
            max(0.5, lineEnd - lineStart)
        }
    }

    public func line(at elapsed: TimeInterval) -> String? {
        var lower = 0, upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].time <= elapsed { lower = middle + 1 } else { upper = middle }
        }
        return lower > 0 ? lines[lower - 1].text : nil
    }

    /// Computes the rich Apple Music lyric stage frame (active line, depth-of-field neighbor previews,
    /// interlude detection, normalized sweep progress, and exact next transition wake timestamp).
    public func frame(at elapsed: TimeInterval, trackDuration: TimeInterval = 0) -> Frame? {
        guard !lines.isEmpty else { return nil }
        let safeElapsed = elapsed.isFinite ? max(0, elapsed) : 0

        var lower = 0, upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].time <= safeElapsed { lower = middle + 1 } else { upper = middle }
        }
        let rawIndex = lower - 1

        func nextNonEmpty(after idx: Int) -> (index: Int, line: Line)? {
            var i = max(0, idx + 1)
            while i < lines.count {
                if !lines[i].text.isEmpty { return (i, lines[i]) }
                i += 1
            }
            return nil
        }

        func prevNonEmpty(before idx: Int) -> String? {
            var i = min(lines.count - 1, idx - 1)
            while i >= 0 {
                if !lines[i].text.isEmpty { return lines[i].text }
                i -= 1
            }
            return nil
        }

        // Before the first timed line: instrumental intro
        if rawIndex < 0 {
            let upcoming = nextNonEmpty(after: -1)
            let wake = upcoming?.line.time ?? lines.first?.time
            return Frame(
                activeIndex: nil,
                previousText: nil,
                activeText: nil,
                nextText: upcoming?.line.text,
                nextTime: upcoming?.line.time,
                lineStart: 0,
                lineEnd: wake ?? 0,
                isInterlude: true,
                activeProgress: 0,
                nextWakeTime: wake
            )
        }

        let current = lines[rawIndex]
        let upcoming = nextNonEmpty(after: rawIndex)

        // Explicit blank timestamp marker in LRC indicates an instrumental interlude
        if current.text.isEmpty {
            return Frame(
                activeIndex: nil,
                previousText: prevNonEmpty(before: rawIndex),
                activeText: nil,
                nextText: upcoming?.line.text,
                nextTime: upcoming?.line.time,
                lineStart: current.time,
                lineEnd: upcoming?.line.time ?? current.time,
                isInterlude: true,
                activeProgress: 0,
                nextWakeTime: upcoming?.line.time
            )
        }

        let nextRawTime: TimeInterval? = (rawIndex + 1 < lines.count) ? lines[rawIndex + 1].time : nil
        let fallbackDuration: TimeInterval = {
            if let nextRawTime, nextRawTime > current.time {
                return nextRawTime - current.time
            }
            if trackDuration > current.time + 0.5 {
                return trackDuration - current.time
            }
            return 4.5
        }()
        // Clamp visual sweep length so long instrumental tails never drag a short lyric for 30s+.
        let clampedSweep = min(max(fallbackDuration, 0.9), 10.0)
        let lineEnd = current.time + clampedSweep
        let progress = min(max((safeElapsed - current.time) / clampedSweep, 0), 1)

        // If a song has no explicit empty LRC marker but a huge >12s gap after the current vocal line finishes,
        // gracefully transition into interlude dots once the vocal sweep settles + 2.5s hold.
        let syntheticInterludeAt: TimeInterval? = {
            guard let nextRawTime, nextRawTime - current.time >= 13.0, upcoming != nil else { return nil }
            let cutoff = current.time + min(7.5, clampedSweep)
            return cutoff < nextRawTime - 2.0 ? cutoff : nil
        }()

        if let cutoff = syntheticInterludeAt, safeElapsed >= cutoff {
            return Frame(
                activeIndex: nil,
                previousText: current.text,
                activeText: nil,
                nextText: upcoming?.line.text,
                nextTime: upcoming?.line.time,
                lineStart: cutoff,
                lineEnd: upcoming?.line.time ?? cutoff,
                isInterlude: true,
                activeProgress: 0,
                nextWakeTime: upcoming?.line.time
            )
        }

        let wake: TimeInterval? = {
            if let cutoff = syntheticInterludeAt, cutoff > safeElapsed {
                return cutoff
            }
            return nextRawTime
        }()

        return Frame(
            activeIndex: rawIndex,
            previousText: prevNonEmpty(before: rawIndex),
            activeText: current.text,
            nextText: upcoming?.line.text,
            nextTime: upcoming?.line.time,
            lineStart: current.time,
            lineEnd: lineEnd,
            isInterlude: false,
            activeProgress: progress,
            nextWakeTime: wake
        )
    }
}

public struct LyricsRecording: Decodable, Sendable {
    public let trackName: String
    public let artistName: String
    public let albumName: String?
    public let duration: Double?
    public let plainLyrics: String?
    public let syncedLyrics: String?

    public static func match(_ records: [Self], track: NowPlayingTrack) -> SongLyrics? {
        func normalized(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: L10n.posixLocale)
        }
        let title = normalized(track.title), artist = normalized(track.artist), album = normalized(track.album)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        let exact = records.filter { normalized($0.trackName) == title && normalized($0.artistName) == artist }
        let sameAlbum = exact.filter { !album.isEmpty && normalized($0.albumName ?? "") == album }
        let candidates = sameAlbum.isEmpty ? exact : sameAlbum
        let sorted = candidates.sorted { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
        for candidate in track.duration > 0 ? sorted : candidates {
            if track.duration > 0, let d = candidate.duration, abs(d - track.duration) > 4 { continue }
            if let lyric = SongLyrics(synced: candidate.syncedLyrics, plain: candidate.plainLyrics) { return lyric }
        }
        return nil
    }
}
