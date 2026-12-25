import SwiftUI
import SaumCore

/// Architecture: Owns expanded footer actions that bridge user intent into the island action router.
/// Geometry invariant: Footer controls stay below the content and use the same capsule chrome as sibling actions.
/// Lifecycle invariant: Button actions are synchronous sends, so no footer task outlives the expanded surface.
/// Troubleshooting: Check action routing and reduced-motion styling before changing footer spacing.

// MARK: - Expanded Notch Footer Timer & Keep-Awake Controls

extension NotchIslandSurfaceView {
    @ViewBuilder
    var footerTimerControl: some View {
        let amber = SaumPalette.warning
        if let timer = model.activeTimer {
            let tint = timer.isBreak ? SaumPalette.normal : amber
            ViewThatFits(in: .horizontal) {
                fullTimerControls(timer, tint: tint)
                Menu {
                    Button(
                        appState.t(timer.isPaused ? "notch.timer.resume" : "notch.timer.pause"),
                        action: actions.handler(.toggleTimerPause)
                    )
                    timerAdjustments(timer)
                    Divider()
                    Button(appState.t("notch.timer.cancel"), action: actions.handler(.cancelTimer))
                } label: {
                    Text(verbatim: timer.formattedClock(at: model.clockTick))
                        .font(NotchType.captionSemibold)
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .fixedSize()
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(tint.opacity(0.16), in: Capsule())
                .accessibilityLabel(appState.t(NotchRailTool.timer.titleKey))
                .accessibilityValue(timer.formattedClock(at: model.clockTick))
            }
            .transition(footerSubBarTransition)
        } else if model.showTimerPresetBar {
            let presets = UserPreferences.sanitizedFocusTimerPresets(appState.prefs.focusTimerPresetsMinutes)
            HStack(spacing: 4) {
                ForEach(0..<presets.count, id: \.self) { index in
                    let mins = presets[index]
                    footerPresetPill(appState.f("notch.timer.preset_fmt", mins), tint: amber) {
                        actions.send(.startTimer(TimeInterval(mins * 60), false))
                    }
                }
                footerPresetCloseButton(action: actions.handler(.toggleTimerPresets))
            }
            .transition(footerSubBarTransition)
        }
    }

    private func fullTimerControls(_ timer: NotchTimerState, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: timer.isBreak ? "cup.and.saucer.fill" : "timer")
                .font(NotchType.micro)
                .foregroundStyle(tint)
            Text(verbatim: timer.formattedClock(at: model.clockTick))
                .font(NotchType.captionSemibold)
                .monospacedDigit()
                .foregroundStyle(timer.isPaused ? NotchInk.tertiary : NotchInk.primary)
                .appleNumericRoll(value: Double(Int(ceil(timer.remainingSeconds(at: model.clockTick)))))
                .lineLimit(1)
                .fixedSize()
            Button {
                actions.send(.extendTimer(5 * 60))
            } label: {
                Text(verbatim: "+5")
                    .font(NotchType.micro)
                    .monospacedDigit()
                    .foregroundStyle(NotchInk.secondary)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14))
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(NotchTactileButtonStyle())
            .help(appState.t("notch.timer.add_5m"))
            .accessibilityLabel(appState.t("notch.timer.add_5m"))

