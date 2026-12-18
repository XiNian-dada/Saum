import AppKit
import QuartzCore
import SwiftUI
import SaumCore

/// Original Saum precision circuit-pulse power flow visualization powered by GPU CoreAnimation (`CAShapeLayer`).
struct PowerFlowView: View {
    let telemetry: BatteryTelemetry
    let isDischargeActive: Bool
    let isPopoverOpen: Bool
    let adapterTitle: String
    let adapterRatedFormat: String
    let batteryTitle: String
    let systemTitle: String
    let language: AppLanguage

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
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

    private var liveDischargeWatts: Double? {
        if let sysW = telemetry.systemPowerW {
            return sysW
        }
        if let batW = telemetry.batteryPowerW {
            return abs(batW)
        }
        if telemetry.batteryAmperageMa < 0 && telemetry.batteryVoltageMv > 0 {
            return abs((Double(telemetry.batteryAmperageMa) * Double(telemetry.batteryVoltageMv)) / 1_000_000.0)
        }
        return nil
    }

    private var isDualChargingMode: Bool {
        telemetry.isExternalConnected
            && !isDischargingMode
            && (telemetry.isCharging || batteryChargeWatts >= 2.0)
    }

    var body: some View {
        Group {
            if isDualChargingMode {
                dualChargingCircuit
                    .transition(reduceMotion ? .opacity : .appleCardSwap)
            } else if isDischargingMode {
                let batteryLevel = HealthLevel.battery(percent: telemetry.chargePercent, isCharging: false)
                let dischargeColor: Color = batteryLevel == .healthy ? Color.readableSecondary : SaumPalette.color(for: batteryLevel)
                let dischargePulseColor: Color = batteryLevel == .healthy ? SaumPalette.neutral : SaumPalette.color(for: batteryLevel)
                let dischargeNSPulseColor: NSColor = batteryLevel == .critical ? .systemRed : (batteryLevel == .warning ? .systemOrange : .secondaryLabelColor)
                singleCircuit(
                    sourceIcon: MenuBarReading.batterySymbol(percent: telemetry.chargePercent),
                    sourceColor: dischargeColor,
                    sourceValue: "\(telemetry.chargePercent)%",
                    sourceNumericValue: Double(telemetry.chargePercent),
                    sourceCaption: batteryTitle,
                    pulseColor: dischargePulseColor,
                    nsPulseColor: dischargeNSPulseColor,
                    systemWatts: liveDischargeWatts
                )
                .transition(reduceMotion ? .opacity : .appleCardSwap)
            } else {
                // Keep live SMC adapter input strictly separated from USB-PD rated max wattage.
                let liveInputW = telemetry.adapterPowerW
                let liveSystemW = telemetry.systemPowerW ?? liveInputW
                singleCircuit(
                    sourceIcon: "powerplug.fill",
                    sourceColor: .primary,
                    sourceValue: liveInputW.map { L10n.format("overview.power_fmt", language: language, $0) } ?? "—",
                    sourceNumericValue: liveInputW?.rounded(),
                    sourceCaption: adapterSourceCaption(hasLiveInput: liveInputW != nil),
                    pulseColor: SaumPalette.info,
                    nsPulseColor: .systemBlue,
                    systemWatts: liveSystemW
                )
                .transition(reduceMotion ? .opacity : .appleCardSwap)
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: isDualChargingMode)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: isDischargingMode)
    }

    private func adapterSourceCaption(hasLiveInput: Bool) -> String {
        if hasLiveInput {
            return adapterTitle
        }
        if let ratedW = telemetry.adapterWatts {
            return String(format: adapterRatedFormat, ratedW)
        }
        return adapterTitle
    }

