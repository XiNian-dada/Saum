import SwiftUI
import SaumCore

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
    static let listeningModeWideDetailsHeight: CGFloat = 32
    static let crowdedDetailsHeight: CGFloat = 58

    var wideBottomHorizontalPadding: CGFloat { 24 }

    private var isListeningMode: Bool {
        if case .listeningMode = payload { return true }
        return false
    }

    static func wideDetailsHeight(for payload: NotchSystemEventPayload?) -> CGFloat {
        if case .listeningMode = payload { return listeningModeWideDetailsHeight }
        return wideDetailsHeight
    }

    static func wingWidth(cutout: CGRect, bar: CGRect, statusFrames: [CGRect], for payload: NotchSystemEventPayload? = nil) -> CGFloat? {
        let available = NotchRestingLayout.sideClearance(cutout: cutout, menuBar: bar, statusFrames: statusFrames) - 10
        if case .listeningMode = payload { return available >= 44 ? min(72, available) : nil }
        return available >= 54 ? min(76, available) : nil
    }

    var body: some View {
        Group {
            if let wingWidth {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        leadingGlyph(compact: false)
                            .padding(.horizontal, 10)
                            .frame(width: wingWidth, alignment: .center)
                        Color.clear
                            .frame(width: notchWidth)
                        trailingMetric(compact: false)
                            .padding(.horizontal, 10)
                            .frame(width: wingWidth, alignment: .center)
                    }
                    .frame(height: notchHeight)

                    bottomRow(compact: false)
                        .padding(.horizontal, wideBottomHorizontalPadding)
                        .padding(.bottom, isListeningMode ? 6 : 8)
                        .frame(height: Self.wideDetailsHeight(for: payload), alignment: .center)
                        .modifier(NotchDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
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
                .modifier(NotchDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                .padding(.top, notchHeight + 2)
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch.system.event")
        .accessibilityLabel(Text(verbatim: accessibilityTitle))
    }

    @ViewBuilder
    func leadingGlyph(compact: Bool) -> some View {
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
                shouldSwing: true,
                pointSize: compact ? 13 : 14
            )
            .frame(width: compact ? 22 : 26, height: 22)
        case .processExited(let notice):
            NotchBellGlyph(
                symbolName: "checkmark.circle.fill",
                color: SaumPalette.normal,
                triggerID: notice.id.uuidString,
                shouldSwing: false,
                pointSize: compact ? 13 : 14
            )
            .frame(width: compact ? 22 : 26, height: 22)
        case .keepAwakeReleased(let notice):
            switch notice.reason {
            case .lowBattery(let percent):
                NotchBatteryGlyph(
                    percent: percent,
                    startPercentOffset: 0.16,
                    fillColor: SaumPalette.warning,
                    badgeSymbol: "cup.and.saucer.fill",
                    badgeColor: SaumPalette.warning,
                    reduceMotion: reduceMotion
                )
                .scaleEffect(compact ? 0.80 : 1.0)
                .frame(width: compact ? 34 : 42, height: 22)
            case .processExited:
                NotchBellGlyph(
                    symbolName: "checkmark.circle.fill",
                    color: SaumPalette.normal,
                    triggerID: notice.id.uuidString,
                    shouldSwing: false,
                    pointSize: compact ? 13 : 14
                )
                .frame(width: compact ? 22 : 26, height: 22)
            case .timedCompleted, .manual:
                NotchBellGlyph(
                    symbolName: "cup.and.saucer.fill",
                    color: SaumPalette.warning,
                    triggerID: notice.id.uuidString,
                    shouldSwing: false,
                    pointSize: compact ? 13 : 14
                )
                .frame(width: compact ? 22 : 26, height: 22)
            }
        case .listeningMode(let notice):
            NotchAirPodsListeningModeGlyph(mode: notice.mode, compact: compact, reduceMotion: reduceMotion)
        }
    }

    @ViewBuilder
    func trailingMetric(compact: Bool) -> some View {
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
                let symbol = isConn ? "link" : (notice.event == .lowBattery ? "battery.25percent" : "minus.circle")
                let tint = isConn ? SaumPalette.info : (notice.event == .lowBattery ? SaumPalette.warning : SaumPalette.neutral)
                ViewThatFits(in: .horizontal) {
                    if !compact {
                        HStack(spacing: 4) {
                            Image(systemName: symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tint)
                            Text(verbatim: L10n.string(statusKey, language: language))
                                .font(NotchType.caption)
                                .foregroundStyle(isConn ? .white.opacity(0.84) : .secondary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .accessibilityLabel(Text(verbatim: L10n.string(statusKey, language: language)))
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
                .minimumScaleFactor(0.85)

        case .privacy(let notice):
            let activeTint: Color = switch notice.kind {
            case .camera: SaumPalette.cameraInUse
            case .microphone: SaumPalette.microphoneInUse
            case .screenRecording: SaumPalette.screenRecordingInUse
            }
            let activeKey = notice.kind == .screenRecording ? "notch.privacy.state.recording" : "notch.privacy.state.active"
            let status = L10n.string(notice.isActive ? activeKey : "notch.privacy.state.off", language: language)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    PrivacyStatusDot(tint: activeTint, isActive: notice.isActive, reduceMotion: reduceMotion)
                    Text(verbatim: status)
                        .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                        .foregroundStyle(notice.isActive ? activeTint : .white.opacity(0.58))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                PrivacyStatusDot(tint: activeTint, isActive: notice.isActive, reduceMotion: reduceMotion)
            }
            .accessibilityLabel(Text(verbatim: status))

        case .timerComplete(_, _, let isBreak):
            Text(verbatim: L10n.string("notch.timer.complete_badge", language: language))
                .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                .foregroundStyle(isBreak ? SaumPalette.normal : SaumPalette.warning)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

        case .processExited(let notice):
            Text(verbatim: SaumFormat.duration(notice.elapsedSeconds, language: language))
                .font(.system(size: compact ? 11 : 13, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(SaumPalette.normal)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

        case .keepAwakeReleased(let notice):
            switch notice.reason {
            case .lowBattery(let percent):
                Text(verbatim: "\(percent)%")
                    .font(.system(size: compact ? 11 : 13, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(SaumPalette.warning)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            case .timedCompleted:
                Text(verbatim: L10n.string("notch.keep_awake.ended_badge", language: language))
                    .font(compact ? NotchType.micro : NotchType.caption.weight(.semibold))
                    .foregroundStyle(SaumPalette.warning)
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
                    .minimumScaleFactor(0.85)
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
                .minimumScaleFactor(0.85)
                .id(notice.mode)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                .animation(reduceMotion ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.content, value: notice.mode)
        }
    }

    private func eventActionPill(
        _ title: String,
        foreground: Color = .white.opacity(0.92),
        fill: Color,
        stroke: Color? = nil,
        horizontalPadding: CGFloat = 8,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(NotchType.caption.weight(.semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 3.5)
                .background(fill, in: Capsule())
                .overlay {
                    if let stroke {
                        Capsule().strokeBorder(stroke, lineWidth: 0.5)
                    }
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text(verbatim: L10n.string("notch.event.action_hint", language: language)))
    }

    @ViewBuilder
    func bottomRow(compact: Bool) -> some View {
        switch payload {
        case .timerComplete(_, let duration, let isBreak):
            let accentTint = isBreak ? SaumPalette.normal : SaumPalette.warning
            HStack(spacing: 6) {
                Text(verbatim: L10n.string(isBreak ? "notch.timer.break_complete_title" : "notch.timer.complete_title", language: language))
                    .font(compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if !compact {
                    Spacer(minLength: 4)
                    if isBreak {
                        eventActionPill(
                            L10n.format("notch.timer.focus_fmt", language: language, defaultFocusMinutes),
                            fill: SaumPalette.warning.opacity(0.22),
                            stroke: SaumPalette.warning.opacity(0.36)
                        ) { onStartTimer?(TimeInterval(defaultFocusMinutes * 60), false) }
                    } else {
                        eventActionPill(
                            L10n.format("notch.timer.break_fmt", language: language, 5),
                            fill: SaumPalette.normal.opacity(0.22),
                            stroke: SaumPalette.normal.opacity(0.36)
                        ) { onStartTimer?(5 * 60, true) }
                    }

                    eventActionPill(
                        L10n.string("notch.timer.restart", language: language),
                        foreground: .white.opacity(0.90),
                        fill: Color.white.opacity(0.14),
                        stroke: Color.white.opacity(0.10)
                    ) { onStartTimer?(duration, isBreak) }

                    eventActionPill(
                        L10n.string("notch.timer.done", language: language),
                        foreground: .black,
                        fill: accentTint,
                        horizontalPadding: 8
                    ) { onDismiss?() }
                }
            }
        case .processExited(let notice):
            HStack(spacing: 8) {
                Text(verbatim: L10n.format("notch.process_exit.title_fmt", language: language, notice.name))
                    .font(compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(0.85)

                if !compact, let appPID = notice.appToActivatePID {
                    Spacer(minLength: 4)
                    eventActionPill(
                        L10n.string("notch.process_exit.open", language: language),
                        foreground: .white.opacity(0.94),
                        fill: SaumPalette.normal.opacity(0.24),
                        stroke: SaumPalette.normal.opacity(0.40),
                        horizontalPadding: 8
                    ) {
                        onActivateProcessApp?(appPID)
                        onDismiss?()
                    }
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
                    .minimumScaleFactor(0.85)

                if !compact,
                   case .processExited(_, _, let appPID, _) = notice.reason,
                   let pid = appPID,
                   let onActivateProcessApp {
                    Spacer(minLength: 4)
                    eventActionPill(
                        L10n.string("notch.process_exit.open", language: language),
                        fill: SaumPalette.normal.opacity(0.24),
                        stroke: SaumPalette.normal.opacity(0.40)
                    ) {
                        onActivateProcessApp(pid)
                        onDismiss?()
                    }
                }
            }
        default:
            Text(verbatim: accessibilityTitle)
                .font(compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .truncationMode(.middle)
                    .minimumScaleFactor(0.85)
        }
    }

    var accessibilityTitle: String {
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
