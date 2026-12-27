import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    func syncWeatherMonitor() {
        updateWeatherMonitorConfiguration()
        if appState.prefs.notchShowWeatherGreeting {
            if !appState.suppressPreferencesPersistence {
                weatherMonitor.start()
            }
        } else {
            weatherMonitor.stop()
            pendingWeather = nil
            if model.phase == .weatherGreeting { collapse() }
        }
    }

    @discardableResult
    func receiveWeatherGreeting(_ notice: WeatherGreetingNotice, forceImmediate: Bool = false) -> Bool {
        guard isSurfaceActive, isPreviewSurface || forceImmediate || appState.prefs.notchShowWeatherGreeting else { return false }
        if forceImmediate || (!presentationPolicy.quiet && settingsPreview == nil && (model.phase == .collapsed || model.phase == .hoverPeek)) {
            showWeatherGreeting(notice)
        } else {
            pendingWeather = (notice, .now)
        }
        return true
    }

    @discardableResult
    func showNextPendingWeather() -> Bool {
        guard !presentationPolicy.quiet, let pendingWeather else { return false }
        self.pendingWeather = nil
        guard isPreviewSurface || appState.prefs.notchShowWeatherGreeting,
              NotchTransientQueuePolicy.isFresh(
                receivedAt: pendingWeather.receivedAt,
                now: .now,
                maxAge: NotchTransientQueuePolicy.weatherGreetingMaxAge
              ) else { return false }
        showWeatherGreeting(pendingWeather.notice)
        return true
    }

    func showWeatherGreeting(_ notice: WeatherGreetingNotice) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        cancelDetailsRevealTask()

        let start = ContinuousClock.now
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let wingWidth: CGFloat?
        if let geometry = peripheralMenuBarGeometry() {
            wingWidth = NotchWeatherGreetingCard.wingWidth(
                cutout: geometry.cutout,
                bar: geometry.bar,
                statusFrames: geometry.statusFrames
            )
        } else {
            wingWidth = nil
        }

        withAnimation(SaumMotion.Notch.adaptive(SaumMotion.Notch.hud, reduceMotion: reduceMotion)) {
            model.clearTransientPayloads(.allTransients, preserving: [.weather, .airPodsShowcase])
            model.weatherWingWidth = wingWidth
            model.weatherDetailsRevealed = reduceMotion
            model.weatherNotice = notice
            model.phase = .weatherGreeting
        }
        syncPanelMousePassThrough()

        let noticeID = notice.id
        if !reduceMotion {
            scheduleDelayedDetailReveal(
                startingAt: start,
                afterMilliseconds: SaumChoreography.contentDelayMs
            ) { [weak self] in
                guard let self, self.model.phase == .weatherGreeting,
                      self.model.weatherNotice?.id == noticeID else { return nil }
                return { self.model.weatherDetailsRevealed = true }
            }
        }
        scheduleHoverExitDismiss(
            startingAt: start,
            after: .milliseconds(5400),
            allowPointerApproach: false,
            cancelExisting: false
        ) { [weak self] in
            guard let self else { return false }
            return self.model.phase == .weatherGreeting && self.model.weatherNotice?.id == noticeID
        }
    }

    func scheduleWeatherAutoDismiss(afterSeconds seconds: Double) {
        guard !isPreviewSurface else { return }
        let noticeID = model.weatherNotice?.id
        scheduleHoverExitDismiss(after: .seconds(seconds), allowPointerApproach: true) { [weak self] in
            guard let self else { return false }
            return self.model.phase == .weatherGreeting && self.model.weatherNotice?.id == noticeID
        }
    }

    // MARK: - Zero-Polling System Monitors (Volume HUD, Bluetooth HID, Network, Battery Milestones, Focus Timer)

    func syncSystemEventMonitors() {
        syncSceneObservation()
        syncLyricVisibility()

        let nextCountdownHints = appState.prefs.notchShowCountdownHints
        if model.showCountdownHints != nextCountdownHints {
            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                model.showCountdownHints = nextCountdownHints
                if !nextCountdownHints {
                    countdownHintDismissTask?.cancel()
                    countdownHintDismissTask = nil
                    model.activeCountdownHint = nil
                }
            }
            syncCountdownHintAndScheduleTick()
            syncPanelMousePassThrough()
        }
        let allowLiveMonitors = !appState.suppressPreferencesPersistence && !isPreviewSurface

        if appState.prefs.notchShowVolumeHUD && allowLiveMonitors {
            volumeMonitor.start()
        } else {
            volumeMonitor.stop()
            if !appState.prefs.notchShowVolumeHUD, model.phase == .volumeHUD, model.volumeState?.kind == .volume {
                collapse()
            }
        }

        if appState.prefs.notchShowBrightnessHUD && allowLiveMonitors {
            brightnessMonitor.start()
        } else {
            brightnessMonitor.stop()
            if !appState.prefs.notchShowBrightnessHUD,
               model.phase == .volumeHUD,
               model.volumeState?.kind == .displayBrightness || model.volumeState?.kind == .keyboardBacklight {
                collapse()
            }
        }

        if appState.prefs.notchShowPrivacyIndicators && allowLiveMonitors {
            privacySensorMonitor.start()
        } else {
            privacySensorMonitor.stop()
            // In an isolated benchmark the fixture owns the snapshot until the next
            // simulated event. Preference synchronization must not end a recording.
            if !appState.prefs.notchShowPrivacyIndicators, model.privacySensorSnapshot != PrivacySensorSnapshot() {
                model.privacySensorSnapshot = PrivacySensorSnapshot()
                syncPanelMousePassThrough()
            }
            applyScenePolicy()
            if !appState.prefs.notchShowPrivacyIndicators {
                removePendingSystemEvent(.privacy)
                if model.phase == .systemEvent, case .privacy = model.systemEvent { collapse() }
            }
        }

        if appState.prefs.notchShowNetworkStatus && allowLiveMonitors {
            networkMonitor.start()
        } else {
            networkMonitor.stop()
            if !appState.prefs.notchShowNetworkStatus {
                removePendingSystemEvent(.network)
                if model.phase == .systemEvent, case .network = model.systemEvent { collapse() }
            }
        }

        if appState.prefs.notchShowBluetoothPeripherals && allowLiveMonitors {
            bluetoothHIDMonitor.start()
        } else {
            bluetoothHIDMonitor.stop()
            if !appState.prefs.notchShowBluetoothPeripherals {
                removePendingSystemEvent(.bluetooth)
                if model.phase == .systemEvent, case .bluetooth = model.systemEvent { collapse() }
            }
        }

        if !appState.prefs.notchShowBatteryMilestones {
            batteryMilestoneTracker.reset()
            removePendingSystemEvent(.battery)
            removePendingSystemEvent(.lowBattery)
            removePendingSystemEvent(.criticalBattery)
            if model.phase == .systemEvent, case .battery = model.systemEvent { collapse() }
        }

        if !appState.prefs.notchDropShelfEnabled {
            clearDropShelfContents()
            sensorDropTargeted = false
            panelDropTargeted = false
            dropUntargetTask?.cancel()
            dropUntargetTask = nil
            model.isDropTargeted = false
            if model.phase == .dropShelf {
                collapse()
            }
        }
        syncDropSensorPanel()

        if appState.prefs.notchShowNowPlaying && allowLiveMonitors {
            nowPlayingMonitor.desktopArtworkEnabled = appState.prefs.notchOnlineArtwork
            nowPlayingMonitor.start()
            appState.onMusicSamplingTick = { [weak self] in self?.nowPlayingMonitor.sampleDesktopPlayers() }
        } else {
            nowPlayingMonitor.stop()
            if !isPreviewSurface { appState.onMusicSamplingTick = nil }
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
            if !appState.prefs.notchShowNowPlaying {
                dismissNowPlayingAndClearTrack()
            }
        }
    }


    func presentVolumeHUD(_ next: NotchVolumeState) {
        let allowed = switch next.kind {
        case .volume: isPreviewSurface || appState.prefs.notchShowVolumeHUD
        case .displayBrightness, .keyboardBacklight: isPreviewSurface || appState.prefs.notchShowBrightnessHUD
        }
        guard isSurfaceActive, !presentationPolicy.quiet, allowed else { return }
        guard [.collapsed, .hoverPeek, .focusHUD, .weatherGreeting, .volumeHUD].contains(model.phase) else { return }
        hudDismissTask?.cancel()

        let alreadyVisible = (model.phase == .volumeHUD)
        let sameKind = alreadyVisible && (model.volumeState?.kind == next.kind)
        let prevState = sameKind ? model.volumeState : nil
        var nextImpulse = next.boundary == nil ? 0 : model.volumeBoundaryImpulse
        if let boundary = next.boundary, boundary != prevState?.boundary {
            volumeBoundaryStep += 1
            nextImpulse = boundary == .maximum ? volumeBoundaryStep : -volumeBoundaryStep
            performNotchHaptic(.levelChange)
        }

        if sameKind {
            // Container geometry is unchanged; mutate directly so the single-pass Animatable
            // liquid bar, speaker/sun glyphs, and numeric roll animate with zero conflicting parent transactions.
            model.volumeState = next
            model.volumeBoundaryImpulse = nextImpulse
        } else {
            withAnimation(notchAnimation(alreadyVisible ? SaumMotion.Notch.morph : SaumMotion.Notch.hud)) {
                model.clearTransientPayloads([.schedulePeek, .weather, .focusHUD, .systemEvent])
                model.volumeState = next
                model.volumeBoundaryImpulse = nextImpulse
                model.phase = .volumeHUD
            }
        }
        syncPanelMousePassThrough()

        guard !isPreviewSurface else { return }
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1450))
            guard !Task.isCancelled, let self, self.model.phase == .volumeHUD else { return }
            self.collapse()
        }
    }

    func handlePrivacySensorUpdate(snapshot: PrivacySensorSnapshot, notices: [PrivacySensorNotice]) {
        guard isSurfaceActive, appState.prefs.notchShowPrivacyIndicators else { return }
        let prev = model.privacySensorSnapshot
        let changedRestingDot = (model.showsPrivacyDotOnRightEar != snapshot.hasAnyActive)
            || (prev.cameraActive != snapshot.cameraActive)
            || (prev.microphoneActive != snapshot.microphoneActive)
            || (prev.screenRecordingActive != snapshot.screenRecordingActive)
        if changedRestingDot {
            refreshRestingSideClearance(animated: false)
            withAnimation(notchAnimation(SaumMotion.Notch.hud)) {
                model.privacySensorSnapshot = snapshot
            }
        } else {
            model.privacySensorSnapshot = snapshot
        }
        syncPanelMousePassThrough()
        applyScenePolicy()
        if let primary = notices.first(where: { $0.kind == .screenRecording })
            ?? notices.first(where: { $0.kind == .camera && !shouldSuppressCameraPrivacyNotice() })
            ?? notices.first(where: { $0.kind != .camera || !shouldSuppressCameraPrivacyNotice() }) {
            receiveSystemEvent(.privacy(primary))
        }
    }

    func showSystemEvent(
        _ payload: NotchSystemEventPayload,
        completingTimerAt completionDate: Date? = nil
    ) {
        cancelHoverAndDismissTasks()
        cancelDetailsRevealTask()

        let start = ContinuousClock.now
        let reduceMotion = motionAccessibilityOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let revealsDetailsImmediately = completionDate != nil
        let isInPlaceUpdate = model.phase == .systemEvent && model.systemEvent?.presentationID == payload.presentationID
        let wingWidth: CGFloat? = isInPlaceUpdate
            ? model.systemEventWingWidth
            : peripheralMenuBarGeometry().flatMap {
                NotchSystemEventCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
            }

        let preserveSchedule = model.isPersistentSchedulePeek
            && (model.previewEvent?.startDate ?? .distantPast) > Date()
        let preservedPayloads: NotchIslandModel.TransientPayloadMask = preserveSchedule
            ? [.systemEvent, .airPodsShowcase, .schedulePeek]
            : [.systemEvent, .airPodsShowcase]

        withAnimation(SaumMotion.Notch.adaptive(isInPlaceUpdate ? SaumMotion.Notch.morph : SaumMotion.Notch.hud, reduceMotion: reduceMotion)) {
            if let completionDate {
                model.clockTick = completionDate
                model.activeTimer = nil
                countdownHintTask?.cancel()
                countdownHintTask = nil
                countdownHintDismissTask?.cancel()
                countdownHintDismissTask = nil
                model.activeCountdownHint = nil
            }
            model.clearTransientPayloads(.allTransients, preserving: preservedPayloads)
            model.systemEventWingWidth = wingWidth
            model.systemEventDetailsRevealed = reduceMotion || isInPlaceUpdate || revealsDetailsImmediately
            model.systemEvent = payload
            model.phase = .systemEvent
        }
        syncPanelMousePassThrough()

        let stableID = payload.stableID
        let holdMs: Int = switch payload {
        case .timerComplete: 12_000
        case .processExited: 8_000
        case .keepAwakeReleased(let notice):
            if case .processExited = notice.reason { 8_000 } else { 4_800 }
        case .listeningMode: 2_600
        default: 4_200
        }
        if !reduceMotion && !isInPlaceUpdate && !revealsDetailsImmediately {
            scheduleDelayedDetailReveal(
                startingAt: start,
                afterMilliseconds: SaumChoreography.contentDelayMs
            ) { [weak self] in
                guard let self, self.model.phase == .systemEvent,
                      self.model.systemEvent?.stableID == stableID else { return nil }
                return { self.model.systemEventDetailsRevealed = true }
            }
        }
        scheduleHoverExitDismiss(
            startingAt: start,
            after: .milliseconds(holdMs),
            allowPointerApproach: false,
            protectControlFocus: true
        ) { [weak self] in
            guard let self else { return false }
            return self.model.phase == .systemEvent && self.model.systemEvent?.stableID == stableID
        }
    }

    func scheduleSystemEventAutoDismiss(afterSeconds seconds: Double) {
        guard !isPreviewSurface else { return }
        let stableID = model.systemEvent?.stableID
        scheduleHoverExitDismiss(
            after: .seconds(seconds),
            allowPointerApproach: true,
            protectControlFocus: true
        ) { [weak self] in
            guard let self else { return false }
            return self.model.phase == .systemEvent && self.model.systemEvent?.stableID == stableID
        }
    }

    func presentProcessExitNotice(_ notice: ProcessExitNotice) {
        guard isSurfaceActive else { return }
        if !isPreviewSurface && !appState.suppressPreferencesPersistence {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        receiveSystemEvent(.processExited(notice), forceImmediate: true)
    }

    func activateProcessApp(pid: Int32) {
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate()
        }
        collapse(userInitiated: true)
    }

    func presentKeepAwakeReleaseNotice(_ notice: KeepAwakeReleaseNotice) {
        guard isSurfaceActive else { return }
        if !isPreviewSurface && !appState.suppressPreferencesPersistence,
           case .processExited = notice.reason {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        receiveSystemEvent(.keepAwakeReleased(notice), forceImmediate: true)
    }


    func scheduleDelayedDetailReveal(
        startingAt start: ContinuousClock.Instant,
        afterMilliseconds milliseconds: Int,
        stateChange: @escaping () -> (() -> Void)?
    ) {
        detailsRevealTask?.cancel()
        detailsRevealTask = Task { [weak self] in
            try? await Task.sleep(
                until: start.advanced(by: .milliseconds(milliseconds)),
                clock: .continuous
            )
            guard !Task.isCancelled, self != nil, let reveal = stateChange() else { return }
            withAnimation(SaumMotion.Notch.content) { reveal() }
        }
    }

    func scheduleHoverExitDismiss(
        startingAt start: ContinuousClock.Instant? = nil,
        after duration: Duration,
        allowPointerApproach: Bool,
        cancelExisting: Bool = true,
        protectControlFocus: Bool = false,
        isCurrentPresentation: @escaping () -> Bool
    ) {
        if cancelExisting { hudDismissTask?.cancel() }
        hudDismissTask = Task { [weak self] in
            guard let self, !self.isPreviewSurface else { return }
            if let start {
                try? await Task.sleep(until: start.advanced(by: duration), clock: .continuous)
            } else {
                try? await Task.sleep(for: duration)
            }
            guard !Task.isCancelled else { return }
            if allowPointerApproach { await self.allowPointerApproach() }
            guard !Task.isCancelled, isCurrentPresentation(), !self.isPointerInsideIsland else { return }
            if protectControlFocus, self.hasIslandControlFocus {
                self.scheduleHoverExitDismiss(
                    after: .seconds(1.8),
                    allowPointerApproach: false,
                    cancelExisting: false,
                    protectControlFocus: true,
                    isCurrentPresentation: isCurrentPresentation
                )
                return
            }
            self.collapse()
        }
    }

}
