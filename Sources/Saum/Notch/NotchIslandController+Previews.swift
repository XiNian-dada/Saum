import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    /// Use the production surface and transitions with a separate queue. Real events keep their clocks and monitors.
    func playSettingsPreview(_ effect: NotchPreviewEffect, reduceAudioMotion: Bool = false) {
        guard !isSuspendedForBenchmark else { return }
        guard let screen = targetNotchScreen() else { return }
        settingsPreviewTask?.cancel()
        let preview = settingsPreview ?? NotchIslandController(appState: appState, isPreviewSurface: true)
        settingsPreview = preview
        preview.isSurfaceActive = true
        preview.onPeripheralPreviewCollapsed = nil
        preview.clearDeferredEjections()
        preview.cancelPendingTimers()
        preview.notificationQueue = NotchNotificationQueue()
        // Mirror the live resting ear state (in-progress schedule countdown ring, Focus, Caps Lock)
        // so the preview starts from and collapses seamlessly back into the user's real notch silhouette.
        preview.model.scheduleDigest = model.scheduleDigest
        preview.model.dayAgendas = model.dayAgendas
        preview.model.focusState = model.focusState
        preview.model.isCapsLockActive = model.isCapsLockActive
        preview.model.privacySensorSnapshot = PrivacySensorSnapshot()
        preview.model.clockTick = Date()
        preview.model.selectedDayOffset = 0
        preview.model.focusHUD = nil
        preview.model.previewEvent = nil
        preview.model.isPersistentSchedulePeek = false
        preview.model.usbNotice = nil
        preview.model.audioNotice = nil
        preview.model.audioInitialPose = nil
        preview.model.audioPlacementSteps = []
        preview.model.reduceAudioPreviewMotion = reduceAudioMotion
        preview.model.weatherNotice = nil
        preview.model.weatherWingWidth = nil
        preview.model.weatherDetailsRevealed = false
        preview.model.volumeState = nil
        preview.model.volumeBoundaryImpulse = 0
        preview.model.systemEvent = nil
        preview.model.systemEventWingWidth = nil
        preview.model.systemEventDetailsRevealed = false
        preview.model.activeTimer = nil
        preview.model.showTimerPresetBar = false
        preview.model.dropShelfItems = []
        preview.model.dropShelfIcons = [:]
        preview.model.dropShelfThumbnailIDs = []
        preview.model.isDropTargeted = false
        preview.model.nowPlayingTrack = nil
        preview.model.nowPlayingArtwork = nil
        preview.model.nowPlayingLyrics = nil
        preview.model.nowPlayingLyricsFailed = false
        preview.model.nowPlayingAccentColor = NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        preview.model.visibleNotifications = []
        preview.model.notificationOverflowCount = 0
        preview.model.isNotificationStackHovered = false
        preview.model.phase = .collapsed
        preview.updateScreenGeometry(for: screen)
        preview.model.showLyrics = appState.prefs.notchShowLyrics
        preview.model.showCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        preview.model.showCountdownHints = appState.prefs.notchShowCountdownHints
        preview.model.activeCountdownHint = nil
        preview.model.showCalendarSection = appState.prefs.notchShowCalendar
        preview.model.calendarAccess = .authorized
        preview.ensurePanel()
        preview.positionPanel(on: screen)
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        removeDismissMonitors()
        isPointerInsideIsland = false
        if model.phase == .notificationStack, model.isNotificationStackHovered {
            resumeNotificationExpirationAfterHover()
        }
        syncPanelVisibility()
        let duration: Duration? = switch effect {
        case .focusWork, .focusOff, .focusDND, .notification: .milliseconds(3400)
        case .notificationPair, .notificationBurst, .powerConnected, .powerDisconnected: .milliseconds(2800)
        case .capsOn, .capsOff, .hover: .milliseconds(1600)
        case .collapse: .zero
        case .expand, .schedule, .countdown, .alert: .seconds(5)
        case .weatherSunny, .weatherRainCold: .milliseconds(4200)
        case .volumeUp, .volumeMute, .brightnessDisplay: .milliseconds(2400)
        case .batteryLimitReached, .batteryLow, .keepAwakeLowBattery, .bluetoothKeyboard, .bluetoothMouse, .networkHotspot, .networkOffline, .airPodsListeningMode:
            .milliseconds(3600)
        case .privacyCamera, .privacyMic, .privacyScreenRecording:
            .milliseconds(2400)
        case .timerComplete, .processExited: .milliseconds(4200)
        case .dropShelf, .nowPlaying: .seconds(4)
        case .usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval, .displayConnect, .displayDisconnect,
             .headphonesConnect, .airPodsConnect, .airPodsCaseOpen, .airPodsPro3CaseOpen, .airPodsPro1CaseOpen,
             .airPodsGen4CaseOpen, .airPodsGen3CaseOpen, .airPodsGen1_2CaseOpen, .airPodsMaxShowcase,
             .powerbeatsPro2CaseOpen, .beatsEarbudsCaseOpen, .beatsSoloBudsCaseOpen, .beatsStudioBudsPlusCaseOpen,
             .beatsHeadphonesShowcase, .beatsSolo4Showcase, .beatsFlexShowcase, .beatsPillShowcase,
             .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect: nil
        }
        guard let duration else {
            // Let the event presenter own the same reading time and dismissal as a real attachment.
            if effect == .usbIPhone {
                preview.previewIPhoneVariantIndex = previewIPhoneVariantIndex
                previewIPhoneVariantIndex = (previewIPhoneVariantIndex + 1) % 4
            } else if effect == .usbIPad {
                preview.previewIPadVariantIndex = previewIPadVariantIndex
                previewIPadVariantIndex = (previewIPadVariantIndex + 1) % 3
            }
            preview.onPeripheralPreviewCollapsed = { [weak self] in self?.finishSettingsPreviewAfterCollapse() }
            preview.performSampleEffect(effect)
            return
        }
        // A collapse test starts expanded, including when it is the first button pressed.
        if effect == .collapse {
            preview.expand()
        } else {
            preview.performSampleEffect(effect)
        }
        settingsPreviewTask = Task { [weak self, weak preview] in
            guard !Task.isCancelled, let preview else { return }
            if effect == .collapse {
                try? await Task.sleep(for: .milliseconds(440))
                guard !Task.isCancelled else { return }
            }
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            preview.collapse()
            if [.privacyCamera, .privacyMic, .privacyScreenRecording].contains(effect) {
                // Keep persistent right-ear indicator dot clearly visible after the initial banner collapses.
                try? await Task.sleep(for: .milliseconds(3500))
                guard !Task.isCancelled else { return }
                preview.model.privacySensorSnapshot = PrivacySensorSnapshot()
            }
            self?.finishSettingsPreviewAfterCollapse()
        }
    }

    func finishSettingsPreviewAfterCollapse() {
        settingsPreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            self?.endSettingsPreview()
        }
    }

    func endSettingsPreview() {
        guard removeSettingsPreview() else { return }
        if isSurfaceActive {
            showPendingPeripheralIfPossible()
            if model.phase == .expanded { installDismissMonitors() }
        }
        syncPanelVisibility()
    }

    /// Creates the exact production `NotchIslandSurfaceView` for embedding inside the Onboarding stage
    /// (zero fake mockups, 100% identical glyphs, layout, typography, and springs to the physical notch).
    func makeEmbeddedSurfaceView() -> AnyView {
        AnyView(
            NotchIslandSurfaceView(
                previewMusic: true,
                appState: appState,
                model: model,
                onTapNotch: {},
                onOpenMainPopover: {},
                onOpenSettings: {},
                onTriggerMenuBarShelf: {},
                onRequestCalendarAccess: {},
                onDismissSchedulePeek: {},
                onSelectDayOffset: { [weak self] offset in
                    self?.model.selectedDayOffset = offset
                },
                onOpenNotification: { _ in },
                onDismissNotification: { _ in },
                onDismissAllNotifications: {},
                onStartTimer: { _, _ in },
                onExtendTimer: { _ in },
                onToggleTimerPause: {},
                onCancelTimer: {},
                onToggleTimerPresets: {},
                onStartKeepAwakeTimed: { _ in },
                onStartKeepAwakeIndefinite: {},
                onStopKeepAwake: {},
                onToggleKeepAwakePresets: {},
                onOpenDropShelf: {},
                onCaptureScreenshot: {},
                onPasteDropShelf: {},
                onRevealDropItem: { _ in },
                onRemoveDropItem: { _ in },
                onClearDropShelf: {},
                onAirDropShelf: {},
                onOpenNowPlaying: {},
                onToggleNowPlayingPlayPause: { [weak self] in
                    self?.toggleNowPlayingPlayPause()
                },
                onPreviousNowPlayingTrack: {},
                onNextNowPlayingTrack: {},
                onSeekNowPlaying: { [weak self] fraction in
                    self?.seekNowPlaying(to: fraction)
                },
                onToggleNowPlayingLyrics: { [weak self] in
                    self?.toggleNowPlayingLyrics()
                },
                onOpenNowPlayingApp: {},
                onOpenAgendaFromMusic: {},
                onConnectAirPodsShowcase: { [weak self] in
                    self?.connectAirPodsFromShowcase()
                },
                onDismissAirPodsShowcase: { [weak self] in
                    self?.airPodsProximityMonitor.dismissManually()
                    self?.collapse(userInitiated: true)
                },
                onAirPodsShowcaseFrontAligned: { [weak self] in
                    self?.handleAirPodsShowcaseFrontAligned()
                },
                onActivateProcessApp: { _ in },
                onCollapse: {}
            )
        )
    }

    /// Plays the exact production preview choreography on this embedded showcase controller
    /// (no floating panel created, no system monitors started).
    func playEmbeddedShowcase(_ effect: NotchPreviewEffect) {
        guard isEmbeddedShowcase else { return }
        isSurfaceActive = true
        onPeripheralPreviewCollapsed = nil
        clearDeferredEjections()
        cancelPendingTimers()
        notificationQueue = NotchNotificationQueue()

        model.hasHardwareNotch = true
        model.notchWidth = 184
        model.notchHeight = 32
        model.restingSideClearance = 160
        model.hardwareNotchCenterOffset = 0
        model.clockTick = Date()
        model.selectedDayOffset = 0
        model.privacySensorSnapshot = PrivacySensorSnapshot()
        model.focusHUD = nil
        model.previewEvent = nil
        model.isPersistentSchedulePeek = false
        model.usbNotice = nil
        model.audioNotice = nil
        model.audioInitialPose = nil
        model.audioPlacementSteps = []
        model.reduceAudioPreviewMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.weatherNotice = nil
        model.weatherWingWidth = nil
        model.weatherDetailsRevealed = false
        model.volumeState = nil
        model.volumeBoundaryImpulse = 0
        model.systemEvent = nil
        model.systemEventWingWidth = nil
        model.systemEventDetailsRevealed = false
        model.activeTimer = nil
        model.showTimerPresetBar = false
        model.dropShelfItems = []
        model.dropShelfIcons = [:]
        model.dropShelfThumbnailIDs = []
        model.isDropTargeted = false
        model.nowPlayingTrack = nil
        model.nowPlayingArtwork = nil
        model.nowPlayingLyrics = nil
        model.nowPlayingLyricsFailed = false
        model.nowPlayingAccentColor = NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        model.visibleNotifications = []
        model.notificationOverflowCount = 0
        model.isNotificationStackHovered = false
        model.showLyrics = appState.prefs.notchShowLyrics
        model.showCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        model.showCalendarSection = appState.prefs.notchShowCalendar
        model.calendarAccess = .authorized
        model.phase = .collapsed

        performSampleEffect(effect)
    }

    func syncEmbeddedMusicLyrics() {
        guard isEmbeddedShowcase, isSurfaceActive else { return }
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.showLyrics = appState.prefs.notchShowLyrics
            model.showCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        }
        syncNowPlayingLyricsIfNeeded()
    }

    func showEmbeddedDisabledNotch() {
        guard isEmbeddedShowcase else { return }
        cancelPendingTimers()
        clearDeferredEjections()
        withAnimation(notchAnimation(SaumMotion.Notch.collapse)) {
            model.privacySensorSnapshot = PrivacySensorSnapshot()
            model.focusHUD = nil
            model.previewEvent = nil
            model.usbNotice = nil
            model.audioNotice = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.dropShelfItems = []
            model.nowPlayingTrack = nil
            model.nowPlayingArtwork = nil
            model.nowPlayingLyrics = nil
            model.visibleNotifications = []
            model.phase = .collapsed
        }
        isSurfaceActive = false
    }

    func teardownEmbeddedShowcase() {
        guard isEmbeddedShowcase else { return }
        cancelPendingTimers()
        clearDeferredEjections()
        onPeripheralPreviewCollapsed = nil
        isSurfaceActive = false
        model.phase = .collapsed
    }


    var settingsPreviewPhase: NotchIslandPhase? { settingsPreview?.model.phase }

    func performSampleEffect(_ effect: NotchPreviewEffect) {
        switch effect {
        case .hover: enterHoverPeek()
        case .expand: expand()
        case .collapse: collapse()
        case .focusWork, .focusDND:
            let mode = effect == .focusWork ? "com.apple.focus.work" : "com.apple.donotdisturb.mode.default"
            presentFocusHUD(for: FocusDatabaseParser.resolveState(activeIdentifier: mode, configurations: [:], language: appState.language))
        case .focusOff: presentFocusHUD(for: .inactive)
        case .notification: previewSingleNotification()
        case .notificationPair: previewPairedNotifications()
        case .notificationBurst: previewStackedNotifications()
        case .alert:
            let item = NotchNotificationItem(source: .saum, bundleIdentifier: Bundle.main.bundleIdentifier,
                appName: "Saum", title: appState.t("settings.notch.preview.alert"),
                body: appState.t("notch.preview.alert_body"), severity: .warning)
            handleIncomingNotification(item, icon: NSApp.applicationIconImage, axBanner: nil, bypassMuteAndMode: true)
        case .schedule, .countdown:
            previewSchedulePeek(countdown: effect == .countdown)
        case .powerConnected, .powerDisconnected:
            presentPowerChangeHUD(connected: effect == .powerConnected, percent: appState.battery?.chargePercent ?? 80)
        case .capsOn, .capsOff: presentCapsLockHUD(enabled: effect == .capsOn)
        case .displayConnect, .displayDisconnect:
            let name = Self.externalDisplays().sorted { $0.key < $1.key }.first?.value ?? appState.t("notch.display.unnamed")
            receiveUSBEvent(USBConnectionNotice(id: 2, name: name, kind: effect == .displayConnect ? .displayConnected : .displayDisconnected))
        case .usbEject, .usbUnsafeRemoval:
            receiveUSBEvent(USBConnectionNotice(id: 1, name: appState.t("notch.usb.sample_drive"), kind: effect == .usbEject ? .ejected : .unsafeRemoval))
        case .usbDisconnect:
            receiveUSBEvent(USBConnectionNotice(id: 1, name: appState.t("notch.usb.sample_drive"), kind: .disconnected, isStorageDevice: true))
        case .usbIPhone:
            let samples: [(String, USBConnectionNotice.AppleMobileDeviceVariant)] = [
                ("iPhone 16 Pro", .iPhoneDynamicIsland),
                ("iPhone 13", .iPhoneNotch),
                ("iPhone SE", .iPhoneSE),
                ("iPhone 8", .iPhoneClassic)
            ]
            let sample = samples[previewIPhoneVariantIndex % samples.count]
            receiveUSBEvent(USBConnectionNotice(id: .random(in: 1...UInt64.max), name: sample.0, kind: .accessory, category: .iPhone, mobileVariant: sample.1))
        case .usbIPad:
            let samples: [(String, USBConnectionNotice.AppleMobileDeviceVariant)] = [
                ("iPad Pro", .iPadPro),
                ("iPad mini", .iPadMini),
                ("iPad", .iPadHomeButton)
            ]
            let sample = samples[previewIPadVariantIndex % samples.count]
            receiveUSBEvent(USBConnectionNotice(id: .random(in: 1...UInt64.max), name: sample.0, kind: .accessory, category: .iPad, mobileVariant: sample.1))
        case .usbDevice:
            receiveUSBEvent(USBConnectionNotice(id: .random(in: 1...UInt64.max), name: appState.t("notch.usb.sample_device"), kind: .accessory))
        case .usbDrive:
            let attachment = UInt64.random(in: 1...UInt64.max)
            receiveUSBEvent(USBConnectionNotice(id: attachment, name: appState.t("notch.usb.sample_model"), kind: .storageConnected))
            receiveUSBEvent(USBConnectionNotice(id: attachment, name: appState.t("notch.usb.sample_drive"), kind: .volumeReady,
                usage: .init(total: 128_000_000_000, available: 82_000_000_000)))
        case .headphonesConnect:
            receiveAudioEvent(NotchAudioNotice(id: UUID().uuidString, kind: .headphones))
        case .airPodsConnect:
            let id = UUID().uuidString
            let name = appState.t("notch.audio.preview_name")
            let battery = NotchAudioNotice.Battery(leftPercent: 82, rightPercent: 85, casePercent: 41)
            let left = NotchAudioNotice.Placement(left: true, right: false)
            receiveAudioEvent(.init(id: id, kind: .airPods, model: .airPodsPro2, productID: AirPodsModel.airPodsPro2.defaultProductID, displayName: name, battery: battery, placement: left))
            let start = ContinuousClock.now
            settingsPreviewTask?.cancel()
            settingsPreviewTask = Task { [weak self] in
                var previous = left
                for (delay, placement) in [(820, NotchAudioNotice.Placement(left: true, right: true)),
                                           (1620, .init(left: false, right: true)), (2340, .init(left: false, right: false))] {
                    try? await Task.sleep(until: start.advanced(by: .milliseconds(delay)), clock: .continuous)
                    guard !Task.isCancelled, let self, model.audioNotice?.id == id, isSurfaceActive else { return }
                    updateAudioEvent(.init(id: id, kind: .airPods, model: .airPodsPro2, productID: AirPodsModel.airPodsPro2.defaultProductID, displayName: name, battery: battery,
                                           placement: placement, previousPlacement: previous))
                    previous = placement
                }
            }
        case .airPodsCaseOpen:
            previewAirPods3DShowcase(model: .airPodsPro2, displayName: "AirPods Pro 2")
        case .airPodsPro3CaseOpen:
            previewAirPods3DShowcase(model: .airPodsPro3, displayName: "AirPods Pro 3")
        case .airPodsPro1CaseOpen:
            previewAirPods3DShowcase(model: .airPodsPro1, displayName: "AirPods Pro", leftPercent: 91, rightPercent: 89, casePercent: 77)
        case .airPodsGen4CaseOpen:
            previewAirPods3DShowcase(model: .airPodsGen4, displayName: "AirPods 4", leftPercent: 95, rightPercent: 93, casePercent: 80)
        case .airPodsGen3CaseOpen:
            previewAirPods3DShowcase(model: .airPodsGen3, displayName: "AirPods (3)", leftPercent: 88, rightPercent: 90, casePercent: 72)
        case .airPodsGen1_2CaseOpen:
            previewAirPods3DShowcase(model: .airPodsGen1_2, displayName: "AirPods", leftPercent: 84, rightPercent: 86, casePercent: 68)
        case .airPodsMaxShowcase:
            previewAirPods3DShowcase(model: .airPodsMax, displayName: "AirPods Max", leftPercent: 88, rightPercent: nil, casePercent: nil)
        case .powerbeatsPro2CaseOpen:
            previewAirPods3DShowcase(model: .powerbeatsPro2, displayName: "Powerbeats Pro 2", leftPercent: 92, rightPercent: 94, casePercent: 81)
        case .beatsEarbudsCaseOpen:
            previewAirPods3DShowcase(model: .powerbeatsFit, displayName: "Powerbeats Fit", leftPercent: 90, rightPercent: 92, casePercent: 74)
        case .beatsSoloBudsCaseOpen:
            previewAirPods3DShowcase(model: .beatsSoloBuds, displayName: "Beats Solo Buds", leftPercent: 87, rightPercent: 85, casePercent: 68)
        case .beatsStudioBudsPlusCaseOpen:
            previewAirPods3DShowcase(model: .beatsStudioBudsPlus, displayName: "Beats Studio Buds +", leftPercent: 93, rightPercent: 91, casePercent: 79)
        case .beatsHeadphonesShowcase:
            previewAirPods3DShowcase(model: .beatsStudioPro, displayName: "Beats Studio Pro", leftPercent: 86, rightPercent: nil, casePercent: nil)
        case .beatsSolo4Showcase:
            previewAirPods3DShowcase(model: .beatsSolo4, displayName: "Beats Solo 4", leftPercent: 84, rightPercent: nil, casePercent: nil)
        case .beatsFlexShowcase:
            previewAirPods3DShowcase(model: .beatsFlex, displayName: "Beats Flex", leftPercent: 78, rightPercent: nil, casePercent: nil)
        case .beatsPillShowcase:
            previewAirPods3DShowcase(model: .beatsPill, displayName: "Beats Pill", leftPercent: 95, rightPercent: nil, casePercent: nil)
        case .airPodsGen4Connect:
            let battery = NotchAudioNotice.Battery(leftPercent: 94, rightPercent: 92, casePercent: 78)
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .airPodsGen4,
                                    productID: AirPodsModel.airPodsGen4.defaultProductID, displayName: "AirPods 4",
                                    battery: battery, placement: .init(left: true, right: true)))
        case .airPodsMaxConnect:
            let battery = NotchAudioNotice.Battery(mainPercent: 88)
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .airPodsMax,
                                    productID: AirPodsModel.airPodsMax.defaultProductID, displayName: "AirPods Max",
                                    battery: battery))
        case .beatsConnect:
            let battery = NotchAudioNotice.Battery(leftPercent: 89, rightPercent: 91, casePercent: 64)
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .powerbeatsFit,
                                    productID: AirPodsModel.powerbeatsFit.defaultProductID, displayName: "Powerbeats Fit",
                                    battery: battery, placement: .init(left: true, right: true)))
        case .airPodsListeningMode:
            let name = appState.t("notch.audio.preview_name")
            let key = "preview-airpods-mode"
            receiveSystemEvent(
                .listeningMode(AirPodsListeningModeNotice(deviceKey: key, deviceName: name, mode: .noiseCancellation, previousMode: .off)),
                forceImmediate: true
            )
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { @MainActor [weak self] in
                for (delayMs, nextMode, prevMode) in [(950, AirPodsListeningMode.transparency, AirPodsListeningMode.noiseCancellation),
                                                      (950, AirPodsListeningMode.adaptive, AirPodsListeningMode.transparency)] {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled, let self, self.isSurfaceActive,
                          case .listeningMode(let cur) = self.model.systemEvent, cur.deviceKey == key else { return }
                    self.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: key, deviceName: name, mode: nextMode, previousMode: prevMode)),
                        forceImmediate: true
                    )
                }
            }
        case .weatherSunny:
            let city = appState.prefs.weatherManualCity?.name ?? appState.t("notch.weather.sample_city")
            let snapshot = WeatherSnapshot(
                cityName: city,
                temperatureC: 20,
                apparentTemperatureC: 20,
                dailyHighC: 22,
                dailyLowC: 15,
                precipitationProbability: 10,
                condition: .clear,
                dailyCondition: .clear,
                isDay: true
            )
            let morningDate = Calendar.current.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date()
            let notice = WeatherGreetingComposer.compose(
                snapshot: snapshot,
                slot: .morning,
                at: morningDate,
                language: appState.language
            )
            receiveWeatherGreeting(notice, forceImmediate: true)
        case .weatherRainCold:
            let city = appState.prefs.weatherManualCity?.name ?? appState.t("notch.weather.sample_city")
            let snapshot = WeatherSnapshot(
                cityName: city,
                temperatureC: 6,
                apparentTemperatureC: 3,
                dailyHighC: 9,
                dailyLowC: 4,
                precipitationProbability: 85,
                condition: .rain,
                dailyCondition: .rain,
                isDay: false
            )
            let eveningDate = Calendar.current.date(bySettingHour: 19, minute: 30, second: 0, of: Date()) ?? Date()
            let notice = WeatherGreetingComposer.compose(
                snapshot: snapshot,
                slot: .evening,
                at: eveningDate,
                language: appState.language
            )
            receiveWeatherGreeting(notice, forceImmediate: true)
        case .batteryLimitReached:
            let limit = appState.prefs.chargeLimitPercent
            receiveSystemEvent(
                .battery(BatteryMilestoneNotice(kind: .chargeLimitReached(limitPercent: limit), chargePercent: limit)),
                forceImmediate: true
            )
        case .batteryLow:
            receiveSystemEvent(
                .battery(BatteryMilestoneNotice(kind: .low20, chargePercent: 20)),
                forceImmediate: true
            )
        case .keepAwakeLowBattery:
            receiveSystemEvent(
                .keepAwakeReleased(KeepAwakeReleaseNotice(reason: .lowBattery(percent: 19))),
                forceImmediate: true
            )
        case .bluetoothKeyboard:
            receiveSystemEvent(
                .bluetooth(BluetoothPeripheralNotice(
                    id: "preview-bt-keyboard",
                    name: appState.t("notch.bt.sample_keyboard"),
                    kind: .keyboard,
                    event: .connected,
                    batteryPercent: 84
                )),
                forceImmediate: true
            )
        case .bluetoothMouse:
            receiveSystemEvent(
                .bluetooth(BluetoothPeripheralNotice(
                    id: "preview-bt-mouse",
                    name: appState.t("notch.bt.sample_mouse"),
                    kind: .mouse,
                    event: .lowBattery,
                    batteryPercent: 12
                )),
                forceImmediate: true
            )
        case .volumeUp:
            presentVolumeHUD(NotchVolumeState(level: 0.46, isMuted: false))
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
                self.presentVolumeHUD(NotchVolumeState(level: 0.74, isMuted: false))
            }
        case .volumeMute:
            presentVolumeHUD(NotchVolumeState(level: 0.48, isMuted: false))
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
                self.presentVolumeHUD(NotchVolumeState(level: 0.48, isMuted: true))
            }
        case .brightnessDisplay:
            presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.42, isMuted: false))
            volumePreviewTask?.cancel()
            volumePreviewTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
                self.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.78, isMuted: false))
            }
        case .privacyCamera:
            model.privacySensorSnapshot = PrivacySensorSnapshot(cameraActive: true, cameraDeviceName: "FaceTime HD")
            receiveSystemEvent(
                .privacy(PrivacySensorNotice(kind: .camera, isActive: true, deviceName: "FaceTime HD")),
                forceImmediate: true
            )
        case .privacyMic:
            model.privacySensorSnapshot = PrivacySensorSnapshot(microphoneActive: true, microphoneDeviceName: "MacBook Pro")
            receiveSystemEvent(
                .privacy(PrivacySensorNotice(kind: .microphone, isActive: true, deviceName: "MacBook Pro")),
                forceImmediate: true
            )
        case .privacyScreenRecording:
            model.privacySensorSnapshot = PrivacySensorSnapshot(screenRecordingActive: true)
            receiveSystemEvent(
                .privacy(PrivacySensorNotice(kind: .screenRecording, isActive: true)),
                forceImmediate: true
            )
        case .networkHotspot:
            receiveSystemEvent(
                .network(NetworkTransitionNotice(kind: .connectedHotspot)),
                forceImmediate: true
            )
        case .networkOffline:
            receiveSystemEvent(
                .network(NetworkTransitionNotice(kind: .wentOffline)),
                forceImmediate: true
            )
        case .timerComplete:
            receiveSystemEvent(
                .timerComplete(id: UUID(), duration: 25 * 60, isBreak: false),
                forceImmediate: true
            )
        case .processExited:
            receiveSystemEvent(
                .processExited(ProcessExitNotice(
                    id: UUID(),
                    pid: 0,
                    name: "xcodebuild",
                    elapsedSeconds: 272,
                    appToActivatePID: nil,
                    appDisplayName: "Xcode"
                )),
                forceImmediate: true
            )
        case .dropShelf:
            let sample1 = NotchDropItem(
                url: URL(fileURLWithPath: "/tmp/Saum-Report.pdf"),
                fileName: "Saum-Report.pdf",
                isDirectory: false,
                fileSizeBytes: 420_000
            )
            let sample2 = NotchDropItem(
                url: URL(fileURLWithPath: "/tmp/Design-Mockup.png"),
                fileName: "Design-Mockup.png",
                isDirectory: false,
                fileSizeBytes: 1_280_000
            )
            dropShelfQueue = NotchDropShelfQueue(items: [sample1, sample2])
            model.dropShelfItems = [sample1, sample2]
            model.dropShelfIcons = [
                sample1.id: NSWorkspace.shared.icon(for: .pdf),
                sample2.id: NSWorkspace.shared.icon(for: .png)
            ]
            openDropShelf(targeted: false)
        case .nowPlaying:
            let cover = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
            let sampleTrack = NowPlayingTrack(
                source: .appleMusic,
                trackID: "preview:midnight-city",
                title: "Midnight City",
                artist: "M83",
                album: "Hurry Up, We're Dreaming",
                duration: 243,
                elapsedAtSnapshot: 78,
                snapshotDate: Date(),
                isPlaying: true
            )
            model.nowPlayingTrack = sampleTrack
            model.nowPlayingArtwork = cover.image
            model.nowPlayingAccentColor = cover.accent
            openNowPlaying()
        }
    }

    private func previewAirPods3DShowcase(
        model: AirPodsModel,
        displayName: String,
        leftPercent: Int? = 92,
        rightPercent: Int? = 94,
        casePercent: Int? = 76
    ) {
        let isOverEar = !model.hasChargingCase
        let openPacket = AirPodsProximityPacket(
            productID: model.defaultProductID,
            model: model,
            leftPercent: leftPercent,
            rightPercent: isOverEar ? nil : rightPercent,
            casePercent: isOverEar ? nil : casePercent,
            leftCharging: !isOverEar,
            rightCharging: !isOverEar,
            caseCharging: false,
            leftInEar: false,
            rightInEar: false,
            leftInCase: !isOverEar,
            rightInCase: !isOverEar,
            isLidOpen: true,
            lidOpenCounter: 1,
            rssi: -46
        )
        let openUpdate = AirPodsProximityMonitor.ShowcaseUpdate(
            packet: openPacket,
            displayName: displayName,
            isPairedToThisMac: true
        )
        presentAirPodsShowcase(openUpdate, forceImmediate: true)
        let start = ContinuousClock.now
        settingsPreviewTask?.cancel()
        settingsPreviewTask = Task { [weak self] in
            try? await Task.sleep(until: start.advanced(by: .milliseconds(2100)), clock: .continuous)
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .airPodsShowcase else { return }
            let wornPacket = AirPodsProximityPacket(
                productID: openPacket.productID,
                model: openPacket.model,
                leftPercent: leftPercent,
                rightPercent: isOverEar ? nil : rightPercent,
                casePercent: isOverEar ? nil : casePercent,
                leftCharging: false,
                rightCharging: !isOverEar,
                caseCharging: false,
                leftInEar: !isOverEar,
                rightInEar: false,
                leftInCase: false,
                rightInCase: !isOverEar,
                isLidOpen: true,
                lidOpenCounter: 1,
                rssi: -46
            )
            self.handoffAirPodsShowcaseToConnected(
                AirPodsProximityMonitor.ShowcaseUpdate(
                    packet: wornPacket,
                    displayName: displayName,
                    isPairedToThisMac: true
                )
            )
        }
    }

    func previewExpand() {
        guard isSurfaceActive else { return }
        expand()
    }

    func previewCollapse() {
        guard isSurfaceActive else { return }
        collapse(allowCountdownRestore: false)
    }

    func previewHoverPeek() {
        guard isSurfaceActive else { return }
        enterHoverPeek()
    }

    func previewFocusHUD() {
        guard isSurfaceActive else { return }
        let sample = model.focusState.isActive
            ? model.focusState
            : FocusModeState(
                isActive: true,
                modeIdentifier: "com.apple.donotdisturb.mode.default",
                displayName: appState.t("notch.focus.dnd"),
                symbolName: "moon.fill",
                tint: .indigo
            )
        presentFocusHUD(for: sample)
    }

    func previewSchedulePeek(countdown: Bool = false) {
        guard isSurfaceActive else { return }
        let now = Date()
        let event = model.scheduleDigest.displayEvents.first ?? CalendarEventSummary(
            id: "preview-upcoming",
            title: appState.t("notch.preview.sample_event_title"),
            startDate: now.addingTimeInterval(countdown ? 5 : 15 * 60),
            endDate: now.addingTimeInterval(45 * 60),
            isAllDay: false,
            calendarTitle: "Calendar",
            colorRed: 0.24,
            colorGreen: 0.58,
            colorBlue: 0.98,
            location: appState.t("notch.preview.sample_location")
        )
        presentSchedulePeek(for: event, now: now, persistent: countdown)
    }

    func injectBenchSampleData(focusActive: Bool, sampleEvents: [CalendarEventSummary]) {
        guard isSurfaceActive else { return }
        let now = Date()
        model.clockTick = now
        if focusActive {
            model.focusState = FocusModeState(
                isActive: true,
                modeIdentifier: "com.apple.focus.work",
                displayName: appState.t("notch.focus.work"),
                symbolName: "laptopcomputer",
                tint: .blue
            )
        } else {
            model.focusState = .inactive
        }
        model.calendarAccess = .authorized
        let digest = NotchSchedulePlanner.evaluate(
            events: sampleEvents,
            now: now,
            imminentLeadMinutes: 15,
            reminderLeadMinutes: 10
        )
        model.scheduleDigest = digest
        model.dayAgendas = NotchSchedulePlanner.buildDayAgendas(from: sampleEvents, now: now)
        model.visibleEventCount = min(2, digest.displayEvents.count)
        syncPanelMousePassThrough()
    }

    func injectBenchNowPlaying(track: NowPlayingTrack?, artwork: NSImage?, accent: NSColor?, lyrics: SongLyrics? = nil) {
        guard isSurfaceActive else { return }
        model.benchLyrics = lyrics
        handleNowPlayingUpdate(track: track, artwork: artwork, tint: accent)
    }

    func openNowPlayingForBench() {
        openNowPlaying()
    }

    func previewSelectDayOffset(_ offset: Int) {
        guard isSurfaceActive else { return }
        selectDayOffset(offset, haptic: false)
    }

    /// Previews a single crisp Apple-style notification banner inside the Notch Island.
    func previewSingleNotification() {
        guard isSurfaceActive else { return }
        let sample = NotchNotificationItem(
            id: "preview-single-\(UUID().uuidString)",
            source: .accessibilityBanner,
            bundleIdentifier: nil,
            appName: "Antigravity",
            title: "Antigravity",
            body: appState.t("notch.notif.preview_single_body"),
            isMirroredFromPhone: false
        )
        let icon = notificationMonitor.resolveLocalAppIcon(bundleIdentifier: nil, appName: "Antigravity")
        handleIncomingNotification(sample, icon: icon, axBanner: nil, bypassMuteAndMode: true)
    }

    /// Previews a burst of stacked notifications (expanding vertically up to 3 rows + overflow, with accelerated dismissal).
    func previewStackedNotifications() {
        guard isSurfaceActive else { return }
        dismissAllNotifications(userInitiated: false)
        let now = Date()
        let samples: [NotchNotificationItem] = [
            NotchNotificationItem(
                id: "preview-stack-1-\(UUID().uuidString)",
                source: .notificationDatabase,
                appName: appState.t("notch.notif.preview_meituan_app"),
                title: appState.t("notch.notif.preview_meituan_title"),
                body: appState.t("notch.notif.preview_meituan_body"),
                isMirroredFromPhone: true,
                receivedAt: now.addingTimeInterval(-0.6)
            ),
            NotchNotificationItem(
                id: "preview-stack-2-\(UUID().uuidString)",
                source: .notificationDatabase,
                appName: "QQ",
                title: appState.t("notch.notif.preview_chat_title"),
                body: appState.t("notch.notif.preview_chat_body"),
                isMirroredFromPhone: true,
                receivedAt: now.addingTimeInterval(-0.4)
            ),
            NotchNotificationItem(
                id: "preview-stack-3-\(UUID().uuidString)",
                source: .notificationDatabase,
                appName: "bilibili",
                title: "HOMOLAB",
                body: appState.t("notch.notif.preview_video_body"),
                isMirroredFromPhone: true,
                receivedAt: now.addingTimeInterval(-0.2)
            ),
            NotchNotificationItem(
                id: "preview-stack-4-\(UUID().uuidString)",
                source: .accessibilityBanner,
                appName: "Antigravity",
                title: "Antigravity",
                body: appState.t("notch.notif.preview_single_body"),
                isMirroredFromPhone: false,
                receivedAt: now
            )
        ]
        for item in samples {
            let icon = notificationMonitor.resolveLocalAppIcon(bundleIdentifier: item.bundleIdentifier, appName: item.appName)
            handleIncomingNotification(item, icon: icon, axBanner: nil, bypassMuteAndMode: true)
        }
    }

    func previewPairedNotifications() {
        for bundle in ["com.apple.finder", "com.apple.Safari"] {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let item = NotchNotificationItem(source: .notificationDatabase, bundleIdentifier: bundle,
                appName: name, title: name, body: appState.t("notch.notif.preview_chat_body"))
            handleIncomingNotification(item, icon: NSWorkspace.shared.icon(forFile: url.path),
                                       axBanner: nil, bypassMuteAndMode: true)
        }
    }

    /// Deterministic notification fixture injector for UI benchmarks and visual audits.
    func injectBenchNotificationStack(count: Int) {
        guard isSurfaceActive else { return }
        dismissAllNotifications(userInitiated: false)
        if count == 2 {
            previewPairedNotifications()
        } else if count <= 1 {
            previewSingleNotification()
        } else {
            previewStackedNotifications()
        }
    }

    /// Presents a Saum-originated system alert in the Notch Island when notification response is enabled.
    func presentSaumAlert(_ anomaly: Anomaly) {
        guard isSurfaceActive, appState.prefs.notchNotificationMode != .off else { return }
        let item = NotchNotificationItem(
            id: "saum-alert-\(anomaly.id)",
            source: .saum,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            appName: "Saum",
            title: anomaly.title,
            body: anomaly.detail,
            isMirroredFromPhone: false,
            severity: anomaly.severity,
            fingerprint: "saum|\(anomaly.id)|\(anomaly.detail)"
        )
        handleIncomingNotification(item, icon: nil, axBanner: nil, bypassMuteAndMode: anomaly.severity == .critical)
    }

}
