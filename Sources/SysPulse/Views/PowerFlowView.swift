import SwiftUI
import SysPulseCore

/// AlDente-inspired curved Sankey power flow diagram using 20 FPS capped wave translation.
struct PowerFlowView: View {
    let telemetry: BatteryTelemetry
    let isDischargeActive: Bool
    let isPopoverOpen: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDischargingMode: Bool {
        !telemetry.isExternalConnected || telemetry.isAdapterInhibitedSMC || isDischargeActive
    }

    private var batteryChargeWatts: Double {
        if let batW = telemetry.batteryPowerW, batW > 0.2 {
            return batW
        }
        if telemetry.batteryAmperageMa > 0 && telemetry.batteryVoltageMv > 0 {
            return (Double(telemetry.batteryAmperageMa) * Double(telemetry.batteryVoltageMv)) / 1_000_000.0
        }
        if telemetry.isExternalConnected,
           let adpW = telemetry.adapterPowerW,
           let sysW = telemetry.systemPowerW {
            let excess = adpW - sysW
            if (telemetry.isCharging && excess > 0.3)
                || (!telemetry.isChargingInhibitedSMC && excess >= 4.0)
                || excess >= 8.0 {
                return excess
            }
        }
        return 0
    }

    private var isDualChargingMode: Bool {
        telemetry.isExternalConnected
            && !isDischargingMode
            && (telemetry.isCharging || batteryChargeWatts >= 2.0)
    }

