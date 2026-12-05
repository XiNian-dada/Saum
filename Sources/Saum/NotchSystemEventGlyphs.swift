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

    @State private var muteShake: CGFloat = 0
    @State private var rubberStretch: CGFloat = 1.0
    @State private var barThicknessBoost: CGFloat = 0.0
    @State private var boundaryTask: Task<Void, Never>?

    private static let outerInset: CGFloat = 22
    private static let cutoutInset: CGFloat = 10

    private var titleText: String {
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

    var body: some View {
        let cutout = hasHardwareNotch ? notchWidth : 0
        let wing = max(64, (totalWidth - cutout) / 2)
        let isMuted = state.kind == .volume && (state.isMuted || state.level <= 0.005)
        let isWarmSun = state.kind == .displayBrightness

        HStack(alignment: .center, spacing: 0) {
            HStack(spacing: 6) {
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
                        .modifier(ErrorShakeEffect(progress: reduceMotion ? 0 : muteShake, amplitude: 2.6))
                    case .keyboardBacklight:
                        Image(systemName: state.symbolName)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white.opacity(0.96), Color.white.opacity(0.72))
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 21, height: 21)
                            .scaleEffect(reduceMotion ? 1.0 : (0.94 + 0.08 * CGFloat(state.effectiveLevel)))
                            .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.14), value: state.effectiveLevel)
                    }
                }
                .frame(width: 21, height: 21, alignment: .center)

                Text(verbatim: titleText)
                    .font(NotchType.calloutTitle(for: language))
                    .foregroundStyle(isMuted ? .white.opacity(0.66) : .white.opacity(0.94))
                    .lineLimit(1)
                    .minimumScaleFactor(0.90)
            }
            .padding(.leading, Self.outerInset)
            .padding(.trailing, Self.cutoutInset)
            .frame(width: wing, alignment: .leading)

            Color.clear.frame(width: cutout)

            HStack(spacing: 7) {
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
                    .appleNumericRoll(value: Double(state.percent))
                    .lineLimit(1)
                    .frame(minWidth: 28, alignment: .trailing)
            }
            .padding(.leading, Self.cutoutInset)
            .padding(.trailing, Self.outerInset)
            .frame(width: wing, alignment: .trailing)
        }
        .frame(height: totalHeight)
        .onChange(of: state.isMuted) { _, muted in
            guard muted, state.kind == .volume, !reduceMotion else { return }
            muteShake = 0
            withAnimation(.linear(duration: 0.34)) {
                muteShake = 1
            }
        }
        .onChange(of: state.effectiveLevel) { _, _ in
            guard !reduceMotion else { return }
            withAnimation(.spring(duration: 0.16, bounce: 0.18)) {
                barThicknessBoost = 0.85
            }
            boundaryTask?.cancel()
            boundaryTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.28, bounce: 0.10)) {
                    barThicknessBoost = 0.0
                    rubberStretch = 1.0
                }
            }
        }
        .onChange(of: boundaryImpulse) { _, impulse in
            guard impulse != 0, !reduceMotion else { return }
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
private struct LiquidHUDProgressBar: View, Animatable {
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
private struct NotchBrightnessSunGlyph: View {
    let level: Double
    let reduceMotion: Bool

    var body: some View {
        let clamped = min(max(level, 0.0), 1.0)
        BrightnessSunCanvas(progress: CGFloat(clamped), reduceMotion: reduceMotion)
            .frame(width: 21, height: 21)
            .animation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.14), value: clamped)
    }
}

private struct BrightnessSunCanvas: View, Animatable {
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
private struct NotchVolumeSpeakerGlyph: View {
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

private struct VolumeSpeakerCanvas: View, Animatable {
    var level: CGFloat
    var muteProgress: CGFloat

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(level, muteProgress) }
        set {
            level = newValue.first
            muteProgress = newValue.second
        }
    }

