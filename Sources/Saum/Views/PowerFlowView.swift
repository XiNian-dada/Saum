import AppKit
import QuartzCore
import SwiftUI
import SaumCore

/// Keep the system hue for the wash and increase contrast only on the foreground glyph.
struct BatteryInk: ShapeStyle {
    static let caption = Color.primary.opacity(0.90)
    let tint: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        if tint == Self.caption || tint == .primary { return tint }
        let rgb = tint.resolve(in: environment)
        let dark = environment.colorScheme == .dark
        let amount = environment.colorSchemeContrast == .increased ? 0.56 : 0.40
        func channel(_ value: Float) -> Double {
            Double(value) * (1 - amount) + (dark ? amount : 0)
        }
        return Color(.sRGB, red: channel(rgb.red), green: channel(rgb.green), blue: channel(rgb.blue))
    }
}

private enum CircuitLayout {
    static func columnWidth(in width: CGFloat) -> CGFloat {
        min(148, max(0, floor((width - 48) / 2)))
    }
    static let singleHeight: CGFloat = 70
    static let branchHeight: CGFloat = 49
    static let branchSpacing: CGFloat = 10
    static let dualHeight = 2 * branchHeight + branchSpacing
}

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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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
        GeometryReader { proxy in
            let columnWidth = CircuitLayout.columnWidth(in: proxy.size.width)
            if isDualChargingMode {
                dualChargingCircuit(columnWidth: columnWidth)
                    .transition(reduceMotion ? .opacity : .appleCardSwap)
            } else if isDischargingMode {
                let batteryLevel = HealthLevel.battery(percent: telemetry.chargePercent, isCharging: false)
                // Amber denotes outward flow. Keep the battery glyph independent for low-charge alerts.
                singleCircuit(
                    columnWidth: columnWidth,
                    sourceIcon: MenuBarReading.batterySymbol(percent: telemetry.chargePercent),
                    sourceIconColor: batteryLevel == .healthy ? Color.primary : SaumPalette.color(for: batteryLevel),
                    sourceValue: "\(telemetry.chargePercent)%",
                    hasSourceValue: true,
                    sourceCaption: batteryTitle,
                    pulseColor: .orange,
                    nsPulseColor: .systemOrange,
                    systemWatts: liveDischargeWatts
                )
                .transition(reduceMotion ? .opacity : .appleCardSwap)
            } else {
                // Keep live SMC adapter input strictly separated from USB-PD rated max wattage.
                let liveInputW = telemetry.adapterPowerW
                let liveSystemW = telemetry.systemPowerW ?? liveInputW
                singleCircuit(
                    columnWidth: columnWidth,
                    sourceIcon: "powerplug.fill",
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
        .frame(height: isDualChargingMode ? CircuitLayout.dualHeight : CircuitLayout.singleHeight)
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

    private func dualChargingCircuit(columnWidth: CGFloat) -> some View {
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

        return HStack(spacing: 0) {
            sourceTile(
                width: columnWidth,
                icon: "powerplug.fill",
                accent: flowTint(SaumPalette.info, watts: liveAdapterW),
                value: liveAdapterW.map { L10n.format("overview.power_fmt", language: language, $0) } ?? "—",
                hasValue: liveAdapterW != nil,
                caption: adapterSourceCaption(hasLiveInput: liveAdapterW != nil),
                height: CircuitLayout.dualHeight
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
            .frame(maxWidth: .infinity)
            .frame(height: CircuitLayout.dualHeight)

            VStack(spacing: CircuitLayout.branchSpacing) {
                destinationSplitTile(
                    icon: "battery.100percent.bolt",
                    accentColor: flowTint(SaumPalette.normal, watts: chargeW),
                    title: batteryTitle,
                    watts: chargeW,
                    share: min(1.0, max(0.0, chargeW / totalW))
                )

                destinationSplitTile(
                    icon: "macbook",
                    accentColor: flowTint(SaumPalette.info, watts: systemW),
                    title: systemTitle,
                    watts: systemW,
                    share: systemW.map { min(1.0, max(0.0, $0 / totalW)) } ?? 0
                )
            }
            .frame(width: columnWidth)
        }
    }

    private func singleCircuit(
        columnWidth: CGFloat,
        sourceIcon: String,
        sourceIconColor: Color? = nil,
        sourceValue: String,
        hasSourceValue: Bool,
        sourceCaption: String,
        pulseColor: Color,
        nsPulseColor: NSColor,
        systemWatts: Double?
    ) -> some View {
        let tileHeight = CircuitLayout.singleHeight
        let accent = flowTint(pulseColor, watts: systemWatts)
        let destinationValue = systemWatts.map { L10n.format("overview.power_fmt", language: language, $0) } ?? "—"
        return HStack(spacing: 0) {
            sourceTile(
                width: columnWidth,
                icon: sourceIcon,
                accent: accent,
                iconColor: sourceIconColor,
                value: sourceValue,
                hasValue: hasSourceValue,
                caption: sourceCaption,
                height: tileHeight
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
            .frame(maxWidth: .infinity)
            .frame(height: tileHeight)

            sourceTile(
                width: columnWidth,
                icon: "macbook",
                accent: accent,
                value: destinationValue,
                hasValue: systemWatts != nil,
                caption: systemTitle,
                height: tileHeight
            )
        }
    }

    private func sourceTile(
        width: CGFloat,
        icon: String,
        accent: Color,
        iconColor: Color? = nil,
        value: String,
        hasValue: Bool,
        caption: String,
        height: CGFloat
    ) -> some View {
        VStack(alignment: .center, spacing: 3) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(BatteryInk(tint: iconColor ?? accent))
                .frame(width: 26, height: 16)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            Text(value)
                .font(.title2.weight(.semibold))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(hasValue ? Color.primary : BatteryInk.caption)
                .lineLimit(1)
            Text(caption)
                .font(.caption.weight(.medium))
                .foregroundStyle(BatteryInk.caption)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: height, alignment: .center)
        .background { nodeSurface(accent) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(caption))
        .accessibilityValue(Text(value))
    }

    private func destinationSplitTile(
        icon: String,
        accentColor: Color,
        title: String,
        watts: Double?,
        share: Double
    ) -> some View {
        let value = watts.map { L10n.format("overview.power_fmt", language: language, $0) } ?? "—"
        return VStack(alignment: .leading, spacing: 6) {
            let caption = Text(title).font(.subheadline.weight(.medium)).foregroundStyle(BatteryInk.caption)
            let reading = Text(value)
                .font(.callout.weight(.semibold))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(watts == nil ? BatteryInk.caption : Color.primary)
                .fixedSize()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BatteryInk(tint: accentColor))
                        .frame(width: 18)
                    caption
                    Spacer(minLength: 0)
                    reading
                }
                HStack(spacing: 2) {
                    caption
                    Spacer(minLength: 0)
                    reading
                }
            }

            AnimatedGaugeBar(progress: share, tint: accentColor, height: 4)
        }
        .padding(.horizontal, 8)
        .frame(height: CircuitLayout.branchHeight)
        .frame(maxWidth: .infinity)
        .background { nodeSurface(accentColor) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value))
    }

    private func flowTint(_ tint: Color, watts: Double?) -> Color {
        PowerFlowPulse(watts: watts).duration == nil ? BatteryInk.caption : tint
    }

    // Static optics stay outside the animated conduit and never affect its bounds.
    private func nodeSurface(_ accent: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        let dark = colorScheme == .dark
        let contrast = colorSchemeContrast == .increased
        let wash = LinearGradient(
            colors: [accent.opacity(dark ? 0.13 : 0.11), accent.opacity(dark ? 0.06 : 0.035)],
            startPoint: .top, endPoint: .bottom
        )
        let rim = LinearGradient(
            stops: [
                .init(color: .white.opacity(dark ? 0.40 : 0.94), location: 0),
                .init(color: accent.opacity(dark ? 0.32 : 0.24), location: 0.38),
                .init(color: .primary.opacity(dark ? 0.11 : 0.16), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
        return shape.fill(wash)
            .background {
                if reduceTransparency { shape.fill(Color(nsColor: .controlBackgroundColor)) }
            }
            .overlay {
                if contrast {
                    shape.strokeBorder(Color.primary.opacity(0.76), lineWidth: SaumStroke.increased)
                } else {
                    shape.strokeBorder(rim, lineWidth: SaumStroke.hairline)
                }
            }
    }
}

// MARK: - Core Animation conduit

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
            let wasDrawable = Self.canDraw(in: lastBounds)
            lastBounds = bounds
            updatePaths()
            if wasDrawable != Self.canDraw(in: bounds) { syncAnimations() }
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        stopAnimations()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncAnimations()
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

    private static func canDraw(in rect: CGRect) -> Bool {
        rect.width > 6 && rect.height > 6
    }

    private var isWindowActuallyVisible: Bool {
        guard let win = window, Self.canDraw(in: bounds), !isHiddenOrHasHiddenAncestor else { return false }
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
        guard Self.canDraw(in: bounds) else { return }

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
            let junctionX = min(w / 2, max(12, w * 0.18))
            let topEndY = CircuitLayout.branchHeight / 2
            let botEndY = h - topEndY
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updatePulse(upperPulseStrip, host: upperPulseHost, isVisibleBranch: true, duration: upperDuration)
        updatePulse(lowerPulseStrip, host: lowerPulseHost, isVisibleBranch: isDual, duration: lowerDuration)
        CATransaction.commit()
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
