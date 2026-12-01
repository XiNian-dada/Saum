import SwiftUI
import SaumCore

struct SettingsView: View {
    @Bindable var state: AppState
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var weatherCityQuery = ""
    @State private var weatherCityResults: [SavedWeatherCity] = []
    @State private var isSearchingWeatherCity = false
    @State private var weatherSearchNoResults = false
    @State private var weatherSearchTask: Task<Void, Never>?
    @State private var isNotchPreviewExpanded = false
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

    // MARK: - Notch Island (Core -> Events -> Music -> Weather -> Notifications -> Permissions -> Preview)

    private var hasVisibleNotchPermissions: Bool {
        state.prefs.notchShowCalendar
            || state.prefs.notchShowFocusPrompts
            || state.prefs.notchNotificationMode == .accessibilityBanner
            || state.prefs.notchNotificationMode == .notificationDatabase
    }

    private var notchCoreCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.notch.section.core"), symbol: "macbook")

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

                alignedSwitchRow(
                    state.t("settings.notch.enable"),
                    subtitle: state.t("settings.notch.enable.subtitle"),
                    isOn: reduceMotion
                        ? $state.prefs.notchIslandEnabled
                        : $state.prefs.notchIslandEnabled.animation(SaumMotion.smooth)
                )

                if state.prefs.notchIslandEnabled {
                    VStack(alignment: .leading, spacing: 9) {
                        rowDivider
                        let cols = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
                        LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                            alignedColumnToggle(state.t("settings.notch.hover_expand"), isOn: $state.prefs.notchHoverToExpand)
                            alignedColumnToggle(state.t("settings.notch.drop_shelf"), isOn: $state.prefs.notchDropShelfEnabled)
                            alignedColumnToggle(state.t("settings.notch.system_pulse"), isOn: $state.prefs.notchShowSystemPulse)
                            alignedColumnToggle(state.t("settings.notch.calendar"), isOn: $state.prefs.notchShowCalendar)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.notchIslandEnabled)
    }

    private var notchEventsCard: some View {
        let cols = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(state.t("settings.notch.section.events"), symbol: "sparkles")

                subsectionLabel(state.t("settings.notch.group.peripherals"))
                LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                    alignedColumnToggle(state.t("settings.notch.audio"), isOn: $state.prefs.notchShowAudioConnections)
                    alignedColumnToggle(state.t("settings.notch.bluetooth_hid"), isOn: $state.prefs.notchShowBluetoothPeripherals)
                    alignedColumnToggle(state.t("settings.notch.usb"), isOn: $state.prefs.notchShowUSBConnections)
                    alignedColumnToggle(state.t("settings.notch.displays"), isOn: $state.prefs.notchShowDisplayConnections)
                }

                VStack(alignment: .leading, spacing: 6) {
                    alignedSwitchRow(
                        state.t("settings.notch.airpods_case_open"),
                        subtitle: state.t("settings.notch.airpods_case_open.help"),
                        isOn: $state.prefs.notchAirPodsCaseOpenPopup
                    )
                    if state.prefs.notchAirPodsCaseOpenPopup {
                        HStack(spacing: 8) {
                            Button {
                                AirPodsShowcaseAssetResolver.openUserAssetsFolder()
                            } label: {
                                Label(state.t("settings.notch.airpods_assets_folder"), systemImage: "folder")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Spacer(minLength: 0)
                        }
                        .padding(.top, 2)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                    }
                }
                .padding(9)
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.notchAirPodsCaseOpenPopup)

                rowDivider

