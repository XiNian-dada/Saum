import SwiftUI
import SaumCore

extension SettingsView {
    // MARK: - Notch Island (Core -> Events -> Music -> Weather -> Notifications -> Permissions -> Preview)

    var hasVisibleNotchPermissions: Bool {
        state.prefs.notchShowCalendar
            || state.prefs.notchShowFocusPrompts
            || state.prefs.notchNotificationMode == .accessibilityBanner
            || state.prefs.notchNotificationMode == .notificationDatabase
    }

    var notchCoreCard: some View {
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

    var notchEventsCard: some View {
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

    var notchMusicCard: some View {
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

    var notchWeatherCard: some View {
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

    var notchNotificationsCard: some View {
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

    var notchPermissionsCard: some View {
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

    var notchPreviewCard: some View {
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

    private var notchNotificationModeDescription: String {
        switch state.prefs.notchNotificationMode {
        case .off: return ""
        case .saumOnly: return state.t("settings.notch.notif_desc.saum")
        case .accessibilityBanner: return state.t("settings.notch.notif_desc.ax")
        case .notificationDatabase: return state.t("settings.notch.notif_desc.db")
        }
    }
}