    var body: some View {
        Group {
            if isDualChargingMode {
                dualChargingDiagram
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else if isDischargingMode {
                let flowW = telemetry.systemPowerW ?? abs(telemetry.batteryPowerW ?? 0)
                singleFlowDiagram(
                    sourceIcon: "battery.75",
                    sourceColor: .orange,
                    sourceText: "\(telemetry.chargePercent)%",
                    waveColor: .orange,
                    flowWatts: flowW,
                    activeWatts: flowW
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                let flowW = telemetry.systemPowerW ?? telemetry.adapterPowerW
                singleFlowDiagram(
                    sourceIcon: "powerplug.fill",
                    sourceColor: .primary,
                    sourceText: adapterLabel,
                    waveColor: Color(red: 0.45, green: 0.72, blue: 0.96),
                    flowWatts: flowW,
                    activeWatts: flowW ?? 0
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(SysPulseMotion.smooth, value: isDualChargingMode)
        .animation(SysPulseMotion.smooth, value: isDischargingMode)
    }

    private var adapterLabel: String {
        if let adapterW = telemetry.adapterPowerW {
            return String(format: "%.0fW", adapterW)
        }
        if let ratedW = telemetry.adapterWatts {
            return "\(ratedW)W"
        }
        return telemetry.isExternalConnected ? "AC" : "0W"
    }

    private var dualChargingDiagram: some View {
        let chargeWatts = batteryChargeWatts
        let systemWatts = telemetry.systemPowerW ?? max(0, (telemetry.adapterPowerW ?? 0) - chargeWatts)
        let totalAdapterWatts = max(telemetry.adapterPowerW ?? 0, systemWatts + chargeWatts)
        let dualAdapterCaption = totalAdapterWatts > 0.5 ? String(format: "%.0fW", totalAdapterWatts) : adapterLabel
        let chargeWaveColor = Color(red: 0.62, green: 0.85, blue: 0.36)
        let systemWaveColor = Color(red: 0.52, green: 0.76, blue: 0.96)

        return HStack(spacing: 8) {
            sourceNode(
                icon: "powerplug.fill",
                iconColor: .primary,
                caption: dualAdapterCaption,
                width: 64,
                height: 124
            )

            ZStack {
                EnergyFlowRibbon(
                    branch: .upper,
                    waveColor: chargeWaveColor,
                    labelText: String(format: "%.1f W", chargeWatts),
                    animate: isPopoverOpen && !reduceMotion && chargeWatts >= 1.0,
                    duration: 2.0
                )
                EnergyFlowRibbon(
                    branch: .lower,
                    waveColor: systemWaveColor,
                    labelText: String(format: "%.1f W", systemWatts),
                    animate: isPopoverOpen && !reduceMotion && systemWatts >= 1.0,
                    duration: 2.2
                )
            }
            .frame(height: 124)

            VStack(spacing: 8) {
                endpointNode(icon: "battery.100.bolt", iconColor: chargeWaveColor, height: 58)
                endpointNode(icon: "laptopcomputer", iconColor: .primary, height: 58)
            }
            .frame(width: 56)
        }
    }

    private func singleFlowDiagram(
        sourceIcon: String,
        sourceColor: Color,
        sourceText: String,
        waveColor: Color,
        flowWatts: Double?,
        activeWatts: Double
    ) -> some View {
        let labelText = flowWatts.map { String(format: "%.1f W", $0) } ?? "—"

        return HStack(spacing: 8) {
            sourceNode(
                icon: sourceIcon,
                iconColor: sourceColor,
                caption: sourceText,
                width: 64,
                height: 70
            )

            EnergyFlowRibbon(
                branch: .straight,
                waveColor: waveColor,
                labelText: labelText,
                animate: isPopoverOpen && !reduceMotion && activeWatts >= 1.0,
                duration: 2.1
            )
            .frame(height: 70)

            endpointNode(icon: "laptopcomputer", iconColor: .primary, height: 70)
                .frame(width: 56)
        }
    }

    private func sourceNode(
        icon: String,
        iconColor: Color,
        caption: String,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(iconColor)
            Text(caption)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(width: width, height: height)
        .background(nodeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(nodeBorderColor, lineWidth: 0.85)
        )
    }

    private func endpointNode(icon: String, iconColor: Color, height: CGFloat) -> some View {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(iconColor)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(nodeBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(nodeBorderColor, lineWidth: 0.85)
            )
    }

    private var nodeBackground: Color {
        Color.white.opacity(colorScheme == .dark ? 0.065 : 0.48)
    }

    private var nodeBorderColor: Color {
        Color.white.opacity(colorScheme == .dark ? 0.16 : 0.65)
    }
}

private enum SankeyBranch {
    case upper
    case lower
    case straight
}

private struct SankeyChannelShape: Shape {
    let branch: SankeyBranch

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 4, h > 4 else {
            return Path(roundedRect: rect, cornerRadius: 12)
        }

        switch branch {
        case .straight:
            return Path(roundedRect: rect, cornerRadius: 14, style: .continuous)

        case .upper:
            let topLeftY = h * 0.08
            let botLeftY = h * 0.485
            let topRightY: CGFloat = 0
            let botRightY = h * 0.455
            return curvedBandPath(
                width: w,
                topLeftY: topLeftY,
                botLeftY: botLeftY,
                topRightY: topRightY,
                botRightY: botRightY
            )

        case .lower:
            let topLeftY = h * 0.515
            let botLeftY = h * 0.92
            let topRightY = h * 0.545
            let botRightY = h
            return curvedBandPath(
                width: w,
                topLeftY: topLeftY,
                botLeftY: botLeftY,
                topRightY: topRightY,
                botRightY: botRightY
            )
        }
    }

    private func curvedBandPath(
        width w: CGFloat,
        topLeftY: CGFloat,
        botLeftY: CGFloat,
        topRightY: CGFloat,
        botRightY: CGFloat
    ) -> Path {
        let c1x = w * 0.44
        let c2x = w * 0.58

        var p = Path()
        p.move(to: CGPoint(x: 0, y: topLeftY))
        p.addCurve(
            to: CGPoint(x: w, y: topRightY),
            control1: CGPoint(x: c1x, y: topLeftY),
            control2: CGPoint(x: c2x, y: topRightY)
        )
        p.addLine(to: CGPoint(x: w, y: botRightY))
        p.addCurve(
            to: CGPoint(x: 0, y: botLeftY),
            control1: CGPoint(x: c2x, y: botRightY),
            control2: CGPoint(x: c1x, y: botLeftY)
        )
        p.closeSubpath()
        return p
    }
}

private struct EnergyFlowRibbon: View {
    let branch: SankeyBranch
    let waveColor: Color
    let labelText: String
    let animate: Bool
    let duration: Double

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = SankeyChannelShape(branch: branch)

        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.05 : 0.36),
                            waveColor.opacity(colorScheme == .dark ? 0.18 : 0.22)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )

            if animate {
                GeometryReader { geo in
                    FlowingWaveOverlay(
                        color: waveColor,
                        channelWidth: geo.size.width,
                        duration: duration
                    )
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }

            shape
                .stroke(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.62), lineWidth: 0.85)

            Text(labelText)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .shadow(
                    color: (colorScheme == .dark ? Color.black : Color.white).opacity(0.40),
                    radius: 2,
                    y: 1
                )
                .offset(y: labelYOffset)
        }
    }

    private var labelYOffset: CGFloat {
        switch branch {
        case .upper: return -29
        case .lower: return 29
        case .straight: return 0
        }
    }
}

private struct FlowingWaveOverlay: View {
    let color: Color
    let channelWidth: CGFloat
    let duration: Double

    var body: some View {
        let bandWidth = max(120, channelWidth * 0.85)
        let travelSpan = channelWidth + bandWidth * 1.1

        TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
            let rawProgress = elapsed.truncatingRemainder(dividingBy: duration) / duration
            let progress = rawProgress < 0 ? rawProgress + 1 : rawProgress
            let xOffset = -bandWidth * 0.95 + CGFloat(progress) * travelSpan

            LinearGradient(
                colors: [
                    .clear,
                    color.opacity(0.14),
                    color.opacity(0.42),
                    color.opacity(0.82),
                    color.opacity(0.12),
                    .clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: bandWidth)
            .frame(maxHeight: .infinity)
            .offset(x: xOffset)
        }
    }
}