                subsectionLabel(state.t("settings.notch.group.system_hud"))
                LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                    alignedColumnToggle(state.t("settings.notch.volume_hud"), isOn: $state.prefs.notchShowVolumeHUD)
                    alignedColumnToggle(state.t("settings.notch.brightness_hud"), isOn: $state.prefs.notchShowBrightnessHUD)
                    alignedColumnToggle(state.t("settings.notch.focus_prompts"), isOn: $state.prefs.notchShowFocusPrompts)
                    alignedColumnToggle(state.t("settings.notch.battery_milestones"), isOn: $state.prefs.notchShowBatteryMilestones)
                    alignedColumnToggle(state.t("settings.notch.privacy_indicators"), isOn: $state.prefs.notchShowPrivacyIndicators)
                    alignedColumnToggle(state.t("settings.notch.network_status"), isOn: $state.prefs.notchShowNetworkStatus)
                }
            }
        }
    }

    private var notchMusicCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    sectionHeader(state.t("settings.notch.section.music"), symbol: "music.note")
                    Spacer(minLength: 8)
                    Toggle(
                        state.t("settings.notch.now_playing"),
                        isOn: reduceMotion
                            ? $state.prefs.notchShowNowPlaying
                            : $state.prefs.notchShowNowPlaying.animation(SaumMotion.smooth)
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if state.prefs.notchShowNowPlaying {
                    VStack(alignment: .leading, spacing: 9) {
                        rowDivider
                        alignedSwitchRow(state.t("settings.notch.artwork"), subtitle: state.t("settings.notch.artwork.help"), isOn: $state.prefs.notchOnlineArtwork)
                        alignedSwitchRow(state.t("settings.notch.lyrics"), subtitle: state.t("settings.notch.lyrics.help"), isOn: $state.prefs.notchShowLyrics)
                        alignedSwitchRow(state.t("settings.notch.collapsed_lyrics"), subtitle: state.t("settings.notch.collapsed_lyrics.help"), isOn: $state.prefs.notchShowCollapsedLyrics)

                        capabilityPermissionRow(
                            title: state.t("settings.notch.desktop_music"), subtitle: state.t("settings.notch.desktop_music.help"),
                            granted: state.hasAccessibilityPermission, optional: true,
                            action: { state.onRequestAccessibilityPermission?() }
                        )
                        .padding(9)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.notchShowNowPlaying)
    }

    private var notchWeatherCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    sectionHeader(state.t("settings.notch.section.weather"), symbol: "cloud.sun")
                    Spacer(minLength: 8)
                    Toggle(
                        state.t("settings.notch.weather"),
                        isOn: reduceMotion
                            ? $state.prefs.notchShowWeatherGreeting
                            : $state.prefs.notchShowWeatherGreeting.animation(SaumMotion.smooth)
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if state.prefs.notchShowWeatherGreeting {
                    VStack(alignment: .leading, spacing: 10) {
                        rowDivider
                        weatherGreetingSettingsBlock
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.notchShowWeatherGreeting)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.weatherLocationMode)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.weatherGreetingCadence)
    }

    private var notchNotificationsCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    sectionHeader(state.t("settings.notch.section.notifications"), symbol: "bell.badge")
                    Spacer(minLength: 8)
                    Picker(
                        state.t("settings.notch.notifications"),
                        selection: reduceMotion
                            ? $state.prefs.notchNotificationMode
                            : $state.prefs.notchNotificationMode.animation(SaumMotion.smooth)
                    ) {
                        Text(state.t("settings.notch.notif_mode.off")).tag(NotchNotificationMode.off)
                        Text(state.t("settings.notch.notif_mode.saum")).tag(NotchNotificationMode.saumOnly)
                        Text(state.t("settings.notch.notif_mode.ax")).tag(NotchNotificationMode.accessibilityBanner)
                        Text(state.t("settings.notch.notif_mode.db")).tag(NotchNotificationMode.notificationDatabase)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }

                if state.prefs.notchNotificationMode != .off {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(notchNotificationModeDescription)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        rowDivider

                        if state.prefs.notchNotificationMode == .accessibilityBanner
                            || state.prefs.notchNotificationMode == .notificationDatabase {
                            alignedSwitchRow(
                                state.t("settings.notch.notif.other_devices"),
                                subtitle: state.t("settings.notch.notif.other_devices.subtitle"),
                                isOn: $state.prefs.notchNotificationIncludeMirroredDevices
                            )
                        }

                        alignedSwitchRow(
                            state.t("settings.notch.notif.mute_focus"),
                            isOn: $state.prefs.notchNotificationMuteInFocus
                        )

                        alignedSwitchRow(
                            state.t("settings.notch.notif.hide_preview"),
                            subtitle: state.t("settings.notch.notif.hide_preview.subtitle"),
                            isOn: $state.prefs.notchNotificationHidePreview
                        )
                        .disabled(state.prefs.notchNotificationPrivacyMode)

                        alignedSwitchRow(
                            state.t("settings.notch.notif.privacy_mode"),
                            subtitle: state.t("settings.notch.notif.privacy_mode.subtitle"),
                            isOn: $state.prefs.notchNotificationPrivacyMode
                        )
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.notchNotificationMode)
    }

    private var notchPermissionsCard: some View {
        let needsNotifAX = (state.prefs.notchNotificationMode == .accessibilityBanner)
        let needsNotifDB = (state.prefs.notchNotificationMode == .notificationDatabase)
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    sectionHeader(state.t("settings.notch.section.permissions"), symbol: "lock.shield")
                    Spacer(minLength: 8)
                    Button {
                        state.onRefreshNotchStatus?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5))
                            Text(state.t("settings.notch.refresh_status"))
                        }
                    }
                    .compactPillButton(.neutral)
                    .help(state.t("settings.notch.refresh_status.help"))
                }

                VStack(spacing: 8) {
                    if state.prefs.notchShowCalendar {
                        capabilityPermissionRow(
                            title: state.t("settings.notch.perm.calendar"),
                            subtitle: state.t(state.calendarAccessStatus == .authorized
                                ? "settings.notch.perm.calendar.granted"
                                : "settings.notch.perm.calendar.missing"),
                            granted: state.calendarAccessStatus == .authorized,
                            action: { state.onRequestCalendarAccess?() }
                        )
                    }
                    if state.prefs.notchShowFocusPrompts {
                        capabilityPermissionRow(
                            title: state.t("settings.notch.perm.focus_detail"),
                            subtitle: state.t(state.hasDetailedFocusAccess
                                ? "settings.notch.perm.focus_granted"
                                : "settings.notch.perm.focus_basic"),
                            granted: state.hasDetailedFocusAccess,
                            optional: true,
                            action: { SystemActions.openFullDiskAccessSettings() }
                        )
                    }
                    if needsNotifAX {
                        capabilityPermissionRow(
                            title: state.t("settings.notch.perm.notif_ax"),
                            subtitle: state.t(state.hasAccessibilityPermission
                                ? "settings.notch.perm.notif_ax.granted"
                                : "settings.notch.perm.notif_ax.missing"),
                            granted: state.hasAccessibilityPermission,
                            action: { state.onRequestAccessibilityPermission?() }
                        )
                        if state.hasAccessibilityPermission && !state.hasNotchNotificationAXSubscription {
                            Text(state.t("settings.notch.perm.notif_ax_unavailable"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.orange)
                        }
                    }
                    if needsNotifDB {
                        capabilityPermissionRow(
                            title: state.t("settings.notch.perm.notif_db"),
                            subtitle: state.t(state.hasNotchNotificationDBAccess
                                ? "settings.notch.perm.notif_db.granted"
                                : "settings.notch.perm.notif_db.missing"),
                            granted: state.hasNotchNotificationDBAccess,
                            action: { SystemActions.openFullDiskAccessSettings() }
                        )
                    }
                }
            }
        }
    }

    private var notchPreviewCard: some View {
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    if reduceMotion {
                        isNotchPreviewExpanded.toggle()
                    } else {
                        withAnimation(SaumMotion.smooth) {
                            isNotchPreviewExpanded.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        sectionHeader(state.t("settings.notch.preview_menu"), symbol: "play.circle")
                        Spacer(minLength: 8)
                        Text(state.f("settings.notch.preview.count_fmt", NotchPreviewEffect.allCases.count))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(isNotchPreviewExpanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isNotchPreviewExpanded {
                    VStack(alignment: .leading, spacing: 9) {
                        rowDivider
                        Text(state.t(state.hasHardwareNotchScreen ? "settings.notch.preview_hint" : "settings.notch.no_hardware_notch"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        previewRow("settings.notch.preview.island", [.hover, .expand, .collapse])
                        previewRow("settings.notch.preview.music", [.nowPlaying])
                        previewRow("settings.notch.preview.timer", [.timerComplete, .dropShelf])
                        previewRow("settings.notch.notifications", [.notification, .notificationPair, .notificationBurst, .alert])
                        previewRow("settings.notch.preview.agenda", [.schedule, .countdown])
                        previewRow("settings.notch.preview.focus", [.focusWork, .focusDND, .focusOff])
                        previewRow("settings.notch.preview.audio", [.headphonesConnect, .airPodsCaseOpen, .airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect, .airPodsListeningMode])
                        previewRow("settings.notch.preview.bluetooth", [.bluetoothKeyboard, .bluetoothMouse])
                        previewRow("settings.notch.usb", [.usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval])
                        previewRow("settings.notch.displays", [.displayConnect, .displayDisconnect])
                        previewRow("settings.notch.preview.volume", [.volumeUp, .volumeMute, .brightnessDisplay])
                        previewRow("settings.notch.preview.power", [.powerConnected, .powerDisconnected])
                        previewRow("settings.notch.preview.battery", [.batteryLimitReached, .batteryLow])
                        previewRow("settings.notch.preview.privacy", [.privacyCamera, .privacyMic])
                        previewRow("settings.notch.preview.network", [.networkHotspot, .networkOffline])
                        previewRow("settings.notch.preview.weather", [.weatherSunny, .weatherRainCold])
                        previewRow("notch.capslock.title", [.capsOn, .capsOff])
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: isNotchPreviewExpanded)
    }

    private func previewRow(_ title: String, _ effects: [NotchPreviewEffect]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(state.t(title))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.readableSecondary)
                .frame(width: 78, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) { previewButtons(effects) }
                    .fixedSize()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 5)], alignment: .leading, spacing: 5) {
                    previewButtons(effects)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func previewButtons(_ effects: [NotchPreviewEffect]) -> some View {
        ForEach(effects, id: \.self) { effect in
            let button = Button { state.onPreviewNotchEffect?(effect) } label: {
                Text(state.t(effect.titleKey))
                    .lineLimit(nil)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!state.hasHardwareNotchScreen)
            .accessibilityIdentifier("notchPreview.\(effect.rawValue)")

            if effect == .usbUnsafeRemoval {
                let description = state.t("settings.notch.preview.usbUnsafeRemoval.help")
                button.help(description).accessibilityLabel(description)
            } else {
                button
            }
        }
    }

    private var weatherGreetingSettingsBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(state.t("settings.notch.weather.cadence"))
                    .font(.system(size: 12.5))
                Spacer(minLength: 8)
                Picker(
                    state.t("settings.notch.weather.cadence"),
                    selection: reduceMotion
                        ? $state.prefs.weatherGreetingCadence
                        : $state.prefs.weatherGreetingCadence.animation(SaumMotion.smooth)
                ) {
                    Text(state.t("settings.notch.weather.cadence.three_times")).tag(WeatherGreetingCadence.threeTimesDaily)
                    Text(state.t("settings.notch.weather.cadence.hourly")).tag(WeatherGreetingCadence.hourly)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
            }

            Text(state.t(state.prefs.weatherGreetingCadence == .hourly
                ? "settings.notch.weather.cadence.hint.hourly"
                : "settings.notch.weather.cadence.hint.three_times"))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)

            alignedSwitchRow(
                state.t("settings.notch.weather.change_alerts"),
                subtitle: state.t("settings.notch.weather.change_alerts.subtitle"),
                isOn: $state.prefs.notchWeatherChangeAlerts
            )

            rowDivider

            HStack(spacing: 8) {
                Text(state.t("settings.notch.weather.location_mode"))
                    .font(.system(size: 12.5))
                Spacer(minLength: 8)
                Picker(
                    state.t("settings.notch.weather.location_mode"),
                    selection: reduceMotion
                        ? $state.prefs.weatherLocationMode
                        : $state.prefs.weatherLocationMode.animation(SaumMotion.smooth)
                ) {
                    Text(state.t("settings.notch.weather.mode.manual")).tag(WeatherLocationMode.manual)
                    Text(state.t("settings.notch.weather.mode.automatic")).tag(WeatherLocationMode.automatic)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
            }

            if state.prefs.weatherLocationMode == .manual {
                HStack(spacing: 8) {
                    Image(systemName: state.prefs.weatherManualCity == nil ? "mappin.slash" : "mappin.and.ellipse")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state.prefs.weatherManualCity == nil ? Color.orange : Color.accentColor)
                    Text(
                        state.prefs.weatherManualCity.map { state.f("settings.notch.weather.current_city_fmt", $0.displayLabel) }
                            ?? state.t("settings.notch.weather.city_unset")
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(state.prefs.weatherManualCity == nil ? Color.orange : Color.readableSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if state.prefs.weatherManualCity != nil {
                        Button(state.t("settings.notch.weather.test_now")) {
                            state.onRefreshWeatherGreetingNow?()
                        }
                        .compactPillButton(.neutral)
                        .disabled(!state.hasHardwareNotchScreen)
                    }
                }

                HStack(spacing: 6) {
                    TextField(state.t("settings.notch.weather.city_placeholder"), text: $weatherCityQuery)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(size: 12))
                        .onSubmit { triggerWeatherCitySearch() }

                    Button(state.t("settings.notch.weather.search")) {
                        triggerWeatherCitySearch()
                    }
                    .compactPillButton(.neutral)
                    .disabled(weatherCityQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearchingWeatherCity)
                }

                if isSearchingWeatherCity {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(state.t("settings.notch.weather.searching"))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.readableSecondary)
                    }
                } else if !weatherCityResults.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(weatherCityResults) { city in
                            let selected = state.prefs.weatherManualCity == city
                            Button {
                                state.prefs.weatherManualCity = city
                                weatherCityResults = []
                                weatherCityQuery = ""
                                weatherSearchNoResults = false
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "mappin.circle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(selected ? Color.green : Color.readableSecondary)
                                    Text(city.displayLabel)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 4)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(selected ? 0.08 : 0.035))
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if weatherSearchNoResults {
                    Text(state.t("settings.notch.weather.no_results"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.readableSecondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    let locSubtitleKey: String = switch state.weatherLocationAccessStatus {
                    case .authorized: "settings.notch.weather.perm.granted"
                    case .denied: "settings.notch.weather.perm.denied"
                    case .notDetermined: "settings.notch.weather.perm.missing"
                    }
                    capabilityPermissionRow(
                        title: state.t("settings.notch.weather.perm.title"),
                        subtitle: state.t(locSubtitleKey),
                        granted: state.weatherLocationAccessStatus == .authorized,
                        action: { state.onRequestWeatherLocationAccess?() }
                    )

                    if state.weatherLocationAccessStatus == .authorized {
                        HStack(spacing: 6) {
                            if let city = state.weatherDetectedCityName, !city.isEmpty {
                                Image(systemName: "location.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.accentColor)
                                Text(state.f("settings.notch.weather.auto_city_fmt", city))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.readableSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button(state.t("settings.notch.weather.test_now")) {
                                state.onRefreshWeatherGreetingNow?()
                            }
                            .compactPillButton(.neutral)
                            .disabled(!state.hasHardwareNotchScreen)
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .onDisappear {
            weatherSearchTask?.cancel()
            weatherSearchTask = nil
        }
    }

    private func triggerWeatherCitySearch() {
        let query = weatherCityQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        weatherSearchTask?.cancel()
        isSearchingWeatherCity = true
        weatherSearchNoResults = false
        weatherSearchTask = Task {
            let results = await state.onSearchWeatherCities?(query) ?? []
            guard !Task.isCancelled else { return }
            isSearchingWeatherCity = false
            weatherCityResults = results
            weatherSearchNoResults = results.isEmpty
        }
    }

    // MARK: - Menu Bar Items

    private var menuBarCard: some View {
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

    private var menuBarShelfCard: some View {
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

    private var notchNotificationModeDescription: String {
        switch state.prefs.notchNotificationMode {
        case .off: return ""
        case .saumOnly: return state.t("settings.notch.notif_desc.saum")
        case .accessibilityBanner: return state.t("settings.notch.notif_desc.ax")
        case .notificationDatabase: return state.t("settings.notch.notif_desc.db")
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

    private func sectionHeader(_ title: String, symbol: String? = nil) -> some View {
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

    private func subsectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.readableSecondary)
            .padding(.top, 1)
    }

    private var rowDivider: some View {
        Divider()
    }

    private func alignedSwitchRow(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) -> some View {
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

    private func metricIcon(_ metric: MenuBarMetric) -> Image {
        let item = MenuBarReading.example(for: metric).item(icon: state.prefs.menuBarIcons[metric])
        return Image(nsImage: MenuBarRenderer.specimen(item, scale: displayScale)).renderingMode(.template).resizable()
    }

    private func alignedColumnToggle(_ title: String, icon: Image? = nil, isOn: Binding<Bool>) -> some View {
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

    private func checkboxRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func capabilityPermissionRow(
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
