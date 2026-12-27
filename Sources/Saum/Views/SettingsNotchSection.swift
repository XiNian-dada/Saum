import SwiftUI
import SaumCore

extension SettingsView {
    // MARK: - Notch Island (Grouped Preferences Sections)

    var hasVisibleNotchPermissions: Bool {
        state.prefs.notchShowCalendar
            || state.prefs.notchShowFocusPrompts
            || state.prefs.notchNotificationMode == .accessibilityBanner
            || state.prefs.notchNotificationMode == .notificationDatabase
    }

    private func notchHeader(_ key: String, samples: [NotchPreviewEffect]) -> some View {
        HStack {
            Text(state.t(key))
            Spacer()
            if state.hasHardwareNotchScreen, samples.count == 1, let sample = samples.first {
                Button {
                    state.onPreviewNotchEffect?(sample)
                } label: {
                    Label(state.t("settings.notch.quick_preview"), systemImage: "play.circle")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .textCase(nil)
                .help(state.t("settings.notch.preview_hint"))
                .accessibilityLabel(state.f("settings.notch.preview_section_fmt", state.t(key)))
            } else if state.hasHardwareNotchScreen {
                Menu {
                    ForEach(samples, id: \.rawValue) { effect in
                        Button(state.t(effect.titleKey)) {
                            state.onPreviewNotchEffect?(effect)
                        }
                    }
                } label: {
                    Label(state.t("settings.notch.quick_preview"), systemImage: "play.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.small)
                .textCase(nil)
                .help(state.t("settings.notch.preview_hint"))
                .accessibilityLabel(state.f("settings.notch.preview_section_fmt", state.t(key)))
            }
        }
    }

    @ViewBuilder
    var notchFormSections: some View {
        Section {
            if state.isAtollRunning {
                Label {
                    Text(state.t("settings.notch.atoll_conflict"))
                        .font(.subheadline)
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(contrast == .increased ? Color.primary : SaumPalette.warning)
                }
            }
            if !state.hasHardwareNotchScreen {
                Label {
                    Text(state.t("settings.notch.no_hardware_notch"))
                        .font(.subheadline)
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                } icon: {
                    Image(systemName: "macbook")
                        .foregroundStyle(.secondary)
                }
            }
            alignedSwitchRow(
                state.t("settings.notch.enable"),
                subtitle: state.t("settings.notch.enable.subtitle"),
                isOn: reduceMotion
                    ? $state.prefs.notchIslandEnabled
                    : $state.prefs.notchIslandEnabled.animation(SaumMotion.smooth)
            )
            .settingsAnchor("settings.notch.enable")
            if state.prefs.notchIslandEnabled {
                Toggle(state.t("settings.notch.hover_expand"), isOn: $state.prefs.notchHoverToExpand)
                    .settingsAnchor("settings.notch.hover_expand")
            }
        } header: {
            notchHeader("settings.notch.section.core", samples: [.hover, .expand, .schedule, .dropShelf])
                .settingsAnchor("settings.notch.section.core")
        }
        .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.notchIslandEnabled)

        if state.prefs.notchIslandEnabled {
            Section {
                Toggle(state.t("settings.notch.drop_shelf"), isOn: $state.prefs.notchDropShelfEnabled)
                    .settingsAnchor("settings.notch.drop_shelf")
                Toggle(state.t("settings.notch.system_pulse"), isOn: $state.prefs.notchShowSystemPulse)
                    .settingsAnchor("settings.notch.system_pulse")
                DisclosureGroup(state.t("scene.title"), isExpanded: $state.scenePreferencesExpanded) {
                    Toggle(state.t("scene.fullscreen"), isOn: $state.prefs.notchQuietFullScreen)
                    Toggle(state.t("scene.focus"), isOn: $state.prefs.notchQuietFocus)
                    alignedSwitchRow(state.t("scene.capture"), subtitle: state.t("scene.hint"), isOn: $state.prefs.notchPrivateDuringCapture)
                        .disabled(!state.prefs.notchShowPrivacyIndicators)
                    Toggle(state.t("scene.external"), isOn: $state.prefs.notchExternalFeedback)
                }
                .settingsAnchor("scene.title")
                SettingsNotchToolsView(state: state)
                    .settingsAnchor("settings.notch.pinned_tools")
            } header: {
                Text(state.t("settings.notch.section.tools"))
                    .settingsAnchor("settings.notch.section.tools")
            }

            Section {
                focusTimerPresetsRow
                    .settingsAnchor("settings.notch.timer_presets")
                Toggle(state.t("settings.notch.calendar"), isOn: $state.prefs.notchShowCalendar)
                    .settingsAnchor("settings.notch.calendar")
                alignedSwitchRow(
                    state.t("settings.notch.countdown_hints"),
                    subtitle: state.t("settings.notch.countdown_hints.help"),
                    isOn: $state.prefs.notchShowCountdownHints
                )
                .settingsAnchor("settings.notch.countdown_hints")
            } header: {
                Text(state.t("settings.notch.section.agenda"))
                    .settingsAnchor("settings.notch.section.agenda")
            }
        }

        if state.prefs.notchIslandEnabled {
            Section {
                Toggle(state.t("settings.notch.audio"), isOn: $state.prefs.notchShowAudioConnections)
                    .settingsAnchor("settings.notch.audio")
                Toggle(state.t("settings.notch.bluetooth_hid"), isOn: $state.prefs.notchShowBluetoothPeripherals)
                    .settingsAnchor("settings.notch.bluetooth_hid")
                Toggle(state.t("settings.notch.usb"), isOn: $state.prefs.notchShowUSBConnections)
                    .settingsAnchor("settings.notch.usb")
                Toggle(state.t("settings.notch.displays"), isOn: $state.prefs.notchShowDisplayConnections)
                    .settingsAnchor("settings.notch.displays")

                alignedSwitchRow(
                    state.t("settings.notch.airpods_case_open"),
                    subtitle: state.t("settings.notch.airpods_case_open.help"),
                    isOn: $state.prefs.notchAirPodsCaseOpenPopup
                )
                .settingsAnchor("settings.notch.airpods_case_open")
                if state.prefs.notchAirPodsCaseOpenPopup {
                    Toggle(state.t("settings.notch.airpods_custom_assets"), isOn: $state.prefs.notchAirPodsUseCustomAssets)
                        .settingsAnchor("settings.notch.airpods_custom_assets")
                    if state.prefs.notchAirPodsUseCustomAssets {
                        LabeledContent(state.t("settings.notch.airpods_assets_folder")) {
                            Button {
                                AirPodsShowcaseAssetResolver.openUserAssetsFolder()
                            } label: {
                                Label(state.t("notch.process_exit.open"), systemImage: "folder")
                            }
                            .accessibilityLabel(state.t("settings.notch.airpods_assets_folder"))
                        }
                        .settingsAnchor("settings.notch.airpods_assets_folder")
                    }
                }
            } header: {
                notchHeader("settings.notch.group.peripherals", samples: [
                    .airPodsConnect, .airPodsCaseOpen, .bluetoothKeyboard, .usbDrive, .usbEject, .displayConnect
                ])
                .settingsAnchor("settings.notch.group.peripherals")
            }
            .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.notchAirPodsCaseOpenPopup)

            Section {
                Toggle(state.t("settings.notch.downloads"), isOn: $state.prefs.notchShowDownloads)
                    .settingsAnchor("settings.notch.downloads")
                Toggle(state.t("settings.notch.volume_hud"), isOn: $state.prefs.notchShowVolumeHUD)
                    .settingsAnchor("settings.notch.volume_hud")
                Toggle(state.t("settings.notch.brightness_hud"), isOn: $state.prefs.notchShowBrightnessHUD)
                    .settingsAnchor("settings.notch.brightness_hud")
                Toggle(state.t("settings.notch.focus_prompts"), isOn: $state.prefs.notchShowFocusPrompts)
                    .settingsAnchor("settings.notch.focus_prompts")
                Toggle(state.t("settings.notch.battery_milestones"), isOn: $state.prefs.notchShowBatteryMilestones)
                    .settingsAnchor("settings.notch.battery_milestones")
                Toggle(state.t("settings.notch.privacy_indicators"), isOn: $state.prefs.notchShowPrivacyIndicators)
                    .settingsAnchor("settings.notch.privacy_indicators")
                Toggle(state.t("settings.notch.network_status"), isOn: $state.prefs.notchShowNetworkStatus)
                    .settingsAnchor("settings.notch.network_status")
            } header: {
                notchHeader("settings.notch.group.system_hud", samples: [
                    .downloadProgress, .downloadComplete, .volumeUp, .brightnessDisplay, .focusWork, .batteryLimitReached, .privacyCamera, .networkOffline
                ])
                .settingsAnchor("settings.notch.group.system_hud")
            }

            Section {
                Toggle(
                    state.t("settings.notch.now_playing"),
                    isOn: reduceMotion
                        ? $state.prefs.notchShowNowPlaying
                        : $state.prefs.notchShowNowPlaying.animation(SaumMotion.smooth)
                )
                .settingsAnchor("settings.notch.section.music")

                if state.prefs.notchShowNowPlaying {
                    alignedSwitchRow(state.t("settings.notch.artwork"), subtitle: state.t("settings.notch.artwork.help"), isOn: $state.prefs.notchOnlineArtwork)
                        .settingsAnchor("settings.notch.artwork")
                    alignedSwitchRow(state.t("settings.notch.lyrics"), subtitle: state.t("settings.notch.lyrics.help"), isOn: $state.prefs.notchShowLyrics)
                        .settingsAnchor("settings.notch.lyrics")
                    alignedSwitchRow(state.t("settings.notch.collapsed_lyrics"), subtitle: state.t("settings.notch.collapsed_lyrics.help"), isOn: $state.prefs.notchShowCollapsedLyrics)
                        .settingsAnchor("settings.notch.collapsed_lyrics")

                    capabilityPermissionRow(
                        title: state.t("settings.notch.desktop_music"),
                        subtitle: state.t("settings.notch.desktop_music.help"),
                        granted: state.hasAccessibilityPermission,
                        action: { state.onRequestAccessibilityPermission?() }
                    )
                    .settingsAnchor("settings.notch.desktop_music")
                }
            } header: {
                notchHeader("settings.notch.section.music", samples: [.nowPlaying])
            }
            .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.notchShowNowPlaying)

            Section(state.t("settings.notch.section.weather")) {
                Toggle(
                    state.t("settings.notch.weather"),
                    isOn: reduceMotion
                        ? $state.prefs.notchShowWeatherGreeting
                        : $state.prefs.notchShowWeatherGreeting.animation(SaumMotion.smooth)
                )
                .settingsAnchor("settings.notch.section.weather")

                if state.prefs.notchShowWeatherGreeting {
                    weatherGreetingSettingsBlock
                }
            }
            .onDisappear { cancelWeatherCitySearch() }
            .onChange(of: state.prefs.weatherLocationMode) { _, _ in cancelWeatherCitySearch() }
            .onChange(of: state.prefs.notchShowWeatherGreeting) { _, enabled in
                if !enabled { cancelWeatherCitySearch() }
            }
            .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.notchShowWeatherGreeting)
            .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.weatherLocationMode)
            .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.weatherGreetingCadence)

            Section {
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
                .pickerStyle(.menu)
                .settingsAnchor("settings.notch.section.notifications")

                if state.prefs.notchNotificationMode != .off {
                    if state.prefs.notchNotificationMode == .accessibilityBanner
                        || state.prefs.notchNotificationMode == .notificationDatabase {
                        alignedSwitchRow(
                            state.t("settings.notch.notif.other_devices"),
                            subtitle: state.t("settings.notch.notif.other_devices.subtitle"),
                            isOn: $state.prefs.notchNotificationIncludeMirroredDevices
                        )
                        .settingsAnchor("settings.notch.notif.other_devices")
                    }

                    Toggle(state.t("settings.notch.notif.mute_focus"), isOn: $state.prefs.notchNotificationMuteInFocus)
                        .settingsAnchor("settings.notch.notif.mute_focus")

                    alignedSwitchRow(
                        state.t("settings.notch.notif.hide_preview"),
                        subtitle: state.t("settings.notch.notif.hide_preview.subtitle"),
                        isOn: $state.prefs.notchNotificationHidePreview
                    )
                    .settingsAnchor("settings.notch.notif.hide_preview")
                    .disabled(state.prefs.notchNotificationPrivacyMode)

                    alignedSwitchRow(
                        state.t("settings.notch.notif.privacy_mode"),
                        subtitle: state.t("settings.notch.notif.privacy_mode.subtitle"),
                        isOn: $state.prefs.notchNotificationPrivacyMode
                    )
                    .settingsAnchor("settings.notch.notif.privacy_mode")
                }
            } header: {
                Text(state.t("settings.notch.section.notifications"))
            } footer: {
                if state.prefs.notchNotificationMode != .off {
                    Text(notchNotificationModeDescription)
                }
            }
            .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: state.prefs.notchNotificationMode)

            if hasVisibleNotchPermissions {
                let needsNotifAX = (state.prefs.notchNotificationMode == .accessibilityBanner)
                let needsNotifDB = (state.prefs.notchNotificationMode == .notificationDatabase)
                Section {
                    if state.prefs.notchShowCalendar {
                        capabilityPermissionRow(
                            title: state.t("settings.notch.perm.calendar"),
                            subtitle: state.t(state.calendarAccessStatus == .authorized
                                ? "settings.notch.perm.calendar.granted"
                                : "settings.notch.perm.calendar.missing"),
                            granted: state.calendarAccessStatus == .authorized,
                            actionTitle: state.t(state.calendarAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.calendar.connect"),
                            action: { state.onRequestCalendarAccess?() }
                        )
                        .settingsAnchor("settings.notch.perm.calendar")
                    }
                    if state.prefs.notchShowFocusPrompts {
                        capabilityPermissionRow(
                            title: state.t("settings.notch.perm.focus_detail"),
                            subtitle: state.t(state.hasDetailedFocusAccess
                                ? "settings.notch.perm.focus_granted"
                                : "settings.notch.perm.focus_basic"),
                            granted: state.hasDetailedFocusAccess,
                            action: { SystemActions.openFullDiskAccessSettings() }
                        )
                        .settingsAnchor("settings.notch.perm.focus_detail")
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
                        .settingsAnchor("settings.notch.perm.notif_ax")
                        if state.hasAccessibilityPermission && !state.hasNotchNotificationAXSubscription {
                            Label {
                                Text(state.t("settings.notch.perm.notif_ax_unavailable"))
                                    .font(.subheadline)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(contrast == .increased ? Color.primary : SaumPalette.warning)
                            }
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
                        .settingsAnchor("settings.notch.perm.notif_db")
                    }
                } header: {
                    HStack {
                        Text(state.t("settings.notch.section.permissions"))
                        Spacer()
                        Button(state.t("settings.notch.refresh_status")) {
                            state.onRefreshNotchStatus?()
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .textCase(nil)
                        .help(state.t("settings.notch.refresh_status.help"))
                    }
                }
            }
        }

        Section {
            DisclosureGroup(isExpanded: $isNotchPreviewExpanded) {
                Group {
                    Text(state.t(state.hasHardwareNotchScreen ? "settings.notch.preview_hint" : "settings.notch.no_hardware_notch"))
                        .font(.subheadline)
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(Self.notchPreviewCategories) { category in
                        SettingsNotchPreviewRowView(
                            categoryTitle: state.t(category.titleKey),
                            items: category.effects.map { effect in
                                SettingsNotchPreviewItem(
                                    effect: effect,
                                    title: state.t(effect.titleKey),
                                    helpText: effect == .usbUnsafeRemoval
                                        ? state.t("settings.notch.preview.usbUnsafeRemoval.help")
                                        : nil
                                )
                            },
                            isDisabled: !state.hasHardwareNotchScreen,
                            onTrigger: { effect in state.onPreviewNotchEffect?(effect) }
                        )
                        .equatable()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Label(state.t("settings.notch.preview_menu"), systemImage: "play.circle")
                    Spacer(minLength: 8)
                    Text(state.f("settings.notch.preview.count_fmt", NotchPreviewEffect.allCases.count))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .disclosureGroupStyle(SettingsNotchPreviewDisclosureStyle(state: state))
            .settingsAnchor("settings.notch.preview_menu")
        }
    }

    private static let notchPreviewCategories: [NotchPreviewCategory] = [
        NotchPreviewCategory("settings.notch.preview.island", [.hover, .expand, .collapse]),
        NotchPreviewCategory("settings.notch.preview.music", [.nowPlaying]),
        NotchPreviewCategory("settings.notch.downloads", [.downloadProgress, .downloadComplete]),
        NotchPreviewCategory("settings.notch.preview.timer", [.timerComplete, .processExited, .dropShelf]),
        NotchPreviewCategory("settings.notch.notifications", [.notification, .notificationPair, .notificationBurst, .alert]),
        NotchPreviewCategory("settings.notch.preview.agenda", [.schedule, .countdown]),
        NotchPreviewCategory("settings.notch.preview.focus", [.focusWork, .focusDND, .focusOff]),
        NotchPreviewCategory("settings.notch.preview.audio", [.headphonesConnect, .airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect, .airPodsListeningMode]),
        NotchPreviewCategory("settings.notch.preview.audio3D", [
            .airPodsPro3CaseOpen, .airPodsCaseOpen, .airPodsPro1CaseOpen,
            .airPodsGen4CaseOpen, .airPodsGen3CaseOpen, .airPodsGen1_2CaseOpen, .airPodsMaxShowcase,
            .powerbeatsPro2CaseOpen, .beatsEarbudsCaseOpen, .beatsSoloBudsCaseOpen, .beatsStudioBudsPlusCaseOpen,
            .beatsHeadphonesShowcase, .beatsSolo4Showcase, .beatsFlexShowcase, .beatsPillShowcase
        ]),
        NotchPreviewCategory("settings.notch.preview.bluetooth", [.bluetoothKeyboard, .bluetoothMouse]),
        NotchPreviewCategory("settings.notch.usb", [.usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval]),
        NotchPreviewCategory("settings.notch.displays", [.displayConnect, .displayDisconnect]),
        NotchPreviewCategory("settings.notch.preview.volume", [.volumeUp, .volumeMute, .brightnessDisplay]),
        NotchPreviewCategory("settings.notch.preview.power", [.powerConnected, .powerDisconnected]),
        NotchPreviewCategory("settings.notch.preview.battery", [.batteryLimitReached, .batteryLow, .keepAwakeLowBattery]),
        NotchPreviewCategory("settings.notch.preview.privacy", [.privacyCamera, .privacyMic, .privacyScreenRecording]),
        NotchPreviewCategory("settings.notch.preview.network", [.networkHotspot, .networkOffline]),
        NotchPreviewCategory("settings.notch.preview.weather", [.weatherSunny, .weatherRainCold]),
        NotchPreviewCategory("notch.capslock.title", [.capsOn, .capsOff])
    ]

    @ViewBuilder
    private var weatherGreetingSettingsBlock: some View {
        LabeledContent {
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
            .fixedSize()
        } label: {
            Text(state.t("settings.notch.weather.cadence"))
            Text(state.t(state.prefs.weatherGreetingCadence == .hourly
                ? "settings.notch.weather.cadence.hint.hourly"
                : "settings.notch.weather.cadence.hint.three_times"))
                .monospacedDigit()
        }
        .settingsAnchor("settings.notch.weather.cadence")

        alignedSwitchRow(
            state.t("settings.notch.weather.change_alerts"),
            subtitle: state.t("settings.notch.weather.change_alerts.subtitle"),
            isOn: $state.prefs.notchWeatherChangeAlerts
        )
        .settingsAnchor("settings.notch.weather.change_alerts")

        LabeledContent(state.t("settings.notch.weather.location_mode")) {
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
            .fixedSize()
        }
        .settingsAnchor("settings.notch.weather.location_mode")

        if state.prefs.weatherLocationMode == .manual {
            HStack(spacing: 8) {
                if let city = state.prefs.weatherManualCity {
                    Label(state.f("settings.notch.weather.current_city_fmt", city.displayLabel), systemImage: "mappin.and.ellipse")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    refreshWeatherButton
                } else {
                    Label(state.t("settings.notch.weather.city_unset"), systemImage: "mappin.slash")
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                TextField(state.t("settings.notch.weather.city_placeholder"), text: Binding(
                    get: { weatherCityQuery },
                    set: { query in
                        guard query != weatherCityQuery else { return }
                        cancelWeatherCitySearch()
                        weatherCityQuery = query
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .onSubmit { triggerWeatherCitySearch() }

                Button(state.t("settings.notch.weather.search")) {
                    triggerWeatherCitySearch()
                }
                .disabled(weatherCityQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearchingWeatherCity)
            }
            .settingsAnchor("settings.notch.weather.mode.manual")

            if isSearchingWeatherCity {
                HStack(spacing: 6) {
                    if !reduceMotion { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    Text(state.t("settings.notch.weather.searching"))
                        .font(.subheadline)
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                }
            } else if !weatherCityResults.isEmpty {
                VStack(spacing: 2) {
                    ForEach(weatherCityResults) { city in
                        let selected = state.prefs.weatherManualCity?.id == city.id
                        Button {
                            state.prefs.weatherManualCity = city
                            weatherCityResults = []
                            weatherCityQuery = ""
                            weatherSearchNoResults = false
                        } label: {
                            HStack(spacing: 8) {
                                Text(city.displayLabel)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(contrast == .increased ? Color.primary : Color.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(minHeight: 28)
                            .interactiveRow()
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(city.displayLabel)
                    }
                }
            } else if weatherSearchNoResults {
                Text(state.t("settings.notch.weather.no_results"))
                    .font(.subheadline)
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
            }
        } else {
            capabilityPermissionRow(
                title: state.t("settings.notch.weather.perm.title"),
                subtitle: state.t({
                    switch state.weatherLocationAccessStatus {
                    case .authorized: return "settings.notch.weather.perm.granted"
                    case .denied: return "settings.notch.weather.perm.denied"
                    case .notDetermined: return "settings.notch.weather.perm.missing"
                    }
                }()),
                granted: state.weatherLocationAccessStatus == .authorized,
                actionTitle: state.t(state.weatherLocationAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.location.use"),
                action: { state.onRequestWeatherLocationAccess?() }
            )
            .settingsAnchor("settings.notch.weather.perm.title")

            if state.weatherLocationAccessStatus == .authorized {
                HStack(spacing: 6) {
                    if let city = state.weatherDetectedCityName, !city.isEmpty {
                        Label(state.f("settings.notch.weather.auto_city_fmt", city), systemImage: "location.fill")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    refreshWeatherButton
                }
            }
        }
    }

    private var refreshWeatherButton: some View {
        Button(state.t("settings.notch.weather.test_now")) { state.onRefreshWeatherGreetingNow?() }
            .controlSize(.small)
            .fixedSize()
            .disabled(!state.hasHardwareNotchScreen)
            .help(state.t(state.hasHardwareNotchScreen ? "settings.notch.weather.test_now" : "settings.notch.no_hardware_notch"))
    }

    private func cancelWeatherCitySearch() {
        weatherSearchTask?.cancel()
        weatherSearchTask = nil
        isSearchingWeatherCity = false
        weatherCityResults = []
        weatherSearchNoResults = false
    }

    private func triggerWeatherCitySearch() {
        let query = weatherCityQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isSearchingWeatherCity else { return }
        isSearchingWeatherCity = true
        weatherSearchNoResults = false
        weatherSearchTask = Task {
            let results = await state.onSearchWeatherCities?(query) ?? []
            guard !Task.isCancelled else { return }
            weatherSearchTask = nil
            isSearchingWeatherCity = false
            weatherCityResults = results
            weatherSearchNoResults = results.isEmpty
        }
    }

    private var focusTimerPresetsRow: some View {
        let presets = UserPreferences.sanitizedFocusTimerPresets(state.prefs.focusTimerPresetsMinutes)
        let baseOptions = [1, 3, 5, 10, 15, 20, 25, 30, 40, 45, 50, 60, 90, 120]
        return LabeledContent {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { index in
                    let current = presets[index]
                    let options = Array(Set(baseOptions + [current])).sorted()
                    Picker(state.f("settings.notch.timer_preset_fmt", index + 1), selection: Binding(
                        get: { presets[index] },
                        set: { newValue in
                            var updated = UserPreferences.sanitizedFocusTimerPresets(state.prefs.focusTimerPresetsMinutes)
                            updated[index] = newValue
                            state.prefs.focusTimerPresetsMinutes = UserPreferences.sanitizedFocusTimerPresets(updated)
                        }
                    )) {
                        ForEach(options, id: \.self) { mins in
                            Text(state.f("notch.timer.preset_fmt", mins)).tag(mins)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .monospacedDigit()
                    .controlSize(.small)
                    .fixedSize()
                }

                Button {
                    state.prefs.focusTimerPresetsMinutes = UserPreferences.defaultFocusTimerPresetsMinutes
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.subheadline.weight(.medium))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(presets == UserPreferences.defaultFocusTimerPresetsMinutes)
                .help(state.t("settings.notch.timer_presets.reset"))
                .accessibilityLabel(state.t("settings.notch.timer_presets.reset"))
            }
        } label: {
            Text(state.t("settings.notch.timer_presets"))
            Text(state.f("settings.notch.timer_presets.help_fmt", state.prefs.primaryFocusTimerMinutes))
                .monospacedDigit()
        }
    }

    private var notchNotificationModeDescription: String {
        switch state.prefs.notchNotificationMode {
        case .off: return ""
        case .saumOnly: return state.t("settings.notch.notif_desc.saum")
        case .accessibilityBanner: return state.t("settings.notch.notif_desc.ax")
        case .notificationDatabase: return state.t("settings.notch.notif_desc.db")
        }
    }
}

private struct NotchPreviewCategory: Identifiable {
    let titleKey: String
    let effects: [NotchPreviewEffect]

    var id: String { titleKey }

    init(_ titleKey: String, _ effects: [NotchPreviewEffect]) {
        self.titleKey = titleKey
        self.effects = effects
    }
}

private struct SettingsNotchPreviewItem: Identifiable, Equatable {
    let effect: NotchPreviewEffect
    let title: String
    let helpText: String?

    var id: NotchPreviewEffect { effect }
}

private struct SettingsNotchPreviewRowView: View, @MainActor Equatable {
    let categoryTitle: String
    let items: [SettingsNotchPreviewItem]
    let isDisabled: Bool
    let onTrigger: (NotchPreviewEffect) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.categoryTitle == rhs.categoryTitle
            && lhs.items == rhs.items
            && lhs.isDisabled == rhs.isDisabled
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(categoryTitle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 116, alignment: .leading)
                .help(categoryTitle)
                .padding(.top, 3)

            SettingsPreviewFlowLayout(horizontalSpacing: SaumSpace.sm, verticalSpacing: SaumSpace.sm) {
                ForEach(items) { item in
                    previewChip(for: item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func previewChip(for item: SettingsNotchPreviewItem) -> some View {
        let button = Button {
            onTrigger(item.effect)
        } label: {
            Text(item.title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(SettingsPreviewChipButtonStyle(isDisabled: isDisabled))
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous))
        .disabled(isDisabled)
        .accessibilityIdentifier("notchPreview.\(item.effect.rawValue)")

        if let helpText = item.helpText {
            button.help(helpText).accessibilityHint(helpText)
        } else {
            button
        }
    }
}
