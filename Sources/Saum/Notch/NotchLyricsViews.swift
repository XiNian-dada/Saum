import AppKit
import SwiftUI
import SaumCore

/// Pure SwiftUI GPU 3-dot Apple Music instrumental interlude breathing wave (zero SwiftUI timers).
struct NotchLyricInterludeDots: View {
    let tint: NSColor
    let isPlaying: Bool
    let reduceMotion: Bool
    var dotSize: CGFloat = 6
    var spacing: CGFloat = 6

    @State private var pulsing = false

    private var dotColor: Color {
        _ = tint
        return .white
    }

    var body: some View {
        let shouldPulse = isPlaying && !reduceMotion && pulsing
        HStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(dotColor)
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect(shouldPulse ? 1.18 : 0.86)
                    .opacity(isPlaying ? (shouldPulse ? 0.92 : 0.36) : 0.40)
                    .animation(
                        shouldPulse
                            ? .easeInOut(duration: 0.72).repeatForever(autoreverses: true).delay(Double(idx) * 0.20)
                            : .easeOut(duration: 0.16),
                        value: shouldPulse
                    )
            }
        }
        .onAppear {
            pulsing = isPlaying && !reduceMotion
        }
        .onChange(of: isPlaying) { _, playing in
            pulsing = playing && !reduceMotion
        }
        .onChange(of: reduceMotion) { _, rm in
            pulsing = isPlaying && !rm
        }
        .onDisappear {
            pulsing = false
        }
    }
}

/// Pure GPU compositor transition (scale + vertical glide + opacity, zero `.blur()` filter toggle)
/// so Metal `Canvas` word-timed lyrics never switch offscreen rasterization or flash on line exit.
private struct LyricDepthModifier: ViewModifier {
    let offsetY: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: .center)
            .offset(y: offsetY)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static var appleMusicLyricLine: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LyricDepthModifier(offsetY: 14, scale: 0.94, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            ),
            removal: .modifier(
                active: LyricDepthModifier(offsetY: -14, scale: 0.96, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            )
        )
    }

    static var compactChinLyricLine: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LyricDepthModifier(offsetY: 7, scale: 0.96, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            ),
            removal: .modifier(
                active: LyricDepthModifier(offsetY: -7, scale: 0.97, opacity: 0.0),
                identity: LyricDepthModifier(offsetY: 0, scale: 1.0, opacity: 1.0)
            )
        )
    }
}

/// GPU-driven horizontal feathered mask for smooth line-arrival optical sheen when word timings are unavailable.
private struct NotchLyricArrivalMask: View, Animatable {
    var progress: CGFloat
    let featherWidth: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let clamped = min(max(progress, 0), 1)
            let leadX = clamped * (w + featherWidth)
            let solidStop = min(max((leadX - featherWidth) / w, 0), 1)
            let edgeStop = min(max(leadX / w, solidStop), 1)

            LinearGradient(
                stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white, location: solidStop),
                    .init(color: .clear, location: edgeStop),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}

/// Lush Apple Music line-focused lyric view used when only line-level LRC timestamps are available.
private struct NotchLineFocusLyricView: View {
    let lineKey: String
    let text: String
    let isPlaying: Bool
    let highlightColor: Color
    let accentColor: Color
    let reduceMotion: Bool

    @State private var arrivalSheen: CGFloat = 0

    var body: some View {
        let baseText = Text(verbatim: text)
            .font(.system(size: 16.5, weight: .bold))
            .multilineTextAlignment(.center)
            .lineSpacing(1.0)
            .lineLimit(2)
            .minimumScaleFactor(0.86)
            .fixedSize(horizontal: false, vertical: true)

        Group {
            if reduceMotion {
                baseText
                    .foregroundStyle(highlightColor.opacity(isPlaying ? 0.98 : 0.74))
            } else {
                ZStack {
                    baseText
                        .foregroundStyle(.white.opacity(0.42))

                    baseText
                        .foregroundStyle(highlightColor)
                        .mask(
                            NotchLyricArrivalMask(progress: arrivalSheen, featherWidth: 42)
                        )
                }
                .scaleEffect(isPlaying ? 1.0 : 0.965, anchor: .center)
                .opacity(isPlaying ? 1.0 : 0.76)
                .animation(.spring(duration: 0.34, bounce: 0.12), value: isPlaying)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .onAppear { triggerSheen(animate: isPlaying) }
        .onChange(of: lineKey) { _, _ in triggerSheen(animate: isPlaying) }
    }

    private func triggerSheen(animate: Bool) {
        guard animate, !reduceMotion else {
            var snap = Transaction()
            snap.disablesAnimations = true
            withTransaction(snap) { arrivalSheen = 1.0 }
            return
        }
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) { arrivalSheen = 0.0 }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.36)) {
                arrivalSheen = 1.0
            }
        }
    }
}