            Button {
                actions.send(.toggleTimerPause)
            } label: {
                Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                    .font(NotchType.micro)
                    .foregroundStyle(NotchInk.secondary)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
                    .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.tile, hoverColor: .white, hoverAlpha: 0.14))
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(NotchTactileButtonStyle())
            .help(appState.t(timer.isPaused ? "notch.timer.resume" : "notch.timer.pause"))

            footerCircleDismissButton(
                minHitWidth: 26,
                helpText: appState.t("notch.timer.cancel"),
                action: actions.handler(.cancelTimer)
            )
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .background {
            footerTintedPillBackground(tint: tint, borderOpacity: 0.32)
        }
        .fixedSize()
        .contextMenu { timerAdjustments(timer) }
    }

    @ViewBuilder
    private func timerAdjustments(_ timer: NotchTimerState) -> some View {
        Button(appState.f("notch.timer.adjust_plus_fmt", 1)) { actions.send(.extendTimer(60)) }
        Button(appState.f("notch.timer.adjust_plus_fmt", 5)) { actions.send(.extendTimer(5 * 60)) }
        Button(appState.f("notch.timer.adjust_plus_fmt", 10)) { actions.send(.extendTimer(10 * 60)) }
        Divider()
        Button(appState.f("notch.timer.adjust_minus_fmt", 1)) { actions.send(.extendTimer(-60)) }
            .disabled(timer.remainingSeconds(at: model.clockTick) <= 60)
    }

    @ViewBuilder
    var footerKeepAwakeControl: some View {
        let warmGold = SaumPalette.warning
        if let awake = model.keepAwakeState {
            let statusTip = "\(appState.t("keep_awake.title")) · \(awake.formattedStatusSummary(at: model.clockTick, language: appState.language))"
            let stopTip = "\(statusTip) (\(appState.t("keep_awake.stop")))"
            let label = awake.formattedCompactLabel(at: model.clockTick, language: appState.language)
            ViewThatFits(in: .horizontal) {
                if model.activeTimer == nil {
                    HStack(spacing: 5) {
                        HStack(spacing: 5) {
                            Image(systemName: "cup.and.saucer.fill")
                                .font(NotchType.micro)
                                .foregroundStyle(warmGold)
                            Text(verbatim: label)
                                .font(NotchType.captionSemibold)
                                .monospacedDigit()
                                .foregroundStyle(NotchInk.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 64)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(statusTip)
                        footerCircleDismissButton(
                            minHitWidth: 28,
                            helpText: appState.t("keep_awake.stop"),
                            action: actions.handler(.stopKeepAwake)
                        )
                        .accessibilityLabel(stopTip)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .background {
                        footerTintedPillBackground(tint: warmGold, borderOpacity: 0.34)
                    }
                    .fixedSize()
                    .help(statusTip)
                }
                if model.activeTimer == nil, case .timed = awake.mode {
                    compactKeepAwakeButton(label: label, stopTip: stopTip)
                }
                compactKeepAwakeButton(label: nil, stopTip: stopTip)
            }
            .contextMenu { keepAwakeContextMenu(for: awake) }
            .transition(footerSubBarTransition)
        } else if model.showKeepAwakePresetBar {
            HStack(spacing: 4) {
                footerPresetPill(appState.t("keep_awake.preset.short_30m"), tint: warmGold) {
                    actions.send(.startKeepAwakeTimed(30 * 60))
                }
                footerPresetPill(appState.t("keep_awake.preset.short_1h"), tint: warmGold) {
                    actions.send(.startKeepAwakeTimed(60 * 60))
                }
                footerPresetPill(appState.t("keep_awake.preset.short_indef"), tint: warmGold) {
                    actions.send(.startKeepAwakeIndefinite)
                }
                footerPresetCloseButton(action: actions.handler(.toggleKeepAwakePresets))
            }
            .transition(footerSubBarTransition)
        }
    }

    private func compactKeepAwakeButton(label: String?, stopTip: String) -> some View {
        let tint = SaumPalette.warning
        return Button(action: actions.handler(.stopKeepAwake)) {
            HStack(spacing: 4) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(NotchType.micro)
                if let label {
                    Text(verbatim: label)
                        .font(NotchType.captionSemibold.monospacedDigit())
                        .lineLimit(1)
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, label == nil ? 0 : 6)
            .frame(minWidth: 22, minHeight: 22)
            .background(tint.opacity(0.18), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.36), lineWidth: 0.5))
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .fixedSize()
        .help(stopTip)
        .accessibilityLabel(stopTip)
    }

    @ViewBuilder
    func keepAwakeContextMenu(for awake: KeepAwakeState) -> some View {
        switch awake.mode {
        case .timed, .indefinite:
            Button {
                appState.setKeepAwakePreventDisplaySleep(!appState.prefs.keepAwakePreventDisplaySleep)
            } label: {
                Label(
                    appState.t("keep_awake.prevent_display_sleep"),
                    systemImage: appState.prefs.keepAwakePreventDisplaySleep ? "checkmark.circle.fill" : "sun.max"
                )
            }
            Divider()
        case .untilProcessExits:
            EmptyView()
        }
        Button(appState.t("keep_awake.preset.30m")) { actions.send(.startKeepAwakeTimed(30 * 60)) }
        Button(appState.t("keep_awake.preset.1h")) { actions.send(.startKeepAwakeTimed(60 * 60)) }
        Button(appState.t("keep_awake.preset.2h")) { actions.send(.startKeepAwakeTimed(2 * 60 * 60)) }
        Button(appState.t("keep_awake.preset.indefinite")) { actions.send(.startKeepAwakeIndefinite) }
        Divider()
        Button(appState.t("keep_awake.stop"), action: actions.handler(.stopKeepAwake))
    }

    private func footerCircleButton(
        minHitWidth: CGFloat,
        helpText: String,
        fill: Color,
        scale: CGFloat,
        litBorder: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(NotchType.micro)
                .scaleEffect(scale)
                .foregroundStyle(NotchInk.secondary)
                .frame(width: 22, height: 22)
                .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.tile, hoverColor: .white, hoverAlpha: 0.14))
                .background(fill, in: Circle())
                .overlay {
                    if litBorder {
                        NotchTopLitBorder(
                            shape: Circle(), topOpacity: NotchSurface.controlTopRimOpacity,
                            bottomOpacity: NotchSurface.controlBottomRimOpacity
                        )
                    }
                }
                .frame(minWidth: minHitWidth, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .help(helpText)
    }

    private func footerCircleDismissButton(
        minHitWidth: CGFloat, helpText: String, action: @escaping () -> Void
    ) -> some View {
        footerCircleButton(
            minHitWidth: minHitWidth, helpText: helpText,
            fill: Color.white.opacity(0.10), scale: 0.95, action: action
        )
    }

    private func footerTintedPillBackground(tint: Color, borderOpacity: Double) -> some View {
        Capsule()
            .fill(tint.opacity(0.16))
            .overlay(Capsule().strokeBorder(tint.opacity(borderOpacity), lineWidth: 0.5))
            .frame(height: 26)
    }

    func footerPresetPill(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(NotchType.captionSemibold)
                .monospacedDigit()
                .foregroundStyle(NotchInk.primary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    ZStack {
                        Capsule().fill(tint.opacity(0.18))
                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                    }
                )
                .clipShape(Capsule())
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle())
    }

    func footerPresetCloseButton(action: @escaping () -> Void) -> some View {
        footerCircleButton(
            minHitWidth: 28, helpText: "",
            fill: NotchSurface.controlFill, scale: 0.95, litBorder: true, action: action
        )
    }
}
