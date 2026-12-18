import AppKit
import SwiftUI
import SaumCore

struct SettingsView: View {
    @Bindable var state: AppState
    let registerSearch: (NSSearchField) -> Void
    @Environment(\.displayScale) var displayScale
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var weatherCityQuery = ""
    @State var weatherCityResults: [SavedWeatherCity] = []
    @State var isSearchingWeatherCity = false
    @State var weatherSearchNoResults = false
    @State var weatherSearchTask: Task<Void, Never>?
    @State var isNotchPreviewExpanded = false
    @State private var cleaningAccessibilityGranted = CleaningModeController.hasAccessibilityPermission

    var body: some View {
        SearchableSettings(state: state, registerSearch: registerSearch) {
            settingsForm
        }
        .onChange(of: state.language) { _, _ in
            state.onSettingsSectionChanged?(state.selectedSettingsSection)
            AppDelegate.sharedDelegate.installMainMenu()
        }
        .onAppear { state.motionBindings?.settingsPreview = $isNotchPreviewExpanded }
        .task { await state.refreshNotificationAuthorization() }
    }

    private var settingsForm: some View {
        Form {
            switch state.selectedSettingsSection {
            case .general:
                generalSections
            case .monitoring:
                monitoringSections
            case .menuBar:
                menuBarFormSections
            case .appearance:
                MenuBarAppearanceView(state: state)
            case .notch:
                notchFormSections
            case .clipboard:
                SettingsClipboardSection(state: state)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - General

    @ViewBuilder
    private var generalSections: some View {
        Section(state.t("settings.section.general")) {
            Picker(state.t("settings.language"), selection: $state.language) {
                Text(state.t("settings.language.system")).tag(AppLanguage.system)
                Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                Text(state.t("settings.language.en")).tag(AppLanguage.en)
            }
            .pickerStyle(.menu)
            .settingsAnchor("settings.language")

            Toggle(state.t("settings.launch_at_login"), isOn: Binding(
                get: { state.launchAtLogin },
                set: { state.setLaunchAtLogin($0) }
            ))
            .settingsAnchor("settings.launch_at_login")
            if let message = state.launchAtLoginMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(SaumPalette.warning)
            }

            Toggle(state.t("settings.haptic_feedback"), isOn: $state.prefs.hapticFeedbackEnabled)
                .settingsAnchor("settings.haptic_feedback")

            LabeledContent(state.t("settings.general.onboarding")) {
                Button(state.t("settings.general.replay_onboarding")) {
                    state.onShowOnboarding?()
                }
            }
        }

        updatesSection

        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    if !cleaningAccessibilityGranted {
                        Button(state.t("cleaning.authorize")) {
                            CleaningModeController.requestAccessibilityPermission()
                        }
                    }
                    Button(state.t("cleaning.start")) { AppDelegate.sharedDelegate.toggleCleaningMode() }
                        .disabled(state.suppressPreferencesPersistence)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.t("cleaning.title"))
                    Text(state.t(cleaningAccessibilityGranted ? "cleaning.full_detail" : "cleaning.local_detail"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(state.t("cleaning.title"))
                .settingsAnchor("cleaning.title")
        } footer: {
            Text(state.t("cleaning.emergency_hint"))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            cleaningAccessibilityGranted = CleaningModeController.hasAccessibilityPermission
        }

        Section {
            ForEach(SystemProfile.allCases) { profile in
                let isSelected = (state.activeSystemProfile == profile)
                Button {
                    state.applySystemProfile(profile)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: profile.symbolName)
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.t(profile.titleKey))
                                .foregroundStyle(.primary)
                            Text(state.t(profile.subtitleKey))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        } header: {
            Text(state.t("settings.section.profiles"))
                .settingsAnchor("settings.section.profiles")
        } footer: {
            Text(state.t("settings.profiles.subtitle"))
        }

        Section(state.t("settings.section.hotkeys")) {
            alignedSwitchRow(
                state.t("settings.hotkeys.enable"),
                subtitle: state.t("settings.hotkeys.subtitle"),
                isOn: reduceMotion
                    ? $state.prefs.globalHotkeysEnabled
                    : $state.prefs.globalHotkeysEnabled.animation(SaumMotion.smooth)
            )
            .settingsAnchor("settings.section.hotkeys")

            if state.prefs.globalHotkeysEnabled {
                hotkeyRow(.togglePopover, isOn: $state.prefs.hotkeyTogglePopover)
                hotkeyRow(.toggleOverflowShelf, isOn: $state.prefs.hotkeyToggleShelf)
                hotkeyRow(.toggleFocusTimer, isOn: $state.prefs.hotkeyToggleFocusTimer)
                hotkeyRow(.toggleCollapsedLyrics, isOn: $state.prefs.hotkeyToggleCollapsedLyrics)
                hotkeyRow(.captureScreenshot, isOn: $state.prefs.hotkeyCaptureScreenshot)
                hotkeyRow(.toggleCleaningMode, isOn: $state.prefs.hotkeyToggleCleaningMode)
                hotkeyRow(.toggleClipboardHistory, isOn: $state.prefs.hotkeyToggleClipboard)
                    .onChange(of: state.prefs.hotkeyToggleClipboard) { _, _ in
                        AppDelegate.sharedDelegate.syncClipboardState()
                    }
            }
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.prefs.globalHotkeysEnabled)
    }

    @ViewBuilder
    private var updatesSection: some View {
        let installed = state.installedReleaseInfo
        let isChecking = (state.updateCheckState == .checking)

        Section {
            HStack(spacing: 14) {
                ReleaseFlowerEmblemView(codename: installed.codename, size: 58)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: "Saum \(installed.displayVersion)")
                            .font(.headline)
                            .monospacedDigit()
                        if installed.version.isPrerelease {
                            StatusBadge(text: state.t("settings.updates.prerelease_badge"), color: SaumPalette.warning)
                        }
                    }
                    Text(verbatim: "\(state.t("settings.updates.current_version")) · v\(installed.version.semanticVersion) (\(installed.buildNumber))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button {
                    state.checkForUpdates(userInitiated: true)
                } label: {
                    if isChecking {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.small)
                            Text(state.t("settings.updates.checking"))
                        }
                    } else {
                        Text(state.t("settings.updates.check_now"))
                    }
                }
                .disabled(isChecking)
            }
            .padding(.vertical, 4)
            .settingsAnchor("settings.section.updates")

