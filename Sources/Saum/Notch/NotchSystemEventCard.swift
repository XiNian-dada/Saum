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

    var wideBottomHorizontalPadding: CGFloat {
        if case .timerComplete = payload { return NotchLayout.cardInset }
        return 24
    }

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
                    NotchWingLayout(wing: wingWidth, cutout: notchWidth, height: notchHeight) {
                        leadingGlyph(compact: false)
                    } trailing: {
                        trailingMetric(compact: false)
                            .padding(.horizontal, isListeningMode ? 4 : 6)
                    }

                    bottomRow(compact: false)
                        .padding(.horizontal, wideBottomHorizontalPadding)
                        .padding(.bottom, isListeningMode ? 6 : 8)
                        .frame(height: Self.wideDetailsHeight(for: payload), alignment: .center)
                        .modifier(NotchDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                }
            } else {
                VStack(spacing: 3) {
                    HStack(spacing: 0) {
                        leadingGlyph(compact: true)
                        Spacer(minLength: 4)
                        trailingMetric(compact: true)
                    }
                    .frame(height: 22)

                    bottomRow(compact: true)
                        .frame(height: 20, alignment: .center)
                }
                .padding(.horizontal, notchWidth < 120 ? NotchLayout.compactCardInset : 16)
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
                .frame(width: compact ? 34 : 42, height: 22)
                .scaleEffect(compact ? 0.80 : 1.0)
        case .bluetooth(let notice):
            NotchBluetoothPeripheralGlyph(
                kind: notice.kind,
                connected: notice.event != .disconnected,
                isLowBattery: notice.event == .lowBattery,
                reduceMotion: reduceMotion
            )
            .frame(width: compact ? 34 : 42, height: 22)
            .scaleEffect(compact ? 0.80 : 1.0)
        case .network(let notice):
            NotchNetworkGlyph(kind: notice.kind, compact: compact, reduceMotion: reduceMotion)
        case .privacy(let notice):
            NotchPrivacySensorGlyph(notice: notice, compact: compact, reduceMotion: reduceMotion)
        case .timerComplete(let id, _, let isBreak):
            NotchBellGlyph(
                symbolName: isBreak ? "cup.and.saucer.fill" : "timer",
                color: isBreak ? SaumPalette.normal : SaumPalette.warning,
                triggerID: id.uuidString,
                shouldSwing: !reduceMotion,
                iconFont: compact ? NotchType.iconRegular : NotchType.iconMedium
            )
            .frame(width: compact ? 22 : 26, height: 22)
        case .processExited(let notice):
            NotchBellGlyph(
                symbolName: "checkmark.circle.fill",
                color: SaumPalette.normal,
                triggerID: notice.id.uuidString,
                shouldSwing: false,
                iconFont: compact ? NotchType.iconRegular : NotchType.iconMedium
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
                .frame(width: compact ? 34 : 42, height: 22)
                .scaleEffect(compact ? 0.80 : 1.0)
            case .processExited:
                NotchBellGlyph(
                    symbolName: "checkmark.circle.fill",
                    color: SaumPalette.normal,
                    triggerID: notice.id.uuidString,
                    shouldSwing: false,
                    iconFont: compact ? NotchType.iconRegular : NotchType.iconMedium
                )
                .frame(width: compact ? 22 : 26, height: 22)
            case .timedCompleted, .manual:
                NotchBellGlyph(
                    symbolName: "cup.and.saucer.fill",
                    color: SaumPalette.warning,
                    triggerID: notice.id.uuidString,
                    shouldSwing: false,
                    iconFont: compact ? NotchType.iconRegular : NotchType.iconMedium
                )
                .frame(width: compact ? 22 : 26, height: 22)
            }
        case .listeningMode(let notice):
            NotchAirPodsListeningModeGlyph(mode: notice.mode, compact: compact, reduceMotion: reduceMotion)
        }
    }

    @ViewBuilder
    func trailingMetric(compact: Bool) -> some View {
        let metricFont = compact ? NotchType.captionSemibold : NotchType.headline
        switch payload {
        case .battery(let notice):
            let tint: Color = switch notice.kind {
            case .critical10: SaumPalette.critical
            case .low20: SaumPalette.warning
            case .chargeLimitReached, .fullyCharged: SaumPalette.normal
            }
            let reading = Text(verbatim: "\(notice.chargePercent)%")
                .font(metricFont)
                .monospacedDigit()
                .foregroundStyle(tint.gradient)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if reduceMotion {
                reading
            } else {
                reading.appleNumericRoll(value: Double(notice.chargePercent))
            }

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
                                .font(NotchType.iconCompact)
                                .foregroundStyle(tint)
                            Text(verbatim: L10n.string(statusKey, language: language))
                                .font(NotchType.caption)
                                .foregroundStyle(isConn ? NotchInk.secondary : NotchInk.tertiary)
                        }
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    Image(systemName: symbol)
                        .font(NotchType.iconCompact)
                        .foregroundStyle(tint)
                }
                .accessibilityLabel(Text(verbatim: L10n.string(statusKey, language: language)))
            }

        case .network:
            // The title already states the network transition. Leave the trailing wing quiet
            // instead of repeating Hotspot, Offline, or Online a second time.
            Color.clear.frame(width: compact ? 1 : 2)

        case .privacy(let notice):
            if notice.isActive {
                let tint: Color = switch notice.kind {
                case .camera: SaumPalette.cameraInUse
                case .microphone: SaumPalette.microphoneInUse
                case .screenRecording: SaumPalette.screenRecordingInUse
                }
                Circle()
                    .fill(tint.gradient)
                    .frame(width: 7, height: 7)
                    .overlay(NotchTopLitBorder(shape: Circle(), topOpacity: 0.30, bottomOpacity: 0.05))
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: compact ? 1 : 2)
            }

        case .timerComplete(_, _, let isBreak):
            let tint = isBreak ? SaumPalette.normal : SaumPalette.warning
            Text(verbatim: "0:00")
                .font(metricFont)
                .monospacedDigit()
                .foregroundStyle(tint.gradient)
                .fixedSize()

        case .processExited(let notice):
            elapsedMetric(SaumFormat.duration(notice.elapsedSeconds, language: language), compact: compact)

        case .keepAwakeReleased(let notice):
            switch notice.reason {
            case .lowBattery(let percent):
                Text(verbatim: "\(percent)%")
                    .font(metricFont)
                    .monospacedDigit()
                    .foregroundStyle(SaumPalette.warning)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            case .timedCompleted:
                Text(verbatim: L10n.string("notch.keep_awake.ended_badge", language: language))
                    .font(compact ? NotchType.micro : NotchType.captionSemibold)
                    .foregroundStyle(SaumPalette.warning)
                    .lineLimit(1)
            case .manual:
                Text(verbatim: L10n.string("notch.hud.disabled", language: language))
                    .font(compact ? NotchType.micro : NotchType.captionSemibold)
                    .foregroundStyle(NotchInk.secondary)
                    .lineLimit(1)
            case .processExited(_, let elapsedSeconds, _, _):
                elapsedMetric(SaumFormat.duration(elapsedSeconds, language: language), compact: compact)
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
                AnyShapeStyle(NotchInk.tertiary)
            }
            let fullLabel = L10n.string(notice.mode.titleKey, language: language)
            let shortKey = switch notice.mode {
            case .noiseCancellation: "notch.audio.mode.anc_short"
            case .transparency: "notch.audio.mode.transparency_short"
            case .adaptive: "notch.audio.mode.adaptive_short"
            case .off: notice.mode.titleKey
            }
            ViewThatFits(in: .horizontal) {
                Text(verbatim: fullLabel).fixedSize()
                Text(verbatim: L10n.string(shortKey, language: language))
            }
            .font(compact ? NotchType.micro : NotchType.captionSemibold)
            .foregroundStyle(style)
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityLabel(Text(verbatim: fullLabel))
            .id(notice.mode)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            .animation(reduceMotion ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.content, value: notice.mode)
        }
    }

    private func elapsedMetric(_ value: String, compact: Bool) -> some View {
        let label = Text(verbatim: value)
        return ViewThatFits(in: .horizontal) {
            if !compact {
                label.font(NotchType.headline).fixedSize()
            }
            label.font(NotchType.captionSemibold).fixedSize()
            label.font(NotchType.micro)
        }
        .monospacedDigit()
        .foregroundStyle(NotchInk.secondary)
        .lineLimit(1)
        .accessibilityLabel(label)
    }

    private func eventActionPill(
        _ title: String,
        prominent: Bool = false,
        fill: Color,
        compactSymbol: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: title).fixedSize()
                if let compactSymbol {
                    Image(systemName: compactSymbol).frame(width: 14)
                }
            }
            .font(NotchType.captionSemibold)
            .monospacedDigit()
            .foregroundStyle(prominent ? Color.black : NotchInk.primary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: prominent ? .black : .white, hoverAlpha: 0.10))
            .notchGlassInset(in: Capsule(), fill: fill)
            .clipShape(Capsule())
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
        .notchInsetFocus(in: Capsule())
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityHint(Text(verbatim: L10n.string("notch.event.action_hint", language: language)))
    }

    private var shortTitleKey: String? {
        switch payload {
        case .battery(let notice):
            switch notice.kind {
            case .low20: "notch.battery.low_badge"
            case .critical10: "health.label.critical"
            case .chargeLimitReached: "notch.battery.limit_badge"
            case .fullyCharged: "notch.battery.full_badge"
            }
        case .network(let notice):
            switch notice.kind {
            case .connectedHotspot: "notch.network.hotspot_badge"
            case .wentOffline: "notch.network.offline_badge"
            case .restoredOnline: "notch.network.online_badge"
            }
        case .timerComplete(_, _, let isBreak):
            isBreak ? "notch.timer.break_title" : "notch.timer.title"
        case .keepAwakeReleased(let notice):
            switch notice.reason {
            case .lowBattery: "settings.notch.preview.keepAwakeLowBattery"
            case .timedCompleted, .manual: "keep_awake.title"
            case .processExited: nil
            }
        default: nil
        }
    }

    private func eventTitle(_ title: String, compact: Bool) -> some View {
        let label = Text(verbatim: title)
        let font = compact ? NotchType.caption.weight(NotchType.titleWeight(for: language)) : NotchType.calloutTitle(for: language)
        return ViewThatFits(in: .horizontal) {
            if let shortTitleKey {
                label.font(font).fixedSize()
                label.font(NotchType.micro).fixedSize()
                Text(verbatim: L10n.string(shortTitleKey, language: language))
                    .font(compact ? NotchType.micro : font)
            } else {
                label.font(font)
            }
        }
        .foregroundStyle(NotchInk.primary)
        .lineLimit(1)
        .truncationMode(.tail)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    func bottomRow(compact: Bool) -> some View {
        switch payload {
        case .timerComplete(_, let duration, let isBreak):
            HStack(spacing: 6) {
                eventTitle(accessibilityTitle, compact: compact)
                    .layoutPriority(1)

                if !compact {
                    Spacer(minLength: 4)
                    if isBreak {
                        eventActionPill(
                            L10n.format("notch.timer.focus_fmt", language: language, defaultFocusMinutes),
                            fill: SaumPalette.warning.opacity(0.16),
                            compactSymbol: "timer"
                        ) { onStartTimer?(TimeInterval(defaultFocusMinutes * 60), false) }
                    } else {
                        eventActionPill(
                            L10n.format("notch.timer.break_fmt", language: language, 5),
                            fill: SaumPalette.normal.opacity(0.16),
                            compactSymbol: "cup.and.saucer.fill"
                        ) { onStartTimer?(5 * 60, true) }
                    }

                    eventActionPill(
                        L10n.string("notch.timer.restart", language: language),
                        fill: NotchSurface.tileFill,
                        compactSymbol: "arrow.clockwise"
                    ) { onStartTimer?(duration, isBreak) }

                    eventActionPill(
                        L10n.string("notch.timer.done", language: language),
                        prominent: true,
                        fill: .white,
                        compactSymbol: "checkmark"
                    ) { onDismiss?() }
                }
            }
        case .processExited(let notice):
            HStack(spacing: 8) {
                eventTitle(accessibilityTitle, compact: compact)

                if !compact, let appPID = notice.appToActivatePID {
                    Spacer(minLength: 4)
                    eventActionPill(
                        L10n.string("notch.process_exit.open", language: language),
                        fill: SaumPalette.normal.opacity(0.16)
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
                eventTitle(titleText, compact: compact)

                if !compact,
                   case .processExited(_, _, let appPID, _) = notice.reason,
                   let pid = appPID,
                   let onActivateProcessApp {
                    Spacer(minLength: 4)
                    eventActionPill(
                        L10n.string("notch.process_exit.open", language: language),
                        fill: SaumPalette.normal.opacity(0.16)
                    ) {
                        onActivateProcessApp(pid)
                        onDismiss?()
                    }
                }
            }
        case .privacy(let notice):
            let state = privacyStateTitle(notice)
            if let device = privacyDeviceName(notice) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    eventTitle(state, compact: compact)
                        .layoutPriority(1)
                    Text(verbatim: "· \(device)")
                        .font(compact ? NotchType.micro : NotchType.caption)
                        .foregroundStyle(NotchInk.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: accessibilityTitle))
            } else {
                eventTitle(state, compact: compact)
            }
        default:
            eventTitle(accessibilityTitle, compact: compact)
        }
    }

    private func privacyDeviceName(_ notice: PrivacySensorNotice) -> String? {
        guard notice.isActive, let name = notice.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    private func privacyStateTitle(_ notice: PrivacySensorNotice) -> String {
        let key = switch (notice.kind, notice.isActive) {
        case (.camera, true): "notch.privacy.camera_active"
        case (.camera, false): "notch.privacy.camera_off"
        case (.microphone, true): "notch.privacy.mic_active"
        case (.microphone, false): "notch.privacy.mic_off"
        case (.screenRecording, true): "notch.privacy.screen_active"
        case (.screenRecording, false): "notch.privacy.screen_off"
        }
        return L10n.string(key, language: language)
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
            let base = privacyStateTitle(notice)
            if let dev = privacyDeviceName(notice) {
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
