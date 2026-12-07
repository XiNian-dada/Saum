import Foundation

public struct SongLyrics: Sendable, Equatable {
    public struct Word: Sendable, Equatable {
        public let text: String
        public let start: TimeInterval
        public let end: TimeInterval

        private var attack: TimeInterval { min(0.09, (end - start) / 2) }

        public func highlightOpacity(at time: TimeInterval) -> Double {
            if time < start { return 0.48 }
            if time >= end { return 0.79 }
            return 0.84 + 0.16 * min(1, (time - start) / attack)
        }

        public func nextHighlightChange(after time: TimeInterval) -> TimeInterval? {
            if time < start { return start }
            if time >= end { return nil }
            let attackEnd = start + attack
            return time < attackEnd ? min(attackEnd, time + 1.0 / 30) : end
        }

        /// Continuous Apple Music Sing animation envelope for a single timed syllable/word.
        public struct Motion: Sendable, Equatable {
            /// Left-to-right liquid illumination fraction in `0...1` (stays `1` once sung).
            public let fill: Double
            /// Buoyant upward float factor (`0` resting, `~1.0` active, up to `~1.2` on sustained notes).
            public let lift: Double
            /// Luminous vocal glow halo intensity (`0` idle, peaking during active vocals and decaying smoothly).
            public let glow: Double

            public init(fill: Double, lift: Double, glow: Double) {
                self.fill = fill
                self.lift = lift
                self.glow = glow
            }
        }

        /// Computes continuous Apple Music Sing motion: a smooth rising-tide silk float (sung syllables
        /// rise once and stay gracefully elevated without popping up and down), continuous liquid fill,
        /// and gentle lyrical swell reserved for genuinely sustained vocal notes (>= 0.65s).
        public func appleMusicMotion(at time: TimeInterval) -> Motion {
            let duration = max(0.06, end - start)
            let isSustained = (end - start) >= 0.65

            if time <= start {
                return Motion(fill: 0, lift: 0, glow: 0)
            }

            let elapsed = time - start
            // Monotonic rising-tide float: rises smoothly once and stays elevated at 1.0 (zero popcorn bounce).
            let riseWindow = max(0.32, min(0.58, duration))
            let uRise = min(1, elapsed / riseWindow)
            let baseRise = 1 - pow(1 - uRise, 4)

            if time < end {
                let raw = min(max(elapsed / duration, 0), 1)
                let smooth = raw * raw * (3 - 2 * raw)
                let fill = 0.80 * raw + 0.20 * smooth

                let swell = isSustained ? (0.38 * sin(raw * .pi)) : 0.0
                let lift = baseRise + swell

                let glowAttack = min(0.18, duration * 0.55)
                let uGlow = min(1, elapsed / max(0.04, glowAttack))
                let baseGlow = (1 - pow(1 - uGlow, 2)) * 0.85
                let glow = baseGlow + (isSustained ? (0.40 * sin(raw * .pi)) : 0.0)
                return Motion(fill: fill, lift: lift, glow: glow)
            }

            // After syllable ends: stays cleanly illuminated & elevated; glow dissolves continuously from 0.85 into a subtle sheen.
            let afterEnd = time - end
            let glowDecay: TimeInterval = isSustained ? 0.62 : 0.52
            let residualSheen = 0.16
            let glow: Double = {
                guard afterEnd < glowDecay else { return residualSheen }
                let u = min(max(afterEnd / glowDecay, 0), 1)
                let peak = 0.85
                return residualSheen + (peak - residualSheen) * pow(1 - u, 2.2)
            }()
            return Motion(fill: 1, lift: baseRise, glow: glow)
        }
    }

    public struct Line: Sendable, Equatable {
        public let time: TimeInterval
        public let text: String
        public var words: [Word] = []
        public var vocalEnd: TimeInterval? { words.last?.end }

