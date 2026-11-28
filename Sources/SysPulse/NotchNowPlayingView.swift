import AppKit
import QuartzCore
import SwiftUI
import SysPulseCore

/// Pure CoreAnimation GPU 4-bar miniature audio spectrum (`CAKeyframeAnimation` on `bounds.size.height`).
/// Zero SwiftUI timers or `TimelineView` wakeups; automatically strips animations on pause, detach, or Reduce Motion.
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

    private static let restingFractions: [CGFloat] = [0.28, 0.44, 0.34, 0.24]
    private static let durations: [CFTimeInterval] = [0.74, 0.58, 0.68, 0.82]
    private static let keyframeSequences: [[CGFloat]] = [
        [0.28, 0.86, 0.38, 0.66, 0.24, 0.78, 0.28],
        [0.42, 0.26, 0.96, 0.48, 0.84, 0.32, 0.42],
        [0.34, 0.78, 0.30, 0.92, 0.40, 0.72, 0.34],
        [0.24, 0.62, 0.44, 0.76, 0.28, 0.56, 0.24]
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for _ in 0..<4 {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.cornerCurve = .continuous
            layer?.addSublayer(bar)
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
        layoutBars()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAnimations()
        } else {
            syncAnimations()
        }
    }

    func configure(tint: NSColor, isPlaying: Bool, reduceMotion: Bool, barWidth: CGFloat, spacing: CGFloat, maxHeight: CGFloat) {
        let geomChanged = (self.barWidth != barWidth || self.spacing != spacing || self.maxHeight != maxHeight)
        let colorChanged = (self.currentTint != tint)
        let stateChanged = (self.isPlaying != isPlaying || self.reduceMotion != reduceMotion)

        self.barWidth = barWidth
        self.spacing = spacing
        self.maxHeight = maxHeight
        self.currentTint = tint
        self.isPlaying = isPlaying
        self.reduceMotion = reduceMotion

        if colorChanged || geomChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let cg = tint.cgColor
            for bar in barLayers {
                bar.backgroundColor = cg
                bar.cornerRadius = barWidth * 0.5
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
        let startX = (bounds.width - totalW) * 0.5 + barWidth * 0.5
        let cy = bounds.height * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, bar) in barLayers.enumerated() {
            let h = max(3.0, maxHeight * Self.restingFractions[idx])
            bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: h)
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

/// Compact 20x20 album cover badge for the collapsed resting left ear wing.
struct NotchRestingArtworkBadge: View {
    let artwork: NSImage?
    let accentColor: Color
    let sourceSymbol: String

    var body: some View {
        ZStack {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(
                    colors: [accentColor.opacity(0.95), accentColor.opacity(0.45)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: sourceSymbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
            }
        }
        .frame(width: 20, height: 20)
        .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
        )
    }
}

/// Pure black Apple Dynamic Island Now Playing player card with cover back-glow,
/// pause artwork compression, interactive liquid progress scrubber, and tactile transport controls.
struct NotchNowPlayingCardView: View {
    let track: NowPlayingTrack
    let artwork: NSImage?
    let accentNSColor: NSColor
    let clockTick: Date
    let language: AppLanguage
    let showLyrics: Bool
    let previewLyrics: Bool
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasHardwareNotch: Bool
    let earRadius: CGFloat
    let reduceMotion: Bool

    let onTogglePlayPause: () -> Void
    let onPreviousTrack: () -> Void
    let onNextTrack: () -> Void
    let onSeek: (Double) -> Void
    let onOpenPlayer: () -> Void
    let onOpenAgenda: () -> Void
    let onCollapse: () -> Void

    @State private var dragScrubFraction: Double?
    @State private var loadedLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    @State private var lyricsFailed = false

    private var accentColor: Color { Color(nsColor: accentNSColor) }

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30
        let liveFraction = dragScrubFraction ?? track.progressFraction(at: clockTick)
        let displayedElapsed = dragScrubFraction.map { $0 * track.duration } ?? track.estimatedElapsed(at: clockTick)
        let displayedRemaining = max(0, track.duration - displayedElapsed)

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

                HStack(spacing: 6) {
                    Spacer(minLength: 0)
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

            // Hero Track Row: Cover with Apple pause-compression + Track Metadata + Live GPU Spectrum
            HStack(alignment: .center, spacing: 12) {
                Button(action: onOpenPlayer) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(accentColor.opacity(track.isPlaying ? 0.34 : 0.14))
                            .frame(width: 48, height: 48)
                            .blur(radius: 10)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: track.isPlaying)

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
                                    colors: [accentColor.opacity(0.95), accentColor.opacity(0.42)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: track.source.symbolName)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                            }
                        }
                        .animation(.easeOut(duration: 0.18), value: artwork.map(ObjectIdentifier.init))
                        .frame(width: 50, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6)
                        )
                        .scaleEffect(track.isPlaying || reduceMotion ? 1.0 : 0.88)
                        .opacity(track.isPlaying ? 1.0 : 0.82)
                        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.12), value: track.isPlaying)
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
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 8)))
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
                HStack(spacing: 8) {
                    Text(verbatim: NowPlayingTrack.formatClock(displayedElapsed))
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.54))
                        .monospacedDigit()
                        .frame(minWidth: 32, alignment: .leading)

                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let fillW = max(liveFraction > 0.005 ? 4.5 : 0, w * CGFloat(liveFraction))
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.16))
                            Capsule(style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [accentColor.opacity(0.86), Color.white.opacity(0.92)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: fillW)
                                .animation(
                                    (reduceMotion || dragScrubFraction != nil) ? nil : .linear(duration: 0.25),
                                    value: liveFraction
                                )
                        }
                        .frame(height: dragScrubFraction != nil ? 6.5 : 4.5)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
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
                    .allowsHitTesting(!track.source.usesAccessibility)

                    Text(verbatim: "-\(NowPlayingTrack.formatClock(displayedRemaining))")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.54))
                        .monospacedDigit()
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }

            if showLyrics {
                Group {
                    if let loadedLyrics, loadedLyrics.id == MusicRecordingKey(track) {
                        if let lyrics = loadedLyrics.lyrics {
                            if track.duration > 1, !lyrics.lines.isEmpty {
                                let line = lyrics.line(at: displayedElapsed)
                                Text(verbatim: line ?? L10n.string("notch.lyrics.intro", language: language))
                                    .lineLimit(2)
                            } else {
                                ScrollView(.vertical) {
                                    Text(verbatim: lyrics.plain).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .id(track.trackID)
                            }
                        } else {
                            Text(verbatim: L10n.string(lyricsFailed ? "notch.lyrics.failed" : "notch.lyrics.empty", language: language))
                        }
                    } else {
                        Text(verbatim: L10n.string("notch.lyrics.loading", language: language))
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 39)
                .accessibilityIdentifier("notch.music.lyrics")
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
        .accessibilityIdentifier("notch.now_playing.card")
        .task(id: showLyrics ? MusicRecordingKey(track) : nil) {
            loadedLyrics = nil
            lyricsFailed = false
            guard showLyrics else { return }
            let id = MusicRecordingKey(track)
            if previewLyrics {
                loadedLyrics = (id, SongLyrics(synced: nil, plain: L10n.string("notch.lyrics.preview", language: language)))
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
