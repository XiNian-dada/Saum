import SwiftUI
import SysPulseCore

// MARK: - Unified System Event Payload (Battery / Bluetooth HID / Network / Privacy / Focus Timer)

enum NotchSystemEventPayload: Equatable {
    case battery(BatteryMilestoneNotice)
    case bluetooth(BluetoothPeripheralNotice)
    case network(NetworkTransitionNotice)
    case privacy(PrivacySensorNotice)
    case timerComplete(id: UUID, duration: TimeInterval)

    var stableID: String {
        switch self {
        case .battery(let n): return "battery-\(n.id.uuidString)"
        case .bluetooth(let n): return "bt-\(n.id)-\(n.event)"
        case .network(let n): return "net-\(n.id.uuidString)"
        case .privacy(let n): return "privacy-\(n.kind.rawValue)-\(n.isActive)-\(n.id.uuidString)"
        case .timerComplete(let id, _): return "timer-\(id.uuidString)"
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
            HStack(spacing: 6.5) {
                Group {
                    if isMuted {
                        Image(systemName: state.symbolName)
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(Color.white.opacity(0.72))
                    } else if isWarmSun {
                        Image(systemName: state.symbolName)
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.48))
                    } else {
                        Image(systemName: state.symbolName)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white.opacity(0.96), Color.white.opacity(0.72))
                    }
                }
                .font(.system(size: 13.5, weight: .semibold))
                .frame(width: 21, alignment: .center)
                .modifier(ErrorShakeEffect(progress: reduceMotion ? 0 : muteShake, amplitude: 2.8))

