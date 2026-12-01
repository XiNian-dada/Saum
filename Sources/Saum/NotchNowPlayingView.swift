import AppKit
import QuartzCore
import SwiftUI
import SaumCore

/// Pure Metal `Canvas` 4-bar acoustic spectrum visualizer.
/// Synthesizes non-repeating multi-harmonic organic wave motion (zero mechanical 2-keyframe looping,
/// zero SwiftUI `.repeatForever` / `.blur` transition glitches on macOS 26), gently boosted by
/// real syllable phrasing when timed lyrics are loaded, and pauses automatically to 0 Hz when paused.
struct NotchMiniSpectrumView: View {
    let tint: NSColor
    let isPlaying: Bool
    let reduceMotion: Bool
    var barWidth: CGFloat = 2.2
    var spacing: CGFloat = 2.0
    var maxHeight: CGFloat = 13.0
    var track: NowPlayingTrack? = nil
    var lyrics: SongLyrics? = nil

    private static let restingFractions: [CGFloat] = [0.30, 0.50, 0.36, 0.26]
    // Center-weighted acoustic contour (bass/vocal punch in inner bars, crisp treble shimmer on outer bars).
    private static let barWeights: [Double] = [0.78, 1.00, 0.94, 0.72]
    // Incommensurate frequencies (rad/s) for organic, non-repeating ~120 BPM musical groove.
    private static let freqA: [Double] = [7.1, 8.9, 7.9, 9.7]
    private static let freqB: [Double] = [11.3, 13.7, 15.1, 12.7]
    private static let freqC: [Double] = [3.1, 2.3, 3.7, 4.1]
    private static let phaseA: [Double] = [0.2, 1.7, 3.4, 5.1]
    private static let phaseB: [Double] = [1.1, 2.9, 0.6, 4.3]

    private var color: Color { Color(nsColor: tint) }

    var body: some View {
        let active = isPlaying && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let vocalEnergy = active ? vocalEnergyBoost(at: timeline.date) : 0.0
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
                let count = 4
                let totalW = CGFloat(count) * barWidth + CGFloat(count - 1) * spacing
                let startX = (size.width - totalW) * 0.5
                let midY = size.height * 0.5
                let barColor = color

                for idx in 0..<count {
                    let fraction: CGFloat
                    if !isPlaying {
                        fraction = Self.restingFractions[idx]
                    } else if reduceMotion {
                        fraction = max(0.42, Self.restingFractions[idx] * 1.4)
                    } else {
                        let w1 = sin(t * Self.freqA[idx] + Self.phaseA[idx])
                        let w2 = sin(t * Self.freqB[idx] + Self.phaseB[idx]) * 0.52
                        let w3 = sin(t * Self.freqC[idx] + Double(idx) * 1.3) * 0.34
                        // Normalize smooth multi-harmonic sum into [0, 1] with gentle groove compression.
                        let raw = min(max((w1 + w2 + w3 + 1.86) / 3.72, 0), 1)
                        let shaped = raw * raw * (3 - 2 * raw)
                        let dynamicFloor = 0.22 + 0.10 * vocalEnergy
                        let dynamicCeil = min(1.0, (0.86 + 0.14 * vocalEnergy) * Self.barWeights[idx])
                        fraction = CGFloat(dynamicFloor + shaped * max(0.16, dynamicCeil - dynamicFloor))
                    }

                    let h = max(barWidth, maxHeight * fraction)
                    let rect = CGRect(
                        x: startX + CGFloat(idx) * (barWidth + spacing),
                        y: midY - h * 0.5,
                        width: barWidth,
                        height: h
                    )
                    let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5, style: .continuous)
                    if isPlaying && !reduceMotion {
                        ctx.drawLayer { layer in
                            layer.addFilter(.shadow(color: barColor.opacity(0.45), radius: 1.8, x: 0, y: 0))
                            layer.fill(path, with: .color(barColor))
                        }
                    } else {
                        ctx.fill(path, with: .color(barColor))
                    }
                }
            }
        }
    }

    /// Computes a smooth `0...1` vocal presence envelope from timed lyrics when available
    /// (zero extra permissions; gently amplifies during active sung phrases and settles during interludes).
    private func vocalEnergyBoost(at now: Date) -> Double {
        guard let track, track.duration > 1, let lyrics, !lyrics.lines.isEmpty else { return 0.45 }
        let elapsed = track.estimatedElapsed(at: now)
        guard let frame = lyrics.frame(at: elapsed, trackDuration: track.duration) else { return 0.45 }
        if frame.isInterlude { return 0.12 }
        if let idx = frame.activeIndex, !lyrics.lines[idx].words.isEmpty {
            for word in lyrics.lines[idx].words {
                if elapsed >= word.start && elapsed <= word.end {
                    let dur = max(0.08, word.end - word.start)
                    let u = min(max((elapsed - word.start) / dur, 0), 1)
                    // Syllabic onset punch + gentle sustain lift.
                    return 0.62 + 0.38 * sin(u * .pi)
                }
                if word.start > elapsed { break }
            }
            return 0.35
        }
        return 0.65
    }
}