/// The stage wakes at line boundaries with Apple Music elastic depth-of-field scroll.
/// Active lines render per-word Apple Music Sing liquid illumination & buoyant float when QRC/YRC timings exist.
struct NotchAppleMusicLyricsStage: View {
    let track: NowPlayingTrack
    let lyrics: SongLyrics?
    let externalScrubElapsed: TimeInterval?
    let accentNSColor: NSColor
    let language: AppLanguage
    let canSeek: Bool
    let reduceMotion: Bool
    let onSeekToTime: (TimeInterval) -> Void

    @State private var syncNow = Date()

    private var accentColor: Color { Color(nsColor: accentNSColor) }
    private var lyricHighlightColor: Color { Color(nsColor: NotchLyricHighlightColor.resolve(accentNSColor)) }
    private var lineScrollAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.62, bounce: 0.06)
    }
    private var nextLineAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.56, bounce: 0.05)
    }

    private struct SyncTaskKey: Equatable {
        let trackID: String
        let snapshot: Date
        let elapsed: TimeInterval
        let isPlaying: Bool
        let duration: TimeInterval
        let hasWords: Bool
        let lineCount: Int
    }

    private var currentElapsed: TimeInterval {
        externalScrubElapsed ?? track.estimatedElapsed(at: syncNow)
    }

    var body: some View {
        let frame = track.duration > 1.0 ? lyrics?.frame(at: currentElapsed, trackDuration: track.duration) : nil

        Group {
            if let cue = track.liveLyric, externalScrubElapsed == nil {
                liveCueStage(cue: cue, frame: frame)
            } else if let frame {
                syncedStage(frame)
            } else if let lyrics, lyrics.lines.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(verbatim: lyrics.plain)
                        .font(.system(size: 13.5, weight: .medium))
                        .multilineTextAlignment(.center)
                        .lineSpacing(3.0)
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 4)
                }
                .id(track.trackID)
            } else if lyrics != nil {
                NotchLyricInterludeDots(
                    tint: accentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion
                )
                .frame(width: 34, height: 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: 76, alignment: .center)
        .clipped()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white, location: 0.05),
                    .init(color: .white, location: 0.93),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .task(id: SyncTaskKey(
            trackID: track.trackID,
            snapshot: track.snapshotDate, elapsed: track.elapsedAtSnapshot, isPlaying: track.isPlaying,
            duration: track.duration, hasWords: lyrics?.lines.first?.words.isEmpty == false, lineCount: lyrics?.lines.count ?? 0
        )) {
            syncNow = Date()
            guard track.isPlaying, track.duration > 1, let lyrics, !lyrics.lines.isEmpty else { return }
            while !Task.isCancelled {
                let elapsed = track.estimatedElapsed(at: Date())
                guard elapsed < track.duration,
                      let wake = lyrics.frame(at: elapsed, trackDuration: track.duration)?.nextWakeTime,
                      wake > elapsed, wake <= track.duration else { return }
                // Add an 8ms past-boundary cushion so macOS timer coalescing never wakes early and double-fires.
                let delay = max(0.012, wake - elapsed + 0.008)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                syncNow = Date()
            }
        }
    }

    private func matchedWords(for cueText: String, near frame: SongLyrics.Frame?) -> [SongLyrics.Word] {
        lyrics?.matchedWords(displaying: cueText, at: currentElapsed, near: frame?.activeIndex) ?? []
    }

    @ViewBuilder
    private func liveCueStage(cue: PlayerLyricCue, frame: SongLyrics.Frame?) -> some View {
        let stageID = "\(track.trackID):cue:\(cue.index)"
        let words = matchedWords(for: cue.text, near: frame)
        let previousText = cue.previous ?? frame?.previousText
        let nextText = cue.next ?? frame?.nextText

        VStack(alignment: .center, spacing: 2) {
            secondaryLyricSlot(
                text: previousText,
                key: "\(track.trackID):cueprev:\(cue.index):\(previousText ?? "")",
                seekTime: nil,
                baseOpacity: 0.42
            )

            ZStack {
                activeLyricContent(stageID: stageID, text: cue.text, words: words, scrub: nil)
            }
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 34, alignment: .center)
            .animation(lineScrollAnimation, value: stageID)

            secondaryLyricSlot(
                text: nextText,
                key: "\(track.trackID):cuenext:\(cue.index):\(nextText ?? "")",
                seekTime: nil,
                baseOpacity: 0.50
            )
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func syncedStage(_ frame: SongLyrics.Frame) -> some View {
        let stageID = frame.isInterlude
            ? "\(track.trackID):gap:\(Int((frame.lineStart * 10).rounded()))"
            : "\(track.trackID):line:\(frame.activeIndex ?? -1)"

        VStack(alignment: .center, spacing: 2) {
            secondaryLyricSlot(
                text: frame.previousText,
                key: "\(track.trackID):prev:\(frame.previousText ?? ""):\(frame.activeIndex ?? -1)",
                seekTime: nil,
                baseOpacity: 0.42
            )

            ZStack {
                if frame.isInterlude {
                    HStack(spacing: 7) {
                        NotchLyricInterludeDots(
                            tint: accentNSColor,
                            isPlaying: track.isPlaying,
                            reduceMotion: reduceMotion
                        )
                        .frame(width: 34, height: 14)

                        if frame.previousText == nil {
                            Text(verbatim: L10n.string("notch.lyrics.intro", language: language))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.48))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .center)
                    .id(stageID)
                    .transition(reduceMotion ? .opacity : .appleMusicLyricLine)
                } else if let activeText = frame.activeText {
                    let words = frame.activeIndex.flatMap { lyrics?.lines[$0].words } ?? []
                    activeLyricContent(stageID: stageID, text: activeText, words: words, scrub: externalScrubElapsed)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 34, alignment: .center)
            .animation(lineScrollAnimation, value: stageID)

            secondaryLyricSlot(
                text: frame.nextText,
                key: "\(track.trackID):next:\(frame.nextText ?? ""):\(Int(((frame.nextTime ?? 0) * 10).rounded()))",
                seekTime: frame.nextTime,
                baseOpacity: 0.50
            )
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func activeLyricContent(stageID: String, text: String, words: [SongLyrics.Word], scrub: TimeInterval?) -> some View {
        Group {
            if !words.isEmpty {
                NotchTimedLyricLine(
                    words: words,
                    track: track,
                    scrub: scrub,
                    accentNSColor: accentNSColor,
                    reduceMotion: reduceMotion
                )
            } else {
                NotchLineFocusLyricView(
                    lineKey: stageID,
                    text: text,
                    isPlaying: track.isPlaying && scrub == nil,
                    highlightColor: lyricHighlightColor,
                    accentColor: accentColor,
                    reduceMotion: reduceMotion
                )
            }
        }
        .id(stageID)
        .transition(reduceMotion ? .opacity : .appleMusicLyricLine)
    }

    @ViewBuilder
    private func secondaryLyricSlot(text: String?, key: String, seekTime: TimeInterval?, baseOpacity: Double) -> some View {
        let interactive = canSeek && seekTime != nil
        ZStack {
            if let text, !text.isEmpty {
                NotchSecondaryLyricButton(
                    text: text,
                    interactive: interactive,
                    baseOpacity: baseOpacity,
                    reduceMotion: reduceMotion,
                    onTap: {
                        if interactive, let seekTime {
                            onSeekToTime(seekTime)
                        }
                    }
                )
                .id(key)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 9)),
                    removal: .opacity.combined(with: .offset(y: -9))
                ))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 18, maxHeight: 18, alignment: .center)
        .animation(nextLineAnimation, value: key)
    }
}

