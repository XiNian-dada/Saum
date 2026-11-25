import SwiftUI
import SysPulseCore

struct SettingsView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.t("settings.title"))
                    .font(.system(size: 14.5, weight: .semibold))
                Spacer()
                Button(state.t("settings.done")) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        state.showSettings = false
                    }
                }
                .sysPulseGlassButton(prominent: true)
                .controlSize(.regular)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            ScrollView {
                VStack(spacing: 14) {
                    generalCard
                    if state.totalSavedSuppressionRulesCount > 0 {
                        suppressedAlertsCard
                    }
                    notchIslandCard
                    menuBarCard
                    menuBarShelfCard
                    tabsCard
                    overviewCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .onAppear {
            state.onRefreshOverflowPermissions?()
            state.onRefreshNotchStatus?()
        }
    }

    private var generalCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("settings.section.general"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                HStack {
                    Text(state.t("settings.language"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $state.language) {
                        Text(state.t("settings.language.system")).tag(AppLanguage.system)
                        Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                        Text(state.t("settings.language.en")).tag(AppLanguage.en)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 225)
                }

                Toggle(isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                )) {
                    Text(state.t("settings.launch_at_login"))
                        .font(.system(size: 12.5))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: Binding(
                    get: { state.prefs.notificationsEnabled },
                    set: { state.setNotificationsEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.t("settings.notifications"))
                            .font(.system(size: 12.5))
                        Text(state.t("settings.notifications.subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                HStack {
                    Text(state.t("settings.runaway_threshold"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $state.prefs.runawayThresholdSeconds) {
                        Text("60s").tag(TimeInterval(60))
                        Text("180s").tag(TimeInterval(180))
                        Text("600s").tag(TimeInterval(600))
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }

                HStack {
                    Text(state.t("settings.disk_write_threshold"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $state.prefs.highDiskWriteAlertMBPerSec) {
                        Text("80 MB/s").tag(80.0)
                        Text("120 MB/s").tag(120.0)
                        Text("250 MB/s").tag(250.0)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }

                HStack {
                    Text(state.t("settings.energy_threshold"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $state.prefs.highEnergyThreshold) {
                        Text(state.t("battery.energy.threshold.short.low")).tag(HighEnergyThreshold.low)
                        Text(state.t("battery.energy.threshold.short.medium")).tag(HighEnergyThreshold.medium)
                        Text(state.t("battery.energy.threshold.short.high")).tag(HighEnergyThreshold.high)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }

                Toggle(isOn: $state.prefs.includeSystemInHighEnergy) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.t("settings.energy_include_system"))
                            .font(.system(size: 12.5))
                        Text(state.t("settings.energy_include_system.subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }

    private var suppressedAlertsCard: some View {
        let now = Date()
        let activeSnoozes = state.prefs.snoozedAnomalyUntil
            .filter { $0.value > now }
            .sorted { $0.key < $1.key }
        let mutedKeys = state.prefs.mutedAnomalyKeys

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("settings.section.suppressed_alerts"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Button(state.t("alerts.restore_all")) {
                        state.restoreAllSuppressedAnomalies()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }

                VStack(spacing: 6) {
                    ForEach(mutedKeys, id: \.self) { key in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(readableLabel(forMuteKey: key))
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(state.t("alerts.muted_permanently"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.readableSecondary)
                            }
                            Spacer()
                            Button(state.t("alerts.restore")) {
                                state.unmuteAnomalyKey(key)
                            }
                            .compactPillButton(.neutral)
                        }
                    }

                    ForEach(activeSnoozes, id: \.key) { entry in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(readableLabel(forMuteKey: entry.key))
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(state.f("alerts.snoozed_remaining_fmt", SysPulseFormat.duration(entry.value.timeIntervalSince(now), language: state.language)))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.readableSecondary)
                            }
                            Spacer()
                            Button(state.t("alerts.restore")) {
                                state.unmuteAnomalyKey(entry.key)
                            }
                            .compactPillButton(.neutral)
                        }
                    }
                }
            }
        }
    }

    private func readableLabel(forMuteKey key: String) -> String {
        if let active = state.suppressedAnomalies.first(where: { $0.muteKey == key }) {
            return active.title
        }
        if key == AnomalyEngine.memoryMuteKey {
            return state.t("anomaly.mem.warn.title")
        }
        if key == AnomalyEngine.diskSpaceMuteKey {
            return state.t("anomaly.disk.warn.title")
        }
        if key == AnomalyEngine.diskWriteMuteKey {
            return state.t("anomaly.disk_write.title")
        }
        if key.hasPrefix("port:") {
            return state.f("alerts.rule.port_fmt", String(key.dropFirst("port:".count)))
        }
        if key.hasPrefix("startup:") {
            return state.f("alerts.rule.startup_fmt", String(key.dropFirst("startup:".count)))
        }
        if key.hasPrefix("cpu:") {
            return state.f("alerts.rule.cpu_fmt", String(key.dropFirst("cpu:".count)))
        }
        if key.hasPrefix("log:") {
            return state.f("alerts.rule.log_fmt", String(key.dropFirst("log:".count)))
        }
        return key
    }

    private var notchIslandCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("settings.section.notch"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                if state.isAtollRunning {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        Text(state.t("settings.notch.atoll_conflict"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9)
                    .background(Color.orange.opacity(0.11))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if !state.hasHardwareNotchScreen {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "macbook")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .padding(.top, 1)
                        Text(state.t("settings.notch.no_hardware_notch"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9)
                    .background(Color.primary.opacity(0.055))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Toggle(isOn: $state.prefs.notchIslandEnabled.animation(SysPulseMotion.smooth)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.t("settings.notch.enable"))
                            .font(.system(size: 12.5))
                        Text(state.t("settings.notch.enable.subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                if state.prefs.notchIslandEnabled {
                    VStack(alignment: .leading, spacing: 10) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)

                        let cols = [GridItem(.flexible()), GridItem(.flexible())]
                        LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                            settingToggle(state.t("settings.notch.hover_expand"), isOn: $state.prefs.notchHoverToExpand)
                            settingToggle(state.t("settings.notch.focus_prompts"), isOn: $state.prefs.notchShowFocusPrompts)
                            settingToggle(state.t("settings.notch.calendar"), isOn: $state.prefs.notchShowCalendar)
                            settingToggle(state.t("settings.notch.system_pulse"), isOn: $state.prefs.notchShowSystemPulse)
                        }

                        VStack(spacing: 6) {
                            if state.prefs.notchShowCalendar {
                                permissionStatusRow(
                                    title: state.t("settings.notch.perm.calendar"),
                                    granted: state.calendarAccessStatus == .authorized,
                                    action: { state.onRequestCalendarAccess?() }
                                )
                            }
                            if state.prefs.notchShowFocusPrompts {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(state.hasDetailedFocusAccess ? Color.green : Color.blue)
                                        .frame(width: 6, height: 6)
                                    Text(state.t("settings.notch.perm.focus_detail"))
                                        .font(.system(size: 12))
                                    Spacer()
                                    if state.hasDetailedFocusAccess {
                                        StatusBadge(text: state.t("settings.shelf.perm.granted"), color: .green)
                                    } else {
                                        Button(state.t("settings.notch.perm.focus_basic")) {
                                            SystemActions.openFullDiskAccessSettings()
                                        }
                                        .compactPillButton(.neutral)
                                    }
                                }
                            }
                        }
                        .padding(9)
                        .background(Color.primary.opacity(0.045))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        HStack(spacing: 6) {
                            Button(state.t("settings.notch.preview_expand")) {
                                state.onPreviewNotchExpand?()
                            }
                            .compactPillButton(.prominent)
                            .disabled(!state.hasHardwareNotchScreen)

                            Button(state.t("settings.notch.preview_focus")) {
                                state.onPreviewNotchFocusHUD?()
                            }
                            .compactPillButton(.neutral)
                            .disabled(!state.hasHardwareNotchScreen)

                            Button(state.t("settings.notch.preview_schedule")) {
                                state.onPreviewNotchSchedulePeek?()
                            }
                            .compactPillButton(.neutral)
                            .disabled(!state.hasHardwareNotchScreen)

                            Spacer()

                            Button {
                                state.onRefreshNotchStatus?()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .compactPillButton(.neutral)
                            .help(state.t("settings.shelf.refresh_perms"))
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(SysPulseMotion.smooth, value: state.prefs.notchIslandEnabled)
    }

    private var menuBarCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("settings.section.menubar"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                settingToggle(
                    state.t("settings.menubar.dot_only"),
                    isOn: $state.prefs.menuBarDotOnly.animation(SysPulseMotion.smooth)
                )

                if !state.prefs.menuBarDotOnly {
                    VStack(alignment: .leading, spacing: 10) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)

                        let cols = [GridItem(.flexible()), GridItem(.flexible())]
                        LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                            settingToggle(state.t("settings.menubar.cpu"), isOn: $state.prefs.showMenuBarCPU)
                            settingToggle(state.t("settings.menubar.memory"), isOn: $state.prefs.showMenuBarMemory)
                            settingToggle(state.t("settings.menubar.battery"), isOn: $state.prefs.showMenuBarBattery)
                            settingToggle(state.t("settings.menubar.power"), isOn: $state.prefs.showMenuBarPowerWatts)
                            settingToggle(state.t("settings.menubar.temp"), isOn: $state.prefs.showMenuBarTemp)
                            settingToggle(state.t("settings.menubar.fan"), isOn: $state.prefs.showMenuBarFanRPM)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(SysPulseMotion.smooth, value: state.prefs.menuBarDotOnly)
    }

    private var menuBarShelfCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(state.t("settings.section.shelf"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if state.prefs.menuBarShelfMode != .off {
                        Text(state.t("settings.shelf.trigger_badge"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                    }
                }

                Picker("", selection: $state.prefs.menuBarShelfMode) {
                    Text(state.t("settings.shelf.mode.off")).tag(MenuBarShelfMode.off)
                    Text(state.t("settings.shelf.mode.yield")).tag(MenuBarShelfMode.yieldSpace)
                    Text(state.t("settings.shelf.mode.bartender")).tag(MenuBarShelfMode.bartenderBar)
                }
                .pickerStyle(.segmented)

                Text(shelfModeDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if state.prefs.menuBarShelfMode != .off {
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(height: 0.7)

                    if state.prefs.menuBarShelfMode == .yieldSpace {
                        HStack {
                            Text(state.t("settings.shelf.auto_restore"))
                                .font(.system(size: 12.5))
                            Spacer()
                            Picker("", selection: $state.prefs.menuBarYieldAutoRestoreSeconds) {
                                Text(state.t("settings.shelf.restore.5s")).tag(5.0)
                                Text(state.t("settings.shelf.restore.8s")).tag(8.0)
                                Text(state.t("settings.shelf.restore.15s")).tag(15.0)
                                Text(state.t("settings.shelf.restore.manual")).tag(0.0)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 215)
                        }
                    }

                    Toggle(isOn: $state.prefs.menuBarUseHideBarrier) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.t("settings.shelf.hide_barrier"))
                                .font(.system(size: 12.5))
                            Text(state.t("settings.shelf.hide_barrier.subtitle"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.readableSecondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if state.prefs.menuBarUseHideBarrier {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(state.hideBarrierPlacedSafely ? Color.green : Color.orange)
                                .frame(width: 6, height: 6)
                            Text(state.t(state.hideBarrierPlacedSafely ? "settings.shelf.barrier_ready" : "settings.shelf.barrier_place_hint"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(state.hideBarrierPlacedSafely ? Color.readableSecondary : .orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }

                    if state.prefs.menuBarShelfMode == .bartenderBar {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)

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

                        VStack(spacing: 6) {
                            permissionStatusRow(
                                title: state.t("settings.shelf.perm.screen"),
                                granted: state.hasScreenRecordingPermission,
                                action: { state.onRequestScreenRecordingPermission?() }
                            )
                            permissionStatusRow(
                                title: state.t("settings.shelf.perm.accessibility"),
                                granted: state.hasAccessibilityPermission,
                                action: { state.onRequestAccessibilityPermission?() }
                            )
                        }
                        .padding(9)
                        .background(Color.primary.opacity(0.045))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        HStack(spacing: 8) {
                            Button(state.t("settings.shelf.preview_bar")) {
                                state.onPreviewOverflowBar?()
                            }
                            .compactPillButton(.prominent)

                            Button(state.t("settings.shelf.test_yield")) {
                                state.onToggleYieldSpace?()
                            }
                            .compactPillButton(.neutral)

                            Spacer()

                            Button {
                                state.onRefreshOverflowPermissions?()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .compactPillButton(.neutral)
                            .help(state.t("settings.shelf.refresh_perms"))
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
        .animation(SysPulseMotion.smooth, value: state.prefs.menuBarShelfMode)
        .animation(SysPulseMotion.smooth, value: state.prefs.menuBarUseHideBarrier)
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

    private func permissionStatusRow(title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(granted ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 12))
            Spacer()
            if granted {
                StatusBadge(text: state.t("settings.shelf.perm.granted"), color: .green)
            } else {
                Button(state.t("settings.shelf.perm.authorize"), action: action)
                    .compactPillButton(.neutral)
            }
        }
    }

    private var tabsCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("settings.section.tabs"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                let cols = [GridItem(.flexible()), GridItem(.flexible())]
                LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                    settingToggle(state.t("settings.tabs.processes"), isOn: $state.prefs.showProcessesTab)
                    settingToggle(state.t("settings.tabs.battery"), isOn: $state.prefs.showBatteryTab)
                    settingToggle(state.t("settings.tabs.fans"), isOn: $state.prefs.showFansTab)
                    settingToggle(state.t("settings.tabs.startup"), isOn: $state.prefs.showStartupTab)
                    settingToggle(state.t("settings.tabs.ports"), isOn: $state.prefs.showPortsTab)
                }
            }
        }
    }

    private var overviewCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.t("settings.section.overview"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)

                let cols = [GridItem(.flexible()), GridItem(.flexible())]
                LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                    settingToggle(state.t("settings.overview.cpu"), isOn: $state.prefs.showOverviewCPU)
                    settingToggle(state.t("settings.overview.memory"), isOn: $state.prefs.showOverviewMemory)
                    settingToggle(state.t("settings.overview.disk"), isOn: $state.prefs.showOverviewDisk)
                    settingToggle(state.t("settings.overview.battery"), isOn: $state.prefs.showOverviewBattery)
                    settingToggle(state.t("settings.overview.net_fans"), isOn: $state.prefs.showOverviewNetFans)
                    settingToggle(state.t("settings.overview.top_groups"), isOn: $state.prefs.showOverviewTopGroups)
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.7)

                settingToggle(state.t("settings.overview.sparklines"), isOn: $state.prefs.showOverviewSparklines)
                settingToggle(state.t("settings.overview.caches"), isOn: $state.prefs.showCacheScannerInPorts)
            }
        }
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12.5))
    }
}