                Text(verbatim: titleText)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isMuted ? .white.opacity(0.66) : .white.opacity(0.94))
                    .lineLimit(1)
            }
            .padding(.leading, Self.outerInset)
            .padding(.trailing, Self.cutoutInset)
            .frame(width: wing, alignment: .leading)

            Color.clear.frame(width: cutout)

            HStack(spacing: 7) {
                // Sleek Apple-style liquid capsule bar with subtle elastic boundary stretch.
                GeometryReader { geo in
                    let fillWidth = max(0, geo.size.width * CGFloat(state.effectiveLevel))
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.18))
                        Capsule(style: .continuous)
                            .fill(
                                isMuted
                                    ? AnyShapeStyle(Color.white.opacity(0.32))
                                    : (isWarmSun
                                        ? AnyShapeStyle(LinearGradient(
                                            colors: [Color(red: 1.0, green: 0.86, blue: 0.44), Color.white.opacity(0.98)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        ))
                                        : AnyShapeStyle(Color.white.opacity(0.95)))
                            )
                            .frame(width: max(state.effectiveLevel > 0.005 ? 4 : 0, fillWidth))
                            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.08), value: state.effectiveLevel)
                    }
                }
                .frame(height: 5.5)
                .scaleEffect(
                    x: reduceMotion ? 1.0 : rubberStretch,
                    y: reduceMotion ? 1.0 : (1.0 - (rubberStretch - 1.0) * 0.45),
                    anchor: boundaryImpulse >= 0 ? .leading : .trailing
                )

                Text(verbatim: "\(state.percent)%")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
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
        .onChange(of: boundaryImpulse) { _, impulse in
            guard impulse != 0, !reduceMotion else { return }
            withAnimation(.spring(duration: 0.16, bounce: 0.25)) {
                rubberStretch = 1.06
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(110))
                withAnimation(.spring(duration: 0.26, bounce: 0.18)) {
                    rubberStretch = 1.0
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("notch.volume.hud")
        .accessibilityLabel(Text(verbatim: "\(titleText) \(state.percent)%"))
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
    let onRestartTimer: ((TimeInterval) -> Void)?
    let onDismiss: (() -> Void)?

    static let wideDetailsHeight: CGFloat = 34
    static let crowdedDetailsHeight: CGFloat = 52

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
                            .frame(width: wingWidth)
                        Color.clear
                            .frame(width: notchWidth)
                        trailingMetric(compact: false)
                            .padding(.horizontal, 6)
                            .frame(width: wingWidth)
                    }
                    .frame(height: notchHeight)

                    bottomRow(compact: false)
                        .padding(.horizontal, 24)
                        .frame(height: Self.wideDetailsHeight, alignment: .center)
                        .padding(.bottom, 7)
                        .modifier(SystemEventDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                }
            } else {
                VStack(spacing: 3) {
                    HStack(spacing: 5) {
                        leadingGlyph(compact: true)
                        Spacer(minLength: 4)
                        trailingMetric(compact: true)
                    }
                    .frame(height: 22)

                    bottomRow(compact: true)
                        .frame(height: 20, alignment: .center)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 7)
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
        case .bluetooth(let notice):
            NotchBluetoothPeripheralGlyph(
                kind: notice.kind,
                connected: notice.event != .disconnected,
                isLowBattery: notice.event == .lowBattery,
                reduceMotion: reduceMotion
            )
            .scaleEffect(compact ? 0.80 : 1.0)
        case .network(let notice):
            NotchNetworkGlyph(kind: notice.kind, compact: compact, reduceMotion: reduceMotion)
        case .privacy(let notice):
            NotchPrivacySensorGlyph(notice: notice, compact: compact, reduceMotion: reduceMotion)
        case .timerComplete(let id, _):
            NotchBellGlyph(
                symbolName: "timer",
                color: Color(red: 1.0, green: 0.64, blue: 0.16),
                triggerID: id.uuidString,
                shouldSwing: true
            )
            .scaleEffect(compact ? 1.05 : 1.25)
        }
    }

    @ViewBuilder
    private func trailingMetric(compact: Bool) -> some View {
        switch payload {
        case .battery(let notice):
            let tint: Color = switch notice.kind {
            case .critical10: .red
            case .low20: .orange
            case .chargeLimitReached, .fullyCharged: Color(red: 0.24, green: 0.86, blue: 0.44)
            }
            Text(verbatim: "\(notice.chargePercent)%")
                .font(.system(size: compact ? 11 : 12.5, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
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
                HStack(spacing: 3.5) {
                    Image(systemName: isConn ? "link" : (notice.event == .lowBattery ? "battery.25percent" : "minus.circle"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isConn ? Color(red: 0.34, green: 0.68, blue: 1.0) : (notice.event == .lowBattery ? .orange : .secondary))
                    if !compact {
                        Text(verbatim: L10n.string(statusKey, language: language))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(isConn ? .white.opacity(0.84) : .secondary)
                    }
                }
                .lineLimit(1)
                .fixedSize()
            }

        case .network(let notice):
            let (badgeKey, tint): (String, Color) = switch notice.kind {
            case .connectedHotspot: ("notch.network.hotspot_badge", Color(red: 0.24, green: 0.86, blue: 0.44))
            case .wentOffline: ("notch.network.offline_badge", .orange)
            case .restoredOnline: ("notch.network.online_badge", Color(red: 0.24, green: 0.86, blue: 0.44))
            }
            Text(verbatim: L10n.string(badgeKey, language: language))
                .font(.system(size: compact ? 10 : 11, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

        case .privacy(let notice):
            let activeTint: Color = notice.kind == .camera
                ? Color(red: 0.22, green: 0.86, blue: 0.44)
                : Color(red: 1.0, green: 0.62, blue: 0.14)
            HStack(spacing: 4) {
                Circle()
                    .fill(notice.isActive ? activeTint : Color.white.opacity(0.32))
                    .frame(width: 6, height: 6)
                Text(verbatim: L10n.string(notice.isActive ? "notch.privacy.state.active" : "notch.privacy.state.off", language: language))
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .foregroundStyle(notice.isActive ? activeTint : .white.opacity(0.58))
                    .lineLimit(1)
            }
            .fixedSize()

        case .timerComplete:
            Text(verbatim: L10n.string("notch.timer.complete_badge", language: language))
                .font(.system(size: compact ? 10 : 11, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.24))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
    }

    @ViewBuilder
    private func bottomRow(compact: Bool) -> some View {
        switch payload {
        case .timerComplete(_, let duration):
            HStack(spacing: 8) {
                Text(verbatim: L10n.string("notch.timer.complete_title", language: language))
                    .font(.system(size: compact ? 11 : 12.2, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)

                if !compact {
                    Spacer(minLength: 4)
                    Button(L10n.string("notch.timer.restart", language: language)) {
                        onRestartTimer?(duration)
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))

                    Button(L10n.string("notch.timer.done", language: language)) {
                        onDismiss?()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color(red: 1.0, green: 0.68, blue: 0.24), in: Capsule())
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))
                }
            }
        default:
            Text(verbatim: accessibilityTitle)
                .font(.system(size: compact ? 11 : 12.4, weight: .semibold))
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
            }
            let base = L10n.string(stateKey, language: language)
            if notice.isActive, let dev = notice.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines), !dev.isEmpty {
                return "\(base) · \(dev)"
            }
            return base
        case .timerComplete:
            return L10n.string("notch.timer.complete_title", language: language)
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
                        .scaleEffect(x: currentFill, y: 1.0, anchor: .leading)
                        .padding(2.3)

                    if case .chargeLimitReached = notice.kind {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.black.opacity(0.90))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(active ? 1.0 : 0.72)
                            .opacity(active ? 1.0 : 0.0)
                    } else if case .fullyCharged = notice.kind {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.0, weight: .black))
                            .foregroundStyle(.black.opacity(0.88))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(active ? 1.0 : 0.72)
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
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.42, bounce: 0.14).delay(0.08)) {
                settled = true
            }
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
        case .trackpad: "trackpad.fill"
        case .gamepad: "gamecontroller.fill"
        }

        ZStack {
            // Subtle single-shot wireless pairing pulse arc expanding gently behind the hardware silhouette.
            if connected && !isLowBattery && !reduceMotion {
                Circle()
                    .stroke(Color(red: 0.36, green: 0.72, blue: 1.0).opacity(active ? 0.0 : 0.55), lineWidth: 1.1)
                    .frame(width: active ? 26 : 12, height: active ? 26 : 12)
            }

            Image(systemName: symbolName)
                .font(.system(size: kind == .keyboard ? 15.0 : 15.5, weight: .medium))
                .foregroundStyle(
                    isLowBattery
                        ? LinearGradient(colors: [Color(red: 1.0, green: 0.74, blue: 0.30), Color(red: 1.0, green: 0.56, blue: 0.14)], startPoint: .top, endPoint: .bottom)
                        : Self.bodyGradient
                )
                .opacity(connected ? (active ? 1.0 : 0.72) : (active ? 0.48 : 0.88))
        }
        .frame(width: 42, height: 22)
        .scaleEffect(connected ? (active ? 1.0 : 0.92) : (active ? 0.94 : 1.0))
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.40, bounce: 0.14).delay(0.08)) {
                settled = true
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
        let ringColor: Color = percent <= 10 ? .red : (percent <= 20 ? .orange : Color(red: 0.22, green: 0.86, blue: 0.44))
        ZStack {
            Circle()
                .strokeBorder(.white.opacity(0.22), lineWidth: 2)
            Circle()
                .inset(by: 1)
                .trim(from: 0, to: progress)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(verbatim: "\(percent)")
                .font(.system(size: percent == 100 ? 7.8 : 8.8, weight: .semibold, design: .rounded))
                .foregroundStyle(percent <= 20 ? ringColor : .white)
                .monospacedDigit()
        }
        .frame(width: 24, height: 24)
        .onAppear {
            guard !reduceMotion else {
                filled = true
                return
            }
            withAnimation(.spring(duration: 0.42, bounce: 0.12).delay(0.08)) {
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
    @State private var settled = false
    @State private var shake: CGFloat = 0

    var body: some View {
        let active = settled || reduceMotion
        let (symbol, tint): (String, Color) = switch kind {
        case .connectedHotspot:
            ("personalhotspot", Color(red: 0.24, green: 0.86, blue: 0.44))
        case .wentOffline:
            ("wifi.slash", .orange)
        case .restoredOnline(let iface):
            (iface == .wiredEthernet ? "cable.connector.horizontal" : "wifi", Color(red: 0.24, green: 0.86, blue: 0.44))
        }

        ZStack {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: compact ? 13.5 : 15.0, weight: .semibold))
                .foregroundStyle(tint)
                .modifier(ErrorShakeEffect(progress: reduceMotion ? 0 : shake, amplitude: 2.8))
        }
        .frame(width: compact ? 24 : 42, height: 22)
        .scaleEffect(active ? 1.0 : 0.90)
        .opacity(active ? 1.0 : 0.50)
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.38, bounce: 0.16).delay(0.08)) {
                settled = true
            }
            if case .wentOffline = kind {
                withAnimation(.linear(duration: 0.36).delay(0.12)) {
                    shake = 1
                }
            }
        }
    }
}