    private var dualChargingCircuit: some View {
        let chargeW = batteryChargeWatts
        let systemW: Double? = telemetry.systemPowerW ?? telemetry.adapterPowerW.map { max(0, $0 - chargeW) }
        let liveAdapterW: Double? = {
            if let adpW = telemetry.adapterPowerW {
                return max(adpW, chargeW + (systemW ?? 0))
            }
            if let sysW = systemW {
                return chargeW + sysW
            }
            return nil
        }()
        let totalW = max(0.1, chargeW + (systemW ?? 0))

        let chargeColor = SaumPalette.normal
        let systemColor = SaumPalette.info

        return HStack(spacing: 0) {
            sourceTile(
                icon: "powerplug.fill",
                iconColor: .primary,
                value: liveAdapterW.map { L10n.format("overview.power_fmt", language: language, $0) } ?? "—",
                numericValue: liveAdapterW?.rounded(),
                caption: adapterSourceCaption(hasLiveInput: liveAdapterW != nil),
                height: 108
            )

            PowerConduitView(
                isDual: true,
                upperColor: .systemGreen,
                lowerColor: .systemBlue,
                upperWatts: chargeW,
                lowerWatts: systemW ?? 0,
                isDark: colorScheme == .dark,
                isAnimating: isPopoverOpen && !reduceMotion && (chargeW >= 0.5 || (systemW ?? 0) >= 0.5)
            )
            .frame(height: 108)

            VStack(spacing: 10) {
                destinationSplitTile(
                    icon: "battery.100percent.bolt",
                    accentColor: chargeColor,
                    title: batteryTitle,
                    watts: chargeW,
                    share: min(1.0, max(0.0, chargeW / totalW))
                )

                destinationSplitTile(
                    icon: "macbook",
                    accentColor: systemColor,
                    title: systemTitle,
                    watts: systemW,
                    share: systemW.map { min(1.0, max(0.0, $0 / totalW)) } ?? 0
                )
            }
            .frame(width: 164)
        }
    }

    private func singleCircuit(
        sourceIcon: String,
        sourceColor: Color,
        sourceValue: String,
        sourceNumericValue: Double?,
        sourceCaption: String,
        pulseColor: Color,
        nsPulseColor: NSColor,
        systemWatts: Double?
    ) -> some View {
        HStack(spacing: 0) {
            sourceTile(
                icon: sourceIcon,
                iconColor: sourceColor,
                value: sourceValue,
                numericValue: sourceNumericValue,
                caption: sourceCaption,
                height: 66
            )

            PowerConduitView(
                isDual: false,
                upperColor: nsPulseColor,
                lowerColor: nsPulseColor,
                upperWatts: systemWatts ?? 0,
                lowerWatts: 0,
                isDark: colorScheme == .dark,
                isAnimating: isPopoverOpen && !reduceMotion && (systemWatts ?? 0) >= 0.5
            )
            .frame(height: 66)

            singleDestinationTile(
                icon: "macbook",
                accentColor: pulseColor,
                title: systemTitle,
                watts: systemWatts
            )
            .frame(width: 164)
        }
    }

    private func sourceTile(
        icon: String,
        iconColor: Color,
        value: String,
        numericValue: Double?,
        caption: String,
        height: CGFloat
    ) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.callout.weight(.semibold)).symbolRenderingMode(.monochrome)
                .foregroundStyle(iconColor)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            if let numericValue {
                Text(value)
                    .font(.headline.bold())
                    .monospacedDigit()
                    .appleNumericRoll(value: numericValue)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            } else {
                Text(value)
                    .font(.headline.bold())
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(Color.readableSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 4)
        .frame(width: 86, height: height)
        .background(tileFill)
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
                .stroke(tileStroke, lineWidth: 0.8)
        )
    }

    private func destinationSplitTile(
        icon: String,
        accentColor: Color,
        title: String,
        watts: Double?,
        share: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold)).symbolRenderingMode(.monochrome)
                    .foregroundStyle(accentColor)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if let watts {
                    Text(L10n.format("overview.power_fmt", language: language, watts))
                        .font(.callout.bold())
                        .monospacedDigit()
                        .appleNumericRoll(value: (watts * 10).rounded() / 10)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Text("—")
                        .font(.callout.bold())
                        .foregroundStyle(Color.readableSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }

            AnimatedGaugeBar(progress: share, tint: accentColor, height: 3.5)
        }
        .padding(.horizontal, 9)
        .frame(height: 49)
        .frame(maxWidth: .infinity)
        .background(tileFill)
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
                .stroke(tileStroke, lineWidth: colorSchemeContrast == .increased ? 1.1 : 0.8)
        )
    }

    private func singleDestinationTile(
        icon: String,
        accentColor: Color,
        title: String,
        watts: Double?
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold)).symbolRenderingMode(.monochrome)
                    .foregroundStyle(accentColor)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
            }
            if let watts {
                Text(L10n.format("overview.power_fmt", language: language, watts))
                    .font(.title3.bold())
                    .monospacedDigit()
                    .appleNumericRoll(value: (watts * 10).rounded() / 10)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Text("—")
                    .font(.title3.bold())
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 66)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tileFill)
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
                .stroke(tileStroke, lineWidth: colorSchemeContrast == .increased ? 1.1 : 0.8)
        )
    }

    private var tileFill: Color {
        let isHighContrast = (colorSchemeContrast == .increased)
        return colorScheme == .dark
            ? Color(nsColor: .controlBackgroundColor).opacity(isHighContrast ? 0.65 : 0.48)
            : Color.primary.opacity(isHighContrast ? 0.085 : 0.045)
    }

    private var tileStroke: Color {
        let isHighContrast = (colorSchemeContrast == .increased)
        return Color.primary.opacity(colorScheme == .light ? (isHighContrast ? 0.38 : 0.14) : (isHighContrast ? 0.34 : 0.12))
    }
}

