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
                let dischargeNSPulseColor: NSColor = batteryLevel == .healthy ? .secondaryLabelColor : SaumPalette.nsColor(for: batteryLevel)
                singleCircuit(
                    sourceIcon: MenuBarReading.batterySymbol(percent: telemetry.chargePercent),
                    sourceColor: dischargeColor,
                    sourceValue: "\(telemetry.chargePercent)%",
                    hasSourceValue: true,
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
                    hasSourceValue: liveInputW != nil,
                    sourceCaption: adapterSourceCaption(hasLiveInput: liveInputW != nil),
                    pulseColor: SaumPalette.info,
                    nsPulseColor: SaumPalette.nsInfo,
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
                hasValue: liveAdapterW != nil,
                caption: adapterSourceCaption(hasLiveInput: liveAdapterW != nil),
                height: 108
            )

            PowerConduitView(
                isDual: true,
                upperColor: SaumPalette.nsColor(for: .healthy),
                lowerColor: SaumPalette.nsInfo,
                upperWatts: chargeW,
                lowerWatts: systemW ?? 0,
                isDark: colorScheme == .dark,
                isAnimating: isPopoverOpen && !reduceMotion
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
            .frame(width: 148)
        }
    }

    private func singleCircuit(
        sourceIcon: String,
        sourceColor: Color,
        sourceValue: String,
        hasSourceValue: Bool,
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
                hasValue: hasSourceValue,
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
                isAnimating: isPopoverOpen && !reduceMotion
            )
            .frame(height: 66)

            singleDestinationTile(
                icon: "macbook",
                accentColor: pulseColor,
                title: systemTitle,
                watts: systemWatts
            )
            .frame(width: 148)
        }
    }

    private func sourceTile(
        icon: String,
        iconColor: Color,
        value: String,
        hasValue: Bool,
        caption: String,
        height: CGFloat
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        return VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.callout.weight(.semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(iconColor)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            Text(value)
                .font(.headline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(hasValue ? Color.primary : Color.readableSecondary)
                .lineLimit(1)
            Text(caption)
                .font(.caption)
                .foregroundStyle(Color.readableSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10)
        .frame(width: 148, height: height)
        .background(shape.fill(.quinary))
        .overlay(
            shape.strokeBorder(
                Color(nsColor: .separatorColor),
                lineWidth: colorSchemeContrast == .increased ? SaumStroke.increased : SaumStroke.hairline
            )
        )
    }

    private func destinationSplitTile(
        icon: String,
        accentColor: Color,
        title: String,
        watts: Double?,
        share: Double
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(accentColor)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if let watts {
                    Text(L10n.format("overview.power_fmt", language: language, watts))
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Text("—")
                        .font(.callout.weight(.semibold))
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
        .background(shape.fill(.quinary))
        .overlay(
            shape.strokeBorder(
                Color(nsColor: .separatorColor),
                lineWidth: colorSchemeContrast == .increased ? SaumStroke.increased : SaumStroke.hairline
            )
        )
    }

    private func singleDestinationTile(
        icon: String,
        accentColor: Color,
        title: String,
        watts: Double?
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(accentColor)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
            }
            if let watts {
                Text(L10n.format("overview.power_fmt", language: language, watts))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Text("—")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 66)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(.quinary))
        .overlay(
            shape.strokeBorder(
                Color(nsColor: .separatorColor),
                lineWidth: colorSchemeContrast == .increased ? SaumStroke.increased : SaumStroke.hairline
            )
        )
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
        updateNSView(view, context: context)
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
final class PowerConduitNSView: NSView {
    private static let dashWidth: CGFloat = 14.0

    private let upperTrack = CAShapeLayer()
    private let upperPulseHost = CALayer()
    private let upperPulseMask = CAShapeLayer()
    private let upperPulseStrip = CAReplicatorLayer()
    private let upperPulseDash = CALayer()

    private let lowerTrack = CAShapeLayer()
    private let lowerPulseHost = CALayer()
    private let lowerPulseMask = CAShapeLayer()
    private let lowerPulseStrip = CAReplicatorLayer()
    private let lowerPulseDash = CALayer()

    private let junctionDot = CAShapeLayer()

    private var isDual = false
    private var upperColor: NSColor = SaumPalette.nsColor(for: .healthy)
    private var lowerColor: NSColor = SaumPalette.nsInfo
    private var upperDuration: Double?
    private var lowerDuration: Double?
    private var isDark = true
    private var isAnimating = false
    private var hasConfiguredColors = false

    var suppressMotionForBenchmark = false { didSet { syncAnimations() } }
    var movingBranches: (upper: Bool, lower: Bool) {
        (upperPulseStrip.animation(forKey: "pulseFlow") != nil, lowerPulseStrip.animation(forKey: "pulseFlow") != nil)
    }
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
            shape.lineWidth = 2.0
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.contentsScale = scale
        }

        let branches: [(CALayer, CAShapeLayer, CAReplicatorLayer, CALayer)] = [
            (upperPulseHost, upperPulseMask, upperPulseStrip, upperPulseDash),
            (lowerPulseHost, lowerPulseMask, lowerPulseStrip, lowerPulseDash)
        ]
        for (host, mask, strip, dash) in branches {
            host.masksToBounds = true
            mask.fillColor = nil
            mask.strokeColor = NSColor.white.cgColor
            mask.lineWidth = 2.2
            mask.lineCap = .round
            mask.lineJoin = .round
            mask.contentsScale = scale
            host.mask = mask
            strip.instanceTransform = CATransform3DMakeTranslation(CGFloat(PowerFlowPulse.period), 0, 0)
            strip.addSublayer(dash)
            host.addSublayer(strip)
        }

        junctionDot.contentsScale = scale

        [
            upperTrack, lowerTrack,
            upperPulseHost, lowerPulseHost,
            junctionDot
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
        let upper = PowerFlowPulse(watts: upperWatts).duration
        let lower = isDual ? PowerFlowPulse(watts: lowerWatts).duration : nil
        let animStateChanged = self.isAnimating != isAnimating || upperDuration != upper || lowerDuration != lower
        let visualStyleChanged = !hasConfiguredColors
            || self.isDark != isDark
            || self.upperColor != upperColor
            || self.lowerColor != lowerColor

        self.isDual = isDual
        self.upperColor = upperColor
        self.lowerColor = lowerColor
        self.upperDuration = upper
        self.lowerDuration = lower
        self.isDark = isDark
        self.isAnimating = isAnimating

        if visualStyleChanged {
            hasConfiguredColors = true
            updateColors()
        }
        if modeChanged {
            updatePaths()
        }
        if animStateChanged || modeChanged {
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

            upperPulseDash.backgroundColor = upperColor.cgColor
            lowerPulseDash.backgroundColor = lowerColor.cgColor

            junctionDot.fillColor = (isDark ? NSColor.white : NSColor.labelColor).withAlphaComponent(0.82).cgColor

            CATransaction.commit()
        }
    }

    private func updatePaths() {
        let w = bounds.width
        let h = bounds.height
        guard w > 6, h > 6 else { return }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let period = CGFloat(PowerFlowPulse.period)
        let stripFrame = CGRect(x: -period * 2, y: 0, width: w + period * 4, height: h)
        let dashFrame = CGRect(x: 0, y: 0, width: Self.dashWidth, height: h)
        let instances = max(1, Int(ceil(stripFrame.width / period)))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for shape in [upperTrack, lowerTrack, upperPulseMask, lowerPulseMask, junctionDot] {
            shape.frame = bounds
            shape.contentsScale = scale
        }
        for host in [upperPulseHost, lowerPulseHost] {
            host.frame = bounds
        }
        upperPulseHost.isHidden = upperDuration == nil
        for (strip, dash) in [(upperPulseStrip, upperPulseDash), (lowerPulseStrip, lowerPulseDash)] {
            strip.frame = stripFrame
            strip.instanceCount = instances
            dash.frame = dashFrame
        }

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
            upperPulseMask.path = upperPath

            lowerTrack.path = lowerPath
            lowerPulseMask.path = lowerPath

            lowerTrack.isHidden = false
            lowerPulseHost.isHidden = lowerDuration == nil

            junctionDot.path = CGPath(ellipseIn: CGRect(x: junctionX - 2.5, y: midY - 2.5, width: 5, height: 5), transform: nil)
            junctionDot.isHidden = false
        } else {
            let linePath = CGMutablePath()
            linePath.move(to: CGPoint(x: 0, y: midY))
            linePath.addLine(to: CGPoint(x: w, y: midY))

            upperTrack.path = linePath
            upperPulseMask.path = linePath

            lowerTrack.isHidden = true
            lowerPulseHost.isHidden = true
            junctionDot.isHidden = true
        }

        CATransaction.commit()
    }

    private func syncAnimations() {
        updatePulse(upperPulseStrip, host: upperPulseHost, isVisibleBranch: true, duration: upperDuration)
        updatePulse(lowerPulseStrip, host: lowerPulseHost, isVisibleBranch: isDual, duration: lowerDuration)
    }

    private func stopAnimations() {
        upperPulseStrip.removeAnimation(forKey: "pulseFlow")
        lowerPulseStrip.removeAnimation(forKey: "pulseFlow")
    }

    private func updatePulse(
        _ strip: CAReplicatorLayer,
        host: CALayer,
        isVisibleBranch: Bool,
        duration: Double?
    ) {
        host.isHidden = !isVisibleBranch || duration == nil
        guard isVisibleBranch, let duration, isAnimating, !suppressMotionForBenchmark, isWindowActuallyVisible else {
            strip.removeAnimation(forKey: "pulseFlow")
            return
        }
        let previous = strip.animation(forKey: "pulseFlow")
        if previous?.duration == duration { return }
        let currentOffset = previous == nil ? nil : (strip.presentation()?.transform.m41).map(Double.init)
        let start: Double
        if let currentOffset, currentOffset.isFinite {
            let wrapped = currentOffset.truncatingRemainder(dividingBy: PowerFlowPulse.period)
            start = wrapped >= 0 ? wrapped : wrapped + PowerFlowPulse.period
        } else {
            start = 0
        }
        let anim = CABasicAnimation(keyPath: "transform.translation.x")
        anim.fromValue = start
        anim.toValue = start + PowerFlowPulse.period
        anim.duration = duration
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        anim.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        strip.add(anim, forKey: "pulseFlow")
    }
}
