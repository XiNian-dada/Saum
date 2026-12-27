import AppKit
import SwiftUI
import SaumCore

struct SettingsView: View {
    @Bindable var state: AppState
    let registerSearch: (NSSearchField) -> Void
    let restoreScroll: () -> Void
    @Environment(\.displayScale) var displayScale
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) var contrast
    @State var weatherCityQuery = ""
    @State var weatherCityResults: [SavedWeatherCity] = []
    @State var isSearchingWeatherCity = false
    @State var weatherSearchNoResults = false
    @State var weatherSearchTask: Task<Void, Never>?
    @State var isNotchPreviewExpanded = false
    @State var isShelfAdvancedExpanded = false
    @State var isPermissionsExpanded = false
    @State private var cleaningAccessibilityGranted = CleaningModeController.hasAccessibilityPermission
    @State private var pendingHardwareChange: ManualHardwareChange?

    var body: some View {
        SearchableSettings(
            state: state,
            registerSearch: registerSearch,
            restoreScroll: restoreScroll,
            prepareDisclosure: prepareSearchDisclosure
        ) {
            settingsForm
        }
        .onChange(of: state.language) { _, _ in
            state.onSettingsSectionChanged?(state.selectedSettingsSection)
            AppDelegate.sharedDelegate.installMainMenu()
        }
        .onAppear { state.motionBindings?.settingsPreview = $isNotchPreviewExpanded }
        .task { await state.refreshNotificationAuthorization() }
        .manualHardwareChangeConfirmation(state: state, request: $pendingHardwareChange) { change in
            guard case .systemProfile(let profile) = change else { return }
            state.applySystemProfile(profile, confirmedHardwareChange: true)
        }
    }

    private func prepareSearchDisclosure(_ destination: String) {
        switch destination {
        case "settings.shelf.advanced":
            isShelfAdvancedExpanded = true
        case "scene.title":
            state.scenePreferencesExpanded = true
        case "settings.notch.preview_menu":
            isNotchPreviewExpanded = true
        case "settings.section.permissions":
            isPermissionsExpanded = true
        default:
            break
        }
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
        .focusSection()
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
            .settingsAnchor("settings.general.onboarding")
        }

        SettingsPermissionsSummarySection(state: state, isExpanded: $isPermissionsExpanded)

        updatesSection

        Section {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 6) {
                    Button(state.t("cleaning.start")) { AppDelegate.sharedDelegate.toggleCleaningMode() }
                        .disabled(state.suppressPreferencesPersistence)
                    if !cleaningAccessibilityGranted {
                        Button(state.t("cleaning.authorize")) {
                            CleaningModeController.requestAccessibilityPermission()
                        }
                        .controlSize(.small)
                    }
                }
                .fixedSize()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.t("cleaning.title"))
                    Text(state.t(cleaningAccessibilityGranted ? "cleaning.full_detail" : "cleaning.settings.local_detail"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if state.suppressPreferencesPersistence {
                        Text(state.t("cleaning.settings.benchmark"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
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
                    if state.requiresHardwareConfirmation(for: profile) {
                        pendingHardwareChange = .systemProfile(profile)
                    } else {
                        state.applySystemProfile(profile)
                    }
                } label: {
                    profileRow(profile, selected: isSelected)
                }
                .buttonStyle(.plain)
                .disabled(state.systemProfileBusy)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .settingsAnchor(profile.titleKey)
            }
        } header: {
            Text(state.t("settings.section.profiles"))
                .settingsAnchor("settings.section.profiles")
        } footer: {
            Text(state.t("settings.profiles.subtitle"))
        }

        Section {
            alignedSwitchRow(
                state.t("settings.hotkeys.enable"),
                subtitle: state.t("settings.hotkeys.subtitle"),
                isOn: reduceMotion
                    ? $state.prefs.globalHotkeysEnabled
                    : $state.prefs.globalHotkeysEnabled.animation(SaumMotion.smooth)
            )
            .settingsAnchor("settings.hotkeys.enable")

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
        } header: {
            Text(state.t("settings.section.hotkeys")).settingsAnchor("settings.section.hotkeys")
        }
        .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.globalHotkeysEnabled)
    }

    private func profileRow(_ profile: SystemProfile, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        let status = selected ? state.systemProfileStatus : nil
        let needsRetry = status?.needsRetry == true
        let highContrast = contrast == .increased
        let busy = state.systemProfileBusy
        let ink = highContrast || busy ? Color.primary : Color.accentColor
        let indicator = needsRetry && !highContrast ? SaumPalette.warning : ink
        return HStack(spacing: 10) {
            profileEmblem(profile, selected: selected, ink: ink)
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                Text(state.t(profile.titleKey))
                    .fontWeight(selected ? .medium : .regular)
                    .foregroundStyle(.primary)
                Text(state.t(profile.subtitleKey))
                    .font(.subheadline)
                    .foregroundStyle(highContrast ? Color.primary : Color.secondary)
            }
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: SaumSpace.md)
            if let status {
                Text(state.t(status.titleKey))
                    .font(.subheadline)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(highContrast || needsRetry ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Image(systemName: needsRetry ? "arrow.clockwise" : (selected ? "circle.inset.filled" : "circle"))
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? indicator : (highContrast ? Color.primary : Color.secondary))
                .frame(width: 16)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, SaumSpace.sm)
        .padding(.vertical, SaumSpace.xs)
        .background {
            ZStack {
                if highContrast || reduceTransparency {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                    shape.strokeBorder(ink, lineWidth: SaumStroke.increased)
                } else {
                    shape.fill(LinearGradient(
                        colors: [Color.accentColor.opacity(0.10), Color.accentColor.opacity(0.035)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                }
            }
            .opacity(selected ? 1 : 0)
            .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: selected)
        }
        .background {
            if !busy { Color.clear.interactiveRow(cornerRadius: SaumRadius.tile) }
        }
        .contentShape(shape)
        .contentShape(.focusEffect, shape)
    }

    private func profileEmblem(_ profile: SystemProfile, selected: Bool, ink: Color) -> some View {
        let tile = RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
        return Image(systemName: profile.symbolName)
            .font(.body.weight(.semibold))
            .foregroundStyle(selected ? ink : Color.secondary)
            .frame(width: 28, height: 28)
            .background {
                if !reduceTransparency && contrast != .increased {
                    tile.fill(Color.accentColor.opacity(0.14))
                        .overlay {
                            tile.strokeBorder(
                                LinearGradient(colors: [.white.opacity(0.45), ink.opacity(0.16)], startPoint: .top, endPoint: .bottom),
                                lineWidth: SaumStroke.hairline
                            )
                        }
                        .opacity(selected ? 1 : 0)
                }
            }
            .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: selected)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var updatesSection: some View {
        let installed = state.installedReleaseInfo
        let isChecking = (state.updateCheckState == .checking)

        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: "Saum")
                            .font(.headline)
                        if installed.version.isPrerelease {
                            StatusBadge(text: state.t("settings.updates.prerelease_badge"), color: SaumPalette.warning)
                        }
                    }
                    Text(verbatim: "\(state.t("settings.updates.current_version")) · v\(installed.version.semanticVersion) (\(installed.buildNumber))")
                        .font(.subheadline)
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
            .settingsAnchor("settings.updates.check_now")

            Picker(state.t("settings.updates.channel"), selection: $state.prefs.updateChannel) {
                Text(state.t("settings.updates.channel.stable")).tag(UpdateChannel.stable)
                Text(state.t("settings.updates.channel.beta")).tag(UpdateChannel.beta)
            }
            .pickerStyle(.segmented)
            .padding(.vertical, SaumSpace.xxs)
            .settingsAnchor("settings.updates.channel")
            .onChange(of: state.prefs.updateChannel) { _, _ in
                state.handleUpdateChannelChanged()
            }

            alignedSwitchRow(
                state.t("settings.updates.auto_check"),
                subtitle: state.t("settings.updates.auto_check.subtitle"),
                isOn: $state.prefs.autoCheckUpdates
            )
            .settingsAnchor("settings.updates.auto_check")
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
            Text(state.t("settings.section.updates")).settingsAnchor("settings.section.updates")
        } footer: {
            Text(state.t("settings.updates.channel.footer"))
        }
    }

    private func hotkeyRow(_ action: GlobalHotkeyAction, isOn: Binding<Bool>) -> some View {
        SettingsHotkeyRow(state: state, action: action, isOn: isOn)
            .settingsAnchor(action.titleKey)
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
            .settingsAnchor("settings.notifications")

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
            .settingsAnchor("settings.runaway_threshold")

            Picker(state.t("settings.disk_write_threshold"), selection: $state.prefs.highDiskWriteAlertMBPerSec) {
                Text(state.f("settings.disk.limit_fmt", 80)).tag(80.0)
                Text(state.f("settings.disk.limit_fmt", 120)).tag(120.0)
                Text(state.f("settings.disk.limit_fmt", 250)).tag(250.0)
            }
            .pickerStyle(.menu)
            .settingsAnchor("settings.disk_write_threshold")
        } header: {
            Text(state.t("settings.section.alerts")).settingsAnchor("settings.section.alerts")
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
                    Text(state.t("settings.section.suppressed_alerts")).settingsAnchor("settings.section.suppressed_alerts")
                    Spacer()
                    Button(state.t("alerts.restore_all")) {
                        state.restoreAllSuppressedAnomalies()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .textCase(nil)
                }
            }
        }

        Section {
            Picker(state.t("settings.energy_threshold"), selection: $state.prefs.highEnergyThreshold) {
                Text(state.t("battery.energy.threshold.low")).tag(HighEnergyThreshold.low)
                Text(state.t("battery.energy.threshold.medium")).tag(HighEnergyThreshold.medium)
                Text(state.t("battery.energy.threshold.high")).tag(HighEnergyThreshold.high)
            }
            .pickerStyle(.menu)
            .settingsAnchor("settings.energy_threshold")

            alignedSwitchRow(
                state.t("settings.energy_include_system"),
                subtitle: state.t("settings.energy_include_system.subtitle"),
                isOn: $state.prefs.includeSystemInHighEnergy
            )
            .settingsAnchor("settings.energy_include_system")
        } header: {
            Text(state.t("settings.section.energy")).settingsAnchor("settings.section.energy")
        }

        Section {
            Toggle(state.t("settings.tabs.processes"), isOn: $state.prefs.showProcessesTab)
                .settingsAnchor("settings.tabs.processes")
            Toggle(state.t("settings.tabs.battery"), isOn: $state.prefs.showBatteryTab)
                .settingsAnchor("settings.tabs.battery")
            Toggle(state.t("settings.tabs.fans"), isOn: $state.prefs.showFansTab)
                .settingsAnchor("settings.tabs.fans")
            Toggle(state.t("settings.tabs.startup"), isOn: $state.prefs.showStartupTab)
                .settingsAnchor("settings.tabs.startup")
            Toggle(state.t("settings.tabs.ports"), isOn: $state.prefs.showPortsTab)
                .settingsAnchor("settings.tabs.ports")
            if state.prefs.showPortsTab {
                Toggle(state.t("settings.overview.caches"), isOn: $state.prefs.showCacheScannerInPorts)
                    .settingsAnchor("settings.overview.caches")
            }
        } header: {
            Text(state.t("settings.section.tabs")).settingsAnchor("settings.section.tabs")
        }

        Section {
            Toggle(state.t("settings.overview.cpu"), isOn: $state.prefs.showOverviewCPU)
                .settingsAnchor("settings.overview.cpu")
            Toggle(state.t("settings.overview.memory"), isOn: $state.prefs.showOverviewMemory)
                .settingsAnchor("settings.overview.memory")
            Toggle(state.t("settings.overview.disk"), isOn: $state.prefs.showOverviewDisk)
                .settingsAnchor("settings.overview.disk")
            Toggle(state.t("settings.overview.battery"), isOn: $state.prefs.showOverviewBattery)
                .settingsAnchor("settings.overview.battery")
            Toggle(isOn: $state.prefs.showTrustedAppleDevices) {
                Text(state.t("settings.overview.trusted_devices"))
                Text(state.t("settings.overview.trusted_devices_detail"))
            }
            .settingsAnchor("settings.overview.trusted_devices")
            Toggle(state.t("settings.overview.net_fans"), isOn: $state.prefs.showOverviewNetFans)
                .settingsAnchor("settings.overview.net_fans")
            Toggle(state.t("settings.overview.top_groups"), isOn: $state.prefs.showOverviewTopGroups)
                .settingsAnchor("settings.overview.top_groups")
            Toggle(state.t("settings.overview.sparklines"), isOn: $state.prefs.showOverviewSparklines)
                .settingsAnchor("settings.overview.sparklines")
        } header: {
            Text(state.t("settings.section.overview")).settingsAnchor("settings.section.overview")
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
        actionTitle: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if granted {
                Label {
                    Text(state.t("settings.shelf.perm.granted"))
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SaumPalette.normal)
                }
                .font(.subheadline.weight(.medium))
                .fixedSize()
            } else {
                Button(actionTitle ?? state.t("settings.shelf.perm.authorize"), action: action)
                    .controlSize(.small)
                    .fixedSize()
            }
        } label: {
            Text(title)
            Text(subtitle)
        }
    }
}