// MARK: - CoreAnimation GPU Conduit View (0% SwiftUI CPU, 60 FPS GPU)

private struct PowerConduitView: NSViewRepresentable {
    let isDual: Bool
    let upperColor: NSColor
    let lowerColor: NSColor
    let upperWatts: Double
    let lowerWatts: Double
    let isDark: Bool
    let isAnimating: Bool

    func makeNSView(context: Context) -> PowerConduitNSView {
        let view = PowerConduitNSView()
        view.configure(
            isDual: isDual,
            upperColor: upperColor,
            lowerColor: lowerColor,
            upperWatts: upperWatts,
            lowerWatts: lowerWatts,
            isDark: isDark,
            isAnimating: isAnimating
        )
        return view
    }

    func updateNSView(_ nsView: PowerConduitNSView, context: Context) {
        nsView.configure(
            isDual: isDual,
            upperColor: upperColor,
            lowerColor: lowerColor,
            upperWatts: upperWatts,
            lowerWatts: lowerWatts,
            isDark: isDark,
            isAnimating: isAnimating
        )
    }
}

@MainActor
private final class PowerConduitNSView: NSView {
    private let upperTrack = CAShapeLayer()
    private let upperGlow = CAShapeLayer()
    private let upperPulseHalo = CAShapeLayer()
    private let upperPulse = CAShapeLayer()

    private let lowerTrack = CAShapeLayer()
    private let lowerGlow = CAShapeLayer()
    private let lowerPulseHalo = CAShapeLayer()
    private let lowerPulse = CAShapeLayer()

    private let junctionHalo = CAShapeLayer()
    private let junctionDot = CAShapeLayer()

    private var isDual = false
    private var upperColor: NSColor = .systemGreen
    private var lowerColor: NSColor = .systemBlue
    private var upperDuration: Double = 1.0
    private var lowerDuration: Double = 1.0
    private var isDark = true
    private var isAnimating = false
    private var hasConfiguredColors = false

    private var activeUpperDuration: Double?
    private var activeLowerDuration: Double?
    private var lastBounds: CGRect = .zero
    private nonisolated(unsafe) var windowObservers: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func setupLayers() {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0

        for shape in [upperTrack, lowerTrack] {
            shape.fillColor = nil
            shape.lineWidth = 2.4
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.contentsScale = scale
        }

        for glow in [upperGlow, lowerGlow] {
            glow.fillColor = nil
            glow.lineWidth = 6.0
            glow.lineCap = .round
            glow.lineJoin = .round
            glow.contentsScale = scale
        }

        // Pure vector halo stroke (zero offscreen Gaussian shadow blur).
        for halo in [upperPulseHalo, lowerPulseHalo] {
            halo.fillColor = nil
            halo.lineWidth = 7.0
            halo.lineCap = .round
            halo.lineJoin = .round
            halo.lineDashPattern = [14, 24]
            halo.contentsScale = scale
        }

        for pulse in [upperPulse, lowerPulse] {
            pulse.fillColor = nil
            pulse.lineWidth = 2.8
            pulse.lineCap = .round
            pulse.lineJoin = .round
            pulse.lineDashPattern = [14, 24]
            pulse.contentsScale = scale
        }

        junctionHalo.contentsScale = scale
        junctionDot.contentsScale = scale

        [
            upperTrack, lowerTrack,
            upperGlow, lowerGlow,
            upperPulseHalo, lowerPulseHalo,
            upperPulse, lowerPulse,
            junctionHalo, junctionDot
        ].forEach {
            layer?.addSublayer($0)
        }
    }