/// Isolated secondary lyric row so hover highlights stay scoped to this button rather than re-evaluating the lyrics stage.
private struct NotchSecondaryLyricButton: View {
    let text: String
    let interactive: Bool
    let baseOpacity: Double
    let reduceMotion: Bool
    let onTap: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            Text(verbatim: text)
                .font(NotchType.callout.weight(.medium))
                .foregroundStyle(.white.opacity(isHovered && interactive ? 0.72 : baseOpacity))
                .scaleEffect((isHovered && interactive) || reduceMotion ? 1.0 : 0.94, anchor: .center)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!interactive)
        .onHover { hovering in
            guard interactive else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }
}


/// Whisper-thin single-line lyric strip rendered right beneath the hardware notch when collapsed.
/// Stays strictly on 1 row (`24pt` tall) with `12pt` semibold typography, word-by-word optical sweep
/// when QRC/YRC timings exist, clean line-level fallback, and 0 Hz idle wakeup when paused.
struct NotchCollapsedLyricStripView: View {
    let track: NowPlayingTrack
    let lyrics: SongLyrics?
    let accentNSColor: NSColor
    let reduceMotion: Bool

    @State private var syncNow = Date()

    private var accentColor: Color { Color(nsColor: accentNSColor) }
    private var lyricHighlightColor: Color { Color(nsColor: NotchLyricHighlightColor.resolve(accentNSColor)) }
    private var lineAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.44, bounce: 0.05)
    }

    private struct SyncTaskKey: Equatable {
        let trackID: String
        let snapshot: Date
        let elapsed: TimeInterval
        let isPlaying: Bool
        let duration: TimeInterval
        let lineCount: Int
    }

    private var currentElapsed: TimeInterval {
        track.estimatedElapsed(at: syncNow)
    }

    var body: some View {
        let frame = track.duration > 1.0 ? lyrics?.frame(at: currentElapsed, trackDuration: track.duration) : nil
        let stageID: String = {
            if let cue = track.liveLyric {
                return "\(track.trackID):chin:cue:\(cue.index)"
            }
            if let frame {
                return frame.isInterlude
                    ? "\(track.trackID):chin:gap:\(Int((frame.lineStart * 10).rounded()))"
                    : "\(track.trackID):chin:line:\(frame.activeIndex ?? -1)"
            }
            return "\(track.trackID):chin:empty"
        }()

        ZStack {
            if let cue = track.liveLyric {
                let words = matchedWords(for: cue.text, near: frame)
                compactLineContent(stageID: stageID, text: cue.text, words: words)
            } else if let frame {
                if frame.isInterlude {
                    NotchLyricInterludeDots(
                        tint: accentNSColor,
                        isPlaying: track.isPlaying,
                        reduceMotion: reduceMotion,
                        dotSize: 4.2,
                        spacing: 4.5
                    )
                    .frame(width: 24, height: 12)
                    .padding(.bottom, 3)
                    .id(stageID)
                    .transition(reduceMotion ? .opacity : .compactChinLyricLine)
                } else if let activeText = frame.activeText {
                    let words = frame.activeIndex.flatMap { lyrics?.lines[$0].words } ?? []
                    compactLineContent(stageID: stageID, text: activeText, words: words)
                }
            } else {
                // Held chin during a track skip while the next song's lyrics load: keep calm breathing dots
                // instead of collapsing the chin or flashing an empty bar.
                NotchLyricInterludeDots(
                    tint: accentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion,
                    dotSize: 4.2,
                    spacing: 4.5
                )
                .frame(width: 24, height: 12)
                .padding(.bottom, 3)
                .id("\(track.trackID):chin:loading")
                .transition(reduceMotion ? .opacity : .compactChinLyricLine)
            }
        }
        .animation(lineAnimation, value: stageID)
        .frame(maxWidth: .infinity)
        .frame(height: 24, alignment: .center)
        .clipped()
        .task(id: SyncTaskKey(
            trackID: track.trackID,
            snapshot: track.snapshotDate,
            elapsed: track.elapsedAtSnapshot,
            isPlaying: track.isPlaying,
            duration: track.duration,
            lineCount: lyrics?.lines.count ?? 0
        )) {
            syncNow = Date()
            guard track.isPlaying, track.duration > 1, let lyrics, !lyrics.lines.isEmpty else { return }
            while !Task.isCancelled {
                let elapsed = track.estimatedElapsed(at: Date())
                guard elapsed < track.duration,
                      let wake = lyrics.frame(at: elapsed, trackDuration: track.duration)?.nextWakeTime,
                      wake > elapsed, wake <= track.duration else { return }
                let delay = max(0.012, wake - elapsed + 0.008)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                syncNow = Date()
            }
        }
    }

    private func matchedWords(for cueText: String, near frame: SongLyrics.Frame?) -> [SongLyrics.Word] {
        lyrics?.matchedWords(displaying: cueText, at: currentElapsed, near: frame?.activeIndex) ?? []
    }

    @ViewBuilder
    private func compactLineContent(stageID: String, text: String, words: [SongLyrics.Word]) -> some View {
        Group {
            if !words.isEmpty {
                NotchCompactTimedLyricLine(
                    words: words,
                    track: track,
                    accentNSColor: accentNSColor,
                    reduceMotion: reduceMotion
                )
            } else {
                Text(verbatim: text)
                    .font(.system(size: 12.0, weight: .semibold))
                    .foregroundStyle(lyricHighlightColor.opacity(track.isPlaying ? 0.94 : 0.56))
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                    .truncationMode(.tail)
                    .padding(.bottom, 3)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .id(stageID)
        .transition(reduceMotion ? .opacity : .compactChinLyricLine)
    }
}
