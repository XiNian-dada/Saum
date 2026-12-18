import AppKit
import SwiftUI
import SaumCore

// MARK: - Unified System Event Payload (Battery / Bluetooth HID / Network / Privacy / Focus Timer)

enum NotchSystemEventPayload: Equatable {
    case battery(BatteryMilestoneNotice)
    case bluetooth(BluetoothPeripheralNotice)
    case network(NetworkTransitionNotice)
    case privacy(PrivacySensorNotice)
    case timerComplete(id: UUID, duration: TimeInterval, isBreak: Bool = false)
    case processExited(ProcessExitNotice)
    case keepAwakeReleased(KeepAwakeReleaseNotice)
    case listeningMode(AirPodsListeningModeNotice)

    // Delivery IDs still distinguish pending dismissals. A fresh reading of the same
    // device or sensor should update the visible card in place.
    var presentationID: String {
        switch self {
        case .network: return "network"
        case .privacy(let notice): return "privacy-\(notice.kind.rawValue)"
        case .bluetooth(let notice): return "bt-\(notice.id)"
        default: return stableID
        }
    }

    var stableID: String {
        switch self {
        case .battery(let n): return "battery-\(n.id.uuidString)"
        case .bluetooth(let n): return "bt-\(n.id)-\(n.event)"
        case .network(let n): return "net-\(n.id.uuidString)"
        case .privacy(let n): return "privacy-\(n.kind.rawValue)-\(n.isActive)-\(n.id.uuidString)"
        case .timerComplete(let id, _, _): return "timer-\(id.uuidString)"
        case .processExited(let n): return "proc-exit-\(n.id.uuidString)"
        case .keepAwakeReleased(let n): return "keep-awake-rel-\(n.id.uuidString)"
        case .listeningMode(let n): return "airpods-mode-\(n.deviceKey)"
        }
    }
}

// MARK: - Apple Liquid Volume / Display Brightness / Keyboard Backlight HUD Strip (Concentric 14pt Bottom Radius)

struct NotchVolumeHUDStrip: View {
    let state: NotchVolumeState
    let boundaryImpulse: Int // +1 hit 100%, -1 hit 0%
    let language: AppLanguage
    let notchWidth: CGFloat
    let hasHardwareNotch: Bool
    let totalWidth: CGFloat
    let totalHeight: CGFloat
    let reduceMotion: Bool

    @State private var rubberStretch: CGFloat = 1.0
    @State private var barThicknessBoost: CGFloat = 0.0
    @State private var thicknessTask: Task<Void, Never>?
    @State private var boundaryTask: Task<Void, Never>?

    static let outerInset: CGFloat = 22
    static let cutoutInset: CGFloat = 10

    var titleText: String {
        Self.titleText(for: state, language: language)
    }

    static func titleText(for state: NotchVolumeState, language: AppLanguage) -> String {
        switch state.kind {
        case .volume:
            let muted = state.isMuted || state.level <= 0.005
            return L10n.string(muted ? "notch.volume.muted" : "notch.volume.title", language: language)
        case .displayBrightness:
            return L10n.string("notch.brightness.display_title", language: language)
        case .keyboardBacklight:
            return L10n.string("notch.brightness.keyboard_title", language: language)
        }
    }

