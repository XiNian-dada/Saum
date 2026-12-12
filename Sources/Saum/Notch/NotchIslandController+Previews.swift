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
        preview.model.clearTransientPayloads([.allTransients, .expandedControls], resetAuxiliaryLayout: true, resetDayOffset: true)
        preview.model.reduceAudioPreviewMotion = reduceAudioMotion
        preview.model.activeTimer = nil
        preview.model.clearDropShelfPresentation()
        preview.model.clearNowPlayingPresentation(resetAccentColor: true)
        preview.model.phase = .collapsed
        preview.updateScreenGeometry(for: screen)
        preview.model.language = appState.language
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
        case .dropShelf, .nowPlaying, .downloadProgress, .downloadComplete: .seconds(4)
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
            presentPendingDownload()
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
                onSelectDayOffset: { [weak self] offset in self?.model.selectedDayOffset = offset },
                onToggleNowPlayingPlayPause: { [weak self] in self?.toggleNowPlayingPlayPause() },
                onSeekNowPlaying: { [weak self] fraction in self?.seekNowPlaying(to: fraction) },
                onToggleNowPlayingLyrics: { [weak self] in self?.toggleNowPlayingLyrics() },
                onConnectAirPodsShowcase: { [weak self] in self?.connectAirPodsFromShowcase() },
                onDismissAirPodsShowcase: { [weak self] in
                    self?.airPodsProximityMonitor.dismissManually()
                    self?.collapse(userInitiated: true)
                },
                onAirPodsShowcaseFrontAligned: { [weak self] in self?.handleAirPodsShowcaseFrontAligned() }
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
        model.privacySensorSnapshot = PrivacySensorSnapshot()
        model.clearTransientPayloads([.allTransients, .expandedControls], resetAuxiliaryLayout: true, resetDayOffset: true)
        model.reduceAudioPreviewMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.activeTimer = nil
        model.clearDropShelfPresentation()
        model.clearNowPlayingPresentation(resetAccentColor: true)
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
            model.clearTransientPayloads([.allTransients, .expandedControls])
            model.clearDropShelfPresentation()
            model.clearNowPlayingPresentation()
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

    private struct ShowcasePreviewSpec {
        let model: AirPodsModel
        let name: String
        let left: Int?
        let right: Int?
        let casePercent: Int?
    }

    private static let showcasePreviewSpecs: [NotchPreviewEffect: ShowcasePreviewSpec] = [
        .airPodsCaseOpen: .init(model: .airPodsPro2, name: "AirPods Pro 2", left: 92, right: 94, casePercent: 76),
        .airPodsPro3CaseOpen: .init(model: .airPodsPro3, name: "AirPods Pro 3", left: 92, right: 94, casePercent: 76),
        .airPodsPro1CaseOpen: .init(model: .airPodsPro1, name: "AirPods Pro", left: 91, right: 89, casePercent: 77),
        .airPodsGen4CaseOpen: .init(model: .airPodsGen4, name: "AirPods 4", left: 95, right: 93, casePercent: 80),
        .airPodsGen3CaseOpen: .init(model: .airPodsGen3, name: "AirPods (3)", left: 88, right: 90, casePercent: 72),
        .airPodsGen1_2CaseOpen: .init(model: .airPodsGen1_2, name: "AirPods", left: 84, right: 86, casePercent: 68),
        .airPodsMaxShowcase: .init(model: .airPodsMax, name: "AirPods Max", left: 88, right: nil, casePercent: nil),
        .powerbeatsPro2CaseOpen: .init(model: .powerbeatsPro2, name: "Powerbeats Pro 2", left: 92, right: 94, casePercent: 81),
        .beatsEarbudsCaseOpen: .init(model: .powerbeatsFit, name: "Powerbeats Fit", left: 90, right: 92, casePercent: 74),
        .beatsSoloBudsCaseOpen: .init(model: .beatsSoloBuds, name: "Beats Solo Buds", left: 87, right: 85, casePercent: 68),
        .beatsStudioBudsPlusCaseOpen: .init(model: .beatsStudioBudsPlus, name: "Beats Studio Buds +", left: 93, right: 91, casePercent: 79),
        .beatsHeadphonesShowcase: .init(model: .beatsStudioPro, name: "Beats Studio Pro", left: 86, right: nil, casePercent: nil),
        .beatsSolo4Showcase: .init(model: .beatsSolo4, name: "Beats Solo 4", left: 84, right: nil, casePercent: nil),
        .beatsFlexShowcase: .init(model: .beatsFlex, name: "Beats Flex", left: 78, right: nil, casePercent: nil),
        .beatsPillShowcase: .init(model: .beatsPill, name: "Beats Pill", left: 95, right: nil, casePercent: nil)
    ]

    func performSampleEffect(_ effect: NotchPreviewEffect) {
        if let spec = Self.showcasePreviewSpecs[effect] {
            previewAirPods3DShowcase(
                model: spec.model,
                displayName: spec.name,
                leftPercent: spec.left,
                rightPercent: spec.right,
                casePercent: spec.casePercent
            )
            return
        }
        if performPeripheralSampleEffect(effect) || performSystemAndMediaSampleEffect(effect) {
            return
        }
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
            handleIncomingNotification(item, icon: resolveSaumAlertIcon(), axBanner: nil, bypassMuteAndMode: true)
        case .schedule, .countdown:
            previewSchedulePeek(countdown: effect == .countdown)
        case .powerConnected, .powerDisconnected:
            presentPowerChangeHUD(connected: effect == .powerConnected, percent: appState.battery?.chargePercent ?? 80)
        case .capsOn, .capsOff: presentCapsLockHUD(enabled: effect == .capsOn)
        default: break
        }
    }

    private func performPeripheralSampleEffect(_ effect: NotchPreviewEffect) -> Bool {
        switch effect {
        case .displayConnect, .displayDisconnect:
            let name = Self.externalDisplays().sorted { $0.key < $1.key }.first?.value ?? appState.t("notch.display.unnamed")
            receiveUSBEvent(USBConnectionNotice(id: 2, name: name, kind: effect == .displayConnect ? .displayConnected : .displayDisconnected))
        case .usbEject, .usbUnsafeRemoval:
            receiveUSBEvent(USBConnectionNotice(id: 1, name: appState.t("notch.usb.sample_drive"), kind: effect == .usbEject ? .ejected : .unsafeRemoval))
        case .usbDisconnect:
            receiveUSBEvent(USBConnectionNotice(id: 1, name: appState.t("notch.usb.sample_drive"), kind: .disconnected, isStorageDevice: true))
        case .usbIPhone:
            let samples: [(String, USBConnectionNotice.AppleMobileDeviceVariant)] = [
                ("iPhone 16 Pro", .iPhoneDynamicIsland), ("iPhone 13", .iPhoneNotch),
                ("iPhone SE", .iPhoneSE), ("iPhone 8", .iPhoneClassic)
            ]
            let sample = samples[previewIPhoneVariantIndex % samples.count]
            receiveUSBEvent(USBConnectionNotice(id: .random(in: 1...UInt64.max), name: sample.0, kind: .accessory, category: .iPhone, mobileVariant: sample.1))
        case .usbIPad:
            let samples: [(String, USBConnectionNotice.AppleMobileDeviceVariant)] = [
                ("iPad Pro", .iPadPro), ("iPad mini", .iPadMini), ("iPad", .iPadHomeButton)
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
            previewAirPodsSequentialConnect()
        case .airPodsGen4Connect:
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .airPodsGen4,
                                    productID: AirPodsModel.airPodsGen4.defaultProductID, displayName: "AirPods 4",
                                    battery: .init(leftPercent: 94, rightPercent: 92, casePercent: 78), placement: .init(left: true, right: true)))
        case .airPodsMaxConnect:
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .airPodsMax,
                                    productID: AirPodsModel.airPodsMax.defaultProductID, displayName: "AirPods Max",
                                    battery: .init(mainPercent: 88)))
        case .beatsConnect:
            receiveAudioEvent(.init(id: UUID().uuidString, kind: .airPods, model: .powerbeatsFit,
                                    productID: AirPodsModel.powerbeatsFit.defaultProductID, displayName: "Powerbeats Fit",
                                    battery: .init(leftPercent: 89, rightPercent: 91, casePercent: 64), placement: .init(left: true, right: true)))
        case .airPodsListeningMode:
            previewAirPodsListeningModeCycle()
        default:
            return false
        }
        return true
    }

    private func previewAirPodsSequentialConnect() {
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
    }

    private func previewAirPodsListeningModeCycle() {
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
    }

    private func previewTwoStepHUD(initial: NotchVolumeState, delayMs: Int, next: NotchVolumeState) {
        presentVolumeHUD(initial)
        volumePreviewTask?.cancel()
        volumePreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
            self.presentVolumeHUD(next)
        }
    }

    private func performSystemAndMediaSampleEffect(_ effect: NotchPreviewEffect) -> Bool {
        switch effect {
        case .weatherSunny, .weatherRainCold:
            let sunny = (effect == .weatherSunny)
            let city = appState.prefs.weatherManualCity?.name ?? appState.t("notch.weather.sample_city")
            let snapshot = WeatherSnapshot(
                cityName: city,
                temperatureC: sunny ? 20 : 6,
                apparentTemperatureC: sunny ? 20 : 3,
                dailyHighC: sunny ? 22 : 9,
                dailyLowC: sunny ? 15 : 4,
                precipitationProbability: sunny ? 10 : 85,
                condition: sunny ? .clear : .rain,
                dailyCondition: sunny ? .clear : .rain,
                isDay: sunny
            )
            let date = Calendar.current.date(bySettingHour: sunny ? 8 : 19, minute: 30, second: 0, of: Date()) ?? Date()
            receiveWeatherGreeting(
                WeatherGreetingComposer.compose(snapshot: snapshot, slot: sunny ? .morning : .evening, at: date, language: appState.language),
                forceImmediate: true
            )
        case .batteryLimitReached:
            let limit = appState.prefs.chargeLimitPercent
            receiveSystemEvent(.battery(.init(kind: .chargeLimitReached(limitPercent: limit), chargePercent: limit)), forceImmediate: true)
        case .batteryLow:
            receiveSystemEvent(.battery(.init(kind: .low20, chargePercent: 20)), forceImmediate: true)
        case .keepAwakeLowBattery:
            receiveSystemEvent(.keepAwakeReleased(.init(reason: .lowBattery(percent: 19))), forceImmediate: true)
        case .bluetoothKeyboard:
            receiveSystemEvent(.bluetooth(.init(id: "preview-bt-keyboard", name: appState.t("notch.bt.sample_keyboard"), kind: .keyboard, event: .connected, batteryPercent: 84)), forceImmediate: true)
        case .bluetoothMouse:
            receiveSystemEvent(.bluetooth(.init(id: "preview-bt-mouse", name: appState.t("notch.bt.sample_mouse"), kind: .mouse, event: .lowBattery, batteryPercent: 12)), forceImmediate: true)
        case .volumeUp:
            previewTwoStepHUD(initial: .init(level: 0.46, isMuted: false), delayMs: 260, next: .init(level: 0.74, isMuted: false))
        case .volumeMute:
            previewTwoStepHUD(initial: .init(level: 0.48, isMuted: false), delayMs: 220, next: .init(level: 0.48, isMuted: true))
        case .brightnessDisplay:
            previewTwoStepHUD(initial: .init(kind: .displayBrightness, level: 0.42, isMuted: false), delayMs: 260, next: .init(kind: .displayBrightness, level: 0.78, isMuted: false))
        case .privacyCamera:
            model.privacySensorSnapshot = PrivacySensorSnapshot(cameraActive: true, cameraDeviceName: "FaceTime HD")
            receiveSystemEvent(.privacy(.init(kind: .camera, isActive: true, deviceName: "FaceTime HD")), forceImmediate: true)
        case .privacyMic:
            model.privacySensorSnapshot = PrivacySensorSnapshot(microphoneActive: true, microphoneDeviceName: "MacBook Pro")
            receiveSystemEvent(.privacy(.init(kind: .microphone, isActive: true, deviceName: "MacBook Pro")), forceImmediate: true)
        case .privacyScreenRecording:
            model.privacySensorSnapshot = PrivacySensorSnapshot(screenRecordingActive: true)
            receiveSystemEvent(.privacy(.init(kind: .screenRecording, isActive: true)), forceImmediate: true)
        case .networkHotspot:
            receiveSystemEvent(.network(.init(kind: .connectedHotspot)), forceImmediate: true)
        case .networkOffline:
            receiveSystemEvent(.network(.init(kind: .wentOffline)), forceImmediate: true)
        case .timerComplete:
            receiveSystemEvent(.timerComplete(id: UUID(), duration: 25 * 60, isBreak: false), forceImmediate: true)
        case .processExited:
            receiveSystemEvent(.processExited(.init(id: UUID(), pid: 0, name: "xcodebuild", elapsedSeconds: 272, appToActivatePID: nil, appDisplayName: "Xcode")), forceImmediate: true)
        case .dropShelf:
            let sample1 = NotchDropItem(url: URL(fileURLWithPath: "/tmp/Saum-Report.pdf"), fileName: "Saum-Report.pdf", isDirectory: false, fileSizeBytes: 420_000)
            let sample2 = NotchDropItem(url: URL(fileURLWithPath: "/tmp/Design-Mockup.png"), fileName: "Design-Mockup.png", isDirectory: false, fileSizeBytes: 1_280_000)
            dropShelfQueue = NotchDropShelfQueue(items: [sample1, sample2])
            model.dropShelfItems = [sample1, sample2]
            model.dropShelfIcons = [sample1.id: NSWorkspace.shared.icon(for: .pdf), sample2.id: NSWorkspace.shared.icon(for: .png)]
            openDropShelf(targeted: false)
        case .downloadProgress, .downloadComplete:
            previewDownload(completed: effect == .downloadComplete)
        case .nowPlaying:
            let cover = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
            model.nowPlayingTrack = Self.makePreviewNowPlayingTrack(variant: 0)
            model.nowPlayingArtwork = cover.image
            model.nowPlayingAccentColor = cover.accent
            openNowPlaying()
        default:
            return false
        }
        return true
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

    func resolveSaumAlertIcon() -> NSImage? {
        if let appIcon = NSApp?.applicationIconImage {
            return appIcon
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            return NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
        }
        return nil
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
            severity: anomaly.severity
        )
        handleIncomingNotification(
            item,
            icon: resolveSaumAlertIcon(),
            axBanner: nil,
            bypassMuteAndMode: anomaly.severity == .critical
        )
    }

}
