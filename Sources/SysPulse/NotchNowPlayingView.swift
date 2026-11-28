import AppKit
import QuartzCore
import SwiftUI
import SysPulseCore

/// Pure CoreAnimation GPU 4-bar miniature audio spectrum (`CAKeyframeAnimation` on `bounds.size.height`).
/// Uses an explicit layer-hosting root `CALayer` so sublayers are never dropped during AppKit view transitions,
/// and automatically strips animations on pause, detach, or Reduce Motion.
struct NotchMiniSpectrumView: NSViewRepresentable {
    let tint: NSColor
    let isPlaying: Bool
    let reduceMotion: Bool
    var barWidth: CGFloat = 2.2
    var spacing: CGFloat = 2.0
    var maxHeight: CGFloat = 13.0

    func makeNSView(context: Context) -> MiniSpectrumNSView {
        let view = MiniSpectrumNSView()
        view.configure(tint: tint, isPlaying: isPlaying, reduceMotion: reduceMotion, barWidth: barWidth, spacing: spacing, maxHeight: maxHeight)
        return view
    }

    func updateNSView(_ nsView: MiniSpectrumNSView, context: Context) {
        nsView.configure(tint: tint, isPlaying: isPlaying, reduceMotion: reduceMotion, barWidth: barWidth, spacing: spacing, maxHeight: maxHeight)
    }
}

@MainActor
final class MiniSpectrumNSView: NSView {
    private var barLayers: [CALayer] = []
    private var barWidth: CGFloat = 2.2
    private var spacing: CGFloat = 2.0
    private var maxHeight: CGFloat = 13.0
    private var isPlaying = false
    private var reduceMotion = false
    private var currentTint: NSColor = .white
    private var animationsActive = false

    private static let restingFractions: [CGFloat] = [0.28, 0.46, 0.34, 0.24]
    private static let durations: [CFTimeInterval] = [0.74, 0.56, 0.66, 0.82]
    private static let keyframeSequences: [[CGFloat]] = [
        [0.28, 0.88, 0.38, 0.68, 0.24, 0.80, 0.28],
        [0.44, 0.26, 0.98, 0.48, 0.86, 0.32, 0.44],
        [0.34, 0.80, 0.30, 0.94, 0.42, 0.74, 0.34],
        [0.24, 0.64, 0.46, 0.78, 0.28, 0.58, 0.24]
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Explicit layer-hosting view ensures `self.layer` is always non-nil and stable.
        let root = CALayer()
        self.layer = root
        self.wantsLayer = true
        for _ in 0..<4 {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.cornerCurve = .continuous
            root.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        ensureBarsAttached()
        layoutBars()
        if isPlaying && !reduceMotion && window != nil && !animationsActive {
            syncAnimations()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAnimations()
        } else {
            ensureBarsAttached()
            layoutBars()
            syncAnimations()
        }
    }

    private func ensureBarsAttached() {
        if layer == nil {
            let root = CALayer()
            layer = root
            wantsLayer = true
        }
        guard let root = layer else { return }
        for bar in barLayers where bar.superlayer !== root {
            root.addSublayer(bar)
        }
    }

    func configure(tint: NSColor, isPlaying: Bool, reduceMotion: Bool, barWidth: CGFloat, spacing: CGFloat, maxHeight: CGFloat) {
        ensureBarsAttached()
        let geomChanged = (self.barWidth != barWidth || self.spacing != spacing || self.maxHeight != maxHeight)
        let colorChanged = (self.currentTint != tint)
        let stateChanged = (self.isPlaying != isPlaying || self.reduceMotion != reduceMotion)

        self.barWidth = barWidth
        self.spacing = spacing
        self.maxHeight = maxHeight
        self.currentTint = tint
        self.isPlaying = isPlaying
        self.reduceMotion = reduceMotion

        if colorChanged || geomChanged || stateChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let cg = tint.cgColor
            for bar in barLayers {
                bar.backgroundColor = cg
                bar.cornerRadius = barWidth * 0.5
                bar.shadowColor = cg
                bar.shadowOpacity = isPlaying ? 0.50 : 0.0
                bar.shadowRadius = 2.2
                bar.shadowOffset = .zero
            }
            CATransaction.commit()
            layoutBars()
        }
        if stateChanged || geomChanged || !animationsActive {
            syncAnimations()
        }
    }