    static func preferredWingWidth(for state: NotchVolumeState, language: AppLanguage) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: AppLanguage.resolveCode(for: language) == "zh-Hans" ? .medium : .semibold)
        let title = titleText(for: state, language: language) as NSString
        let titleWidth = title.size(withAttributes: [.font: font]).width
        return ceil(outerInset + 21 + 6 + titleWidth + cutoutInset + 4)
    }

    var body: some View {
        let isMuted = state.kind == .volume && (state.isMuted || state.level <= 0.005)
        let isWarmSun = state.kind == .displayBrightness
        let topBandHeight: CGFloat = hasHardwareNotch
            ? (totalHeight == 38 ? 32 : max(32, totalHeight - 4))
            : totalHeight

        let leadingCluster = HStack(spacing: 6) {
            Group {
                switch state.kind {
                case .displayBrightness:
                    NotchBrightnessSunGlyph(
                        level: state.effectiveLevel,
                        reduceMotion: reduceMotion
                    )
                case .volume:
                    NotchVolumeSpeakerGlyph(
                        level: state.effectiveLevel,
                        isMuted: isMuted,
                        reduceMotion: reduceMotion
                    )
                case .keyboardBacklight:
                    NotchKeyboardBacklightGlyph(
                        level: state.effectiveLevel,
                        reduceMotion: reduceMotion
                    )
                }
            }
            .frame(width: 21, height: 21, alignment: .center)
            .id(state.kind)
            .transition(.identity)

            Text(verbatim: titleText)
                .font(NotchType.calloutTitle(for: language))
                .foregroundStyle(isMuted ? .white.opacity(0.66) : .white.opacity(0.94))
                .lineLimit(1)
                .contentTransition(.identity)
                .animation(nil, value: state.kind)
                .minimumScaleFactor(0.85)
        }

        let trailingCluster = HStack(spacing: 7) {
            // Single-pass Animatable Canvas liquid capsule bar: fixed 8pt frame prevents
            // GeometryReader height relayout and eliminates AnyShapeStyle shader crossfade flashes.
            LiquidHUDProgressBar(
                progress: CGFloat(state.effectiveLevel),
                thicknessBoost: reduceMotion ? 0 : barThicknessBoost,
                muteFactor: isMuted ? 1 : 0,
                warmFactor: isWarmSun ? 1 : 0
            )
            .frame(height: 8)
            .animation(reduceMotion ? nil : .spring(duration: 0.20, bounce: 0.06), value: state.effectiveLevel)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isMuted)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isWarmSun)
            .scaleEffect(
                x: reduceMotion ? 1.0 : rubberStretch,
                y: reduceMotion ? 1.0 : (1.0 - (rubberStretch - 1.0) * 0.48),
                anchor: boundaryImpulse >= 0 ? .leading : .trailing
            )

            Text(verbatim: "\(state.percent)%")
                .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(isMuted ? .white.opacity(0.56) : .white.opacity(0.84))
                .contentTransition(.identity)
                .animation(nil, value: state.percent)
                .lineLimit(1)
                .fixedSize()
                .frame(width: 36, alignment: .trailing)
        }

        Group {
            if hasHardwareNotch {
                let cutout = notchWidth
                let wing = max(64, (totalWidth - cutout) / 2)
                HStack(alignment: .center, spacing: 0) {
                    leadingCluster
                        .padding(.leading, Self.outerInset)
                        .padding(.trailing, Self.cutoutInset)
                        .frame(width: wing, alignment: .leading)
                        .visualEffect { content, proxy in
                            let width = proxy.bounds(of: .named("notch.surface"))?.width ?? proxy.size.width * 2 + cutout
                            let inset = max(0, (proxy.size.width * 2 + cutout - width) / 2)
                            let opacity = max(0, min(1, (proxy.size.width - inset - 28) / 24))
                            return content.offset(x: inset).opacity(opacity)
                        }

                    Color.clear.frame(width: cutout)

                    trailingCluster
                        .padding(.leading, Self.cutoutInset)
                        .padding(.trailing, Self.outerInset)
                        .frame(width: wing, alignment: .trailing)
                        .visualEffect { content, proxy in
                            let width = proxy.bounds(of: .named("notch.surface"))?.width ?? proxy.size.width * 2 + cutout
                            let inset = max(0, (proxy.size.width * 2 + cutout - width) / 2)
                            let opacity = max(0, min(1, (proxy.size.width - inset - 28) / 24))
                            return content.offset(x: -inset).opacity(opacity)
                        }
                }
                .frame(height: topBandHeight)
                .frame(width: totalWidth, height: totalHeight, alignment: .top)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    leadingCluster
                        .layoutPriority(1)
                    trailingCluster
                }
                .padding(.horizontal, Self.outerInset)
                .frame(width: totalWidth, height: totalHeight, alignment: .center)
                .visualEffect { content, proxy in
                    let width = proxy.bounds(of: .named("notch.surface"))?.width ?? totalWidth
                    let opacity = max(0, min(1, (width - 140) / 48))
                    return content.opacity(opacity)
                }
            }
        }
        .onChange(of: state.effectiveLevel) { _, _ in
            guard !reduceMotion, !state.isMuted, state.level > 0.005, state.level < 0.995 else { return }
            withAnimation(.spring(duration: 0.16, bounce: 0.18)) {
                barThicknessBoost = 0.85
            }
            thicknessTask?.cancel()
            thicknessTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.28, bounce: 0.10)) {
                    barThicknessBoost = 0.0
                }
            }
        }
        .onChange(of: boundaryImpulse, initial: true) { _, impulse in
            guard impulse != 0, !reduceMotion else { return }
            thicknessTask?.cancel()
            boundaryTask?.cancel()
            withAnimation(.spring(duration: 0.15, bounce: 0.24)) {
                rubberStretch = 1.065
                barThicknessBoost = 0.9
            }
            boundaryTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(115))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.28, bounce: 0.18)) {
                    rubberStretch = 1.0
                    barThicknessBoost = 0.0
                }
            }
        }
        .onDisappear {
            thicknessTask?.cancel()
            thicknessTask = nil
            boundaryTask?.cancel()
            boundaryTask = nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("notch.volume.hud")
        .accessibilityLabel(Text(verbatim: "\(titleText) \(state.percent)%"))
    }
}

