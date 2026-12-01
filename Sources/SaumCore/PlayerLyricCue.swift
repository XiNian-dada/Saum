import Foundation

/// The highlighted row in the player's own lyrics table. Indices distinguish repeated choruses.
public struct PlayerLyricCue: Equatable, Sendable {
    public let index: Int
    public let text: String
    public let previous: String?
    public let next: String?

    public init(index: Int, text: String, previous: String?, next: String?) {
        self.index = index
        self.text = text
        self.previous = previous
        self.next = next
    }
}

/// Match a locally observed line change to the recording's timestamps, including traditional Chinese.
package struct PlayerLyricTimeline: Sendable {
    private let lyrics: SongLyrics
    private let normalized: [String]
    package let duration: TimeInterval

    package init(lyrics: SongLyrics, duration: TimeInterval) {
        self.lyrics = lyrics
        self.duration = duration
        normalized = lyrics.lines.map { Self.key($0.text) }
    }

    private static func key(_ text: String) -> String {
        let folded = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        return String(folded.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    package func elapsed(previous: NowPlayingTrack?, current: NowPlayingTrack) -> TimeInterval? {
        guard let previous, previous.trackID == current.trackID, current.isPlaying, previous.isPlaying,
              let before = previous.liveLyric, let cue = current.liveLyric, cue.index == before.index + 1,
              before.next == cue.text || cue.previous == before.text else { return nil }
        let interval = current.snapshotDate.timeIntervalSince(previous.snapshotDate)
        guard interval > 0, interval <= 0.65 else { return nil }
        let text = Self.key(cue.text), preceding = Self.key(before.text)
        guard !text.isEmpty, !preceding.isEmpty else { return nil }
        var matches = normalized.indices.filter { i in
            i > 0 && normalized[i] == text && normalized[..<i].last(where: { !$0.isEmpty }) == preceding
        }
        if matches.count > 1, let next = cue.next {
            let upcoming = Self.key(next)
            matches = matches.filter { normalized.dropFirst($0 + 1).first(where: { !$0.isEmpty }) == upcoming }
        }
        // When a whole chorus repeats, QQ's row number can resolve a matching sequence in its own recording.
        guard let i = matches.count == 1 ? matches.first : matches.first(where: { $0 == cue.index }) else { return nil }
        let time = lyrics.lines[i].time + interval / 2
        return time < duration ? time : nil
    }

    /// Estimates initial position from the active 3-line lyric window (`previous` / `text` / `next`)
    /// before a line transition edge has been observed (or after a manual seek in windowless/album view),
    /// so the progress bar appears immediately and tightens onto the exact edge on the next line flip.
    package func provisionalElapsed(for current: NowPlayingTrack) -> TimeInterval? {
        guard let cue = current.liveLyric else { return nil }
        let text = Self.key(cue.text)
        guard !text.isEmpty else { return nil }

        var matches = normalized.indices.filter { normalized[$0] == text }
        guard !matches.isEmpty else { return nil }

        if let prev = cue.previous {
            let prevKey = Self.key(prev)
            if !prevKey.isEmpty {
                matches = matches.filter { i in
                    i > 0 && normalized[..<i].last(where: { !$0.isEmpty }) == prevKey
                }
            }
        }
        guard !matches.isEmpty else { return nil }

        if let next = cue.next {
            let nextKey = Self.key(next)
            if !nextKey.isEmpty {
                matches = matches.filter { i in
                    normalized.dropFirst(i + 1).first(where: { !$0.isEmpty }) == nextKey
                }
            }
        }
        guard !matches.isEmpty else { return nil }

        let resolvedIndex: Int? = if matches.count == 1 {
            matches[0]
        } else if matches.contains(cue.index) {
            cue.index
        } else {
            matches.min(by: { abs($0 - cue.index) < abs($1 - cue.index) })
        }
        guard let i = resolvedIndex else { return nil }
        let time = lyrics.lines[i].time
        return time < duration ? time : nil
    }
}