    private func layoutBars() {
        let totalW = CGFloat(barLayers.count) * barWidth + CGFloat(max(0, barLayers.count - 1)) * spacing
        let w = bounds.width > 0 ? bounds.width : totalW
        let h = bounds.height > 0 ? bounds.height : maxHeight
        let startX = (w - totalW) * 0.5 + barWidth * 0.5
        let cy = h * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, bar) in barLayers.enumerated() {
            let restingH = max(3.0, maxHeight * Self.restingFractions[idx])
            bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: restingH)
            bar.position = CGPoint(x: startX + CGFloat(idx) * (barWidth + spacing), y: cy)
            bar.cornerRadius = barWidth * 0.5
        }
        CATransaction.commit()
    }

    private func stopAnimations() {
        animationsActive = false
        for bar in barLayers {
            bar.removeAnimation(forKey: "eqPulse")
        }
        layoutBars()
    }

    private func syncAnimations() {
        guard window != nil, isPlaying, !reduceMotion else {
            stopAnimations()
            return
        }
        animationsActive = true
        for (idx, bar) in barLayers.enumerated() {
            let anim = CAKeyframeAnimation(keyPath: "bounds.size.height")
            anim.values = Self.keyframeSequences[idx].map { max(3.0, maxHeight * $0) }
            anim.duration = Self.durations[idx]
            anim.repeatCount = .infinity
            anim.calculationMode = .cubic
            anim.isRemovedOnCompletion = false
            anim.beginTime = CACurrentMediaTime() - Double(idx) * 0.13
            bar.add(anim, forKey: "eqPulse")
        }
    }
}

/// Pure CoreAnimation GPU 3-dot Apple Music instrumental interlude pulse.
/// Zero SwiftUI timers; smoothly animates staggered breathing dots while playing and freezes cleanly on pause/Reduce Motion.
struct NotchLyricInterludeDots: NSViewRepresentable {
    let tint: NSColor
    let isPlaying: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> LyricInterludeDotsNSView {
        let view = LyricInterludeDotsNSView()
        view.configure(tint: tint, isPlaying: isPlaying, reduceMotion: reduceMotion)
        return view
    }

    func updateNSView(_ nsView: LyricInterludeDotsNSView, context: Context) {
        nsView.configure(tint: tint, isPlaying: isPlaying, reduceMotion: reduceMotion)
    }
}

@MainActor
final class LyricInterludeDotsNSView: NSView {
    private var dotLayers: [CALayer] = []
    private var isPlaying = false
    private var reduceMotion = false
    private var tintColor: NSColor = .white
    private var animationsActive = false

    private let dotSize: CGFloat = 6.0
    private let dotSpacing: CGFloat = 6.5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        self.layer = root
        self.wantsLayer = true
        for _ in 0..<3 {
            let dot = CALayer()
            dot.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            dot.cornerRadius = dotSize * 0.5
            root.addSublayer(dot)
            dotLayers.append(dot)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layoutDots()
        if isPlaying && !reduceMotion && window != nil && !animationsActive {
            syncAnimations()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAnimations()
        } else {
            layoutDots()
            syncAnimations()
        }
    }

