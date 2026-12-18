import SwiftUI
import SaumCore

// MARK: - Canonical Hardware Battery Glyph & Milestones (42x22 Optical Stage)

struct NotchBatteryGlyph: View {
    let percent: Int
    var startPercentOffset: CGFloat = 0
    let fillColor: Color
    var showsSheen: Bool = false
    var badgeSymbol: String? = nil
    var badgeColor: Color = .white
    let reduceMotion: Bool
    @State private var settled = false
    @State private var sheenProgress: CGFloat = 0

    var body: some View {
        let active = settled || reduceMotion
        let clamped = min(max(percent, 0), 100)
        let targetFraction = max(0.14, min(1.0, CGFloat(clamped) / 100.0))
        let startFraction = min(1.0, max(0.14, targetFraction + startPercentOffset))
        let currentFill = active ? targetFraction : startFraction

        ZStack {
            HStack(spacing: 1.5) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3.4, style: .continuous)
                        .stroke(Color.white.opacity(0.80), lineWidth: 1.3)

                    RoundedRectangle(cornerRadius: 1.9, style: .continuous)
                        .fill(Color.white.opacity(0.16))
                        .padding(2.3)

                    RoundedRectangle(cornerRadius: 1.9, style: .continuous)
                        .fill(fillColor)
                        .overlay {
                            if showsSheen && !reduceMotion {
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
                        .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: clamped)
                }
                .frame(width: 24.0, height: 13.0)
                .overlay(alignment: .bottomTrailing) {
                    if let badgeSymbol {
                        Circle()
                            .fill(Color.black.opacity(0.94))
                            .frame(width: 12.5, height: 12.5)
                            .overlay {
                                Image(systemName: badgeSymbol)
                                    .symbolRenderingMode(.monochrome)
                                    .font(.system(size: 9.2, weight: .bold))
                                    .foregroundStyle(badgeColor)
                            }
                            .offset(x: -1.0, y: 3.8)
                            .scaleEffect(active ? 1.0 : 0.72)
                            .opacity(active ? 1.0 : 0.0)
                    }
                }
                .zIndex(badgeSymbol == nil ? 0 : 1)

                RoundedRectangle(cornerRadius: 0.9, style: .continuous)
                    .fill(Color.white.opacity(0.64))
                    .frame(width: 1.8, height: 5.0)
            }
        }
        .frame(width: 42, height: 22)
        .scaleEffect(active ? 1.0 : 0.94)
        .opacity(active ? 1.0 : 0.72)
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.42, bounce: 0.14).delay(0.08)) {
                settled = true
            }
            if showsSheen {
                withAnimation(.easeInOut(duration: 0.54).delay(0.24)) {
                    sheenProgress = 1.0
                }
            }
        }
    }
}

struct NotchBatteryMilestoneGlyph: View {
    let notice: BatteryMilestoneNotice
    let reduceMotion: Bool

    var body: some View {
        let spec: (offset: CGFloat, fill: Color, sheen: Bool, badge: String?, badgeTint: Color) = switch notice.kind {
        case .chargeLimitReached:
            (-0.24, SaumPalette.normal, true, "pause.circle.fill", SaumPalette.normal)
        case .fullyCharged:
            (-0.24, SaumPalette.normal, true, "checkmark.circle.fill", SaumPalette.normal)
        case .low20:
            (0.18, SaumPalette.warning, false, nil, .white)
        case .critical10:
            (0.18, SaumPalette.critical, false, "exclamationmark.circle.fill", SaumPalette.critical)
        }

        NotchBatteryGlyph(
            percent: notice.chargePercent,
            startPercentOffset: spec.offset,
            fillColor: spec.fill,
            showsSheen: spec.sheen,
            badgeSymbol: spec.badge,
            badgeColor: spec.badgeTint,
            reduceMotion: reduceMotion
        )
    }
}