    private func bandVisibility(_ v: CGFloat, start: CGFloat, end: CGFloat) -> CGFloat {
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

// MARK: - Unified Concentric System Event Card (Battery / Bluetooth HID / Network / Timer)

struct NotchSystemEventCard: View {
    let payload: NotchSystemEventPayload
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let wingWidth: CGFloat?
    let detailsRevealed: Bool
    let reduceMotion: Bool
    var defaultFocusMinutes: Int = 25
    let onStartTimer: ((TimeInterval, Bool) -> Void)?
    var onActivateProcessApp: ((Int32) -> Void)? = nil
    let onDismiss: (() -> Void)?

    static let wideDetailsHeight: CGFloat = 38
    static let crowdedDetailsHeight: CGFloat = 54

    private var wideBottomHorizontalPadding: CGFloat {
        if case .timerComplete = payload { return 20 }
        return 24
    }

    static func wingWidth(cutout: CGRect, bar: CGRect, statusFrames: [CGRect]) -> CGFloat? {
        let available = NotchRestingLayout.sideClearance(cutout: cutout, menuBar: bar, statusFrames: statusFrames) - 10
        return available >= 54 ? min(76, available) : nil
    }

    var body: some View {
        Group {
            if let wingWidth {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        leadingGlyph(compact: false)
                            .padding(.horizontal, 6)
                            .frame(width: wingWidth, alignment: .center)
                        Color.clear
                            .frame(width: notchWidth)
                        trailingMetric(compact: false)
                            .padding(.horizontal, 6)
                            .frame(width: wingWidth, alignment: .center)
                    }
                    .frame(height: notchHeight)

                    bottomRow(compact: false)
                        .padding(.horizontal, wideBottomHorizontalPadding)
                        .padding(.bottom, 8)
                        .frame(height: Self.wideDetailsHeight, alignment: .center)
                        .modifier(SystemEventDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                }
            } else {
                VStack(spacing: 3) {
                    HStack(spacing: 6) {
                        leadingGlyph(compact: true)
                        Spacer(minLength: 4)
                        trailingMetric(compact: true)
                    }
                    .frame(height: 22)

                    bottomRow(compact: true)
                        .frame(height: 20, alignment: .center)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .frame(width: notchWidth)
                .modifier(SystemEventDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                .padding(.top, notchHeight + 2)
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("notch.system.event")
        .accessibilityLabel(Text(verbatim: accessibilityTitle))
    }

    @ViewBuilder
    private func leadingGlyph(compact: Bool) -> some View {
        switch payload {
        case .battery(let notice):
            NotchBatteryMilestoneGlyph(notice: notice, reduceMotion: reduceMotion)
                .scaleEffect(compact ? 0.80 : 1.0)
                .frame(width: compact ? 34 : 42, height: 22)
        case .bluetooth(let notice):
            NotchBluetoothPeripheralGlyph(
                kind: notice.kind,
                connected: notice.event != .disconnected,
                isLowBattery: notice.event == .lowBattery,
                reduceMotion: reduceMotion
            )
            .scaleEffect(compact ? 0.80 : 1.0)
            .frame(width: compact ? 34 : 42, height: 22)
        case .network(let notice):
            NotchNetworkGlyph(kind: notice.kind, compact: compact, reduceMotion: reduceMotion)
        case .privacy(let notice):
            NotchPrivacySensorGlyph(notice: notice, compact: compact, reduceMotion: reduceMotion)
        case .timerComplete(let id, _, let isBreak):
            NotchBellGlyph(
                symbolName: isBreak ? "cup.and.saucer.fill" : "timer",
                color: isBreak ? SaumPalette.normal : SaumPalette.warning,
                triggerID: id.uuidString,
                shouldSwing: true
            )
            .frame(width: compact ? 22 : 26, height: 22)
            .scaleEffect(compact ? 1.05 : 1.25)
        case .processExited(let notice):
            NotchBellGlyph(
                symbolName: "checkmark.circle.fill",
                color: SaumPalette.normal,
                triggerID: notice.id.uuidString,
                shouldSwing: false
            )
            .frame(width: compact ? 22 : 26, height: 22)
            .scaleEffect(compact ? 1.05 : 1.25)
        case .keepAwakeReleased(let notice):
            let spec: (symbol: String, color: Color, swing: Bool) = switch notice.reason {
            case .lowBattery:
                ("battery.25percent", SaumPalette.warning, true)
            case .processExited:
                ("checkmark.circle.fill", SaumPalette.normal, false)
            case .timedCompleted, .manual:
                ("cup.and.saucer.fill", Color(red: 0.96, green: 0.72, blue: 0.26), false)
            }
            NotchBellGlyph(
                symbolName: spec.symbol,
                color: spec.color,
                triggerID: notice.id.uuidString,
                shouldSwing: spec.swing
            )
            .frame(width: compact ? 22 : 26, height: 22)
            .scaleEffect(compact ? 1.05 : 1.22)
        case .listeningMode(let notice):
            NotchAirPodsListeningModeGlyph(mode: notice.mode, compact: compact, reduceMotion: reduceMotion)
        }
    }

    @ViewBuilder
    private func trailingMetric(compact: Bool) -> some View {
        switch payload {
        case .battery(let notice):
            let tint: Color = switch notice.kind {
            case .critical10: SaumPalette.critical
            case .low20: SaumPalette.warning
            case .chargeLimitReached, .fullyCharged: SaumPalette.normal
            }
            Text(verbatim: "\(notice.chargePercent)%")
                .font(.system(size: compact ? 11 : 13, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .appleNumericRoll(value: Double(notice.chargePercent))
                .lineLimit(1)
                .minimumScaleFactor(0.85)

        case .bluetooth(let notice):
            if let pct = notice.batteryPercent, notice.event != .disconnected {
                NotchMiniBatteryRing(percent: pct, reduceMotion: reduceMotion)
                    .scaleEffect(compact ? 0.88 : 1.0)
            } else {
                let isConn = notice.event == .connected
                let statusKey = switch notice.event {
                case .connected: "notch.bt.state.connected"
                case .disconnected: "notch.bt.state.disconnected"
                case .lowBattery: "notch.bt.state.low_battery"
                }
                HStack(spacing: 4) {
                    Image(systemName: isConn ? "link" : (notice.event == .lowBattery ? "battery.25percent" : "minus.circle"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isConn ? SaumPalette.info : (notice.event == .lowBattery ? SaumPalette.warning : SaumPalette.neutral))
                    if !compact {
                        Text(verbatim: L10n.string(statusKey, language: language))
                            .font(NotchType.caption)
                            .foregroundStyle(isConn ? .white.opacity(0.84) : .secondary)
                    }
                }
                .lineLimit(1)
                .fixedSize()
            }

        case .network(let notice):
            let (badgeKey, tint): (String, Color) = switch notice.kind {
            case .connectedHotspot: ("notch.network.hotspot_badge", SaumPalette.normal)
            case .wentOffline: ("notch.network.offline_badge", SaumPalette.warning)
            case .restoredOnline: ("notch.network.online_badge", SaumPalette.normal)
            }
            Text(verbatim: L10n.string(badgeKey, language: language))
                .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

        case .privacy(let notice):
            let activeTint: Color = switch notice.kind {
            case .camera: SaumPalette.cameraInUse
            case .microphone: SaumPalette.microphoneInUse
            case .screenRecording: SaumPalette.screenRecordingInUse
            }
            let activeKey = notice.kind == .screenRecording ? "notch.privacy.state.recording" : "notch.privacy.state.active"
            HStack(spacing: 4) {
                PrivacyStatusDot(tint: activeTint, isActive: notice.isActive, reduceMotion: reduceMotion)
                Text(verbatim: L10n.string(notice.isActive ? activeKey : "notch.privacy.state.off", language: language))
                    .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                    .foregroundStyle(notice.isActive ? activeTint : .white.opacity(0.58))
                    .lineLimit(1)
            }
            .fixedSize()

        case .timerComplete(_, _, let isBreak):
            Text(verbatim: L10n.string("notch.timer.complete_badge", language: language))
                .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                .foregroundStyle(isBreak ? SaumPalette.normal : SaumPalette.warning)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

        case .processExited(let notice):
            Text(verbatim: SaumFormat.duration(notice.elapsedSeconds, language: language))
                .font(.system(size: compact ? 11 : 13, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(SaumPalette.normal)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

        case .keepAwakeReleased(let notice):
            switch notice.reason {
            case .lowBattery(let percent):
                Text(verbatim: "\(percent)%")
                    .font(.system(size: compact ? 12 : 14, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(SaumPalette.warning)
            case .timedCompleted:
                Text(verbatim: L10n.string("notch.keep_awake.ended_badge", language: language))
                    .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                    .foregroundStyle(Color(red: 0.96, green: 0.72, blue: 0.26))
                    .lineLimit(1)
            case .manual:
                Text(verbatim: L10n.string("keep_awake.stop", language: language))
                    .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)
            case .processExited(_, let elapsedSeconds, _, _):
                Text(verbatim: SaumFormat.duration(elapsedSeconds, language: language))
                    .font(.system(size: compact ? 11 : 13, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(SaumPalette.normal)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }

        case .listeningMode(let notice):
            let style: AnyShapeStyle = switch notice.mode {
            case .noiseCancellation:
                AnyShapeStyle(Color(red: 0.42, green: 0.60, blue: 1.0))
            case .transparency:
                AnyShapeStyle(Color(red: 0.26, green: 0.86, blue: 0.98))
            case .adaptive:
                AnyShapeStyle(LinearGradient(
                    colors: [
                        Color(red: 0.28, green: 0.88, blue: 0.96),
                        Color(red: 0.66, green: 0.56, blue: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ))
            case .off:
                AnyShapeStyle(Color.white.opacity(0.62))
            }
            Text(verbatim: L10n.string(notice.mode.titleKey, language: language))
                .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                .foregroundStyle(style)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
                .id(notice.mode)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.34, bounce: 0.14), value: notice.mode)
        }
    }

    @ViewBuilder
    private func bottomRow(compact: Bool) -> some View {
        switch payload {
        case .timerComplete(_, let duration, let isBreak):
            let accentTint = isBreak ? SaumPalette.normal : SaumPalette.warning
            HStack(spacing: 6) {
                Text(verbatim: L10n.string(isBreak ? "notch.timer.break_complete_title" : "notch.timer.complete_title", language: language))
                    .font(compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                if !compact {
                    Spacer(minLength: 4)
                    if isBreak {
                        Button(L10n.format("notch.timer.focus_fmt", language: language, defaultFocusMinutes)) {
                            onStartTimer?(TimeInterval(defaultFocusMinutes * 60), false)
                        }
                        .font(NotchType.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(SaumPalette.warning.opacity(0.22), in: Capsule())
                        .overlay(Capsule().strokeBorder(SaumPalette.warning.opacity(0.36), lineWidth: 0.5))
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    } else {
                        Button(L10n.format("notch.timer.break_fmt", language: language, 5)) {
                            onStartTimer?(5 * 60, true)
                        }
                        .font(NotchType.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(SaumPalette.normal.opacity(0.22), in: Capsule())
                        .overlay(Capsule().strokeBorder(SaumPalette.normal.opacity(0.36), lineWidth: 0.5))
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    }

                    Button(L10n.string("notch.timer.restart", language: language)) {
                        onStartTimer?(duration, isBreak)
                    }
                    .font(NotchType.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))

                    Button(L10n.string("notch.timer.done", language: language)) {
                        onDismiss?()
                    }
                    .font(NotchType.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accentTint, in: Capsule())
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                }
            }
        case .processExited(let notice):
            HStack(spacing: 8) {
                Text(verbatim: L10n.format("notch.process_exit.title_fmt", language: language, notice.name))
                    .font(compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(0.84)

                if !compact, let appPID = notice.appToActivatePID {
                    Spacer(minLength: 4)
                    Button(L10n.string("notch.process_exit.open", language: language)) {
                        onActivateProcessApp?(appPID)
                        onDismiss?()
                    }
                    .font(NotchType.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(SaumPalette.normal.opacity(0.24), in: Capsule())
                    .overlay(Capsule().strokeBorder(SaumPalette.normal.opacity(0.40), lineWidth: 0.5))
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                }
            }
        case .keepAwakeReleased(let notice):
            let titleText: String = switch notice.reason {
            case .lowBattery:
                L10n.string("notch.keep_awake.low_battery_title", language: language)
            case .timedCompleted:
                L10n.string("notch.keep_awake.ended_title", language: language)
            case .manual:
                L10n.string("feedback.keep_awake_stopped", language: language)
            case .processExited(let name, _, _, _):
                L10n.format("notch.keep_awake.process_done_fmt", language: language, name)
            }
            HStack(spacing: 6) {
                Text(verbatim: titleText)
                    .font(compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                if !compact,
                   case .processExited(_, _, let appPID, _) = notice.reason,
                   let pid = appPID,
                   let onActivateProcessApp {
                    Spacer(minLength: 4)
                    Button(L10n.string("notch.process_exit.open", language: language)) {
                        onActivateProcessApp(pid)
                        onDismiss?()
                    }
                    .font(NotchType.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(SaumPalette.normal.opacity(0.24), in: Capsule())
                    .overlay(Capsule().strokeBorder(SaumPalette.normal.opacity(0.40), lineWidth: 0.5))
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                }
            }
        default:
            Text(verbatim: accessibilityTitle)
                .font(compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.86)
        }
    }

    private var accessibilityTitle: String {
        switch payload {
        case .battery(let notice):
            switch notice.kind {
            case .low20: return L10n.string("notch.battery.low_title", language: language)
            case .critical10: return L10n.string("notch.battery.critical_title", language: language)
            case .chargeLimitReached(let limit): return L10n.format("notch.battery.limit_title_fmt", language: language, limit)
            case .fullyCharged: return L10n.string("notch.battery.full_title", language: language)
            }
        case .bluetooth(let notice):
            let fallbackKey: String = switch notice.kind {
            case .keyboard: "notch.bt.kind.keyboard"
            case .mouse: "notch.bt.kind.mouse"
            case .trackpad: "notch.bt.kind.trackpad"
            case .gamepad: "notch.bt.kind.gamepad"
            }
            let displayName = notice.name.isEmpty ? L10n.string(fallbackKey, language: language) : notice.name
            if notice.event == .lowBattery {
                return "\(displayName) · \(L10n.string("notch.bt.state.low_battery", language: language))"
            }
            return displayName
        case .network(let notice):
            switch notice.kind {
            case .connectedHotspot: return L10n.string("notch.network.hotspot_title", language: language)
            case .wentOffline: return L10n.string("notch.network.offline_title", language: language)
            case .restoredOnline: return L10n.string("notch.network.online_title", language: language)
            }
        case .privacy(let notice):
            let stateKey: String = switch (notice.kind, notice.isActive) {
            case (.camera, true): "notch.privacy.camera_active"
            case (.camera, false): "notch.privacy.camera_off"
            case (.microphone, true): "notch.privacy.mic_active"
            case (.microphone, false): "notch.privacy.mic_off"
            case (.screenRecording, true): "notch.privacy.screen_active"
            case (.screenRecording, false): "notch.privacy.screen_off"
            }
            let base = L10n.string(stateKey, language: language)
            if notice.isActive, let dev = notice.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines), !dev.isEmpty {
                return "\(base) · \(dev)"
            }
            return base
        case .timerComplete(_, _, let isBreak):
            return L10n.string(isBreak ? "notch.timer.break_complete_title" : "notch.timer.complete_title", language: language)
        case .processExited(let notice):
            return L10n.format("notch.process_exit.title_fmt", language: language, notice.name)
        case .keepAwakeReleased(let notice):
            switch notice.reason {
            case .lowBattery(let percent):
                return "\(L10n.string("notch.keep_awake.low_battery_title", language: language)) (\(percent)%)"
            case .timedCompleted:
                return L10n.string("notch.keep_awake.ended_title", language: language)
            case .manual:
                return L10n.string("feedback.keep_awake_stopped", language: language)
            case .processExited(let name, _, _, _):
                return L10n.format("notch.keep_awake.process_done_fmt", language: language, name)
            }
        case .listeningMode(let notice):
            let trimmed = notice.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? L10n.string("notch.audio.airpods", language: language) : trimmed
        }
    }
}

private struct SystemEventDetailsReveal: ViewModifier {
    let revealed: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let visible = revealed || reduceMotion
        content
            .blur(radius: visible ? 0 : 3)
            .scaleEffect(visible ? 1 : 0.95, anchor: .top)
            .offset(y: visible ? 0 : -3)
            .opacity(visible ? 1 : 0)
    }
}

// MARK: - Battery Milestone Glyph (42x22 Optical Stage)

private struct NotchBatteryMilestoneGlyph: View {
    let notice: BatteryMilestoneNotice
    let reduceMotion: Bool
    @State private var settled = false
    @State private var sheenProgress: CGFloat = 0
    @State private var shakeProgress: CGFloat = 0

    private static let appleGreen = Color(red: 0.22, green: 0.86, blue: 0.44)
    private static let appleAmber = Color(red: 1.0, green: 0.65, blue: 0.16)
    private static let appleRed = Color(red: 1.0, green: 0.30, blue: 0.28)

    private var fillColor: Color {
        switch notice.kind {
        case .critical10: return Self.appleRed
        case .low20: return Self.appleAmber
        case .chargeLimitReached, .fullyCharged: return Self.appleGreen
        }
    }

    private var isPositiveMilestone: Bool {
        switch notice.kind {
        case .chargeLimitReached, .fullyCharged: return true
        case .low20, .critical10: return false
        }
    }

    var body: some View {
        let active = settled || reduceMotion
        let targetFraction = max(0.14, min(1.0, CGFloat(notice.chargePercent) / 100.0))
        let startFraction: CGFloat = switch notice.kind {
        case .low20, .critical10: min(1.0, targetFraction + 0.18)
        case .chargeLimitReached, .fullyCharged: max(0.25, targetFraction - 0.24)
        }
        let currentFill = active ? targetFraction : startFraction

        ZStack {
            HStack(spacing: 1.5) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3.4, style: .continuous)
                        .stroke(Color.white.opacity(0.76), lineWidth: 1.3)

                    RoundedRectangle(cornerRadius: 1.9, style: .continuous)
                        .fill(fillColor)
                        .overlay {
                            if isPositiveMilestone && !reduceMotion {
                                SaumSpecularSheen(
                                    progress: sheenProgress,
                                    peakOpacity: SaumEdgeLight.glyphSheenOpacity,
                                    bandWidthFraction: 0.45,
                                    minBandWidth: 8,
                                    maxBandWidth: 16
                                )
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 1.9, style: .continuous))
                        .scaleEffect(x: currentFill, y: 1.0, anchor: .leading)
                        .padding(2.3)

                    if case .chargeLimitReached = notice.kind {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black.opacity(0.90))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(active ? 0.85 : 0.72)
                            .opacity(active ? 1.0 : 0.0)
                    } else if case .fullyCharged = notice.kind {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .black))
                            .foregroundStyle(.black.opacity(0.88))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(active ? 0.80 : 0.68)
                            .opacity(active ? 1.0 : 0.0)
                    }
                }
                .frame(width: 24.0, height: 13.0)

                RoundedRectangle(cornerRadius: 0.9, style: .continuous)
                    .fill(Color.white.opacity(0.62))
                    .frame(width: 1.8, height: 5.0)
            }
        }
        .frame(width: 42, height: 22)
        .scaleEffect(active ? 1.0 : 0.94)
        .opacity(active ? 1.0 : 0.72)
        .modifier(ErrorShakeEffect(progress: reduceMotion ? 0 : shakeProgress, amplitude: 2.6))
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.42, bounce: 0.14).delay(0.08)) {
                settled = true
            }
            if isPositiveMilestone {
                withAnimation(.easeInOut(duration: 0.54).delay(0.24)) {
                    sheenProgress = 1.0
                }
            } else if case .critical10 = notice.kind {
                withAnimation(.linear(duration: 0.36).delay(0.14)) {
                    shakeProgress = 1.0
                }
            }
        }
    }
}

/// Single-shot twin staggered concentric sonar ripples strictly clipped within the optical stage (zero timers).
private struct TwinSonarRipples: View, Animatable {
    var progress: CGFloat
    let tint: Color
    let maxDiameter: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        ZStack {
            ring(localPhase: min(1, p / 0.78))
            ring(localPhase: min(1, max(0, (p - 0.22) / 0.78)))
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func ring(localPhase t: CGFloat) -> some View {
        if t > 0.01 && t < 0.99 {
            let eased = 1.0 - pow(1.0 - Double(t), 2.2)
            let diameter = 8.0 + (maxDiameter - 8.0) * CGFloat(eased)
            let opacity = sin(Double(t) * .pi) * 0.55 * (1.0 - Double(t) * 0.35)
            Circle()
                .stroke(tint.opacity(opacity), lineWidth: 1.15)
                .frame(width: diameter, height: diameter)
        }
    }
}

// MARK: - Bluetooth HID Peripheral Glyphs (Unified 42x22 Apple Hardware Stage)

private struct NotchBluetoothPeripheralGlyph: View {
    let kind: BluetoothPeripheralKind
    let connected: Bool
    let isLowBattery: Bool
    let reduceMotion: Bool
    @State private var settled = false
    @State private var rippleProgress: CGFloat = 0

    private static let bodyGradient = LinearGradient(
        colors: [Color(white: 0.99), Color(white: 0.85)],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        let active = settled || reduceMotion
        let symbolName: String = switch kind {
        case .keyboard: "keyboard.fill"
        case .mouse: "computermouse.fill"
        case .trackpad: "rectangle.and.hand.point.up.left.fill"
        case .gamepad: "gamecontroller.fill"
        }

        ZStack {
            if connected && !isLowBattery && !reduceMotion {
                TwinSonarRipples(
                    progress: rippleProgress,
                    tint: Color(red: 0.36, green: 0.72, blue: 1.0),
                    maxDiameter: 21
                )
            }

            Image(systemName: symbolName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(
                    isLowBattery
                        ? LinearGradient(colors: [Color(red: 1.0, green: 0.74, blue: 0.30), Color(red: 1.0, green: 0.56, blue: 0.14)], startPoint: .top, endPoint: .bottom)
                        : Self.bodyGradient
                )
                .opacity(connected ? (active ? 1.0 : 0.72) : (active ? 0.48 : 0.88))
        }
        .frame(width: 42, height: 22)
        .scaleEffect(connected ? (active ? 1.0 : 0.94) : (active ? 0.94 : 1.0))
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.40, bounce: 0.16).delay(0.08)) {
                settled = true
            }
            if connected && !isLowBattery {
                withAnimation(.linear(duration: 0.68).delay(0.10)) {
                    rippleProgress = 1.0
                }
            }
        }
    }
}

private struct NotchMiniBatteryRing: View {
    let percent: Int
    let reduceMotion: Bool
    @State private var filled = false

    var body: some View {
        let progress = (filled || reduceMotion) ? max(0.05, CGFloat(percent) / 100.0) : 0
        let ringColor = NotchBatteryRingView<EmptyView>.ringColor(percent: percent)
        NotchBatteryRingView(
            percent: percent,
            isCharging: false,
            size: 24,
            lineWidth: 2,
            trackOpacity: 0.22,
            progressOverride: progress
        ) {
            Text(verbatim: "\(percent)")
                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(0.75)
                .lineLimit(1)
                .foregroundStyle(ringColor == SaumPalette.normal ? .white : ringColor)
                .appleNumericRoll(value: Double(percent))
        }
        .frame(width: 24, height: 24)
        .scaleEffect((filled || reduceMotion) ? 1.0 : 0.94)
        .onAppear {
            guard !reduceMotion else {
                filled = true
                return
            }
            withAnimation(.spring(duration: 0.42, bounce: 0.14).delay(0.08)) {
                filled = true
            }
        }
    }
}

// MARK: - Network & Personal Hotspot Glyph (42x22 Stage)

private struct NotchNetworkGlyph: View {
    let kind: NetworkTransitionKind
    let compact: Bool
    let reduceMotion: Bool
    @State private var phase: CGFloat = 0
    @State private var shake: CGFloat = 0

    var body: some View {
        let stageWidth: CGFloat = compact ? 24 : 42
        let activePhase: CGFloat = reduceMotion ? 1.0 : phase

        ZStack {
            switch kind {
            case .connectedHotspot, .restoredOnline(.cellularHotspot):
                HotspotInterlockCanvas(progress: activePhase)
                    .frame(width: compact ? 20 : 26, height: 18)
            case .restoredOnline(.wifi), .restoredOnline(.other):
                WiFiSignalCanvas(progress: activePhase, isOffline: false)
                    .frame(width: compact ? 18 : 22, height: 18)
            case .wentOffline:
                WiFiSignalCanvas(progress: activePhase, isOffline: true)
                    .frame(width: compact ? 18 : 22, height: 18)
                    .modifier(ErrorShakeEffect(progress: reduceMotion ? 0 : shake, amplitude: 2.6))
            case .restoredOnline(.wiredEthernet):
                Image(systemName: "cable.connector.horizontal")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: compact ? 13 : 15, weight: .semibold))
                    .foregroundStyle(SaumPalette.normal)
                    .offset(x: (1.0 - activePhase) * -4.0)
                    .opacity(0.45 + 0.55 * Double(activePhase))
            }
        }
        .frame(width: stageWidth, height: 22)
        .scaleEffect(0.94 + 0.06 * activePhase)
        .onAppear {
            guard !reduceMotion else {
                phase = 1.0
                return
            }
            switch kind {
            case .connectedHotspot, .restoredOnline(.cellularHotspot):
                withAnimation(.spring(duration: 0.46, bounce: 0.24).delay(0.08)) {
                    phase = 1.0
                }
            case .restoredOnline(.wifi), .restoredOnline(.other):
                withAnimation(.easeOut(duration: 0.52).delay(0.08)) {
                    phase = 1.0
                }
            case .wentOffline:
                withAnimation(.easeOut(duration: 0.40).delay(0.08)) {
                    phase = 1.0
                }
                withAnimation(.linear(duration: 0.36).delay(0.14)) {
                    shake = 1.0
                }
            case .restoredOnline(.wiredEthernet):
                withAnimation(.spring(duration: 0.38, bounce: 0.16).delay(0.08)) {
                    phase = 1.0
                }
            }
        }
    }
}

/// Apple Personal Hotspot interlocking twin-chain glyph: two green rings physically converge and interlock.
private struct HotspotInterlockCanvas: View, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = progress
        let clamped = min(max(p, 0), 1)
        let green = Color(red: 0.24, green: 0.86, blue: 0.44)
        let sep = (1.0 - p) * 3.6

        Canvas { ctx, size in
            let cy = size.height * 0.5
            let cx = size.width * 0.5
            let ringW: CGFloat = 11.8
            let ringH: CGFloat = 7.8
            let stroke = StrokeStyle(lineWidth: 1.85, lineCap: .round)

            let leftRect = CGRect(x: cx - ringW + 2.7 - sep, y: cy - ringH * 0.5, width: ringW, height: ringH)
            let rightRect = CGRect(x: cx - 2.7 + sep, y: cy - ringH * 0.5, width: ringW, height: ringH)

            let leftPath = Path(roundedRect: leftRect, cornerRadius: ringH * 0.5, style: .continuous)
            let rightPath = Path(roundedRect: rightRect, cornerRadius: ringH * 0.5, style: .continuous)

            let glowAlpha = sin(Double(clamped) * .pi) * 0.36
            if glowAlpha > 0.02 {
                ctx.fill(
                    Path(ellipseIn: CGRect(x: cx - 7, y: cy - 5, width: 14, height: 10)),
                    with: .color(green.opacity(glowAlpha))
                )
            }

            let alpha = 0.45 + 0.55 * Double(clamped)
            ctx.stroke(leftPath, with: .color(green.opacity(alpha)), style: stroke)
            // Knockout seam at top crossing so the rings visually weave through each other
            ctx.stroke(
                rightPath,
                with: .color(.black.opacity(0.85 * Double(clamped))),
                style: StrokeStyle(lineWidth: 3.1, lineCap: .round)
            )
            ctx.stroke(rightPath, with: .color(green.opacity(alpha)), style: stroke)
        }
    }
}

/// Ascending 3-arc Apple Wi-Fi signal wave (restored) or knockout diagonal slash reveal (offline).
private struct WiFiSignalCanvas: View, Animatable {
    var progress: CGFloat
    let isOffline: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func stageAlpha(_ p: CGFloat, start: CGFloat, span: CGFloat) -> Double {
        let v = min(max((p - start) / span, 0), 1)
        return Double(v)
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let green = Color(red: 0.24, green: 0.86, blue: 0.44)
        let orange = Color(red: 1.0, green: 0.62, blue: 0.16)

        Canvas { ctx, size in
            let origin = CGPoint(x: size.width * 0.5, y: size.height * 0.78)
            let radii: [CGFloat] = [4.0, 7.2, 10.4]

            let dotAlpha = isOffline ? (0.85 - 0.35 * Double(p)) : (0.25 + 0.75 * stageAlpha(p, start: 0.0, span: 0.28))
            let dotR: CGFloat = 1.45
            ctx.fill(
                Path(ellipseIn: CGRect(x: origin.x - dotR, y: origin.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color((isOffline ? orange : green).opacity(dotAlpha))
            )

            for (idx, r) in radii.enumerated() {
                let start = CGFloat(idx + 1) * 0.18
                let vis = isOffline ? (0.82 - 0.42 * Double(p)) : (0.14 + 0.86 * stageAlpha(p, start: start, span: 0.34))
                let tint = isOffline ? orange.opacity(vis) : green.opacity(vis)
                var arc = Path()
                arc.addArc(
                    center: origin,
                    radius: r,
                    startAngle: .degrees(-136),
                    endAngle: .degrees(-44),
                    clockwise: false
                )
                ctx.stroke(arc, with: .color(tint), style: StrokeStyle(lineWidth: 1.55, lineCap: .round))
            }

            if isOffline {
                let slashT = min(max((p - 0.12) / 0.68, 0), 1)
                if slashT > 0.02 {
                    let p0 = CGPoint(x: size.width * 0.20, y: size.height * 0.16)
                    let p1 = CGPoint(x: size.width * 0.80, y: size.height * 0.84)
                    let cur = CGPoint(x: p0.x + (p1.x - p0.x) * slashT, y: p0.y + (p1.y - p0.y) * slashT)
                    var slash = Path()
                    slash.move(to: p0)
                    slash.addLine(to: cur)
                    ctx.stroke(slash, with: .color(.black), style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
                    ctx.stroke(slash, with: .color(orange), style: StrokeStyle(lineWidth: 1.55, lineCap: .round))
                }
            }
        }
    }
}

// MARK: - Camera & Microphone Privacy Sensor Glyph (42x22 Stage)

private struct PrivacyStatusDot: View {
    let tint: Color
    let isActive: Bool
    let reduceMotion: Bool
    @State private var pulseProgress: CGFloat = 0

    var body: some View {
        ZStack {
            if isActive && !reduceMotion {
                TwinSonarRipples(progress: pulseProgress, tint: tint, maxDiameter: 14)
            }
            Circle()
                .fill(isActive ? tint : Color.white.opacity(0.32))
                .frame(width: 6, height: 6)
                .shadow(color: isActive ? tint.opacity(0.55) : .clear, radius: 2.5, x: 0, y: 0)
        }
        .frame(width: 12, height: 12)
        .onAppear {
            guard isActive, !reduceMotion else { return }
            withAnimation(.linear(duration: 0.65).delay(0.10)) {
                pulseProgress = 1.0
            }
        }
    }
}

private struct NotchPrivacySensorGlyph: View {
    let notice: PrivacySensorNotice
    let compact: Bool
    let reduceMotion: Bool
    @State private var settled = false
    @State private var cadenceProgress: CGFloat = 0

    private var activeTint: Color {
        switch notice.kind {
        case .camera: SaumPalette.cameraInUse
        case .microphone: SaumPalette.microphoneInUse
        case .screenRecording: SaumPalette.screenRecordingInUse
        }
    }

    var body: some View {
        let active = settled || reduceMotion
        let symbol: String = switch (notice.kind, notice.isActive) {
        case (.camera, true): "video.fill"
        case (.camera, false): "video.slash.fill"
        case (.microphone, true): "mic.fill"
        case (.microphone, false): "mic.slash.fill"
        case (.screenRecording, true): "record.circle.fill"
        case (.screenRecording, false): "record.circle"
        }

        ZStack {
            if notice.isActive && (notice.kind == .camera || notice.kind == .screenRecording) && !reduceMotion {
                TwinSonarRipples(progress: cadenceProgress, tint: activeTint, maxDiameter: 21)
            }

            if notice.isActive && notice.kind == .microphone && !compact {
                PrivacyMicCadenceBars(
                    progress: reduceMotion ? 1.0 : cadenceProgress,
                    tint: activeTint
                )
            }

            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: compact ? 13 : 15, weight: .semibold))
                .foregroundStyle(notice.isActive ? activeTint : Color.white.opacity(0.46))
        }
        .frame(width: compact ? 24 : 42, height: 22)
        .scaleEffect(active ? 1.0 : 0.94)
        .opacity(active ? 1.0 : 0.56)
        .onAppear {
            guard !reduceMotion else {
                settled = true
                cadenceProgress = 1.0
                return
            }
            withAnimation(.spring(duration: 0.38, bounce: 0.16).delay(0.08)) {
                settled = true
            }
            if notice.isActive {
                withAnimation(.linear(duration: notice.kind == .microphone ? 0.78 : 0.66).delay(0.10)) {
                    cadenceProgress = 1.0
                }
            }
        }
    }
}

/// Finite single-shot acoustic vocal bars flanking the live microphone silhouette (zero timers, 0% idle CPU).
private struct PrivacyMicCadenceBars: View, Animatable {
    var progress: CGFloat
    let tint: Color

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func barHeight(offsetPhase: Double, resting: CGFloat) -> CGFloat {
        let p = Double(min(max(progress, 0), 1))
        let envelope = exp(-p * 2.4) * (1.0 - p)
        let wave = abs(sin((p * 2.5 + offsetPhase) * .pi))
        return resting + CGFloat(wave * envelope) * 7.5
    }

    var body: some View {
        let p = Double(min(max(progress, 0), 1))
        let alpha = 0.35 + 0.45 * min(1.0, p * 3.0)
        HStack(spacing: 2.2) {
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha * 0.72))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.15, resting: 4.5))
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.45, resting: 7.5))
            Spacer().frame(width: 16)
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.70, resting: 7.5))
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha * 0.72))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.95, resting: 4.5))
        }
        .frame(width: 34, height: 18)
        .allowsHitTesting(false)
    }
}

