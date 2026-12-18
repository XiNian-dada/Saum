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
        preview.preparePreviewSurface(reduceAudioMotion: reduceAudioMotion)
        // Mirror the live resting ear state (in-progress schedule countdown ring, Focus, Caps Lock)
        // so the preview starts from and collapses seamlessly back into the user's real notch silhouette.
        preview.model.scheduleDigest = model.scheduleDigest
        preview.model.dayAgendas = model.dayAgendas
        preview.model.focusState = model.focusState
        preview.model.isCapsLockActive = model.isCapsLockActive
        preview.model.phase = .collapsed
        preview.updateScreenGeometry(for: screen)
        preview.model.language = appState.language
        preview.model.showCountdownHints = appState.prefs.notchShowCountdownHints
        preview.model.activeCountdownHint = nil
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
    func makeEmbeddedSurfaceView(reduceMotionOverride: Bool? = nil) -> AnyView {
        let actions = NotchSurfaceActions { [weak self] action in
            guard let self else { return }
            switch action {
            case .selectDayOffset(let offset): self.model.selectedDayOffset = offset
            case .toggleNowPlayingPlayPause: self.toggleNowPlayingPlayPause()
            case .seekNowPlaying(let fraction): self.seekNowPlaying(to: fraction)
            case .toggleNowPlayingLyrics: self.toggleNowPlayingLyrics()
            case .connectAirPodsShowcase: self.connectAirPodsFromShowcase()
            case .dismissAirPodsShowcase:
                self.airPodsProximityMonitor.dismissManually()
                self.collapse(userInitiated: true)
            case .airPodsShowcaseFrontAligned: self.handleAirPodsShowcaseFrontAligned()
            default: break
            }
        }
        return AnyView(
            NotchIslandSurfaceView(
                configuration: NotchSurfaceConfiguration(
                    previewMusic: true,
                    isBenchMode: false,
                    reduceMotionOverride: reduceMotionOverride
                ),
                services: NotchSurfaceServices(mirrorController: nil, audioOutputDevicesProvider: { [] }),
                actions: actions,
                appState: appState,
                model: model
            )
        )
    }

    /// Plays the exact production preview choreography on this embedded showcase controller
    /// (no floating panel created, no system monitors started).
    func playEmbeddedShowcase(_ effect: NotchPreviewEffect) {
        guard isEmbeddedShowcase else { return }
        preparePreviewSurface(
            reduceAudioMotion: motionAccessibilityOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        model.hasHardwareNotch = true
        model.notchWidth = 184
        model.notchHeight = 32
        model.restingSideClearance = 160
        model.hardwareNotchCenterOffset = 0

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

    struct ShowcasePreviewSpec {
        let model: AirPodsModel
        let name: String
        let left: Int?
        let right: Int?
        let casePercent: Int?
    }

    static let showcasePreviewSpecs: [NotchPreviewEffect: ShowcasePreviewSpec] = [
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
        let icon = notificationMonitor.previewIcon(for: sample)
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
            let icon = notificationMonitor.previewIcon(for: item)
            handleIncomingNotification(item, icon: icon, axBanner: nil, bypassMuteAndMode: true)
        }
    }

    func previewPairedNotifications() {
        for (bundle, name) in [("com.apple.finder", "Finder"), ("com.apple.Safari", "Safari")] {
            let item = NotchNotificationItem(source: .notificationDatabase, bundleIdentifier: bundle,
                appName: name, title: name, body: appState.t("notch.notif.preview_chat_body"))
            handleIncomingNotification(item, icon: notificationMonitor.previewIcon(for: item),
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