        /// Keep the player's displayed script while applying word boundaries from its QRC recording.
        package func words(displaying displayed: String) -> [Word] {
            guard !words.isEmpty, !displayed.isEmpty else { return [] }
            if text == displayed { return words }
            let script = StringTransform("Traditional-Simplified")
            guard text.count == displayed.count,
                  let source = text.applyingTransform(script, reverse: false),
                  let target = displayed.applyingTransform(script, reverse: false), source == target else { return [] }
            var remaining = displayed[...]
            var result: [Word] = []
            for word in words {
                guard let end = remaining.index(remaining.startIndex, offsetBy: word.text.count, limitedBy: remaining.endIndex) else { return [] }
                result.append(Word(text: String(remaining[..<end]), start: word.start, end: word.end))
                remaining = remaining[end...]
            }
            return remaining.isEmpty ? result : []
        }
    }

    public let lines: [Line]
    public let plain: String

    private init(lines: [Line], plain: String) {
        self.lines = lines
        self.plain = plain
    }

    /// Converts Simplified Chinese lyrics to Traditional Chinese using full-line ICU phrase context
    /// while preserving exact per-word millisecond timing boundaries.
    public func convertingToTraditionalChinese() -> SongLyrics {
        let toTrad = StringTransform("Simplified-Traditional")
        let convertedLines: [Line] = lines.map { line in
            let tradText = line.text.applyingTransform(toTrad, reverse: false) ?? line.text
            guard !line.words.isEmpty else {
                return Line(time: line.time, text: tradText)
            }
            if tradText.count == line.text.count {
                var remaining = tradText[...]
                var convertedWords: [Word] = []
                convertedWords.reserveCapacity(line.words.count)
                var aligned = true
                for word in line.words {
                    guard let end = remaining.index(remaining.startIndex, offsetBy: word.text.count, limitedBy: remaining.endIndex) else {
                        aligned = false
                        break
                    }
                    convertedWords.append(Word(text: String(remaining[..<end]), start: word.start, end: word.end))
                    remaining = remaining[end...]
                }
                if aligned && remaining.isEmpty {
                    return Line(time: line.time, text: tradText, words: convertedWords)
                }
            }
            let fallbackWords = line.words.map { w in
                Word(text: w.text.applyingTransform(toTrad, reverse: false) ?? w.text, start: w.start, end: w.end)
            }
            return Line(time: line.time, text: tradText, words: fallbackWords)
        }
        let convertedPlain = plain.applyingTransform(toTrad, reverse: false) ?? plain
        return SongLyrics(lines: convertedLines, plain: convertedPlain)
    }

    /// Infers whether the desktop player is actively converting Simplified source lyrics into Traditional Chinese.
    /// Returns `true` for Traditional, `false` for Simplified, or `nil` when the line has no distinguishing characters.
    public static func detectsTraditionalPreference(displayed: String, source: String) -> Bool? {
        guard !displayed.isEmpty, !source.isEmpty else { return nil }
        let toSimp = StringTransform("Traditional-Simplified")
        let toTrad = StringTransform("Simplified-Traditional")
        guard let simpDisplayed = displayed.applyingTransform(toSimp, reverse: false),
              let simpSource = source.applyingTransform(toSimp, reverse: false),
              simpDisplayed == simpSource else {
            return nil
        }
        if displayed != source {
            if displayed != simpDisplayed && source == simpSource {
                return true
            }
            if displayed == simpDisplayed && source != simpSource {
                return false
            }
            return nil
        }
        // Displayed matches source identically: only conclude Simplified if source actually has Simplified-only characters.
        if let tradSource = source.applyingTransform(toTrad, reverse: false), tradSource != source, source == simpSource {
            return false
        }
        return nil
    }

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