/// Single-shot twin staggered concentric sonar ripples strictly clipped within the optical stage (zero timers).
struct TwinSonarRipples: View, Animatable {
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
    func ring(localPhase t: CGFloat) -> some View {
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

struct NotchBluetoothPeripheralGlyph: View {
    let kind: BluetoothPeripheralKind
    let connected: Bool
    let isLowBattery: Bool
    let reduceMotion: Bool
    @State private var settled = false
    @State private var rippleProgress: CGFloat = 0

    static let bodyGradient = LinearGradient(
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

struct NotchMiniBatteryRing: View {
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
                .font(.system(size: percent >= 100 ? 9 : 10, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(1)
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

struct NotchNetworkGlyph: View {
    let kind: NetworkTransitionKind
    let compact: Bool
    let reduceMotion: Bool
    @State private var phase: CGFloat = 0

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
            case .restoredOnline(.wiredEthernet):
                Image(systemName: "cable.connector.horizontal")
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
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
                withAnimation(SaumMotion.Notch.content.delay(0.08)) {
                    phase = 1.0
                }
            case .wentOffline:
                withAnimation(.easeOut(duration: 0.40).delay(0.08)) {
                    phase = 1.0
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
struct HotspotInterlockCanvas: View, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = progress
        let clamped = min(max(p, 0), 1)
        let green = SaumPalette.normal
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
struct WiFiSignalCanvas: View, Animatable {
    var progress: CGFloat
    let isOffline: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func stageAlpha(_ p: CGFloat, start: CGFloat, span: CGFloat) -> Double {
        let v = min(max((p - start) / span, 0), 1)
        return Double(v)
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let green = SaumPalette.normal
        let orange = SaumPalette.warning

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

struct PrivacyStatusDot: View {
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

struct NotchPrivacySensorGlyph: View {
    let notice: PrivacySensorNotice
    let compact: Bool
    let reduceMotion: Bool
    @State private var settled = false
    @State private var cadenceProgress: CGFloat = 0

    var activeTint: Color {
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
struct PrivacyMicCadenceBars: View, Animatable {
    var progress: CGFloat
    let tint: Color

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func barHeight(offsetPhase: Double, resting: CGFloat) -> CGFloat {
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
struct NotchAirPodsListeningModeGlyph: View {
    let mode: AirPodsListeningMode
    let compact: Bool
    let reduceMotion: Bool

    @State private var pulseProgress: CGFloat = 0

    var accentColor: Color {
        switch mode {
        case .noiseCancellation: Color(red: 0.38, green: 0.56, blue: 1.0)
        case .transparency: Color(red: 0.24, green: 0.86, blue: 0.98)
        case .adaptive: Color(red: 0.48, green: 0.72, blue: 1.0)
        case .off: Color.white.opacity(0.56)
        }
    }

    var body: some View {
        Color.clear
            .frame(width: compact ? 24 : 42, height: 22)
            .overlay {
                ZStack {
                    if mode != .off {
                        Circle()
                            .fill(accentColor.opacity(0.24))
                            .frame(width: 16, height: 16)
                            .blur(radius: 3.5)
                            .frame(width: 22, height: 22)
                            .clipShape(Circle())
                            .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: mode)
                    }

                    AirPodsListeningModeCanvas(
                        mode: mode,
                        pulse: reduceMotion ? 1.0 : pulseProgress
                    )
                    .frame(width: compact ? 24 : 28, height: 26)
                }
                .frame(width: compact ? 24 : 42, height: 26)
                .clipped()
            }
            .onAppear { triggerPulse() }
            .onChange(of: mode) { _, _ in triggerPulse() }
    }

    func triggerPulse() {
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
            withAnimation(SaumMotion.Notch.emphasis) {
                pulseProgress = 1.0
            }
        }
    }
}

struct AirPodsListeningModeCanvas: View, Animatable {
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
                let innerR: CGFloat = 7.2 + (1.0 - p) * 1.4
                let outerR: CGFloat = 9.4 + (1.0 - p) * 1.4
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