// MARK: - Camera & Microphone Privacy Sensor Glyph (42x22 Stage)

private struct NotchPrivacySensorGlyph: View {
    let notice: PrivacySensorNotice
    let compact: Bool
    let reduceMotion: Bool
    @State private var settled = false

    private var activeTint: Color {
        notice.kind == .camera
            ? Color(red: 0.22, green: 0.86, blue: 0.44)
            : Color(red: 1.0, green: 0.62, blue: 0.14)
    }

    var body: some View {
        let active = settled || reduceMotion
        let symbol: String = switch (notice.kind, notice.isActive) {
        case (.camera, true): "video.fill"
        case (.camera, false): "video.slash.fill"
        case (.microphone, true): "mic.fill"
        case (.microphone, false): "mic.slash.fill"
        }

        ZStack {
            if notice.isActive && !reduceMotion {
                Circle()
                    .stroke(activeTint.opacity(active ? 0.0 : 0.62), lineWidth: 1.2)
                    .frame(width: active ? 25 : 11, height: active ? 25 : 11)
            }
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: compact ? 13.0 : 14.5, weight: .semibold))
                .foregroundStyle(notice.isActive ? activeTint : Color.white.opacity(0.46))
        }
        .frame(width: compact ? 24 : 42, height: 22)
        .scaleEffect(active ? 1.0 : 0.90)
        .opacity(active ? 1.0 : 0.52)
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            withAnimation(.spring(duration: 0.38, bounce: 0.16).delay(0.08)) {
                settled = true
            }
        }
    }
}