// MARK: - AirPods Listening Mode Animated Emblem (Noise Cancellation / Transparency / Adaptive / Off)

/// Sculpted Apple Control Center acoustic mode emblem with smooth in-place spring morphs across
/// Noise Cancellation (inward protective shield), Transparency (open outward ambient waves),
/// Adaptive (iridescent cyan-violet harmonic dual arcs), and Off (minimal quiet ring). Zero timers.
private struct NotchAirPodsListeningModeGlyph: View {
    let mode: AirPodsListeningMode
    let compact: Bool
    let reduceMotion: Bool

    @State private var pulseProgress: CGFloat = 0

    private var accentColor: Color {
        switch mode {
        case .noiseCancellation: Color(red: 0.38, green: 0.56, blue: 1.0)
        case .transparency: Color(red: 0.24, green: 0.86, blue: 0.98)
        case .adaptive: Color(red: 0.48, green: 0.72, blue: 1.0)
        case .off: Color.white.opacity(0.56)
        }
    }

    var body: some View {
        ZStack {
            if mode != .off {
                Circle()
                    .fill(accentColor.opacity(0.24))
                    .frame(width: compact ? 18 : 22, height: compact ? 18 : 22)
                    .blur(radius: 4.5)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.34), value: mode)
            }

            AirPodsListeningModeCanvas(
                mode: mode,
                pulse: reduceMotion ? 1.0 : pulseProgress
            )
            .frame(width: compact ? 22 : 28, height: compact ? 22 : 22)
        }
        .frame(width: compact ? 24 : 42, height: 22)
        .clipped()
        .onAppear {
            triggerPulse()
        }
        .onChange(of: mode) { _, _ in
            triggerPulse()
        }
    }

    private func triggerPulse() {
        guard !reduceMotion else {
            pulseProgress = 1.0
            return
        }
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            pulseProgress = 0.0
        }
        DispatchQueue.main.async {
            withAnimation(.spring(duration: 0.52, bounce: 0.20)) {
                pulseProgress = 1.0
            }
        }
    }
}