/// Single-pass Animatable liquid progress capsule for Volume / Brightness / Backlight HUDs.
/// Interpolates width, thickness swell, mute attenuation, and warm sunlight tint continuously
/// without `AnyShapeStyle` shader resets or layout-height thrashing.
struct LiquidHUDProgressBar: View, Animatable {
    var progress: CGFloat
    var thicknessBoost: CGFloat
    var muteFactor: CGFloat
    var warmFactor: CGFloat

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(
                AnimatablePair(progress, thicknessBoost),
                AnimatablePair(muteFactor, warmFactor)
            )
        }
        set {
            progress = newValue.first.first
            thicknessBoost = newValue.first.second
            muteFactor = newValue.second.first
            warmFactor = newValue.second.second
        }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let boost = min(max(thicknessBoost, 0), 1.5)
        let mute = min(max(muteFactor, 0), 1)
        let warm = min(max(warmFactor, 0), 1) * (1 - mute)

        Canvas { ctx, size in
            guard size.width > 1, size.height > 1 else { return }
            let barH = min(size.height, SaumSeam.hudHeight + boost)
            let barY = (size.height - barH) * 0.5
            let trackRect = CGRect(x: 0, y: barY, width: size.width, height: barH)
            let corner = barH * 0.5
            let trackPath = Path(roundedRect: trackRect, cornerRadius: corner, style: .continuous)

            ctx.fill(trackPath, with: .color(Color.white.opacity(SaumSeam.trackOpacity)))
            ctx.stroke(trackPath, with: .color(Color.white.opacity(SaumSeam.trackRimOpacity)), lineWidth: 0.5)

            let fillWidth = size.width * p
            let activeWidth = p > 0.005 ? max(min(4.5, size.width), fillWidth) : 0
            guard activeWidth > 0.5 else { return }

            let fillAlpha = 0.95 * (1 - mute) + 0.32 * mute
            let startColor = Color(
                red: 1.0,
                green: 1.0 - 0.15 * Double(warm),
                blue: 1.0 - 0.58 * Double(warm)
            ).opacity(Double(fillAlpha))
            let endColor = Color(
                red: 1.0,
                green: 1.0 - 0.04 * Double(warm),
                blue: 1.0 - 0.18 * Double(warm)
            ).opacity(Double(fillAlpha))

            let fillRect = CGRect(x: 0, y: barY, width: activeWidth, height: barH)
            let fillPath = Path(roundedRect: fillRect, cornerRadius: corner, style: .continuous)

            ctx.drawLayer { layerCtx in
                layerCtx.clip(to: trackPath)
                layerCtx.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [startColor, endColor]),
                        startPoint: CGPoint(x: 0, y: barY),
                        endPoint: CGPoint(x: activeWidth, y: barY)
                    )
                )

                let sheenVis = min(1, max(0, (p - 0.04) / 0.08)) * (1 - mute)
                if sheenVis > 0.01 {
                    let sheenW = min(SaumSeam.headGleamMaxWidth, activeWidth * 0.45)
                    let sheenRect = CGRect(x: activeWidth - sheenW, y: barY, width: sheenW, height: barH)
                    let sheenPeak = (SaumSeam.headGleamOpacity + 0.14 * Double(warm)) * Double(sheenVis)
                    layerCtx.clip(to: fillPath)
                    layerCtx.fill(
                        Path(sheenRect),
                        with: .linearGradient(
                            Gradient(colors: [.clear, Color.white.opacity(sheenPeak)]),
                            startPoint: CGPoint(x: sheenRect.minX, y: barY),
                            endPoint: CGPoint(x: sheenRect.maxX, y: barY)
                        )
                    )
                }
            }
        }
    }
}

/// Apple Control Center inspired brightness sun: core radius, ray reach, warm ambient halo,
/// and 180-degree rotation track the live display brightness with zero timers.
struct NotchBrightnessSunGlyph: View {
    let level: Double
    let reduceMotion: Bool

