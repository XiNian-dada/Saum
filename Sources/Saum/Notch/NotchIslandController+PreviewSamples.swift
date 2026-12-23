import AppKit
import SwiftUI
import SaumCore

/// Architecture: Builds deterministic preview payloads for benchmark and design surfaces.
/// Geometry invariant: Samples exercise the same model phases and dimensions as production presentation paths.
/// Lifecycle invariant: Preview generation avoids persistent preferences, external I/O, and live monitor ownership.
/// Troubleshooting: If a preview diverges, compare its phase payload with the corresponding controller action.

extension NotchIslandController {
    func preparePreviewSurface(reduceAudioMotion: Bool) {
        isSurfaceActive = true
        onPeripheralPreviewCollapsed = nil
        clearDeferredEjections()
        cancelPendingTimers()
        notificationQueue = NotchNotificationQueue()
        model.clockTick = Date()
        model.privacySensorSnapshot = PrivacySensorSnapshot()
        model.clearTransientPayloads([.allTransients, .expandedControls], resetAuxiliaryLayout: true, resetDayOffset: true)
        model.reduceAudioPreviewMotion = reduceAudioMotion
        model.activeTimer = nil
        model.clearDropShelfPresentation()
        model.clearNowPlayingPresentation(resetAccentColor: true)
        model.showLyrics = appState.prefs.notchShowLyrics
        model.showCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        model.showCalendarSection = appState.prefs.notchShowCalendar
        model.calendarAccess = .authorized
        model.phase = .collapsed
    }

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

    func performPeripheralSampleEffect(_ effect: NotchPreviewEffect) -> Bool {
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

    func previewAirPodsSequentialConnect() {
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

    func previewAirPodsListeningModeCycle() {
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

    func previewTwoStepHUD(initial: NotchVolumeState, delayMs: Int, next: NotchVolumeState) {
        presentVolumeHUD(initial)
        volumePreviewTask?.cancel()
        volumePreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.phase == .volumeHUD else { return }
            self.presentVolumeHUD(next)
        }
    }

    func performSystemAndMediaSampleEffect(_ effect: NotchPreviewEffect) -> Bool {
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

    func previewAirPods3DShowcase(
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
        let candidate = countdown ? model.scheduleDigest.continuousCountdownEvent : model.scheduleDigest.displayEvents.first
        // An ongoing, all-day or stale event cannot demonstrate a countdown.
        let event = candidate.flatMap { event -> CalendarEventSummary? in
            guard countdown else { return event }
            let lead = event.startDate.timeIntervalSince(now)
            guard !event.isAllDay, lead >= 5, lead <= NotchSchedulePlanner.defaultContinuousCountdownSeconds else { return nil }
            return event
        } ?? CalendarEventSummary(
            id: "preview-upcoming",
            title: appState.t("notch.preview.sample_event_title"),
            startDate: now.addingTimeInterval(countdown ? 5 : 15 * 60),
            endDate: now.addingTimeInterval(45 * 60),
            isAllDay: false,
            calendarTitle: appState.t("settings.notch.preview.agenda"),
            colorRed: 0.24,
            colorGreen: 0.58,
            colorBlue: 0.98,
            location: appState.t("notch.preview.sample_location")
        )
        presentSchedulePeek(for: event, now: now, persistent: countdown)
    }

}

extension NotchNowPlayingCardView {
    static func previewSyncedLyrics(for track: NowPlayingTrack, language: AppLanguage) -> SongLyrics? {
        let isZh = AppLanguage.resolveCode(for: language) == "zh-Hans"
        let baseMs = max(0, Int((track.elapsedAtSnapshot - 0.9) * 1000))
        func yrcLine(offsetMs: Int, tokens: [(String, Int)]) -> String {
            let lineStart = baseMs + offsetMs
            let totalDur = tokens.reduce(0) { $0 + $1.1 }
            var cursor = lineStart
            var body = "[\(lineStart),\(totalDur)]"
            for (token, duration) in tokens {
                body += "(\(cursor),\(duration),0)\(token)"
                cursor += duration
            }
            return body
        }
        let lines: [[(String, Int)]] = isZh
            ? [
                [("末", 260), ("班", 240), ("车", 320), ("沿", 300), ("着", 260), ("海", 480), ("岸", 560), ("驶", 340), ("过", 620)],
                [("夜", 280), ("色", 260), ("沿", 240), ("着", 240), ("霓", 360), ("虹", 420), ("温", 320), ("柔", 380), ("倾", 320), ("洒", 560)],
                [("风", 360), ("穿", 280), ("过", 260), ("空", 340), ("旷", 380), ("的", 220), ("午", 320), ("夜", 360), ("街", 340), ("道", 580)]
            ] : [
                [("Waiting ", 460), ("in ", 220), ("a ", 180), ("car ", 560), ("by ", 280), ("the ", 240), ("neon ", 540), ("shore", 720)],
                [("Waiting ", 460), ("for ", 240), ("a ", 180), ("ride ", 560), ("in ", 240), ("the ", 220), ("dark", 780)],
                [("The ", 240), ("city ", 460), ("is ", 260), ("my ", 320), ("church ", 580), ("tonight", 820)]
            ]
        return SongLyrics(wordTimed: lines.enumerated().map { yrcLine(offsetMs: $0.offset * 3400, tokens: $0.element) }.joined(separator: "\n"))
    }
}
