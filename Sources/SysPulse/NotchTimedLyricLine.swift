import SwiftUI
import SysPulseCore

/// Keep shaping, ligatures, line wrapping and bidirectional text in a single native Text.
struct NotchTimedLyricLine: View {
    let words: [SongLyrics.Word]
    let track: NowPlayingTrack
    let scrub: TimeInterval?

    @State private var instant = Date()

    private struct Clock: Equatable {
        let trackID: String
        let snapshot: Date
        let position: TimeInterval
        let playing: Bool
        let scrub: TimeInterval?
        let words: [SongLyrics.Word]
    }

    var body: some View {
        let elapsed = scrub ?? track.estimatedElapsed(at: instant)
        Text(coloredWords(at: elapsed))
            .font(.system(size: 16.5, weight: .bold))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.86)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .task(id: Clock(trackID: track.trackID, snapshot: track.snapshotDate, position: track.elapsedAtSnapshot,
                            playing: track.isPlaying, scrub: scrub, words: words)) {
                instant = Date()
                guard track.isPlaying, scrub == nil else { return }
                // Sleep through rests and sustained notes. Only this line refreshes during a word's short attack.
                while !Task.isCancelled {
                    let now = Date()
                    let position = track.estimatedElapsed(at: now)
                    instant = now
                    guard position < track.duration, let wake = words.compactMap({ $0.nextHighlightChange(after: position) }).min(),
                          wake <= track.duration else { return }
                    do { try await Task.sleep(for: .seconds(max(0.001, wake - position))) }
                    catch { return }
                }
            }
    }

    private func coloredWords(at elapsed: TimeInterval) -> AttributedString {
        var line = AttributedString()
        for word in words {
            var run = AttributedString(word.text)
            run.foregroundColor = .white.opacity(word.highlightOpacity(at: elapsed))
            line.append(run)
        }
        return line
    }
}