    var body: some View {
        let clamped = min(max(level, 0.0), 1.0)
        BrightnessSunCanvas(progress: CGFloat(clamped), reduceMotion: reduceMotion)
            .frame(width: 21, height: 21)
            .animation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.14), value: clamped)
    }
}

struct BrightnessSunCanvas: View, Animatable {
    var progress: CGFloat
    let reduceMotion: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let t = min(max(progress, 0.0), 1.0)
        let warmGold = Color(red: 1.0, green: 0.87 + 0.06 * Double(t), blue: 0.44 + 0.18 * Double(t))
        let rotationRad = reduceMotion ? 0.0 : Double(t) * .pi

        ZStack {
            Circle()
                .fill(Color(red: 1.0, green: 0.84, blue: 0.36).opacity(0.08 + 0.24 * Double(t)))
                .frame(width: 11 + 4.5 * t, height: 11 + 4.5 * t)
                .blur(radius: 3.0)

            Canvas { ctx, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let coreRadius = 3.0 + 0.95 * t
                let innerRayR = coreRadius + 1.55
                let rayLen = 1.55 + 1.45 * t
                let rayOpacity = 0.46 + 0.54 * Double(t)

                let coreRect = CGRect(
                    x: center.x - coreRadius,
                    y: center.y - coreRadius,
                    width: coreRadius * 2,
                    height: coreRadius * 2
                )
                ctx.fill(Path(ellipseIn: coreRect), with: .color(warmGold))

                var rays = Path()
                for i in 0..<8 {
                    let angle = (Double(i) * .pi / 4.0) + rotationRad
                    let c = CGFloat(cos(angle))
                    let s = CGFloat(sin(angle))
                    rays.move(to: CGPoint(x: center.x + c * innerRayR, y: center.y + s * innerRayR))
                    rays.addLine(to: CGPoint(x: center.x + c * (innerRayR + rayLen), y: center.y + s * (innerRayR + rayLen)))
                }
                ctx.stroke(
                    rays,
                    with: .color(warmGold.opacity(rayOpacity)),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
                )
            }
            .frame(width: 21, height: 21)
        }
    }
}

/// Progressive Apple speaker cone with 3 smoothly blooming acoustic wave arcs
/// and an animated dual-layer knockout mute slash (zero timers, 100% vector).
struct NotchVolumeSpeakerGlyph: View {
    let level: Double
    let isMuted: Bool
    let reduceMotion: Bool

    var body: some View {
        let effectiveLevel = isMuted ? 0.0 : min(max(level, 0.0), 1.0)
        let muteValue: CGFloat = isMuted ? 1.0 : 0.0
        VolumeSpeakerCanvas(level: CGFloat(effectiveLevel), muteProgress: muteValue)
            .frame(width: 21, height: 21)
            .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.14), value: effectiveLevel)
            .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.08), value: muteValue)
    }
}