            Picker(state.t("settings.updates.channel"), selection: $state.prefs.updateChannel) {
                Text(state.t("settings.updates.channel.stable")).tag(UpdateChannel.stable)
                Text(state.t("settings.updates.channel.beta")).tag(UpdateChannel.beta)
            }
            .pickerStyle(.segmented)
            .onChange(of: state.prefs.updateChannel) { _, _ in
                state.handleUpdateChannelChanged()
            }

            alignedSwitchRow(
                state.t("settings.updates.auto_check"),
                subtitle: state.t("settings.updates.auto_check.subtitle"),
                isOn: $state.prefs.autoCheckUpdates
            )
            .onChange(of: state.prefs.autoCheckUpdates) { _, enabled in
                if enabled {
                    state.scheduleAutomaticUpdateCheckIfNeeded()
                }
            }

            switch state.updateCheckState {
            case .idle, .checking:
                EmptyView()
            case .upToDate:
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SaumPalette.normal)
                    Text(state.f("settings.updates.up_to_date_fmt", installed.displayVersion))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            case .failed(let message):
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SaumPalette.warning)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(state.t("settings.updates.open_releases")) {
                        state.openGitHubReleasesPage()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            case .available(let candidate):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(state.f("settings.updates.available_fmt", candidate.displayVersion))
                            .font(.callout.weight(.semibold))
                        if candidate.isPrerelease {
                            StatusBadge(text: state.t("settings.updates.prerelease_badge"), color: SaumPalette.warning)
                        }
                        Spacer(minLength: 6)
                        if let size = candidate.dmgSizeBytes, size > 0 {
                            let archLabel = AppUpdateEvaluator.currentArchitecture == "arm64" ? "Apple Silicon" : "Intel"
                            Text(verbatim: "\(archLabel) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !candidate.releaseNotesSummary.isEmpty {
                        Text(verbatim: candidate.releaseNotesSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(6)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 8) {
                        Button(state.t("settings.updates.download_dmg")) {
                            state.downloadUpdate(candidate)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button(state.t("settings.updates.view_release")) {
                            state.openReleasePage(candidate)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        if state.prefs.skippedUpdateTag != candidate.tagName {
                            Button(state.t("settings.updates.skip_version")) {
                                state.skipUpdate(candidate)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if let skipped = state.prefs.skippedUpdateTag,
               !(state.updateCheckState.isAvailable(forTag: skipped)) {
                LabeledContent {
                    Button(state.t("settings.updates.restore_skipped")) {
                        state.clearSkippedUpdate()
                    }
                    .buttonStyle(.link)
                } label: {
                    Text(state.f("settings.updates.skipped_fmt", skipped))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(state.t("settings.section.updates"))
        } footer: {
            Text(state.t("settings.updates.channel.footer"))
        }
    }

    private func hotkeyRow(_ action: GlobalHotkeyAction, isOn: Binding<Bool>) -> some View {
        LabeledContent(state.t(action.titleKey)) {
            HStack(spacing: 8) {
                SettingsHotkeyRecorderView(state: state, action: action)
                Toggle(state.t(action.titleKey), isOn: isOn)
                    .labelsHidden()
            }
        }
    }

    // MARK: - Monitoring

    @ViewBuilder
    private var monitoringSections: some View {
        Section {
            alignedSwitchRow(
                state.t("settings.notifications"),
                subtitle: state.t("settings.notifications.subtitle"),
                isOn: Binding(
                    get: { state.prefs.notificationsEnabled },
                    set: { state.setNotificationsEnabled($0) }
                )
            )
            .disabled(state.isRequestingNotificationAuthorization)
            .settingsAnchor("settings.section.alerts")

            if let message = state.notificationAuthorizationMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(SaumPalette.warning)
            }

            Picker(state.t("settings.runaway_threshold"), selection: $state.prefs.runawayThresholdSeconds) {
                Text(state.t("settings.runaway_threshold.1m")).tag(TimeInterval(60))
                Text(state.t("settings.runaway_threshold.3m")).tag(TimeInterval(180))
                Text(state.t("settings.runaway_threshold.10m")).tag(TimeInterval(600))
            }
            .pickerStyle(.menu)

            Picker(state.t("settings.disk_write_threshold"), selection: $state.prefs.highDiskWriteAlertMBPerSec) {
                Text(state.f("settings.network.limit_fmt", 80)).tag(80.0)
                Text(state.f("settings.network.limit_fmt", 120)).tag(120.0)
                Text(state.f("settings.network.limit_fmt", 250)).tag(250.0)
            }
            .pickerStyle(.menu)
        } header: {
            Text(state.t("settings.section.alerts"))
        } footer: {
            Text(state.t("settings.alerts.thresholds_note"))
        }

        if state.totalSavedSuppressionRulesCount > 0 {
            let now = Date()
            let bootID = AnomalyEngine.currentBootSessionID
            let activeSnoozes = state.prefs.snoozedAnomalyUntil
                .filter { $0.value > now }
                .sorted { $0.key < $1.key }
            let activeRebootSnoozes = bootID.isEmpty
                ? []
                : state.prefs.snoozedAnomalyUntilReboot
                    .filter { $0.value == bootID }
                    .map(\.key)
                    .sorted()
            let activeACSnoozes = (state.battery?.isExternalConnected == true)
                ? []
                : state.prefs.snoozedAnomalyUntilAC.sorted()
            let mutedKeys = state.prefs.mutedAnomalyKeys

            Section {
                ForEach(mutedKeys, id: \.self) { key in
                    suppressedAlertRow(key: key, subtitle: state.t("alerts.muted_permanently"))
                }

                ForEach(activeSnoozes, id: \.key) { entry in
                    suppressedAlertRow(
                        key: entry.key,
                        subtitle: state.f("alerts.snoozed_remaining_fmt", SaumFormat.duration(entry.value.timeIntervalSince(now), language: state.language))
                    )
                }

                ForEach(activeRebootSnoozes, id: \.self) { key in
                    suppressedAlertRow(key: key, subtitle: state.t("alerts.snoozed_until_reboot"))
                }

                ForEach(activeACSnoozes, id: \.self) { key in
                    suppressedAlertRow(key: key, subtitle: state.t("alerts.snoozed_until_ac"))
                }
            } header: {
                HStack {
                    Text(state.t("settings.section.suppressed_alerts"))
                    Spacer()
                    Button(state.t("alerts.restore_all")) {
                        state.restoreAllSuppressedAnomalies()
                    }
                    .buttonStyle(.link)
                }
            }
        }

        Section(state.t("settings.section.energy")) {
            Picker(state.t("settings.energy_threshold"), selection: $state.prefs.highEnergyThreshold) {
                Text(state.t("battery.energy.threshold.low")).tag(HighEnergyThreshold.low)
                Text(state.t("battery.energy.threshold.medium")).tag(HighEnergyThreshold.medium)
                Text(state.t("battery.energy.threshold.high")).tag(HighEnergyThreshold.high)
            }
            .pickerStyle(.menu)
            .settingsAnchor("settings.section.energy")

            alignedSwitchRow(
                state.t("settings.energy_include_system"),
                subtitle: state.t("settings.energy_include_system.subtitle"),
                isOn: $state.prefs.includeSystemInHighEnergy
            )
        }

        Section(state.t("settings.section.tabs")) {
            Toggle(state.t("settings.tabs.processes"), isOn: $state.prefs.showProcessesTab)
                .settingsAnchor("settings.section.tabs")
            Toggle(state.t("settings.tabs.battery"), isOn: $state.prefs.showBatteryTab)
            Toggle(state.t("settings.tabs.fans"), isOn: $state.prefs.showFansTab)
            Toggle(state.t("settings.tabs.startup"), isOn: $state.prefs.showStartupTab)
            Toggle(state.t("settings.tabs.ports"), isOn: $state.prefs.showPortsTab)
            if state.prefs.showPortsTab {
                Toggle(state.t("settings.overview.caches"), isOn: $state.prefs.showCacheScannerInPorts)
            }
        }

        Section(state.t("settings.section.overview")) {
            Toggle(state.t("settings.overview.cpu"), isOn: $state.prefs.showOverviewCPU)
                .settingsAnchor("settings.section.overview")
            Toggle(state.t("settings.overview.memory"), isOn: $state.prefs.showOverviewMemory)
            Toggle(state.t("settings.overview.disk"), isOn: $state.prefs.showOverviewDisk)
            Toggle(state.t("settings.overview.battery"), isOn: $state.prefs.showOverviewBattery)
            Toggle(state.t("settings.overview.net_fans"), isOn: $state.prefs.showOverviewNetFans)
            Toggle(state.t("settings.overview.top_groups"), isOn: $state.prefs.showOverviewTopGroups)
            Toggle(state.t("settings.overview.sparklines"), isOn: $state.prefs.showOverviewSparklines)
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

    // MARK: - Shared Controls

    func alignedSwitchRow(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
            if let subtitle {
                Text(subtitle)
            }
        }
        .accessibilityLabel(title)
        .accessibilityHint(subtitle ?? "")
    }

    func metricIcon(_ metric: MenuBarMetric) -> Image {
        let item = MenuBarReading.example(for: metric).item(icon: state.prefs.menuBarIcons[metric])
        return Image(nsImage: MenuBarRenderer.specimen(item, scale: displayScale))
            .renderingMode(.template)
            .interpolation(.high)
    }

    func alignedColumnToggle(_ title: String, icon: Image? = nil, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 6) {
                if let icon {
                    icon.fixedSize()
                        .frame(width: 28, height: 18, alignment: .center)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(title)
            }
        }
    }

    private func suppressedAlertRow(key: String, subtitle: String) -> some View {
        LabeledContent {
            Button(state.t("alerts.restore")) {
                state.unmuteAnomalyKey(key)
            }
        } label: {
            Text(readableLabel(forMuteKey: key))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(subtitle)
        }
    }

    func capabilityPermissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        optional: Bool = false,
        actionTitle: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if granted {
                Label(state.t("settings.shelf.perm.granted"), systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(SaumPalette.normal)
            } else {
                Button(actionTitle ?? state.t("settings.shelf.perm.authorize"), action: action)
                    .controlSize(.small)
            }
        } label: {
            Text(title)
            Text(subtitle)
        }
    }
}
