import SwiftUI
import SaumCore

/// Fixed-stage Canvas glyphs keep their geometry stable while progress animates on compositing-friendly values.
/// Troubleshooting: reduce-motion paths set terminal progress directly and every drawing remains timer-free.
private func settleGlyph(reduceMotion: Bool, animation: Animation, update: () -> Void) {
    if reduceMotion {
        update()
    } else {
        withAnimation(animation) { update() }
    }
}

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
            settleGlyph(reduceMotion: reduceMotion, animation: .spring(duration: 0.42, bounce: 0.14).delay(0.08)) {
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
            settleGlyph(reduceMotion: reduceMotion, animation: .spring(duration: 0.40, bounce: 0.16).delay(0.08)) {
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
            settleGlyph(reduceMotion: reduceMotion, animation: .spring(duration: 0.42, bounce: 0.14).delay(0.08)) {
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
