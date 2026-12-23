import SwiftUI
import SaumCore

extension SettingsView {
    // MARK: - Menu Bar Items & Overflow Shelf

    @ViewBuilder
    var menuBarFormSections: some View {
        Section {
            alignedSwitchRow(
                state.t("settings.menubar.dot_only"),
                isOn: reduceMotion
                    ? $state.prefs.menuBarDotOnly
                    : $state.prefs.menuBarDotOnly.animation(SaumMotion.smooth)
            )
            .settingsAnchor("settings.menubar.dot_only")

            if !state.prefs.menuBarDotOnly {
                alignedColumnToggle(state.t("settings.menubar.cpu"), icon: metricIcon(.cpu), isOn: $state.prefs.showMenuBarCPU)
                    .settingsAnchor("settings.menubar.cpu")
                alignedColumnToggle(state.t("settings.menubar.memory"), icon: metricIcon(.memory), isOn: $state.prefs.showMenuBarMemory)
                    .settingsAnchor("settings.menubar.memory")
                alignedColumnToggle(state.t("settings.menubar.gpu"), icon: metricIcon(.gpu), isOn: $state.prefs.showMenuBarGPU)
                    .settingsAnchor("settings.menubar.gpu")
                alignedColumnToggle(state.t("settings.menubar.battery"), icon: metricIcon(.battery), isOn: $state.prefs.showMenuBarBattery)
                    .settingsAnchor("settings.menubar.battery")
                alignedColumnToggle(state.t("settings.menubar.power"), icon: metricIcon(.power), isOn: $state.prefs.showMenuBarPowerWatts)
                    .settingsAnchor("settings.menubar.power")
                alignedColumnToggle(state.t("settings.menubar.temp"), icon: metricIcon(.temp), isOn: $state.prefs.showMenuBarTemp)
                    .settingsAnchor("settings.menubar.temp")
                alignedColumnToggle(state.t("settings.menubar.fan"), icon: metricIcon(.fan), isOn: $state.prefs.showMenuBarFanRPM)
                    .settingsAnchor("settings.menubar.fan")
                alignedColumnToggle(state.t("settings.menubar.network"), icon: metricIcon(.network), isOn: $state.prefs.showMenuBarNetwork)
                    .settingsAnchor("settings.menubar.network")
            }
        } header: {
            Text(state.t("settings.section.menubar")).settingsAnchor("settings.section.menubar")
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarDotOnly)

        Section {
            Picker(state.t("settings.section.shelf"), selection: $state.prefs.menuBarShelfMode) {
                Text(state.t("settings.shelf.mode.off")).tag(MenuBarShelfMode.off)
                Text(state.t("settings.shelf.mode.yield")).tag(MenuBarShelfMode.yieldSpace)
                Text(state.t("settings.shelf.mode.bartender")).tag(MenuBarShelfMode.bartenderBar)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .settingsAnchor("settings.section.shelf")

            if state.prefs.menuBarShelfMode != .off {
                let isOverflowBar = state.prefs.menuBarShelfMode == .bartenderBar
                let timerLabel = state.t(isOverflowBar ? "settings.shelf.auto_hide" : "settings.shelf.auto_restore")
                Picker(timerLabel, selection: isOverflowBar ? $state.prefs.menuBarOverflowIdleSeconds : $state.prefs.menuBarYieldAutoRestoreSeconds) {
                    Text(state.t("settings.shelf.restore.5s")).tag(5.0)
                    Text(state.t("settings.shelf.restore.8s")).tag(8.0)
                    Text(state.t("settings.shelf.restore.15s")).tag(15.0)
                    Text(state.t("settings.shelf.restore.manual")).tag(0.0)
                }
                .pickerStyle(.menu)

                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(state.t("settings.shelf.layout_style")) {
                        Picker(state.t("settings.shelf.layout_style"), selection: $state.prefs.menuBarLayoutStyle) {
                            Text(state.t("settings.shelf.style.append")).tag(MenuBarLayoutStyle.append)
                            Text(state.t("settings.shelf.style.clean")).tag(MenuBarLayoutStyle.cleanMinimal)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    Text(state.t(state.prefs.menuBarLayoutStyle == .cleanMinimal
                        ? "settings.shelf.style.desc.clean"
                        : "settings.shelf.style.desc.append"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if state.prefs.menuBarLayoutStyle == .cleanMinimal {
                    HStack(spacing: 8) {
                        Image(systemName: state.hideBarrierPlacedSafely ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(state.hideBarrierPlacedSafely ? SaumPalette.normal : SaumPalette.warning)
                        Text(state.t(state.hideBarrierPlacedSafely ? "settings.shelf.clean_ready" : "settings.shelf.clean_needs_align"))
                            .font(.subheadline)
                            .foregroundStyle(state.hideBarrierPlacedSafely ? AnyShapeStyle(.secondary) : AnyShapeStyle(SaumPalette.warning))
                        Spacer(minLength: 4)
                        Button(state.t("settings.shelf.realign")) {
                            state.onRealignCleanMenuBar?()
                        }
                    }
                } else {
                    alignedSwitchRow(
                        state.t("settings.shelf.hide_barrier"),
                        subtitle: state.t("settings.shelf.hide_barrier.subtitle"),
                        isOn: $state.prefs.menuBarUseHideBarrier
                    )
                    .help(state.t("settings.shelf.hide_barrier.help"))

                    if state.prefs.menuBarUseHideBarrier {
                        Label(
                            state.t(state.hideBarrierPlacedSafely ? "settings.shelf.barrier_ready" : "settings.shelf.barrier_place_hint"),
                            systemImage: state.hideBarrierPlacedSafely ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.subheadline)
                        .foregroundStyle(state.hideBarrierPlacedSafely ? AnyShapeStyle(.secondary) : AnyShapeStyle(SaumPalette.warning))
                    }
                }

                if state.prefs.menuBarShelfMode != .bartenderBar {
                    Button(state.t(state.isYieldingMenuBarSpace ? "settings.shelf.restore_now" : "settings.shelf.test_yield")) {
                        state.onToggleYieldSpace?()
                    }
                }
            }
        } header: {
            HStack {
                Text(state.t("settings.section.shelf"))
                if state.prefs.menuBarShelfMode != .off {
                    Spacer()
                    Text(state.t("settings.shelf.trigger_badge"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text(shelfModeDescription)
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarShelfMode)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarLayoutStyle)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarUseHideBarrier)

        if state.prefs.menuBarShelfMode == .bartenderBar {
            Section(state.t("settings.shelf.subsection.permissions")) {
                if state.prefs.menuBarLayoutStyle == .append {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(state.f("settings.shelf.right_zone_fmt", Int(state.prefs.menuBarOverflowRightZonePt.rounded())))
                                .monospacedDigit()
                            Spacer()
                            if let detected = state.detectedRightSafeZonePt {
                                Text(state.f("settings.shelf.notch_ref_fmt", Int(detected.rounded())))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Button(state.t("settings.shelf.auto_fit")) {
                                state.onAutoFitRightZone?()
                            }
                            .controlSize(.small)
                        }

                        Slider(value: $state.prefs.menuBarOverflowRightZonePt, in: 360...1100, step: 10)

                        Text(state.t("settings.shelf.right_zone.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                capabilityPermissionRow(
                    title: state.t("settings.shelf.perm.screen"),
                    subtitle: state.t("settings.shelf.perm.screen.subtitle"),
                    granted: state.hasScreenRecordingPermission,
                    action: { state.onRequestScreenRecordingPermission?() }
                )
                capabilityPermissionRow(
                    title: state.t("settings.shelf.perm.accessibility"),
                    subtitle: state.t("settings.shelf.perm.accessibility.subtitle"),
                    granted: state.hasAccessibilityPermission,
                    action: { state.onRequestAccessibilityPermission?() }
                )

                HStack(spacing: 8) {
                    Button(state.t("settings.shelf.preview_bar")) {
                        state.onPreviewOverflowBar?()
                    }
                    Button(state.t("settings.shelf.test_yield")) {
                        state.onToggleYieldSpace?()
                    }
                    Spacer()
                    Button {
                        state.onRefreshOverflowPermissions?()
                    } label: {
                        Label(state.t("settings.shelf.refresh_perms"), systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }

    private var shelfModeDescription: String {
        switch state.prefs.menuBarShelfMode {
        case .off:
            return state.t("settings.shelf.desc.off")
        case .yieldSpace:
            return state.t("settings.shelf.desc.yield")
        case .bartenderBar:
            return state.t("settings.shelf.desc.bartender")
        }
    }
}
