import SwiftUI
import SaumCore

struct SettingsView: View {
    @Bindable var state: AppState
    @Environment(\.displayScale) var displayScale
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var weatherCityQuery = ""
    @State var weatherCityResults: [SavedWeatherCity] = []
    @State var isSearchingWeatherCity = false
    @State var weatherSearchNoResults = false
    @State var weatherSearchTask: Task<Void, Never>?
    @State var isNotchPreviewExpanded = false
    @State private var sectionSlideDirection: CGFloat = 1

    private func sectionOrder(_ section: AppState.SettingsSection) -> Int {
        switch section {
        case .general: return 0
        case .monitoring: return 1
        case .menuBar: return 2
        case .appearance: return 3
        case .notch: return 4
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(state.t("settings.title"))
                    .font(.system(size: 14.5, weight: .semibold))
                Spacer()
                Button(state.t("settings.done")) {
                    if reduceMotion {
                        state.showSettings = false
                    } else {
                        withAnimation(SaumMotion.panel) {
                            state.showSettings = false
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            Picker(
                state.t("settings.title"),
                selection: reduceMotion
                    ? $state.selectedSettingsSection
                    : $state.selectedSettingsSection.animation(SaumMotion.panel)
            ) {
                Text(state.t("settings.group.general")).tag(AppState.SettingsSection.general)
                Text(state.t("settings.group.monitoring")).tag(AppState.SettingsSection.monitoring)
                Text(state.t("settings.group.menubar")).tag(AppState.SettingsSection.menuBar)
                Text(state.t("settings.group.appearance")).tag(AppState.SettingsSection.appearance)
                Text(state.t("settings.group.notch")).tag(AppState.SettingsSection.notch)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 10)

            let sectionTransition: AnyTransition = reduceMotion
                ? .opacity
                : .asymmetric(
                    insertion: .opacity
                        .combined(with: .offset(x: sectionSlideDirection * 14))
                        .combined(with: .scale(scale: 0.985)),
                    removal: .opacity
                        .combined(with: .offset(x: -sectionSlideDirection * 10))
                        .combined(with: .scale(scale: 0.99))
                        .animation(.easeOut(duration: 0.14))
                )

            ScrollView {
                VStack(spacing: 14) {
                    switch state.selectedSettingsSection {
                    case .general:
                        generalCard
                        profilesCard
                        hotkeysCard
                    case .monitoring:
                        alertsCard
                        if state.totalSavedSuppressionRulesCount > 0 {
                            suppressedAlertsCard
                        }
                        energyCard
                        interfaceDisplayCard
                    case .menuBar:
                        menuBarCard
                        menuBarShelfCard
                    case .appearance:
                        MenuBarAppearanceView(state: state)
                    case .notch:
                        notchCoreCard
                        if state.prefs.notchIslandEnabled {
                            notchEventsCard
                            notchMusicCard
                            notchWeatherCard
                            notchNotificationsCard
                            if hasVisibleNotchPermissions {
                                notchPermissionsCard
                            }
                        }
                        notchPreviewCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .id(state.selectedSettingsSection)
            .transition(sectionTransition)
            .clipped()
            .animation(reduceMotion ? nil : SaumMotion.panel, value: state.selectedSettingsSection)
            .onChange(of: state.selectedSettingsSection) { oldVal, newVal in
                sectionSlideDirection = sectionOrder(newVal) >= sectionOrder(oldVal) ? 1 : -1
            }
        }
        .onAppear {
            state.onRefreshOverflowPermissions?()
            state.onRefreshNotchStatus?()
        }
        .task { await state.refreshNotificationAuthorization() }
    }

    // MARK: - General

    private var generalCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.section.general"), symbol: "gearshape")

                HStack(spacing: 8) {
                    Text(state.t("settings.language"))
                        .font(.system(size: 12.5))
                    Spacer(minLength: 8)
                    Picker(state.t("settings.language"), selection: $state.language) {
                        Text(state.t("settings.language.system")).tag(AppLanguage.system)
                        Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                        Text(state.t("settings.language.en")).tag(AppLanguage.en)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }

                alignedSwitchRow(
                    state.t("settings.launch_at_login"),
                    isOn: Binding(
                        get: { state.launchAtLogin },
                        set: { state.setLaunchAtLogin($0) }
                    )
                )
                if let message = state.launchAtLoginMessage {
                    Text(message).font(.system(size: 11.5)).foregroundStyle(Color.orange)
                }

                Divider()

                HStack(spacing: 8) {
                    Text(state.t("settings.general.onboarding"))
                        .font(.system(size: 12.5))
                    Spacer(minLength: 8)
                    Button {
                        state.onShowOnboarding?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5))
                            Text(state.t("settings.general.replay_onboarding"))
                        }
                    }
                    .compactPillButton(.neutral)
                }
            }
        }
    }

    // MARK: - Power & Thermal Profiles

    private var profilesCard: some View {
        let active = state.activeSystemProfile
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.section.profiles"), symbol: "gauge.with.dots.needle.67percent")
                Text(state.t("settings.profiles.subtitle"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(SystemProfile.allCases) { profile in
                        let isSelected = (active == profile)
                        Button {
                            state.applySystemProfile(profile)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: profile.symbolName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.readableSecondary)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(state.t(profile.titleKey))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(state.t(profile.subtitleKey))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Color.readableSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(isSelected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.04))
                                    HoverHighlightBackdrop(cornerRadius: 9, hoverAlpha: 0.065)
                                }
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 0.8)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(Rectangle())
                            .animation(reduceMotion ? nil : SaumMotion.snappy, value: isSelected)
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.96))
                    }
                }
            }
        }
    }

    // MARK: - Zero-Permission Global Hotkeys

    private var hotkeysCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.section.hotkeys"), symbol: "keyboard")

                alignedSwitchRow(
                    state.t("settings.hotkeys.enable"),
                    subtitle: state.t("settings.hotkeys.subtitle"),
                    isOn: reduceMotion
                        ? $state.prefs.globalHotkeysEnabled
                        : $state.prefs.globalHotkeysEnabled.animation(SaumMotion.smooth)
                )

                if state.prefs.globalHotkeysEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        rowDivider
                        hotkeyRow(.togglePopover, isOn: $state.prefs.hotkeyTogglePopover)
                        hotkeyRow(.toggleOverflowShelf, isOn: $state.prefs.hotkeyToggleShelf)
                        hotkeyRow(.toggleFocusTimer, isOn: $state.prefs.hotkeyToggleFocusTimer)
                        hotkeyRow(.toggleCollapsedLyrics, isOn: $state.prefs.hotkeyToggleCollapsedLyrics)
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.globalHotkeysEnabled)
    }

    private func hotkeyRow(_ action: GlobalHotkeyAction, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 8) {
                Text(state.t(action.titleKey))
                    .font(.system(size: 12))
                Spacer(minLength: 8)
                Text(verbatim: action.shortcutBadge)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.readableSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    // MARK: - Alerts & Notifications

    private var alertsCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.section.alerts"), symbol: "bell.and.waves.left.and.right")

                alignedSwitchRow(
                    state.t("settings.notifications"),
                    subtitle: state.t("settings.notifications.subtitle"),
                    isOn: Binding(
                        get: { state.prefs.notificationsEnabled },
                        set: { state.setNotificationsEnabled($0) }
                    )
                )
                .disabled(state.isRequestingNotificationAuthorization)
                if let message = state.notificationAuthorizationMessage {
                    Text(message).font(.system(size: 11.5)).foregroundStyle(Color.orange)
                }

                rowDivider

                HStack(spacing: 8) {
                    Text(state.t("settings.runaway_threshold"))
                        .font(.system(size: 12.5))
                    Spacer(minLength: 8)
                    Picker(state.t("settings.runaway_threshold"), selection: $state.prefs.runawayThresholdSeconds) {
                        Text(state.t("settings.runaway_threshold.1m")).tag(TimeInterval(60))
                        Text(state.t("settings.runaway_threshold.3m")).tag(TimeInterval(180))
                        Text(state.t("settings.runaway_threshold.10m")).tag(TimeInterval(600))
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    Text(state.t("settings.disk_write_threshold"))
                        .font(.system(size: 12.5))
                    Spacer(minLength: 8)
                    Picker(state.t("settings.disk_write_threshold"), selection: $state.prefs.highDiskWriteAlertMBPerSec) {
                        Text("80 MB/s").tag(80.0)
                        Text("120 MB/s").tag(120.0)
                        Text("250 MB/s").tag(250.0)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }

                Text(state.t("settings.alerts.thresholds_note"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Energy List

    private var energyCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.section.energy"), symbol: "bolt.fill")

                HStack(spacing: 8) {
                    Text(state.t("settings.energy_threshold"))
                        .font(.system(size: 12.5))
                    Spacer(minLength: 8)
                    Picker(state.t("settings.energy_threshold"), selection: $state.prefs.highEnergyThreshold) {
                        Text(state.t("battery.energy.threshold.low")).tag(HighEnergyThreshold.low)
                        Text(state.t("battery.energy.threshold.medium")).tag(HighEnergyThreshold.medium)
                        Text(state.t("battery.energy.threshold.high")).tag(HighEnergyThreshold.high)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }

                alignedSwitchRow(
                    state.t("settings.energy_include_system"),
                    subtitle: state.t("settings.energy_include_system.subtitle"),
                    isOn: $state.prefs.includeSystemInHighEnergy
                )
            }
        }
    }

    // MARK: - Suppressed Alerts

    private var suppressedAlertsCard: some View {
        let now = Date()
        let activeSnoozes = state.prefs.snoozedAnomalyUntil
            .filter { $0.value > now }
            .sorted { $0.key < $1.key }
        let mutedKeys = state.prefs.mutedAnomalyKeys

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sectionHeader(state.t("settings.section.suppressed_alerts"), symbol: "bell.slash")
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
                                Text(state.f("alerts.snoozed_remaining_fmt", SaumFormat.duration(entry.value.timeIntervalSince(now), language: state.language)))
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
        if key.hasPrefix("port-app:") {
            return state.f("alerts.rule.port_app_fmt", String(key.dropFirst("port-app:".count)))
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

    // MARK: - Interface Display (Tabs + Overview Cards)

    private var interfaceDisplayCard: some View {
        let cols = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.section.interface"), symbol: "square.grid.2x2")

                subsectionLabel(state.t("settings.section.tabs"))
                LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                    checkboxRow(state.t("settings.tabs.processes"), isOn: $state.prefs.showProcessesTab)
                    checkboxRow(state.t("settings.tabs.battery"), isOn: $state.prefs.showBatteryTab)
                    checkboxRow(state.t("settings.tabs.fans"), isOn: $state.prefs.showFansTab)
                    checkboxRow(state.t("settings.tabs.startup"), isOn: $state.prefs.showStartupTab)
                    checkboxRow(state.t("settings.tabs.ports"), isOn: $state.prefs.showPortsTab)
                }

                if state.prefs.showPortsTab {
                    checkboxRow(state.t("settings.overview.caches"), isOn: $state.prefs.showCacheScannerInPorts)
                        .padding(.top, 2)
                }

                rowDivider

                subsectionLabel(state.t("settings.section.overview"))
                LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                    checkboxRow(state.t("settings.overview.cpu"), isOn: $state.prefs.showOverviewCPU)
                    checkboxRow(state.t("settings.overview.memory"), isOn: $state.prefs.showOverviewMemory)
                    checkboxRow(state.t("settings.overview.disk"), isOn: $state.prefs.showOverviewDisk)
                    checkboxRow(state.t("settings.overview.battery"), isOn: $state.prefs.showOverviewBattery)
                    checkboxRow(state.t("settings.overview.net_fans"), isOn: $state.prefs.showOverviewNetFans)
                    checkboxRow(state.t("settings.overview.top_groups"), isOn: $state.prefs.showOverviewTopGroups)
                }

                checkboxRow(state.t("settings.overview.sparklines"), isOn: $state.prefs.showOverviewSparklines)
                    .padding(.top, 2)
            }
        }
    }

    // MARK: - Shared Aligned Controls

    func sectionHeader(_ title: String, symbol: String? = nil) -> some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
                    .frame(width: 14, alignment: .center)
            }
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.86))
        }
    }

    func subsectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.readableSecondary)
            .padding(.top, 1)
    }

    var rowDivider: some View {
        Divider()
    }

    func alignedSwitchRow(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle ?? "")
    }

    func metricIcon(_ metric: MenuBarMetric) -> Image {
        let item = MenuBarReading.example(for: metric).item(icon: state.prefs.menuBarIcons[metric])
        return Image(nsImage: MenuBarRenderer.specimen(item, scale: displayScale)).renderingMode(.template).resizable()
    }

    func alignedColumnToggle(_ title: String, icon: Image? = nil, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 6) {
                if let icon {
                    icon.scaledToFit()
                        .frame(width: 18, height: 18)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(title)
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    func checkboxRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    func capabilityPermissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        optional: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : (optional ? "info.circle" : "exclamationmark.circle"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(granted ? Color.green : (optional ? Color.readableSecondary : Color.orange))
                .contentTransition(.symbolEffect(.replace))
                .scaleEffect(granted ? 1.0 : 0.96)
                .animation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.22), value: granted)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if granted {
                Text(state.t("settings.shelf.perm.granted"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.readableSecondary)
            } else {
                Button(state.t("settings.shelf.perm.authorize"), action: action)
                    .compactPillButton(.neutral)
            }
        }
    }
}
