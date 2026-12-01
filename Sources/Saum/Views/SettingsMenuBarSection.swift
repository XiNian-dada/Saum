import SwiftUI
import SaumCore

extension SettingsView {
    // MARK: - Menu Bar Items

    var menuBarCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.section.menubar"), symbol: "menubar.rectangle")

                alignedSwitchRow(
                    state.t("settings.menubar.dot_only"),
                    isOn: reduceMotion
                        ? $state.prefs.menuBarDotOnly
                        : $state.prefs.menuBarDotOnly.animation(SaumMotion.smooth)
                )

                if !state.prefs.menuBarDotOnly {
                    VStack(alignment: .leading, spacing: 10) {
                        rowDivider

                        let cols = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
                        LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                            alignedColumnToggle(state.t("settings.menubar.cpu"), icon: metricIcon(.cpu), isOn: $state.prefs.showMenuBarCPU)
                            alignedColumnToggle(state.t("settings.menubar.memory"), icon: metricIcon(.memory), isOn: $state.prefs.showMenuBarMemory)
                            alignedColumnToggle(state.t("settings.menubar.gpu"), icon: metricIcon(.gpu), isOn: $state.prefs.showMenuBarGPU)
                            alignedColumnToggle(state.t("settings.menubar.battery"), icon: metricIcon(.battery), isOn: $state.prefs.showMenuBarBattery)
                            alignedColumnToggle(state.t("settings.menubar.power"), icon: metricIcon(.power), isOn: $state.prefs.showMenuBarPowerWatts)
                            alignedColumnToggle(state.t("settings.menubar.temp"), icon: metricIcon(.temp), isOn: $state.prefs.showMenuBarTemp)
                            alignedColumnToggle(state.t("settings.menubar.fan"), icon: metricIcon(.fan), isOn: $state.prefs.showMenuBarFanRPM)
                            alignedColumnToggle(state.t("settings.menubar.network"), icon: metricIcon(.network), isOn: $state.prefs.showMenuBarNetwork)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarDotOnly)
    }

    // MARK: - Menu Bar Shelf

    var menuBarShelfCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sectionHeader(state.t("settings.section.shelf"), symbol: "rectangle.dock")
                    Spacer()
                    if state.prefs.menuBarShelfMode != .off {
                        Text(state.t("settings.shelf.trigger_badge"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                    }
                }

                Picker(state.t("settings.section.shelf"), selection: $state.prefs.menuBarShelfMode) {
                    Text(state.t("settings.shelf.mode.off")).tag(MenuBarShelfMode.off)
                    Text(state.t("settings.shelf.mode.yield")).tag(MenuBarShelfMode.yieldSpace)
                    Text(state.t("settings.shelf.mode.bartender")).tag(MenuBarShelfMode.bartenderBar)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                Text(shelfModeDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if state.prefs.menuBarShelfMode != .off {
                    rowDivider
                    subsectionLabel(state.t("settings.shelf.subsection.behavior"))

                    let isOverflowBar = state.prefs.menuBarShelfMode == .bartenderBar
                    let timerLabel = state.t(isOverflowBar ? "settings.shelf.auto_hide" : "settings.shelf.auto_restore")
                    HStack(spacing: 8) {
                        Text(timerLabel)
                            .font(.system(size: 12.5))
                        Spacer(minLength: 8)
                        Picker(timerLabel, selection: isOverflowBar ? $state.prefs.menuBarOverflowIdleSeconds : $state.prefs.menuBarYieldAutoRestoreSeconds) {
                            Text(state.t("settings.shelf.restore.5s")).tag(5.0)
                            Text(state.t("settings.shelf.restore.8s")).tag(8.0)
                            Text(state.t("settings.shelf.restore.15s")).tag(15.0)
                            Text(state.t("settings.shelf.restore.manual")).tag(0.0)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(state.t("settings.shelf.layout_style"))
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer(minLength: 8)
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
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if state.prefs.menuBarLayoutStyle == .cleanMinimal {
                        HStack(spacing: 8) {
                            Image(systemName: state.hideBarrierPlacedSafely ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(state.hideBarrierPlacedSafely ? Color.green : Color.orange)
                            Text(state.t(state.hideBarrierPlacedSafely ? "settings.shelf.clean_ready" : "settings.shelf.clean_needs_align"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(state.hideBarrierPlacedSafely ? Color.readableSecondary : .orange)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button(state.t("settings.shelf.realign")) {
                                state.onRealignCleanMenuBar?()
                            }
                            .compactPillButton(.neutral)
                        }
                        .padding(9)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    } else {
                        alignedSwitchRow(
                            state.t("settings.shelf.hide_barrier"),
                            subtitle: state.t("settings.shelf.hide_barrier.subtitle"),
                            isOn: $state.prefs.menuBarUseHideBarrier
                        )
                        .help(state.t("settings.shelf.hide_barrier.help"))

                        if state.prefs.menuBarUseHideBarrier {
                            HStack(spacing: 6) {
                                Image(systemName: state.hideBarrierPlacedSafely ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(state.hideBarrierPlacedSafely ? Color.green : Color.orange)
                                Text(state.t(state.hideBarrierPlacedSafely ? "settings.shelf.barrier_ready" : "settings.shelf.barrier_place_hint"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(state.hideBarrierPlacedSafely ? Color.readableSecondary : .orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if state.prefs.menuBarShelfMode == .bartenderBar {
                        rowDivider
                        subsectionLabel(state.t("settings.shelf.subsection.permissions"))

                        if state.prefs.menuBarLayoutStyle == .append {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(state.f("settings.shelf.right_zone_fmt", Int(state.prefs.menuBarOverflowRightZonePt.rounded())))
                                        .font(.system(size: 12.5, weight: .medium))
                                        .monospacedDigit()
                                    Spacer()
                                    if let detected = state.detectedRightSafeZonePt {
                                        Text(state.f("settings.shelf.notch_ref_fmt", Int(detected.rounded())))
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.readableSecondary)
                                            .monospacedDigit()
                                    }
                                    Button(state.t("settings.shelf.auto_fit")) {
                                        state.onAutoFitRightZone?()
                                    }
                                    .compactPillButton(.neutral)
                                }

                                Slider(
                                    value: $state.prefs.menuBarOverflowRightZonePt,
                                    in: 360...1100,
                                    step: 10
                                )
                                .controlSize(.small)

                                Text(state.t("settings.shelf.right_zone.subtitle"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.readableSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        VStack(spacing: 8) {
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
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        HStack(spacing: 8) {
                            Button(state.t("settings.shelf.preview_bar")) {
                                state.onPreviewOverflowBar?()
                            }
                            .compactPillButton(.neutral)

                            Button(state.t("settings.shelf.test_yield")) {
                                state.onToggleYieldSpace?()
                            }
                            .compactPillButton(.neutral)

                            Spacer()

                            Button {
                                state.onRefreshOverflowPermissions?()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 10.5))
                                    Text(state.t("settings.shelf.refresh_perms"))
                                }
                            }
                            .compactPillButton(.neutral)
                        }
                    } else {
                        HStack {
                            Button(state.t(state.isYieldingMenuBarSpace ? "settings.shelf.restore_now" : "settings.shelf.test_yield")) {
                                state.onToggleYieldSpace?()
                            }
                            .compactPillButton(.neutral)
                            Spacer()
                        }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarShelfMode)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarLayoutStyle)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.menuBarUseHideBarrier)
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