struct VolumeSpeakerCanvas: View, Animatable {
    var level: CGFloat
    var muteProgress: CGFloat

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(level, muteProgress) }
        set {
            level = newValue.first
            muteProgress = newValue.second
        }
    }

    func bandVisibility(_ v: CGFloat, start: CGFloat, end: CGFloat) -> CGFloat {
        min(max((v - start) / max(0.001, end - start), 0), 1)
    }

    var body: some View {
        let lvl = min(max(level, 0), 1)
        let mute = min(max(muteProgress, 0), 1)

        Canvas { ctx, size in
            let cy = size.height * 0.5
            let bodyAlpha = 0.96 - 0.30 * Double(mute)

            // Precision Apple speaker body silhouette (left-aligned for optical balance with waves)
            var cone = Path()
            cone.move(to: CGPoint(x: 2.3, y: cy - 2.3))
            cone.addLine(to: CGPoint(x: 5.2, y: cy - 2.3))
            cone.addLine(to: CGPoint(x: 8.8, y: cy - 5.3))
            cone.addQuadCurve(to: CGPoint(x: 9.7, y: cy - 4.7), control: CGPoint(x: 9.7, y: cy - 5.6))
            cone.addLine(to: CGPoint(x: 9.7, y: cy + 4.7))
            cone.addQuadCurve(to: CGPoint(x: 8.8, y: cy + 5.3), control: CGPoint(x: 9.7, y: cy + 5.6))
            cone.addLine(to: CGPoint(x: 5.2, y: cy + 2.3))
            cone.addLine(to: CGPoint(x: 2.3, y: cy + 2.3))
            cone.addQuadCurve(to: CGPoint(x: 1.5, y: cy + 1.5), control: CGPoint(x: 1.5, y: cy + 2.3))
            cone.addLine(to: CGPoint(x: 1.5, y: cy - 1.5))
            cone.addQuadCurve(to: CGPoint(x: 2.3, y: cy - 2.3), control: CGPoint(x: 1.5, y: cy - 2.3))
            cone.closeSubpath()
            ctx.fill(cone, with: .color(Color.white.opacity(bodyAlpha)))

            // 3 progressive concentric sound wave arcs blooming outward as level rises
            let waveOrigin = CGPoint(x: 9.3, y: cy)
            let waveSpecs: [(r: CGFloat, start: CGFloat, end: CGFloat, angleDeg: Double)] = [
                (3.1, 0.01, 0.26, 36),
                (5.7, 0.30, 0.58, 39),
                (8.3, 0.62, 0.90, 42)
            ]
            for spec in waveSpecs {
                let vis = bandVisibility(lvl, start: spec.start, end: spec.end) * (1.0 - mute)
                let restingTrackAlpha = (1.0 - mute) * 0.14
                let alpha = restingTrackAlpha + Double(vis) * 0.78
                if alpha > 0.02 {
                    let dynamicR = spec.r - (1.0 - vis) * 0.65
                    var arc = Path()
                    arc.addArc(
                        center: waveOrigin,
                        radius: dynamicR,
                        startAngle: .degrees(-spec.angleDeg),
                        endAngle: .degrees(spec.angleDeg),
                        clockwise: false
                    )
                    ctx.stroke(
                        arc,
                        with: .color(Color.white.opacity(alpha)),
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                    )
                }
            }

            // Crisp animated diagonal mute slash with black knockout seam
            if mute > 0.02 {
                let p0 = CGPoint(x: 2.8, y: 3.4)
                let p1 = CGPoint(x: 17.2, y: 17.6)
                let cur = CGPoint(
                    x: p0.x + (p1.x - p0.x) * mute,
                    y: p0.y + (p1.y - p0.y) * mute
                )
                var slash = Path()
                slash.move(to: p0)
                slash.addLine(to: cur)
                ctx.stroke(slash, with: .color(.black), style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
                ctx.stroke(slash, with: .color(Color.white.opacity(0.84)), style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
            }
        }
    }
}

/// Precision vector keyboard backlight emblem matching `NotchBrightnessSunGlyph` and
/// `NotchVolumeSpeakerGlyph` (`1.45pt` round stroke & white luminance, zero timers).
struct NotchKeyboardBacklightGlyph: View {
    let level: Double
    let reduceMotion: Bool

    var body: some View {
        let clamped = min(max(level, 0.0), 1.0)
        KeyboardBacklightCanvas(progress: CGFloat(clamped))
            .frame(width: 21, height: 21)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: clamped)
    }
}

struct KeyboardBacklightCanvas: View, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let t = min(max(progress, 0.0), 1.0)

        Canvas { ctx, size in
            let cx = size.width * 0.5
            let barW: CGFloat = 11.6
            let barH: CGFloat = 2.2
            let barY: CGFloat = 14.8
            let barRect = CGRect(x: cx - barW * 0.5, y: barY - barH * 0.5, width: barW, height: barH)
            let barPath = Path(roundedRect: barRect, cornerRadius: barH * 0.5, style: .continuous)
            ctx.fill(barPath, with: .color(Color.white.opacity(0.70 + 0.26 * Double(t))))

            let rayLen: CGFloat = 2.2 + 2.6 * t
            let rayAlpha = 0.30 + 0.66 * Double(t)
            let raySpecs: [(xOffset: CGFloat, deg: Double)] = [(-3.2, -28), (0.0, 0), (3.2, 28)]

            var rays = Path()
            for spec in raySpecs {
                let rad = spec.deg * .pi / 180.0
                let dx = CGFloat(sin(rad))
                let dy = CGFloat(-cos(rad))
                let start = CGPoint(x: cx + spec.xOffset + dx * 1.4, y: barY - 2.3 + dy * 1.4)
                let end = CGPoint(x: start.x + dx * rayLen, y: start.y + dy * rayLen)
                rays.move(to: start)
                rays.addLine(to: end)
            }
            ctx.stroke(
                rays,
                with: .color(Color.white.opacity(rayAlpha)),
                style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
            )
        }
    }
}
