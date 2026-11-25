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
                    menuBarCard
                    tabsCard
                    overviewCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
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