    /// YRC stores absolute millisecond onsets and durations for each sung syllable.
    public init?(wordTimed text: String) {
        var parsed: [Line] = []
        for row in text.split(whereSeparator: \.isNewline).prefix(2000) where row.hasPrefix("[") {
            guard let headerEnd = row.firstIndex(of: "]"), row.utf8.count <= 16_384 else { continue }
            let header = row.dropFirst()[..<headerEnd].split(separator: ",")
            guard header.count == 2, let start = Int(header[0]), (0...86_400_000).contains(start) else { continue }
            var tail = row[row.index(after: headerEnd)...]
            var words: [Word] = []
            var pendingSpace = ""
            while !tail.isEmpty, words.count < 512 {
                guard tail.first == "(", let end = tail.firstIndex(of: ")") else { break }
                let fields = tail[tail.index(after: tail.startIndex)..<end].split(separator: ",")
                guard fields.count == 3, let ms = Int(fields[0]), let length = Int(fields[1]),
                      (0...86_400_000).contains(ms), (0...86_400_000).contains(length) else { break }
                tail = tail[tail.index(after: end)...]
                // Parentheses in sung text are literal unless they introduce a numeric timing tag.
                let nextTag = tail.range(of: #"\(\d+,\d+,\d+\)"#, options: .regularExpression)?.lowerBound ?? tail.endIndex
                let token = String(tail[..<nextTag])
                tail = tail[nextTag...]
                if length == 0 && token.allSatisfy(\.isWhitespace) {
                    pendingSpace += token
                    continue
                }
                let onset = Double(ms) / 1000
                guard ms >= start, onset >= (words.last?.start ?? 0) else { words.removeAll(); break }
                words.append(Word(text: pendingSpace + token, start: onset, end: Double(ms + length) / 1000))
                pendingSpace = ""
            }
            guard tail.isEmpty, !words.isEmpty else { continue }
            let lineText = words.map(\.text).joined()
            if !lineText.trimmingCharacters(in: .whitespaces).isEmpty {
                parsed.append(Line(time: Double(start) / 1000, text: lineText, words: words))
            }
        }
        guard !parsed.isEmpty else { return nil }
        lines = parsed.sorted { $0.time < $1.time }
        plain = lines.map(\.text).joined(separator: "\n")
    }

    /// QRC puts absolute millisecond timestamps *after* each sung token in a multiline XML attribute.
    package init?(qqXML xml: String) {
        guard let start = xml.range(of: "LyricContent=\""),
              let end = xml.range(of: "\"/>", range: start.upperBound..<xml.endIndex) else { return nil }
        let body = xml[start.upperBound..<end.lowerBound]
        let timing = /\((\d{1,8}),(\d{1,8})\)/
        var offset: TimeInterval = 0
        var parsed: [Line] = []
        for row in body.split(whereSeparator: \.isNewline).prefix(2000) {
            if row.hasPrefix("[offset:"), let endBracket = row.firstIndex(of: "]") {
                let rawTag = row[row.index(row.startIndex, offsetBy: 8)..<endBracket]
                if let ms = Double(rawTag), ms.isFinite, (-60_000...60_000).contains(ms) {
                    offset = ms / 1000
                }
                continue
            }
            guard row.first == "[", row.utf8.count <= 16_384, let bracket = row.firstIndex(of: "]") else { continue }
            let header = row.dropFirst()[..<bracket].split(separator: ",")
            guard header.count == 2, let ms = Int(header[0]), (0...86_400_000).contains(ms) else { continue }
            let content = row[row.index(after: bracket)...]
            var cursor = content.startIndex
            var words: [Word] = []
            for match in content.matches(of: timing).prefix(512) {
                guard let onset = Int(match.1), let length = Int(match.2), onset >= ms, onset + length <= 86_400_000,
                      Double(onset) / 1000 >= (words.last?.start ?? 0) else { break }
                let token = String(content[cursor..<match.range.lowerBound])
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
                    .replacingOccurrences(of: "&amp;", with: "&")
                if !token.isEmpty {
                    words.append(Word(text: token, start: Double(onset) / 1000, end: Double(onset + length) / 1000))
                }
                cursor = match.range.upperBound
            }
            guard cursor == content.endIndex, !words.isEmpty else { continue }
            parsed.append(Line(time: Double(ms) / 1000, text: words.map(\.text).joined(), words: words))
        }
        guard !parsed.isEmpty else { return nil }
        let shifted = parsed.map { line -> Line in
            guard offset != 0 else { return line }
            let shiftedTime = max(0, line.time - offset)
            let shiftedWords = line.words.map { w in
                let s = max(0, w.start - offset)
                return Word(text: w.text, start: s, end: max(s, w.end - offset))
            }
            return Line(time: shiftedTime, text: line.text, words: shiftedWords)
        }
        lines = shifted.sorted { $0.time < $1.time }
        plain = lines.map(\.text).joined(separator: "\n")
    }

    public struct Frame: Sendable, Equatable {
        public let previousIndex: Int?
        public let activeIndex: Int?
        public let nextIndex: Int?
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

        func prevNonEmpty(before idx: Int) -> (index: Int, line: Line)? {
            var i = min(lines.count - 1, idx - 1)
            while i >= 0 {
                if !lines[i].text.isEmpty { return (i, lines[i]) }
                i -= 1
            }
            return nil
        }

        // Before the first timed line: instrumental intro
        if rawIndex < 0 {
            let upcoming = nextNonEmpty(after: -1)
            let wake = upcoming?.line.time ?? lines.first?.time
            return Frame(
                previousIndex: nil,
                activeIndex: nil,
                nextIndex: upcoming?.index,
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
        let previous = prevNonEmpty(before: rawIndex)
        let upcoming = nextNonEmpty(after: rawIndex)

        // Explicit blank timestamp marker in LRC indicates an instrumental interlude
        if current.text.isEmpty {
            return Frame(
                previousIndex: previous?.index,
                activeIndex: nil,
                nextIndex: upcoming?.index,
                previousText: previous?.line.text,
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
        let lineEnd = current.vocalEnd ?? (current.time + clampedSweep)
        let progress = min(max((safeElapsed - current.time) / clampedSweep, 0), 1)

        // Only word timing identifies an actual vocal end. LRC stays active until its next stamped line.
        let interludeAt = current.vocalEnd.flatMap { end in
            (nextRawTime ?? trackDuration) - end > 1.5 ? end : nil
        }

        if let cutoff = interludeAt, safeElapsed >= cutoff {
            return Frame(
                previousIndex: rawIndex,
                activeIndex: nil,
                nextIndex: upcoming?.index,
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
            if let cutoff = interludeAt, cutoff > safeElapsed {
                return cutoff
            }
            return nextRawTime
        }()

        return Frame(
            previousIndex: previous?.index,
            activeIndex: rawIndex,
            nextIndex: upcoming?.index,
            previousText: previous?.line.text,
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

    /// Matches live player cue text against nearby timed lines without prematurely dropping
    /// word timings during long (> 2.5s) lines or right at line-end / interlude boundaries.
    public func matchedWords(displaying cueText: String, at elapsed: TimeInterval, near activeIndex: Int?) -> [Word] {
        guard !lines.isEmpty, !cueText.isEmpty else { return [] }
        let candidates: [Int]
        if let idx = activeIndex {
            candidates = [idx, idx + 1, idx - 1, idx - 2].filter { lines.indices.contains($0) }
        } else {
            let nearest = lines.lastIndex(where: { $0.time <= elapsed + 2.5 }) ?? 0
            candidates = [nearest, nearest - 1, nearest + 1].filter { lines.indices.contains($0) }
        }
        for i in candidates {
            let start = lines[i].time
            let nextStart = (i + 1 < lines.count) ? lines[i + 1].time : (start + 8.0)
            let end = lines[i].words.last?.end ?? nextStart
            guard i == activeIndex || (elapsed >= start - 2.5 && elapsed <= end + 2.5) else { continue }
            let matched = lines[i].words(displaying: cueText)
            if !matched.isEmpty { return matched }
        }
        return []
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