    func configure(tint: NSColor, isPlaying: Bool, reduceMotion: Bool) {
        let stateChanged = (self.isPlaying != isPlaying || self.reduceMotion != reduceMotion)
        let colorChanged = (self.tintColor != tint)
        self.tintColor = tint
        self.isPlaying = isPlaying
        self.reduceMotion = reduceMotion

        if colorChanged || stateChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let blended = NSColor.white.blended(withFraction: 0.22, of: tint) ?? .white
            for dot in dotLayers {
                dot.backgroundColor = blended.cgColor
                dot.shadowColor = tint.cgColor
                dot.shadowOpacity = isPlaying ? 0.55 : 0.0
                dot.shadowRadius = 3.5
                dot.shadowOffset = .zero
            }
            CATransaction.commit()
            layoutDots()
        }
        if stateChanged || !animationsActive {
            syncAnimations()
        }
    }

    private func layoutDots() {
        let cy = (bounds.height > 0 ? bounds.height : 12) * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, dot) in dotLayers.enumerated() {
            dot.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
            dot.position = CGPoint(x: dotSize * 0.5 + CGFloat(idx) * (dotSize + dotSpacing), y: cy)
            dot.opacity = isPlaying ? 0.85 : 0.42
            dot.transform = CATransform3DIdentity
        }
        CATransaction.commit()
    }

    private func stopAnimations() {
        animationsActive = false
        for dot in dotLayers {
            dot.removeAnimation(forKey: "dotPulse")
        }
        layoutDots()
    }

    private func syncAnimations() {
        guard window != nil, isPlaying, !reduceMotion else {
            stopAnimations()
            return
        }
        animationsActive = true
        let period: CFTimeInterval = 1.65
        let now = CACurrentMediaTime()
        for (idx, dot) in dotLayers.enumerated() {
            let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
            opacityAnim.values = [0.28, 0.96, 0.55, 0.28, 0.28]
            opacityAnim.keyTimes = [0.0, 0.28, 0.56, 0.78, 1.0]

            let scaleAnim = CAKeyframeAnimation(keyPath: "transform.scale")
            scaleAnim.values = [0.84, 1.18, 0.94, 0.84, 0.84]
            scaleAnim.keyTimes = [0.0, 0.28, 0.56, 0.78, 1.0]

            let group = CAAnimationGroup()
            group.animations = [opacityAnim, scaleAnim]
            group.duration = period
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            group.isRemovedOnCompletion = false
            group.beginTime = now - Double(idx) * 0.24
            dot.add(group, forKey: "dotPulse")
        }
    }
}

/// Compact rounded album cover badge for the collapsed resting notch ear or crowded mini-player strip.
struct NotchRestingArtworkBadge: View {
    let artwork: NSImage?
    let accentColor: Color
    let sourceSymbol: String
    var size: CGFloat = 20

    var body: some View {
        let radius = max(4.5, size * 0.275)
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
                    colors: [accentColor.opacity(0.95), accentColor.opacity(0.45)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: sourceSymbol)
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
        )
    }
}

/// Depth-of-field blur + lift transition matching Apple Music's iconic lyric line choreography.
private struct LyricDepthModifier: ViewModifier {
    let blurRadius: CGFloat
    let offsetY: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: .leading)
            .offset(y: offsetY)
            .blur(radius: blurRadius)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static var appleMusicLyricLine: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: LyricDepthModifier(blurRadius: 2.6, offsetY: 16, scale: 0.93, opacity: 0.0),
                identity: LyricDepthModifier(blurRadius: 0, offsetY: 0, scale: 1.0, opacity: 1.0)
            ),
            removal: .modifier(
                active: LyricDepthModifier(blurRadius: 3.2, offsetY: -15, scale: 0.94, opacity: 0.0),
                identity: LyricDepthModifier(blurRadius: 0, offsetY: 0, scale: 1.0, opacity: 1.0)
            )
        )
    }
}

/// Pure GPU-driven horizontal feathered mask for Apple Music Sing-style left-to-right vocal illumination.
/// Updates SwiftUI state ONCE per lyric line (zero per-frame body evaluations); CoreAnimation interpolates at 120Hz.
private struct NotchLyricSweepOverlay: View, Animatable {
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
            let totalSpan = w + featherWidth
            let leadX = clamped * totalSpan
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

/// Active Apple Music lyric line with soft progressive left-to-right luminance sweep and pause relaxation.
private struct NotchLyricActiveLineView: View {
    let lineKey: String
    let text: String
    let initialProgress: Double
    let sweepDuration: TimeInterval
    let isPlaying: Bool
    let accentColor: Color
    let reduceMotion: Bool