private struct AirPodsListeningModeCanvas: View, Animatable {
    let mode: AirPodsListeningMode
    var pulse: CGFloat

    nonisolated var animatableData: CGFloat {
        get { pulse }
        set { pulse = newValue }
    }

    var body: some View {
        let p = min(max(pulse, 0), 1)
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.5
            let center = CGPoint(x: cx, y: cy)

            // Center listener / acoustic core silhouette (Apple Control Center person-head + shoulders silhouette)
            let headR: CGFloat = 2.7
            let headCenter = CGPoint(x: cx, y: cy - 2.3)
            let coreColor: Color = (mode == .off) ? Color.white.opacity(0.64) : Color.white.opacity(0.96)
            ctx.fill(
                Path(ellipseIn: CGRect(x: headCenter.x - headR, y: headCenter.y - headR, width: headR * 2, height: headR * 2)),
                with: .color(coreColor)
            )
            var shoulders = Path()
            shoulders.addArc(
                center: CGPoint(x: cx, y: cy + 5.8),
                radius: 4.5,
                startAngle: .degrees(202),
                endAngle: .degrees(338),
                clockwise: false
            )
            shoulders.closeSubpath()
            ctx.fill(shoulders, with: .color(coreColor))

            switch mode {
            case .noiseCancellation:
                // Protective indigo acoustic shield contracting inward around the listener
                let tint = Color(red: 0.40, green: 0.58, blue: 1.0)
                let innerR: CGFloat = 7.4 + (1.0 - p) * 2.2
                let outerR: CGFloat = 9.9 + (1.0 - p) * 2.6
                for side in [-1.0, 1.0] {
                    let startA = side > 0 ? -52.0 : 128.0
                    let endA = side > 0 ? 52.0 : 232.0
                    var inner = Path()
                    inner.addArc(center: center, radius: innerR, startAngle: .degrees(startA), endAngle: .degrees(endA), clockwise: false)
                    ctx.stroke(inner, with: .color(tint.opacity(0.94)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

                    var outer = Path()
                    outer.addArc(center: center, radius: outerR, startAngle: .degrees(startA + 10), endAngle: .degrees(endA - 10), clockwise: false)
                    ctx.stroke(outer, with: .color(tint.opacity(0.42 + 0.22 * Double(p))), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
                }

            case .transparency:
                // Open sky-cyan ambient waves radiating smoothly outward through clear air
                let tint = Color(red: 0.24, green: 0.86, blue: 0.98)
                let ring1: CGFloat = 6.2 + p * 1.4
                let ring2: CGFloat = 8.4 + p * 2.0
                for side in [-1.0, 1.0] {
                    let startA = side > 0 ? -42.0 : 138.0
                    let endA = side > 0 ? 42.0 : 222.0
                    var r1 = Path()
                    r1.addArc(center: center, radius: ring1, startAngle: .degrees(startA), endAngle: .degrees(endA), clockwise: false)
                    ctx.stroke(r1, with: .color(tint.opacity(0.95)), style: StrokeStyle(lineWidth: 1.45, lineCap: .round))

                    var r2 = Path()
                    r2.addArc(center: center, radius: ring2, startAngle: .degrees(startA - 6), endAngle: .degrees(endA + 6), clockwise: false)
                    ctx.stroke(r2, with: .color(tint.opacity(0.54 * Double(p))), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [2.2, 2.0]))
                }

            case .adaptive:
                // Iridescent cyan -> indigo -> violet harmonic dual arcs balancing shield + pass-through
                let grad = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [
                        Color(red: 0.24, green: 0.88, blue: 0.98),
                        Color(red: 0.44, green: 0.62, blue: 1.0),
                        Color(red: 0.72, green: 0.52, blue: 1.0)
                    ]),
                    startPoint: CGPoint(x: cx - 11, y: cy - 8),
                    endPoint: CGPoint(x: cx + 11, y: cy + 8)
                )
                let sweep = Double(p) * 18.0
                var leftArc = Path()
                leftArc.addArc(center: center, radius: 7.4 + (1 - p) * 1.2, startAngle: .degrees(132 - sweep * 0.4), endAngle: .degrees(228 + sweep * 0.4), clockwise: false)
                ctx.stroke(leftArc, with: grad, style: StrokeStyle(lineWidth: 1.65, lineCap: .round))

                var rightArc = Path()
                rightArc.addArc(center: center, radius: 7.4 + (1 - p) * 1.2, startAngle: .degrees(-48 - sweep * 0.4), endAngle: .degrees(48 + sweep * 0.4), clockwise: false)
                ctx.stroke(rightArc, with: grad, style: StrokeStyle(lineWidth: 1.65, lineCap: .round))

                var halo = Path()
                halo.addArc(center: center, radius: 9.8, startAngle: .degrees(-35 + sweep), endAngle: .degrees(35 + sweep), clockwise: false)
                ctx.stroke(halo, with: grad, style: StrokeStyle(lineWidth: 1.15, lineCap: .round, dash: [2.4, 2.2]))

                var haloL = Path()
                haloL.addArc(center: center, radius: 9.8, startAngle: .degrees(145 + sweep), endAngle: .degrees(215 + sweep), clockwise: false)
                ctx.stroke(haloL, with: grad, style: StrokeStyle(lineWidth: 1.15, lineCap: .round, dash: [2.4, 2.2]))

            case .off:
                // Quiet muted outer ring signifying neutral passive audio
                let ring = Path(ellipseIn: CGRect(x: cx - 8.2, y: cy - 8.2, width: 16.4, height: 16.4))
                ctx.stroke(
                    ring,
                    with: .color(Color.white.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [2.2, 2.8])
                )
            }
        }
    }
}