/// Pure SwiftUI GPU 3-dot Apple Music instrumental interlude breathing wave (zero SwiftUI timers).
struct NotchLyricInterludeDots: View {
    let tint: NSColor
    let isPlaying: Bool
    let reduceMotion: Bool
    var dotSize: CGFloat = 6
    var spacing: CGFloat = 6

    @State private var pulsing = false

    private var dotColor: Color {
        Color(nsColor: NSColor.white.blended(withFraction: 0.24, of: tint) ?? .white)
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(dotColor)
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect((isPlaying && !reduceMotion && pulsing) ? 1.20 : 0.84)
                    .opacity(isPlaying ? ((pulsing && !reduceMotion) ? 0.96 : 0.36) : 0.40)
                    .shadow(color: Color(nsColor: tint).opacity(isPlaying ? 0.45 : 0.0), radius: dotSize * 0.5, x: 0, y: 0)
                    .animation(
                        (isPlaying && !reduceMotion && pulsing)
                            ? .easeInOut(duration: 0.72).repeatForever(autoreverses: true).delay(Double(idx) * 0.20)
                            : .easeOut(duration: 0.20),
                        value: pulsing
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

/// Compact rounded album cover badge for the collapsed resting notch ear or crowded mini-player strip.
/// Uses exact 5pt inner corner radius on a 20pt cover (`11pt` outer bottom radius - `6pt` inset = `5pt` concentric).
struct NotchRestingArtworkBadge: View {
    let artwork: NSImage?
    let accentColor: Color
    let sourceSymbol: String
    var size: CGFloat = 20
    var cornerRadius: CGFloat? = nil

    var body: some View {
        let radius = cornerRadius ?? max(4.5, size * 0.25)
        ZStack {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .id(ObjectIdentifier(artwork))
                    .transition(.opacity)
            } else {
                LinearGradient(
                    colors: [Color.white.opacity(0.14), accentColor.opacity(0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: sourceSymbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
        )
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
                        .shadow(color: highlightColor.opacity(isPlaying ? 0.34 : 0.08), radius: 2.5, x: 0, y: 0)
                        .shadow(color: accentColor.opacity(isPlaying ? 0.48 : 0.12), radius: 9.5, x: 0, y: 0)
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
private struct NotchAppleMusicLyricsStage: View {
    let track: NowPlayingTrack
    let lyrics: SongLyrics?
    let externalScrubElapsed: TimeInterval?
    let accentNSColor: NSColor
    let language: AppLanguage
    let canSeek: Bool
    let reduceMotion: Bool
    let onSeekToTime: (TimeInterval) -> Void

    @State private var syncNow = Date()
    @State private var isNextLineHovered = false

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
            } else if let lyrics {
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
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: 64, alignment: .center)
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
        guard let lines = lyrics?.lines, !lines.isEmpty else { return [] }
        if let idx = frame?.activeIndex {
            // Check active index first, then immediate ±1 neighbor within 2.5s so live cue flips latch QRC words on frame 0.
            let candidates = [idx, idx + 1, idx - 1].filter { $0 >= 0 && $0 < lines.count }
            for i in candidates where abs(lines[i].time - currentElapsed) <= 2.5 {
                let matched = lines[i].words(displaying: cueText)
                if !matched.isEmpty { return matched }
            }
        }
        return []
    }

    @ViewBuilder
    private func liveCueStage(cue: PlayerLyricCue, frame: SongLyrics.Frame?) -> some View {
        let stageID = "\(track.trackID):cue:\(cue.index)"
        let words = matchedWords(for: cue.text, near: frame)

        VStack(alignment: .center, spacing: 2.5) {
            ZStack {
                activeLyricContent(stageID: stageID, text: cue.text, words: words, scrub: nil)
            }
            .animation(lineScrollAnimation, value: stageID)

            if let next = cue.next, !next.isEmpty {
                upcomingLineRow(
                    text: next,
                    key: "\(track.trackID):cuenext:\(cue.index):\(next)",
                    seekTime: nil
                )
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func syncedStage(_ frame: SongLyrics.Frame) -> some View {
        let stageID = frame.isInterlude
            ? "\(track.trackID):gap:\(Int((frame.lineStart * 10).rounded()))"
            : "\(track.trackID):line:\(frame.activeIndex ?? -1)"

        VStack(alignment: .center, spacing: 2.5) {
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
            .animation(lineScrollAnimation, value: stageID)

            if let nextText = frame.nextText {
                upcomingLineRow(
                    text: nextText,
                    key: "\(track.trackID):next:\(nextText):\(Int(((frame.nextTime ?? 0) * 10).rounded()))",
                    seekTime: frame.nextTime
                )
            }
        }
        .padding(.vertical, 2)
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
    private func upcomingLineRow(text: String, key: String, seekTime: TimeInterval?) -> some View {
        let interactive = canSeek && seekTime != nil
        Button {
            if interactive, let seekTime {
                onSeekToTime(seekTime)
            }
        } label: {
            Text(verbatim: text)
                .font(.system(size: 12.8, weight: .medium))
                .foregroundStyle(.white.opacity(isNextLineHovered && interactive ? 0.72 : 0.42))
                .blur(radius: (reduceMotion || (isNextLineHovered && interactive)) ? 0 : 0.45)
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
                isNextLineHovered = hovering
            }
        }
        .id(key)
        .transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 9)),
            removal: .opacity.combined(with: .offset(y: -9))
        ))
        .animation(nextLineAnimation, value: key)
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
        guard let lines = lyrics?.lines, !lines.isEmpty else { return [] }
        if let idx = frame?.activeIndex {
            let candidates = [idx, idx + 1, idx - 1].filter { $0 >= 0 && $0 < lines.count }
            for i in candidates where abs(lines[i].time - currentElapsed) <= 2.5 {
                let matched = lines[i].words(displaying: cueText)
                if !matched.isEmpty { return matched }
            }
        }
        return []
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
                    .shadow(color: accentColor.opacity(track.isPlaying ? 0.36 : 0.08), radius: 4.0, x: 0, y: 0)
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

/// Pure black Apple Dynamic Island Now Playing player card with subtle album ambient aura,
/// pause artwork compression, interactive liquid progress scrubber, Apple Music synchronized lyrics,
/// and tactile transport controls.
struct NotchNowPlayingCardView: View {
    let track: NowPlayingTrack
    let artwork: NSImage?
    let accentNSColor: NSColor
    let clockTick: Date
    let language: AppLanguage
    let showLyrics: Bool
    let sharedLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    let sharedLyricsFailed: Bool
    let skipDirection: Int
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasHardwareNotch: Bool
    let earRadius: CGFloat
    let reduceMotion: Bool

    let onTogglePlayPause: () -> Void
    let onPreviousTrack: () -> Void
    let onNextTrack: () -> Void
    let onSeek: (Double) -> Void
    let onToggleLyrics: () -> Void
    let onOpenPlayer: () -> Void
    let onOpenAgenda: () -> Void
    let onCollapse: () -> Void

    @State private var dragScrubFraction: Double?
    @State private var isScrubberHovered = false

    private var accentColor: Color { Color(nsColor: accentNSColor) }

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
        let liveFraction = dragScrubFraction ?? track.progressFraction(at: clockTick)
        let displayedElapsed = dragScrubFraction.map { $0 * track.duration } ?? track.estimatedElapsed(at: clockTick)
        let displayedRemaining = max(0, floor(track.duration) - floor(max(0, displayedElapsed)))
        let canSeek = track.canSeek && track.duration > 1.0
        let slideDir: CGFloat = skipDirection >= 0 ? 1 : -1

        VStack(alignment: .leading, spacing: 8) {
            // Top flanking header bar (aligned with physical hardware notch)
            HStack(spacing: 0) {
                Button(action: onOpenPlayer) {
                    HStack(spacing: 5.5) {
                        Image(systemName: track.source.symbolName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(accentColor)
                        Text(verbatim: track.source.name(in: language))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                .help(L10n.string("notch.music.open_player", language: language))
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: hasHardwareNotch ? notchWidth : 0)

                HStack(spacing: 5) {
                    Spacer(minLength: 0)

                    // Quick Apple Music Lyrics Toggle
                    Button(action: onToggleLyrics) {
                        Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(showLyrics ? accentColor : .white.opacity(0.72))
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(showLyrics ? accentColor.opacity(0.22) : Color.white.opacity(0.10))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                    .help(L10n.string("notch.music.toggle_lyrics", language: language))
                    .accessibilityLabel(L10n.string("notch.music.toggle_lyrics", language: language))

                    Button(action: onOpenAgenda) {
                        Image(systemName: "calendar")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.10))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                    .help(L10n.string("notch.music.open_agenda", language: language))

                    Button(action: onCollapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.70))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.10))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                    .help(L10n.string("notch.action.collapse", language: language))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)

            // Hero Track Row: Cover with Apple pause-compression + Directional Track Metadata + Live GPU Spectrum
            HStack(alignment: .center, spacing: 11) {
                Button(action: onOpenPlayer) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(accentColor.opacity(track.isPlaying ? 0.36 : 0.12))
                            .frame(width: 44, height: 44)
                            .blur(radius: 10)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: track.isPlaying)

                        ZStack {
                            if let artwork {
                                Image(nsImage: artwork)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fill)
                                    .id(ObjectIdentifier(artwork))
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                            } else {
                                LinearGradient(
                                    colors: [Color.white.opacity(0.14), accentColor.opacity(0.22)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: track.source.symbolName)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.62))
                            }
                        }
                        .id(track.trackID)
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: slideDir * 12)).combined(with: .scale(scale: 0.92)),
                            removal: .opacity.combined(with: .offset(x: -slideDir * 10)).combined(with: .scale(scale: 0.94))
                        ))
                        .animation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.14), value: track.trackID)
                        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.12), value: artwork.map(ObjectIdentifier.init))
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                        )
                        .scaleEffect(track.isPlaying || reduceMotion ? 1.0 : 0.88)
                        .opacity(track.isPlaying ? 1.0 : 0.80)
                        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.20), value: track.isPlaying)
                    }
                    .frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .help(L10n.string("notch.music.open_player", language: language))

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(verbatim: track.title)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.97))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !track.subtitle.isEmpty {
                        Text(verbatim: track.subtitle)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.64))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if !track.isPlaying {
                        Text(verbatim: L10n.string("notch.music.paused", language: language))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.52))
                            .lineLimit(1)
                    }
                }
                .id(track.trackID)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(x: slideDir * 12)).combined(with: .scale(scale: 0.97, anchor: .leading)),
                    removal: .opacity.combined(with: .offset(x: -slideDir * 10))
                ))
                .frame(maxWidth: .infinity, alignment: .leading)

                let activeLyrics: SongLyrics? = {
                    let rec = MusicRecordingKey(track)
                    return sharedLyrics?.id == rec ? sharedLyrics?.lyrics : nil
                }()
                NotchMiniSpectrumView(
                    tint: accentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion,
                    barWidth: 2.5,
                    spacing: 2.4,
                    maxHeight: 16,
                    track: track,
                    lyrics: activeLyrics
                )
                .frame(width: 22, height: 18)
            }

            // Interactive Liquid Progress Scrubber
            if track.duration > 1.0 {
                let isEngaged = canSeek && (dragScrubFraction != nil || isScrubberHovered)
                HStack(spacing: 8) {
                    Text(verbatim: (track.usesLyricClock ? "≈" : "") + NowPlayingTrack.formatClock(displayedElapsed))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(isEngaged ? 0.84 : 0.60))
                        .appleNumericRoll(value: floor(displayedElapsed))
                        .frame(minWidth: 34, alignment: .leading)

                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let fillW = max(liveFraction > 0.005 ? 4.5 : 0, w * CGFloat(liveFraction))
                        let trackHeight: CGFloat = isEngaged ? 6.5 : 4.5
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(isEngaged ? 0.22 : 0.15))
                                .frame(height: trackHeight)

                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [accentColor.opacity(0.90), Color.white.opacity(0.95)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: fillW, height: trackHeight)
                                .shadow(color: accentColor.opacity(isEngaged ? 0.45 : 0.20), radius: isEngaged ? 4 : 2, x: 0, y: 0)
                                .animation(
                                    (reduceMotion || dragScrubFraction != nil) ? nil : .linear(duration: 0.25),
                                    value: liveFraction
                                )

                            if canSeek {
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 9.5, height: 9.5)
                                    .shadow(color: accentColor.opacity(0.65), radius: 3.5, x: 0, y: 0)
                                    .scaleEffect(isEngaged ? 1.0 : 0.01)
                                    .opacity(isEngaged ? 1.0 : 0.0)
                                    .offset(x: min(max(0, fillW - 4.75), max(0, w - 9.5)))
                            }
                        }
                        .frame(maxHeight: .infinity)
                        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.16), value: isEngaged)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            guard canSeek else { return }
                            isScrubberHovered = hovering
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { val in
                                    dragScrubFraction = min(max(Double(val.location.x / w), 0), 1)
                                }
                                .onEnded { val in
                                    let target = min(max(Double(val.location.x / w), 0), 1)
                                    dragScrubFraction = nil
                                    onSeek(target)
                                }
                        )
                    }
                    .frame(height: 14)
                    .allowsHitTesting(canSeek)

                    Text(verbatim: "-\(NowPlayingTrack.formatClock(displayedRemaining))")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(isEngaged ? 0.84 : 0.60))
                        .appleNumericRoll(value: floor(displayedRemaining))
                        .frame(minWidth: 38, alignment: .trailing)
                }
            }

            // Apple Music Synchronized Multi-Line Lyrics Stage (centered to balance card symmetry)
            if showLyrics {
                Group {
                    let recording = MusicRecordingKey(track)
                    let lyrics = sharedLyrics?.id == recording ? sharedLyrics?.lyrics : nil
                    if lyrics != nil || track.liveLyric != nil {
                        NotchAppleMusicLyricsStage(
                            track: track, lyrics: lyrics,
                            externalScrubElapsed: dragScrubFraction.map { $0 * track.duration },
                            accentNSColor: accentNSColor, language: language, canSeek: canSeek, reduceMotion: reduceMotion,
                            onSeekToTime: { seconds in
                                guard track.duration > 1 else { return }
                                onSeek(min(max(seconds / track.duration, 0), 1))
                            }
                        )
                    } else if sharedLyrics?.id == recording {
                        Text(verbatim: L10n.string(sharedLyricsFailed ? "notch.lyrics.failed" : "notch.lyrics.empty", language: language))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.48))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: 64)
                    } else {
                        HStack(spacing: 8) {
                            NotchLyricInterludeDots(
                                tint: accentNSColor,
                                isPlaying: true,
                                reduceMotion: reduceMotion
                            )
                            .frame(width: 34, height: 14)
                            Text(verbatim: L10n.string("notch.lyrics.loading", language: language))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.50))
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: 64)
                    }
                }
                .accessibilityIdentifier("notch.music.lyrics")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 5)))
            }

            // Centered Plush Apple Dynamic Island Transport Controls (soft-rounded sculpted glyphs, zero sharp tips)
            HStack(spacing: 24) {
                Spacer(minLength: 0)
                NotchTransportButton(
                    kind: .previous, reduceMotion: reduceMotion,
                    label: L10n.string("notch.music.previous", language: language), action: onPreviousTrack
                )
                NotchTransportButton(
                    kind: .playPause(isPlaying: track.isPlaying), reduceMotion: reduceMotion,
                    label: L10n.string(track.isPlaying ? "notch.music.pause" : "notch.music.play", language: language),
                    action: onTogglePlayPause
                )
                NotchTransportButton(
                    kind: .next, reduceMotion: reduceMotion,
                    label: L10n.string("notch.music.next", language: language), action: onNextTrack
                )
                Spacer(minLength: 0)
            }
            .padding(.top, -2)
        }
        .padding(.horizontal, earRadius + 14)
        .padding(.bottom, 12)
        .background(alignment: .topLeading) {
            // Whisper-soft Apple Music album-color ambient aura (pure black across top bezel for seamless hardware cutout blend)
            ZStack {
                RadialGradient(
                    colors: [
                        accentColor.opacity(track.isPlaying ? 0.18 : 0.05),
                        accentColor.opacity(track.isPlaying ? 0.06 : 0.015),
                        .clear
                    ],
                    center: UnitPoint(x: 0.18, y: 0.34),
                    startRadius: 8,
                    endRadius: 210
                )

                if showLyrics {
                    // Luminous stage pool floating softly behind active Apple Music Sing vocals
                    RadialGradient(
                        colors: [
                            accentColor.opacity(track.isPlaying ? 0.14 : 0.03),
                            accentColor.opacity(track.isPlaying ? 0.04 : 0.0),
                            .clear
                        ],
                        center: UnitPoint(x: 0.50, y: 0.72),
                        startRadius: 6,
                        endRadius: 155
                    )
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .clear, location: 0.13),
                        .init(color: .white, location: 0.30),
                        .init(color: .white, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.50), value: accentNSColor)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: track.isPlaying)
        }
        .accessibilityIdentifier("notch.now_playing.card")
    }

    static func previewSyncedLyrics(for track: NowPlayingTrack, language: AppLanguage) -> SongLyrics? {
        let isZh = AppLanguage.resolveCode(for: language) == "zh-Hans"
        let baseMs = max(0, Int((track.elapsedAtSnapshot - 0.9) * 1000))
        func yrcLine(offsetMs: Int, tokens: [(String, Int)]) -> String {
            let lineStart = baseMs + offsetMs
            let totalDur = tokens.reduce(0) { $0 + $1.1 }
            var cursor = lineStart
            var body = "[\(lineStart),\(totalDur)]"
            for (tok, dur) in tokens {
                body += "(\(cursor),\(dur),0)\(tok)"
                cursor += dur
            }
            return body
        }
        let yrc: String = isZh
            ? [
                yrcLine(offsetMs: 0, tokens: [("末", 260), ("班", 240), ("车", 320), ("沿", 300), ("着", 260), ("海", 480), ("岸", 560), ("驶", 340), ("过", 620)]),
                yrcLine(offsetMs: 3400, tokens: [("夜", 280), ("色", 260), ("沿", 240), ("着", 240), ("霓", 360), ("虹", 420), ("温", 320), ("柔", 380), ("倾", 320), ("洒", 560)]),
                yrcLine(offsetMs: 6800, tokens: [("风", 360), ("穿", 280), ("过", 260), ("空", 340), ("旷", 380), ("的", 220), ("午", 320), ("夜", 360), ("街", 340), ("道", 580)])
            ].joined(separator: "\n")
            : [
                yrcLine(offsetMs: 0, tokens: [("Waiting ", 460), ("in ", 220), ("a ", 180), ("car ", 560), ("by ", 280), ("the ", 240), ("neon ", 540), ("shore", 720)]),
                yrcLine(offsetMs: 3400, tokens: [("Waiting ", 460), ("for ", 240), ("a ", 180), ("ride ", 560), ("in ", 240), ("the ", 220), ("dark", 780)]),
                yrcLine(offsetMs: 6800, tokens: [("The ", 240), ("city ", 460), ("is ", 260), ("my ", 320), ("church ", 580), ("tonight", 820)])
            ].joined(separator: "\n")
        return SongLyrics(wordTimed: yrc)
    }
}