    @State private var animatedProgress: CGFloat = 0

    var body: some View {
        let baseText = Text(verbatim: text)
            .font(.system(size: 14.5, weight: .bold))
            .lineSpacing(1.5)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

        Group {
            if reduceMotion {
                baseText
                    .foregroundStyle(.white.opacity(isPlaying ? 0.97 : 0.72))
            } else {
                ZStack(alignment: .leading) {
                    // Upcoming un-sung words on the current line stay softly illuminated
                    baseText
                        .foregroundStyle(.white.opacity(0.38))

                    // Sung words illuminate smoothly left-to-right with subtle album-tinted vocal glow
                    baseText
                        .foregroundStyle(.white.opacity(0.98))
                        .shadow(color: accentColor.opacity(isPlaying ? 0.42 : 0.14), radius: 5, x: 0, y: 0)
                        .mask(
                            NotchLyricSweepOverlay(progress: animatedProgress, featherWidth: 32)
                        )
                }
                .scaleEffect(isPlaying ? 1.0 : 0.975, anchor: .leading)
                .opacity(isPlaying ? 1.0 : 0.76)
                .animation(.spring(duration: 0.34, bounce: 0.12), value: isPlaying)
            }
        }
        .onAppear {
            restartSweep(from: initialProgress, animate: isPlaying)
        }
        .onChange(of: lineKey) { _, _ in
            restartSweep(from: initialProgress, animate: isPlaying)
        }
        .onChange(of: isPlaying) { _, playing in
            restartSweep(from: initialProgress, animate: playing)
        }
    }

    private func restartSweep(from start: Double, animate: Bool) {
        let clampedStart = CGFloat(min(max(start, 0), 1))
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            animatedProgress = clampedStart
        }
        guard animate, !reduceMotion, clampedStart < 0.995 else { return }
        let remaining = max(0.18, sweepDuration * Double(1.0 - clampedStart))
        DispatchQueue.main.async {
            withAnimation(.linear(duration: remaining)) {
                animatedProgress = 1.0
            }
        }
    }
}

/// Apple Music-inspired multi-line depth-of-field synchronized lyrics stage with exact-millisecond
/// zero-polling transition wakes, instrumental breathing dots, and click-to-seek upcoming line preview.
private struct NotchAppleMusicLyricsStage: View {
    let track: NowPlayingTrack
    let lyrics: SongLyrics
    let externalScrubElapsed: TimeInterval?
    let accentNSColor: NSColor
    let language: AppLanguage
    let canSeek: Bool
    let reduceMotion: Bool
    let onSeekToTime: (TimeInterval) -> Void

    @State private var syncNow = Date()
    @State private var isNextLineHovered = false

    private var accentColor: Color { Color(nsColor: accentNSColor) }

    private struct SyncTaskKey: Equatable {
        let trackID: String
        let elapsedMs: Int
        let snapshotMs: Int
        let isPlaying: Bool
        let lineCount: Int
    }

    private var currentElapsed: TimeInterval {
        externalScrubElapsed ?? track.estimatedElapsed(at: syncNow)
    }

