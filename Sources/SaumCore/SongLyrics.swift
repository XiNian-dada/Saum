import Foundation

/// Architecture: parses timed and plain lyrics, calculates display frames, and matches recording metadata.
/// Invariants: timestamps are ordered, malformed cues are ignored, and instrumental gaps do not invent active words.
/// Troubleshooting: inspect timestamp parsing and adjacent cue boundaries when highlights start early or linger.
public struct SongLyrics: Sendable, Equatable {
    public struct Word: Sendable, Equatable, Hashable {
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

            // After a syllable ends, illumination holds while the glow fades into a subtle sheen.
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
            return SongLyrics.remapWords(words, to: displayed) ?? []
        }
    }

    public let lines: [Line]
    public let plain: String

    private init(lines: [Line], plain: String) {
        self.lines = lines
        self.plain = plain
    }

    private static func remapWords(_ words: [Word], to text: String) -> [Word]? {
        var remaining = text[...]
        var remapped: [Word] = []
        remapped.reserveCapacity(words.count)
        for word in words {
            guard let end = remaining.index(remaining.startIndex, offsetBy: word.text.count, limitedBy: remaining.endIndex) else {
                return nil
            }
            remapped.append(Word(text: String(remaining[..<end]), start: word.start, end: word.end))
            remaining = remaining[end...]
        }
        return remaining.isEmpty ? remapped : nil
    }

    private struct LyricParseBudget {
        static let maxTagsPerRow = 64
        static let maxParsedLines = 2_000
        static let maxRowUTF8Bytes = 16_384
        static let maxExpandedUTF8Bytes = 512 * 1_024

        var expandedUTF8Bytes = 0

        mutating func accepts(text: String, repetitions: Int) -> Bool {
            let bytes = text.utf8.count
            guard bytes <= Self.maxRowUTF8Bytes,
                  repetitions >= 0,
                  repetitions <= Self.maxParsedLines else { return false }
            let added = bytes.multipliedReportingOverflow(by: repetitions)
            guard !added.overflow else { return false }
            let total = expandedUTF8Bytes.addingReportingOverflow(added.partialValue)
            guard !total.overflow, total.partialValue <= Self.maxExpandedUTF8Bytes else { return false }
            expandedUTF8Bytes = total.partialValue
            return true
        }

        func acceptsFinalPlain(_ text: String) -> Bool {
            text.utf8.count <= Self.maxExpandedUTF8Bytes
        }
    }

    private static func strippingBOM(_ text: Substring) -> Substring {
        guard text.unicodeScalars.first == "\u{FEFF}" else { return text }
        return text[text.unicodeScalars.index(after: text.startIndex)...]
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
            if let convertedWords = Self.remapWords(line.words, to: tradText) {
                return Line(time: line.time, text: tradText, words: convertedWords)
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
        var budget = LyricParseBudget()
        let body = Self.strippingBOM((synced ?? "")[...])
        for row in body.split(whereSeparator: \.isNewline).prefix(LyricParseBudget.maxParsedLines) {
            guard row.utf8.count <= LyricParseBudget.maxRowUTF8Bytes else { return nil }
            var remainder = row[...]
            var times: [Double] = []
            var tagCount = 0
            while remainder.first == "[", let end = remainder.firstIndex(of: "]") {
                tagCount += 1
                guard tagCount <= LyricParseBudget.maxTagsPerRow else { return nil }
                let tag = remainder[remainder.index(after: remainder.startIndex)..<end]
                remainder = remainder[remainder.index(after: end)...]
                if tag.hasPrefix("offset:"), let ms = Double(tag.dropFirst(7)), ms.isFinite {
                    offset = min(60_000, max(-60_000, ms)) / 1000
                } else {
                    let parts = tag.split(separator: ":")
                    if parts.count == 2, let m = Int(parts[0]), (0...1440).contains(m),
                       let s = Double(parts[1]), (0..<60).contains(s) { times.append(Double(m * 60) + s) }
                }
            }
            let text = remainder.trimmingCharacters(in: .whitespaces)
            guard budget.accepts(text: text, repetitions: times.count),
                  timed.count + times.count <= LyricParseBudget.maxParsedLines else { return nil }
            for time in times { timed.append(Line(time: time, text: text)) }
        }
        lines = timed.sorted { $0.time < $1.time }.map { Line(time: max(0, $0.time - offset), text: $0.text) }
        let supplied = Self.strippingBOM((plain ?? "")[...]).trimmingCharacters(in: .whitespacesAndNewlines)
        self.plain = supplied.isEmpty ? lines.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") : supplied
        if self.plain.isEmpty || !budget.acceptsFinalPlain(self.plain) { return nil }
    }

    /// YRC stores absolute millisecond onsets and durations for each sung syllable.
    public init?(wordTimed text: String) {
        var parsed: [Line] = []
        var budget = LyricParseBudget()
        let body = Self.strippingBOM(text[...])
        for row in body.split(whereSeparator: \.isNewline).prefix(LyricParseBudget.maxParsedLines) where row.hasPrefix("[") {
            guard row.utf8.count <= LyricParseBudget.maxRowUTF8Bytes, let headerEnd = row.firstIndex(of: "]") else { continue }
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
                guard ms >= start, onset >= (words.last?.start ?? 0) else {
                    words.removeAll()
                    break
                }
                words.append(Word(text: pendingSpace + token, start: onset, end: Double(ms + length) / 1000))
                pendingSpace = ""
            }
            guard tail.isEmpty, !words.isEmpty else { continue }
            let lineText = words.map(\.text).joined()
            if !lineText.trimmingCharacters(in: .whitespaces).isEmpty {
                guard budget.accepts(text: lineText, repetitions: 1) else { return nil }
                parsed.append(Line(time: Double(start) / 1000, text: lineText, words: words))
            }
        }
        guard !parsed.isEmpty else { return nil }
        lines = parsed.sorted { $0.time < $1.time }
        plain = lines.map(\.text).joined(separator: "\n")
        guard budget.acceptsFinalPlain(plain) else { return nil }
    }

    /// QRC puts absolute millisecond timestamps *after* each sung token in a multiline XML attribute.
    private static func decodeHTMLEntities(_ text: String) -> String {
        let terminator = "\u{3B}"
        let entities = [
            ("&lt" + terminator, "<"),
            ("&gt" + terminator, ">"),
            ("&quot" + terminator, "\""),
            ("&apos" + terminator, "'"),
            ("&amp" + terminator, "&")
        ]
        return entities.reduce(text) { value, entity in
            value.replacingOccurrences(of: entity.0, with: entity.1)
        }
    }

    package init?(qqXML xml: String) {
        guard let start = xml.range(of: "LyricContent=\""),
              let end = xml.range(of: "\"/>", range: start.upperBound..<xml.endIndex) else { return nil }
        let body = Self.strippingBOM(xml[start.upperBound..<end.lowerBound])
        let timing = /\((\d{1,8}),(\d{1,8})\)/
        var offset: TimeInterval = 0
        var parsed: [Line] = []
        var budget = LyricParseBudget()
        for row in body.split(whereSeparator: \.isNewline).prefix(LyricParseBudget.maxParsedLines) {
            guard row.utf8.count <= LyricParseBudget.maxRowUTF8Bytes else { continue }
            if row.hasPrefix("[offset:"), let endBracket = row.firstIndex(of: "]") {
                let rawTag = row[row.index(row.startIndex, offsetBy: 8)..<endBracket]
                if let ms = Double(rawTag), ms.isFinite, (-60_000...60_000).contains(ms) {
                    offset = ms / 1000
                }
                continue
            }
            guard row.first == "[", let bracket = row.firstIndex(of: "]") else { continue }
            let header = row.dropFirst()[..<bracket].split(separator: ",")
            guard header.count == 2, let ms = Int(header[0]), (0...86_400_000).contains(ms) else { continue }
            let content = row[row.index(after: bracket)...]
            var cursor = content.startIndex
            var words: [Word] = []
            for match in content.matches(of: timing).prefix(512) {
                guard let onset = Int(match.1), let length = Int(match.2), onset >= ms, onset + length <= 86_400_000,
                      Double(onset) / 1000 >= (words.last?.start ?? 0) else { break }
                let token = Self.decodeHTMLEntities(String(content[cursor..<match.range.lowerBound]))
                if !token.isEmpty {
                    words.append(Word(text: token, start: Double(onset) / 1000, end: Double(onset + length) / 1000))
                }
                cursor = match.range.upperBound
            }
            guard cursor == content.endIndex, !words.isEmpty else { continue }
            let lineText = words.map(\.text).joined()
            guard budget.accepts(text: lineText, repetitions: 1) else { return nil }
            parsed.append(Line(time: Double(ms) / 1000, text: lineText, words: words))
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
        guard budget.acceptsFinalPlain(plain) else { return nil }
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

    private func upperBound(at time: TimeInterval) -> Int {
        var lower = 0
        var upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].time <= time { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }

    public func line(at elapsed: TimeInterval) -> String? {
        let index = upperBound(at: elapsed) - 1
        return index >= 0 ? lines[index].text : nil
    }

    private func timelineFrame(
        previous: (index: Int, text: String?)?,
        active: (index: Int, text: String?)?,
        next: (index: Int, line: Line)?,
        start: TimeInterval,
        end: TimeInterval,
        progress: Double,
        nextWakeTime: TimeInterval?
    ) -> Frame {
        Frame(
            previousIndex: previous?.index,
            activeIndex: active?.index,
            nextIndex: next?.index,
            previousText: previous?.text,
            activeText: active?.text,
            nextText: next?.line.text,
            nextTime: next?.line.time,
            lineStart: start,
            lineEnd: end,
            isInterlude: active.map { _ in false } ?? true,
            activeProgress: progress,
            nextWakeTime: nextWakeTime
        )
    }

    private func nonEmptyLine(startingAt index: Int, step: Int) -> (index: Int, line: Line)? {
        var cursor = index
        while lines.indices.contains(cursor) {
            if !lines[cursor].text.isEmpty { return (cursor, lines[cursor]) }
            cursor += step
        }
        return nil
    }

    /// Computes the rich Apple Music lyric stage frame (active line, depth-of-field neighbor previews,
    /// interlude detection, normalized sweep progress, and exact next transition wake timestamp).
    public func frame(at elapsed: TimeInterval, trackDuration: TimeInterval = 0) -> Frame? {
        guard !lines.isEmpty else { return nil }
        let safeElapsed = elapsed.isFinite ? max(0, elapsed) : 0

        let rawIndex = upperBound(at: safeElapsed) - 1

        // Before the first timed line: instrumental intro
        if rawIndex < 0 {
            let upcoming = nonEmptyLine(startingAt: 0, step: 1)
            let wake = upcoming?.line.time ?? lines.first?.time
            return timelineFrame(
                previous: nil, active: nil, next: upcoming, start: 0, end: wake ?? 0,
                progress: 0, nextWakeTime: wake
            )
        }

        let current = lines[rawIndex]
        let previous = nonEmptyLine(startingAt: rawIndex - 1, step: -1)
        let upcoming = nonEmptyLine(startingAt: rawIndex + 1, step: 1)

        // Explicit blank timestamp marker in LRC indicates an instrumental interlude
        if current.text.isEmpty {
            let prior = previous.map { (index: $0.index, text: Optional($0.line.text)) }
            return timelineFrame(
                previous: prior, active: nil, next: upcoming, start: current.time,
                end: upcoming?.line.time ?? current.time, progress: 0, nextWakeTime: upcoming?.line.time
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
            return timelineFrame(
                previous: (index: rawIndex, text: current.text), active: nil, next: upcoming,
                start: cutoff, end: upcoming?.line.time ?? cutoff, progress: 0, nextWakeTime: upcoming?.line.time
            )
        }

        let wake: TimeInterval? = {
            if let cutoff = interludeAt, cutoff > safeElapsed {
                return cutoff
            }
            return nextRawTime
        }()

        return timelineFrame(
            previous: previous.map { (index: $0.index, text: Optional($0.line.text)) },
            active: (index: rawIndex, text: current.text),
            next: upcoming,
            start: current.time,
            end: lineEnd,
            progress: progress,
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