/// Continuous tangent-rounded Apple media triangle (no sharp 0pt-radius vertices).
private struct AppleRoundedTriangle: Shape {
    let pointsRight: Bool
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let p0: CGPoint
        let p1: CGPoint
        let p2: CGPoint
        if pointsRight {
            p0 = CGPoint(x: rect.minX, y: rect.minY)
            p1 = CGPoint(x: rect.maxX, y: rect.midY)
            p2 = CGPoint(x: rect.minX, y: rect.maxY)
        } else {
            p0 = CGPoint(x: rect.maxX, y: rect.minY)
            p1 = CGPoint(x: rect.minX, y: rect.midY)
            p2 = CGPoint(x: rect.maxX, y: rect.maxY)
        }
        let r = min(cornerRadius, rect.width * 0.32, rect.height * 0.32)
        let mid20 = CGPoint(x: (p2.x + p0.x) * 0.5, y: (p2.y + p0.y) * 0.5)
        var path = Path()
        path.move(to: mid20)
        path.addArc(tangent1End: p0, tangent2End: p1, radius: r)
        path.addArc(tangent1End: p1, tangent2End: p2, radius: r)
        path.addArc(tangent1End: p2, tangent2End: p0, radius: r)
        path.closeSubpath()
        return path
    }
}

/// Plush Apple Music / Dynamic Island sculpted media glyphs (soft rounded triangles & full-pill pause bars).
private struct NotchTransportButton: View {
    enum Kind: Equatable {
        case previous
        case playPause(isPlaying: Bool)
        case next
    }