    var body: some View {
        let frame = track.duration > 1.0 ? lyrics.frame(at: currentElapsed, trackDuration: track.duration) : nil

        Group {
            if let frame {
                syncedStage(frame)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(verbatim: lyrics.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineSpacing(3.5)
                        .foregroundStyle(.white.opacity(0.84))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                }
                .id(track.trackID)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 64, alignment: .center)
        .clipped()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white, location: 0.10),
                    .init(color: .white, location: 0.86),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .task(id: SyncTaskKey(
            trackID: track.trackID,
            elapsedMs: Int((track.elapsedAtSnapshot * 20).rounded()),
            snapshotMs: Int((track.snapshotDate.timeIntervalSince1970 * 10).rounded()),
            isPlaying: track.isPlaying,
            lineCount: lyrics.lines.count
        )) {
            syncNow = Date()
            guard track.isPlaying, track.duration > 1.0, !lyrics.lines.isEmpty else { return }
            while !Task.isCancelled {
                let now = Date()
                let elapsed = track.estimatedElapsed(at: now)
                guard let currentFrame = lyrics.frame(at: elapsed, trackDuration: track.duration),
                      let wake = currentFrame.nextWakeTime else {
                    return
                }
                let delay = max(0.03, wake - elapsed + 0.015)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                let nextNow = Date()
                if reduceMotion {
                    withAnimation(.easeOut(duration: 0.16)) {
                        syncNow = nextNow
                    }
                } else {
                    withAnimation(.spring(duration: 0.54, bounce: 0.14)) {
                        syncNow = nextNow
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func syncedStage(_ frame: SongLyrics.Frame) -> some View {
        let stageID = frame.isInterlude
            ? "\(track.trackID):gap:\(Int((frame.lineStart * 10).rounded()))"
            : "\(track.trackID):line:\(frame.activeIndex ?? -1)"

        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .leading) {
                if frame.isInterlude {
                    HStack(spacing: 8) {
                        NotchLyricInterludeDots(
                            tint: accentNSColor,
                            isPlaying: track.isPlaying,
                            reduceMotion: reduceMotion
                        )
                        .frame(width: 34, height: 14)

                        if frame.previousText == nil {
                            Text(verbatim: L10n.string("notch.lyrics.intro", language: language))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.42))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .id(stageID)
                    .transition(reduceMotion ? .opacity : .appleMusicLyricLine)
                } else if let activeText = frame.activeText {
                    NotchLyricActiveLineView(
                        lineKey: stageID,
                        text: activeText,
                        initialProgress: frame.activeProgress,
                        sweepDuration: frame.sweepDuration,
                        isPlaying: track.isPlaying && externalScrubElapsed == nil,
                        accentColor: accentColor,
                        reduceMotion: reduceMotion
                    )
                    .id(stageID)
                    .transition(reduceMotion ? .opacity : .appleMusicLyricLine)
                }
            }
            .animation(
                reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.54, bounce: 0.14),
                value: stageID
            )

            if let nextText = frame.nextText {
                let nextKey = "\(track.trackID):next:\(nextText):\(Int(((frame.nextTime ?? 0) * 10).rounded()))"
                Button {
                    if canSeek, let nextTime = frame.nextTime {
                        onSeekToTime(nextTime)
                    }
                } label: {
                    Text(verbatim: nextText)
                        .font(.system(size: 11.8, weight: .medium))
                        .foregroundStyle(.white.opacity(isNextLineHovered && canSeek ? 0.64 : 0.34))
                        .blur(radius: (reduceMotion || (isNextLineHovered && canSeek)) ? 0 : 0.45)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSeek)
                .onHover { hovering in
                    guard canSeek else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        isNextLineHovered = hovering
                    }
                }
                .id(nextKey)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 8)),
                    removal: .opacity.combined(with: .offset(y: -8))
                ))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.48, bounce: 0.10),
                    value: nextKey
                )
            }
        }
        .padding(.vertical, 6)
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
    let previewLyrics: Bool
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
    @State private var loadedLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    @State private var lyricsFailed = false

    private var accentColor: Color { Color(nsColor: accentNSColor) }

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
        let liveFraction = dragScrubFraction ?? track.progressFraction(at: clockTick)
        let displayedElapsed = dragScrubFraction.map { $0 * track.duration } ?? track.estimatedElapsed(at: clockTick)
        let displayedRemaining = max(0, track.duration - displayedElapsed)
        let canSeek = !track.source.usesAccessibility && track.duration > 1.0
        let slideDir: CGFloat = skipDirection >= 0 ? 1 : -1

        VStack(alignment: .leading, spacing: 10) {
            // Top flanking header bar (aligned with physical hardware notch)
            HStack(spacing: 0) {
                Button(action: onOpenPlayer) {
                    HStack(spacing: 5.5) {
                        Image(systemName: track.source.symbolName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accentColor)
                        Text(verbatim: track.source.name(in: language))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.84))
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
            HStack(alignment: .center, spacing: 12) {
                Button(action: onOpenPlayer) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(accentColor.opacity(track.isPlaying ? 0.36 : 0.12))
                            .frame(width: 48, height: 48)
                            .blur(radius: 11)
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
                                    colors: [accentColor.opacity(0.95), accentColor.opacity(0.42)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: track.source.symbolName)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                            }
                        }
                        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.12), value: artwork.map(ObjectIdentifier.init))
                        .frame(width: 50, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                        )
                        .scaleEffect(track.isPlaying || reduceMotion ? 1.0 : 0.88)
                        .opacity(track.isPlaying ? 1.0 : 0.80)
                        .animation(reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.20), value: track.isPlaying)
                    }
                    .frame(width: 52, height: 52)
                }
                .buttonStyle(.plain)
                .help(L10n.string("notch.music.open_player", language: language))

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: track.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !track.subtitle.isEmpty {
                        Text(verbatim: track.subtitle)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if !track.isPlaying {
                        Text(verbatim: L10n.string("notch.music.paused", language: language))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.48))
                            .lineLimit(1)
                    }
                }
                .id(track.trackID)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(x: slideDir * 12)).combined(with: .scale(scale: 0.97, anchor: .leading)),
                    removal: .opacity.combined(with: .offset(x: -slideDir * 10))
                ))
                .frame(maxWidth: .infinity, alignment: .leading)

                NotchMiniSpectrumView(
                    tint: accentNSColor,
                    isPlaying: track.isPlaying,
                    reduceMotion: reduceMotion,
                    barWidth: 2.5,
                    spacing: 2.4,
                    maxHeight: 16
                )
                .frame(width: 22, height: 18)
            }

            // Interactive Liquid Progress Scrubber
            if track.duration > 1.0 {
                let isEngaged = canSeek && (dragScrubFraction != nil || isScrubberHovered)
                HStack(spacing: 8) {
                    Text(verbatim: NowPlayingTrack.formatClock(displayedElapsed))
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(isEngaged ? 0.80 : 0.54))
                        .appleNumericRoll(value: floor(displayedElapsed))
                        .frame(minWidth: 32, alignment: .leading)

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
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(isEngaged ? 0.80 : 0.54))
                        .appleNumericRoll(value: floor(displayedRemaining))
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }

            // Apple Music Synchronized Multi-Line Lyrics Stage
            if showLyrics {
                Group {
                    if let loadedLyrics, loadedLyrics.id == MusicRecordingKey(track) {
                        if let lyrics = loadedLyrics.lyrics {
                            NotchAppleMusicLyricsStage(
                                track: track,
                                lyrics: lyrics,
                                externalScrubElapsed: dragScrubFraction.map { $0 * track.duration },
                                accentNSColor: accentNSColor,
                                language: language,
                                canSeek: canSeek,
                                reduceMotion: reduceMotion,
                                onSeekToTime: { targetSeconds in
                                    guard track.duration > 1.0 else { return }
                                    onSeek(min(max(targetSeconds / track.duration, 0), 1))
                                }
                            )
                        } else {
                            Text(verbatim: L10n.string(lyricsFailed ? "notch.lyrics.failed" : "notch.lyrics.empty", language: language))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.46))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: 64)
                        }
                    } else {
                        HStack(spacing: 8) {
                            NotchLyricInterludeDots(
                                tint: accentNSColor,
                                isPlaying: true,
                                reduceMotion: reduceMotion
                            )
                            .frame(width: 34, height: 14)
                            Text(verbatim: L10n.string("notch.lyrics.loading", language: language))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 64)
                    }
                }
                .accessibilityIdentifier("notch.music.lyrics")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }

            // Centered Tactile Apple Transport Controls
            HStack(spacing: 22) {
                Spacer(minLength: 0)
                NotchTransportButton(
                    symbol: "backward.fill", direction: -1, reduceMotion: reduceMotion,
                    label: L10n.string("notch.music.previous", language: language), action: onPreviousTrack
                )
                NotchTransportButton(
                    symbol: track.isPlaying ? "pause.fill" : "play.fill", direction: 0, reduceMotion: reduceMotion,
                    label: L10n.string(track.isPlaying ? "notch.music.pause" : "notch.music.play", language: language),
                    action: onTogglePlayPause
                )
                NotchTransportButton(
                    symbol: "forward.fill", direction: 1, reduceMotion: reduceMotion,
                    label: L10n.string("notch.music.next", language: language), action: onNextTrack
                )
                Spacer(minLength: 0)
            }
            .padding(.top, -2)
        }
        .padding(.horizontal, earRadius + 15)
        .padding(.bottom, 12)
        .background(alignment: .topLeading) {
            // Whisper-soft Apple Music album-color ambient aura (pure black across top bezel for seamless hardware cutout blend)
            RadialGradient(
                colors: [
                    accentColor.opacity(track.isPlaying ? 0.16 : 0.05),
                    accentColor.opacity(track.isPlaying ? 0.05 : 0.015),
                    .clear
                ],
                center: UnitPoint(x: 0.18, y: 0.34),
                startRadius: 8,
                endRadius: 210
            )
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
        .task(id: showLyrics ? MusicRecordingKey(track) : nil) {
            loadedLyrics = nil
            lyricsFailed = false
            guard showLyrics else { return }
            let id = MusicRecordingKey(track)
            if previewLyrics {
                loadedLyrics = (id, Self.previewSyncedLyrics(for: track, language: language))
                return
            }
            do {
                let lyrics = try await NotchLyrics.shared.lookup(track)
                if !Task.isCancelled { loadedLyrics = (id, lyrics) }
            } catch {
                if !Task.isCancelled {
                    lyricsFailed = true
                    loadedLyrics = (id, nil)
                }
            }
        }
    }

    private static func previewSyncedLyrics(for track: NowPlayingTrack, language: AppLanguage) -> SongLyrics? {
        let isZh = AppLanguage.resolveCode(for: language) == "zh-Hans"
        let base = max(0, Int(track.elapsedAtSnapshot) - 1)
        func stamp(_ offset: Int) -> String {
            let t = max(0, base + offset)
            return String(format: "[%02d:%02d.00]", t / 60, t % 60)
        }
        let lrc: String = isZh
            ? """
            \(stamp(0))\(L10n.string("notch.lyrics.preview", language: language))
            \(stamp(3))夜色沿着霓虹温柔倾洒
            \(stamp(6))风穿过空旷的午夜街道
            \(stamp(9))把心事轻轻放进旋律里
            """
            : """
            \(stamp(0))\(L10n.string("notch.lyrics.preview", language: language))
            \(stamp(3))Waiting for a ride in the neon dark
            \(stamp(6))The city is my church tonight
            \(stamp(9))Under the glow of midnight lights
            """
        return SongLyrics(synced: lrc, plain: nil)
    }
}

/// The tap acknowledges immediately. The play/pause glyph follows the player's confirmed state.
private struct NotchTransportButton: View {
    let symbol: String
    let direction: CGFloat
    let reduceMotion: Bool
    let label: String
    let action: () -> Void
    @State private var taps = 0

    var body: some View {
        let primary = direction == 0
        Button {
            taps &+= 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: primary ? 16 : 13.5, weight: .semibold))
                .foregroundStyle(.white.opacity(primary ? 1 : 0.86))
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .frame(width: primary ? 34 : 30, height: primary ? 34 : 30)
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: taps) { glyph, pulse in
                    glyph
                        .scaleEffect(reduceMotion ? 1 : 1 - pulse * 0.16)
                        .offset(x: reduceMotion ? 0 : direction * 3 * pulse)
                        .background(Circle().fill(.white.opacity((primary ? 0.14 : 0) + 0.23 * pulse)))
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