    func configure(
        isDual: Bool,
        upperColor: NSColor,
        lowerColor: NSColor,
        upperWatts: Double,
        lowerWatts: Double,
        isDark: Bool,
        isAnimating: Bool
    ) {
        let modeChanged = self.isDual != isDual
        let animStateChanged = self.isAnimating != isAnimating
        let visualStyleChanged = !hasConfiguredColors
            || self.isDark != isDark
            || self.upperColor != upperColor
            || self.lowerColor != lowerColor

        self.isDual = isDual
        self.upperColor = upperColor
        self.lowerColor = lowerColor
        self.upperDuration = Self.quantizedDuration(forWatts: upperWatts)
        self.lowerDuration = Self.quantizedDuration(forWatts: lowerWatts)
        self.isDark = isDark
        self.isAnimating = isAnimating

        if visualStyleChanged {
            hasConfiguredColors = true
            updateColors()
        }
        if modeChanged {
            updatePaths()
        }
        if animStateChanged || modeChanged || activeUpperDuration != self.upperDuration || activeLowerDuration != self.lowerDuration {
            syncAnimations()
        }
    }

    override func layout() {
        super.layout()
        if bounds != lastBounds {
            lastBounds = bounds
            updatePaths()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()

        guard let win = window else {
            stopAnimations()
            return
        }

        let nc = NotificationCenter.default
        let occlusionToken = nc.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncAnimations()
            }
        }
        let closeToken = nc.addObserver(
            forName: NSWindow.willCloseNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopAnimations()
            }
        }
        windowObservers = [occlusionToken, closeToken]
        syncAnimations()
    }

    private func removeWindowObservers() {
        let nc = NotificationCenter.default
        for token in windowObservers {
            nc.removeObserver(token)
        }
        windowObservers.removeAll()
    }

    private var isWindowActuallyVisible: Bool {
        guard let win = window else { return false }
        return win.isVisible && win.occlusionState.contains(.visible)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)

            let trackColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(isDark ? 0.14 : 0.12).cgColor
            upperTrack.strokeColor = trackColor
            lowerTrack.strokeColor = trackColor

            upperGlow.strokeColor = upperColor.withAlphaComponent(isDark ? 0.14 : 0.11).cgColor
            lowerGlow.strokeColor = lowerColor.withAlphaComponent(isDark ? 0.14 : 0.11).cgColor

            upperPulseHalo.strokeColor = upperColor.withAlphaComponent(isDark ? 0.28 : 0.22).cgColor
            lowerPulseHalo.strokeColor = lowerColor.withAlphaComponent(isDark ? 0.28 : 0.22).cgColor

            upperPulse.strokeColor = upperColor.cgColor
            lowerPulse.strokeColor = lowerColor.cgColor

            junctionHalo.fillColor = upperColor.withAlphaComponent(isDark ? 0.26 : 0.20).cgColor
            junctionDot.fillColor = (isDark ? NSColor.white : NSColor.labelColor).withAlphaComponent(0.82).cgColor

            CATransaction.commit()
        }
    }

    private func updatePaths() {
        let w = bounds.width
        let h = bounds.height
        guard w > 6, h > 6 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let midY = h * 0.5
        if isDual {
            let junctionX = max(12, w * 0.18)
            let topEndY: CGFloat = 24.5
            let botEndY: CGFloat = h - 24.5
            let span = w - junctionX

            let upperPath = CGMutablePath()
            upperPath.move(to: CGPoint(x: 0, y: midY))
            upperPath.addLine(to: CGPoint(x: junctionX, y: midY))
            upperPath.addCurve(
                to: CGPoint(x: w, y: topEndY),
                control1: CGPoint(x: junctionX + span * 0.45, y: midY),
                control2: CGPoint(x: junctionX + span * 0.52, y: topEndY)
            )

            let lowerPath = CGMutablePath()
            lowerPath.move(to: CGPoint(x: 0, y: midY))
            lowerPath.addLine(to: CGPoint(x: junctionX, y: midY))
            lowerPath.addCurve(
                to: CGPoint(x: w, y: botEndY),
                control1: CGPoint(x: junctionX + span * 0.45, y: midY),
                control2: CGPoint(x: junctionX + span * 0.52, y: botEndY)
            )

            upperTrack.path = upperPath
            upperGlow.path = upperPath
            upperPulseHalo.path = upperPath
            upperPulse.path = upperPath

            lowerTrack.path = lowerPath
            lowerGlow.path = lowerPath
            lowerPulseHalo.path = lowerPath
            lowerPulse.path = lowerPath

            lowerTrack.isHidden = false
            lowerGlow.isHidden = false
            lowerPulseHalo.isHidden = false
            lowerPulse.isHidden = false

            junctionHalo.path = CGPath(ellipseIn: CGRect(x: junctionX - 5.5, y: midY - 5.5, width: 11, height: 11), transform: nil)
            junctionDot.path = CGPath(ellipseIn: CGRect(x: junctionX - 3, y: midY - 3, width: 6, height: 6), transform: nil)
            junctionHalo.isHidden = false
            junctionDot.isHidden = false
        } else {
            let linePath = CGMutablePath()
            linePath.move(to: CGPoint(x: 0, y: midY))
            linePath.addLine(to: CGPoint(x: w, y: midY))

            upperTrack.path = linePath
            upperGlow.path = linePath
            upperPulseHalo.path = linePath
            upperPulse.path = linePath

            lowerTrack.isHidden = true
            lowerGlow.isHidden = true
            lowerPulseHalo.isHidden = true
            lowerPulse.isHidden = true
            junctionHalo.isHidden = true
            junctionDot.isHidden = true
        }

        CATransaction.commit()
    }

    private func syncAnimations() {
        guard isAnimating, isWindowActuallyVisible else {
            stopAnimations()
            return
        }

        if activeUpperDuration != upperDuration || upperPulse.animation(forKey: "pulseFlow") == nil {
            upperPulse.removeAnimation(forKey: "pulseFlow")
            upperPulseHalo.removeAnimation(forKey: "pulseFlow")
            let anim = Self.makePulseAnimation(duration: upperDuration)
            upperPulse.add(anim, forKey: "pulseFlow")
            upperPulseHalo.add(anim, forKey: "pulseFlow")
            activeUpperDuration = upperDuration
        }

        if isDual {
            if activeLowerDuration != lowerDuration || lowerPulse.animation(forKey: "pulseFlow") == nil {
                lowerPulse.removeAnimation(forKey: "pulseFlow")
                lowerPulseHalo.removeAnimation(forKey: "pulseFlow")
                let anim = Self.makePulseAnimation(duration: lowerDuration)
                lowerPulse.add(anim, forKey: "pulseFlow")
                lowerPulseHalo.add(anim, forKey: "pulseFlow")
                activeLowerDuration = lowerDuration
            }
        } else {
            lowerPulse.removeAnimation(forKey: "pulseFlow")
            lowerPulseHalo.removeAnimation(forKey: "pulseFlow")
            activeLowerDuration = nil
        }
    }

    private func stopAnimations() {
        upperPulse.removeAnimation(forKey: "pulseFlow")
        upperPulseHalo.removeAnimation(forKey: "pulseFlow")
        lowerPulse.removeAnimation(forKey: "pulseFlow")
        lowerPulseHalo.removeAnimation(forKey: "pulseFlow")
        activeUpperDuration = nil
        activeLowerDuration = nil
    }

    private static func makePulseAnimation(duration: Double) -> CABasicAnimation {
        let anim = CABasicAnimation(keyPath: "lineDashPhase")
        anim.fromValue = 38.0
        anim.toValue = 0.0
        anim.duration = duration
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        anim.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        return anim
    }

    private static func quantizedDuration(forWatts watts: Double) -> Double {
        let raw = max(0.60, min(1.35, 1.35 - watts * 0.015))
        return (raw / 0.15).rounded() * 0.15
    }
}