    let kind: Kind
    let reduceMotion: Bool
    let label: String
    let action: () -> Void
    @State private var taps = 0

    private var direction: CGFloat {
        switch kind {
        case .previous: -1
        case .playPause: 0
        case .next: 1
        }
    }

    var body: some View {
        let dir = direction
        let primary = (dir == 0)
        Button {
            taps &+= 1
            action()
        } label: {
            ZStack {
                switch kind {
                case .previous:
                    HStack(spacing: -2.0) {
                        AppleRoundedTriangle(pointsRight: false, cornerRadius: 2.3)
                            .fill(.white.opacity(0.92))
                            .frame(width: 11.5, height: 13.0)
                        AppleRoundedTriangle(pointsRight: false, cornerRadius: 2.3)
                            .fill(.white.opacity(0.92))
                            .frame(width: 11.5, height: 13.0)
                    }
                case .next:
                    HStack(spacing: -2.0) {
                        AppleRoundedTriangle(pointsRight: true, cornerRadius: 2.3)
                            .fill(.white.opacity(0.92))
                            .frame(width: 11.5, height: 13.0)
                        AppleRoundedTriangle(pointsRight: true, cornerRadius: 2.3)
                            .fill(.white.opacity(0.92))
                            .frame(width: 11.5, height: 13.0)
                    }
                case .playPause(let isPlaying):
                    ZStack {
                        if isPlaying {
                            HStack(spacing: 4.8) {
                                Capsule(style: .continuous)
                                    .fill(.white)
                                    .frame(width: 5.2, height: 17.5)
                                Capsule(style: .continuous)
                                    .fill(.white)
                                    .frame(width: 5.2, height: 17.5)
                            }
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.72)))
                        } else {
                            AppleRoundedTriangle(pointsRight: true, cornerRadius: 3.3)
                                .fill(.white)
                                .frame(width: 17.0, height: 18.5)
                                .offset(x: 1.5)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.72)))
                        }
                    }
                    .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.28, bounce: 0.22), value: isPlaying)
                }
            }
            .frame(width: primary ? 38 : 34, height: primary ? 36 : 34)
            .keyframeAnimator(initialValue: CGFloat.zero, trigger: taps) { glyph, pulse in
                glyph
                    .scaleEffect(reduceMotion ? 1 : 1 - pulse * 0.16)
                    .offset(x: reduceMotion ? 0 : dir * 3.5 * pulse)
                    .background(Circle().fill(.white.opacity(0.24 * pulse)))
            } keyframes: { _ in
                CubicKeyframe(1, duration: 0.07)
                CubicKeyframe(0, duration: 0.16)
            }
            .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14))
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Deterministic offline vibrant album cover generator for Settings Preview and README showcase GIFs.
@MainActor
enum NotchNowPlayingArtworkFactory {
    static func previewCover(variant: Int = 0) -> (image: NSImage, accent: NSColor) {
        let size = NSSize(width: 128, height: 128)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        let colors: [NSColor] = variant == 0
            ? [
                NSColor(red: 0.96, green: 0.28, blue: 0.48, alpha: 1.0),
                NSColor(red: 0.56, green: 0.24, blue: 0.94, alpha: 1.0),
                NSColor(red: 0.14, green: 0.12, blue: 0.34, alpha: 1.0)
            ]
            : [
                NSColor(red: 0.16, green: 0.80, blue: 0.62, alpha: 1.0),
                NSColor(red: 0.14, green: 0.44, blue: 0.92, alpha: 1.0),
                NSColor(red: 0.08, green: 0.14, blue: 0.28, alpha: 1.0)
            ]
        NSGradient(colors: colors)?.draw(in: rect, angle: -42)
        // Subtle luminous disc motif reminiscent of modern Apple Music Spatial covers
        NSColor.white.withAlphaComponent(0.18).setFill()
        NSBezierPath(ovalIn: NSRect(x: 24, y: 24, width: 80, height: 80)).fill()
        NSColor.white.withAlphaComponent(0.32).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 34, y: 34, width: 60, height: 60))
        ring.lineWidth = 2.0
        ring.stroke()
        if let sym = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 34, weight: .semibold).applying(.init(hierarchicalColor: .white))) {
            sym.draw(in: NSRect(x: 45, y: 43, width: 38, height: 42))
        }
        img.unlockFocus()
        let accent = variant == 0
            ? NSColor(red: 0.98, green: 0.38, blue: 0.56, alpha: 1.0)
            : NSColor(red: 0.22, green: 0.86, blue: 0.66, alpha: 1.0)
        return (img, accent)
    }
}
