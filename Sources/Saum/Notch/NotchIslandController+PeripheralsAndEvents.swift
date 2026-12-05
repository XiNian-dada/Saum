import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    func syncUSBMonitor() {
        if appState.prefs.notchShowUSBConnections {
            usbMonitor.start()
        } else {
            usbMonitor.stop()
            clearDeferredEjections()
            pendingUSB.clear(displayEvents: false)
            if model.phase == .usbConnection, model.usbNotice?.kind.isDisplay == false { collapse() }
        }
        if !appState.prefs.notchShowDisplayConnections {
            pendingUSB.clear(displayEvents: true)
            if model.phase == .usbConnection, model.usbNotice?.kind.isDisplay == true { collapse() }
        }
    }

    func syncAudioMonitor() {
        if appState.prefs.notchShowAudioConnections {
            if !appState.suppressPreferencesPersistence { audioMonitor.start() }
        } else {
            audioMonitor.stop()
            pendingAudio = nil
            if model.phase == .audioConnection { collapse() }
        }
        if appState.prefs.notchAirPodsCaseOpenPopup {
            if !appState.suppressPreferencesPersistence { airPodsProximityMonitor.start() }
        } else {
            airPodsProximityMonitor.stop()
            airPodsMorphTask?.cancel()
            airPodsMorphTask = nil
            if model.phase == .airPodsShowcase { collapse() }
        }
    }

    func syncWeatherMonitor() {
        weatherMonitor.updateConfiguration(
            mode: appState.prefs.weatherLocationMode,
            manualCity: appState.prefs.weatherManualCity,
            cadence: appState.prefs.weatherGreetingCadence,
            changeAlertsEnabled: appState.prefs.notchWeatherChangeAlerts,
            language: appState.language
        )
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
        if forceImmediate || (settingsPreview == nil && (model.phase == .collapsed || model.phase == .hoverPeek)) {
            showWeatherGreeting(notice)
        } else {
            pendingWeather = (notice, .now)
        }
        return true
    }

    @discardableResult
    func showNextPendingWeather() -> Bool {
        guard let pendingWeather else { return false }
        self.pendingWeather = nil
        guard isPreviewSurface || appState.prefs.notchShowWeatherGreeting,
              pendingWeather.receivedAt.duration(to: .now) <= .seconds(90) else { return false }
        showWeatherGreeting(pendingWeather.notice)
        return true
    }

    func showWeatherGreeting(_ notice: WeatherGreetingNotice) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()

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
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
            model.usbNotice = nil
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.focusHUD = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.weatherWingWidth = wingWidth
            model.weatherDetailsRevealed = reduceMotion
            model.weatherNotice = notice
            model.phase = .weatherGreeting
        }
        syncPanelMousePassThrough()

        let noticeID = notice.id
        hudDismissTask = Task { [weak self] in
            if !reduceMotion {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(SaumChoreography.contentDelayMs)), clock: .continuous)
                guard !Task.isCancelled, let self,
                      self.model.phase == .weatherGreeting,
                      self.model.weatherNotice?.id == noticeID else { return }
                withAnimation(SaumMotion.Notch.content) {
                    self.model.weatherDetailsRevealed = true
                }
            }
            guard let self, !self.isPreviewSurface else { return }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(5400)), clock: .continuous)
            guard !Task.isCancelled,
                  self.model.phase == .weatherGreeting,
                  self.model.weatherNotice?.id == noticeID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    func scheduleWeatherAutoDismiss(afterSeconds seconds: Double) {
        guard !isPreviewSurface else { return }
        hudDismissTask?.cancel()
        let noticeID = model.weatherNotice?.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self,
                  self.model.phase == .weatherGreeting,
                  self.model.weatherNotice?.id == noticeID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    // MARK: - Zero-Polling System Monitors (Volume HUD, Bluetooth HID, Network, Battery Milestones, Focus Timer)

    func syncSystemEventMonitors() {
        let lyricsToggled = model.showLyrics != appState.prefs.notchShowLyrics
        model.showLyrics = appState.prefs.notchShowLyrics
        let nextCollapsedLyrics = appState.prefs.notchShowCollapsedLyrics
        if model.showCollapsedLyrics != nextCollapsedLyrics {
            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                model.showCollapsedLyrics = nextCollapsedLyrics
                if !nextCollapsedLyrics { model.holdCollapsedLyricChin = false }
            }
            syncNowPlayingLyricsIfNeeded()
            syncNowPlayingTick()
            syncPanelMousePassThrough()
        } else if lyricsToggled {
            syncNowPlayingLyricsIfNeeded()
        }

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
            if model.privacySensorSnapshot != PrivacySensorSnapshot() {
                model.privacySensorSnapshot = PrivacySensorSnapshot()
                syncPanelMousePassThrough()
            }
            if !appState.prefs.notchShowPrivacyIndicators {
                if case .privacy = pendingSystemEvent?.payload { pendingSystemEvent = nil }
                if model.phase == .systemEvent, case .privacy = model.systemEvent { collapse() }
            }
        }

        if appState.prefs.notchShowNetworkStatus && allowLiveMonitors {
            networkMonitor.start()
        } else {
            networkMonitor.stop()
            if !appState.prefs.notchShowNetworkStatus {
                if case .network = pendingSystemEvent?.payload { pendingSystemEvent = nil }
                if model.phase == .systemEvent, case .network = model.systemEvent { collapse() }
            }
        }

        if appState.prefs.notchShowBluetoothPeripherals && allowLiveMonitors {
            bluetoothHIDMonitor.start()
        } else {
            bluetoothHIDMonitor.stop()
            if !appState.prefs.notchShowBluetoothPeripherals {
                if case .bluetooth = pendingSystemEvent?.payload { pendingSystemEvent = nil }
                if model.phase == .systemEvent, case .bluetooth = model.systemEvent { collapse() }
            }
        }

        if !appState.prefs.notchShowBatteryMilestones {
            batteryMilestoneTracker.reset()
            if case .battery = pendingSystemEvent?.payload { pendingSystemEvent = nil }
            if model.phase == .systemEvent, case .battery = model.systemEvent { collapse() }
        }

        if !appState.prefs.notchDropShelfEnabled {
            cancelDropShelfThumbnailTasks()
            dropShelfQueue.clear()
            model.dropShelfItems = []
            model.dropShelfIcons.removeAll(keepingCapacity: false)
            model.dropShelfThumbnailIDs.removeAll(keepingCapacity: false)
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
                lyricsLoadTask?.cancel()
                lyricsLoadTask = nil
                lyricsLoadingKey = nil
                if model.nowPlayingTrack != nil || model.nowPlayingLyrics != nil {
                    model.nowPlayingTrack = nil
                    model.nowPlayingArtwork = nil
                    model.nowPlayingLyrics = nil
                    model.nowPlayingLyricsFailed = false
                    syncPanelMousePassThrough()
                }
                if model.phase == .nowPlaying {
                    collapse()
                }
            }
        }
    }


    func presentVolumeHUD(_ next: NotchVolumeState) {
        let allowed = switch next.kind {
        case .volume: isPreviewSurface || appState.prefs.notchShowVolumeHUD
        case .displayBrightness, .keyboardBacklight: isPreviewSurface || appState.prefs.notchShowBrightnessHUD
        }
        guard isSurfaceActive, allowed else { return }
        guard [.collapsed, .hoverPeek, .focusHUD, .weatherGreeting, .volumeHUD].contains(model.phase) else { return }
        hudDismissTask?.cancel()

        let alreadyVisible = (model.phase == .volumeHUD)
        let sameKind = alreadyVisible && (model.volumeState?.kind == next.kind)
        let prevState = sameKind ? model.volumeState : nil
        let wasAtMax = prevState.map { !$0.isMuted && $0.level >= 0.995 } ?? false
        let wasAtMin = prevState.map { $0.isMuted || $0.level <= 0.005 } ?? false
        let hitMax = !next.isMuted && next.level >= 0.995
        let hitMin = next.isMuted || next.level <= 0.005
        var nextImpulse = model.volumeBoundaryImpulse
        if hitMax {
            volumeBoundaryStep += 1
            nextImpulse = volumeBoundaryStep
        } else if hitMin {
            volumeBoundaryStep += 1
            nextImpulse = -volumeBoundaryStep
        }
        if !isPreviewSurface && !appState.suppressPreferencesPersistence && ((hitMax && !wasAtMax) || (hitMin && !wasAtMin)) {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }

        if sameKind {
            // Container geometry is unchanged; mutate directly so the single-pass Animatable
            // liquid bar, speaker/sun glyphs, and numeric roll animate with zero conflicting parent transactions.
            model.volumeState = next
            model.volumeBoundaryImpulse = nextImpulse
        } else {
            withAnimation(notchAnimation(alreadyVisible ? SaumMotion.Notch.morph : SaumMotion.Notch.hud)) {
                model.previewEvent = nil
                model.isPersistentSchedulePeek = false
                model.weatherNotice = nil
                model.focusHUD = nil
                model.systemEvent = nil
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
        if let primary = notices.first(where: { $0.kind == .screenRecording })
            ?? notices.first(where: { $0.kind == .camera })
            ?? notices.first {
            receiveSystemEvent(.privacy(primary))
        }
    }

    func receiveSystemEvent(_ payload: NotchSystemEventPayload, forceImmediate: Bool = false) {
        guard isSurfaceActive else { return }
        let canInterruptImmediately: Bool = {
            if forceImmediate { return true }
            if case .timerComplete = payload {
                return model.phase != .expanded
            }
            if case .listeningMode = payload {
                if model.phase == .systemEvent, case .listeningMode = model.systemEvent {
                    return settingsPreview == nil
                }
            }
            return settingsPreview == nil
                && [.collapsed, .hoverPeek, .focusHUD, .weatherGreeting, .volumeHUD].contains(model.phase)
        }()
        if canInterruptImmediately {
            showSystemEvent(payload)
        } else {
            pendingSystemEvent = (payload, .now)
        }
    }

    @discardableResult
    func showNextPendingSystemEvent() -> Bool {
        guard let pending = pendingSystemEvent else { return false }
        pendingSystemEvent = nil
        let maxAge: Duration = {
            if case .timerComplete = pending.payload { return .seconds(60) }
            return .seconds(12)
        }()
        guard pending.receivedAt.duration(to: .now) <= maxAge else { return false }
        showSystemEvent(pending.payload)
        return true
    }

    func showSystemEvent(_ payload: NotchSystemEventPayload) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()

        let start = ContinuousClock.now
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let isInPlaceModeMorph: Bool = {
            guard model.phase == .systemEvent,
                  case .listeningMode(let current) = model.systemEvent,
                  case .listeningMode(let incoming) = payload else { return false }
            return current.deviceKey == incoming.deviceKey
        }()
        let wingWidth: CGFloat? = isInPlaceModeMorph
            ? model.systemEventWingWidth
            : peripheralMenuBarGeometry().flatMap {
                NotchSystemEventCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
            }

        withAnimation(SaumMotion.Notch.adaptive(isInPlaceModeMorph ? SaumMotion.Notch.morph : SaumMotion.Notch.hud, reduceMotion: reduceMotion)) {
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
            model.usbNotice = nil
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.weatherNotice = nil
            model.focusHUD = nil
            model.volumeState = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.systemEventWingWidth = wingWidth
            model.systemEventDetailsRevealed = reduceMotion || isInPlaceModeMorph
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
        hudDismissTask = Task { [weak self] in
            if !reduceMotion && !isInPlaceModeMorph {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(SaumChoreography.contentDelayMs)), clock: .continuous)
                guard !Task.isCancelled, let self,
                      self.model.phase == .systemEvent,
                      self.model.systemEvent?.stableID == stableID else { return }
                withAnimation(SaumMotion.Notch.content) {
                    self.model.systemEventDetailsRevealed = true
                }
            }
            guard let self, !self.isPreviewSurface else { return }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(holdMs)), clock: .continuous)
            guard !Task.isCancelled,
                  self.model.phase == .systemEvent,
                  self.model.systemEvent?.stableID == stableID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
        }
    }

    func scheduleSystemEventAutoDismiss(afterSeconds seconds: Double) {
        guard !isPreviewSurface else { return }
        hudDismissTask?.cancel()
        let stableID = model.systemEvent?.stableID
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self,
                  self.model.phase == .systemEvent,
                  self.model.systemEvent?.stableID == stableID else { return }
            if !self.isPointerInsideIsland {
                self.collapse()
            }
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

    func syncKeepAwakeState(_ state: KeepAwakeState?) {
        keepAwakeTickTask?.cancel()
        keepAwakeTickTask = nil
        model.keepAwakeState = state
        model.showKeepAwakePresetBar = false
        model.clockTick = Date()
        if isSurfaceActive {
            refreshRestingSideClearance(animated: false)
            syncPanelMousePassThrough()
            scheduleNextKeepAwakeTick()
        }
    }

    func toggleKeepAwakePresetBar() {
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.showTimerPresetBar = false
            model.showKeepAwakePresetBar.toggle()
        }
    }

    func scheduleNextKeepAwakeTick() {
        keepAwakeTickTask?.cancel()
        keepAwakeTickTask = nil
        guard isSurfaceActive,
              let awake = model.keepAwakeState,
              case .timed = awake.mode,
              let remaining = awake.remainingSeconds(at: Date()),
              remaining > 0.2 else {
            return
        }
        let sleepSeconds: TimeInterval
        if remaining <= 60.5 {
            let frac = remaining - floor(remaining)
            sleepSeconds = max(0.2, min(1.0, frac > 0.05 ? frac : 1.0))
        } else {
            let currentMinuteBucket = ceil(remaining / 60.0)
            let nextBoundary = max(60.0, (currentMinuteBucket - 1.0) * 60.0)
            sleepSeconds = max(0.5, remaining - nextBoundary + 0.05)
        }
        keepAwakeTickTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sleepSeconds))
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.keepAwakeState != nil else { return }
            self.model.clockTick = Date()
            self.scheduleNextKeepAwakeTick()
        }
    }

    func toggleDefaultFocusTimer() {
        guard isSurfaceActive else { return }
        if model.activeTimer != nil {
            toggleTimerPause()
        } else {
            startTimer(duration: TimeInterval(appState.prefs.primaryFocusTimerMinutes * 60), isBreak: false)
        }
    }

    func startTimer(duration: TimeInterval, isBreak: Bool = false) {
        guard isSurfaceActive else { return }
        let now = Date()
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.clockTick = now
            model.activeTimer = NotchTimerState(totalDuration: duration, startedAt: now, isBreak: isBreak)
            model.showTimerPresetBar = false
            model.showKeepAwakePresetBar = false
            if model.phase == .systemEvent {
                model.systemEvent = nil
                model.phase = .collapsed
            }
        }
        syncPanelMousePassThrough()
        scheduleNextTimerTick()
        syncCountdownHintAndScheduleTick()
    }

    func extendTimer(by delta: TimeInterval) {
        guard isSurfaceActive, let current = model.activeTimer else { return }
        let now = Date()
        let updated = current.extended(by: delta, at: now)
        guard updated != current else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.clockTick = now
            model.activeTimer = updated
        }
        scheduleNextTimerTick()
        syncCountdownHintAndScheduleTick()
    }

    func toggleTimerPause() {
        guard let current = model.activeTimer else { return }
        let now = Date()
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.clockTick = now
            model.activeTimer = current.isPaused ? current.resumed(at: now) : current.paused(at: now)
        }
        scheduleNextTimerTick()
        syncCountdownHintAndScheduleTick()
    }

    func cancelTimer() {
        timerTickTask?.cancel()
        timerTickTask = nil
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.activeTimer = nil
            model.showTimerPresetBar = false
            model.showKeepAwakePresetBar = false
        }
        syncCountdownHintAndScheduleTick()
        syncPanelMousePassThrough()
    }

    func toggleTimerPresetBar() {
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.showKeepAwakePresetBar = false
            model.showTimerPresetBar.toggle()
        }
    }

    /// Evaluates subtle sub-notch countdown milestone hints (quarter/half/whole hours, final 1m,
    /// and continuous final 15s) for whichever countdown currently owns the left-wing ring
    /// (in-progress calendar event or running focus timer), and schedules the exact next zero-polling wake.
    func syncCountdownHintAndScheduleTick() {
        countdownHintTask?.cancel()
        countdownHintTask = nil

        guard isSurfaceActive else {
            clearCountdownHint(animated: false)
            return
        }

        let now = Date()
        let activeSource: (source: NotchCountdownHint.Source, totalDuration: TimeInterval, remaining: TimeInterval)? = {
            if let urgent = model.scheduleDigest.urgentEvent, urgent.isInProgress(at: now) {
                let total = max(1, urgent.endDate.timeIntervalSince(urgent.startDate))
                let rem = urgent.remainingSeconds(at: now)
                if rem > 0.2 {
                    return (
                        .schedule(
                            eventID: urgent.id,
                            title: urgent.title,
                            colorRed: urgent.colorRed,
                            colorGreen: urgent.colorGreen,
                            colorBlue: urgent.colorBlue
                        ),
                        total,
                        rem
                    )
                }
            }
            if let timer = model.activeTimer, !timer.isPaused, !timer.isFinished(at: now) {
                let rem = timer.remainingSeconds(at: now)
                if rem > 0.2 {
                    return (.timer(timerID: timer.id), timer.totalDuration, rem)
                }
            }
            return nil
        }()

        guard let active = activeSource else {
            clearCountdownHint(animated: true)
            return
        }

        let hintsEnabled = model.showCountdownHints
        var nextMilestoneWake: TimeInterval?

        if hintsEnabled {
            let eval = NotchCountdownHintPlanner.evaluate(
                source: active.source,
                totalDuration: active.totalDuration,
                remainingSeconds: active.remaining,
                alreadyTriggeredKeys: triggeredCountdownHintKeys
            )
            nextMilestoneWake = eval.nextMilestoneWakeDelay

            if let hint = eval.hint {
                if hint.isContinuous {
                    countdownHintDismissTask?.cancel()
                    countdownHintDismissTask = nil
                    if model.activeCountdownHint != hint {
                        let wasNil = model.activeCountdownHint == nil
                        if wasNil {
                            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                                model.activeCountdownHint = hint
                            }
                            syncPanelMousePassThrough()
                        } else {
                            model.activeCountdownHint = hint
                        }
                    }
                } else {
                    triggeredCountdownHintKeys.insert(hint.milestoneKey)
                    if triggeredCountdownHintKeys.count > 96 {
                        triggeredCountdownHintKeys.removeFirst()
                    }
                    withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                        model.activeCountdownHint = hint
                    }
                    syncPanelMousePassThrough()
                    scheduleCountdownHintAutoDismiss(forKey: hint.milestoneKey)
                }
            } else if let current = model.activeCountdownHint {
                // Keep a discrete 5s milestone alive until its dismiss timer finishes, as long as the source still matches.
                if current.isContinuous || current.source.sourceKey != active.source.sourceKey {
                    clearCountdownHint(animated: true)
                }
            }
        } else {
            clearCountdownHint(animated: true)
        }

        guard let wakeDelay = NotchCountdownHintPlanner.nextCombinedWakeDelay(
            remainingSeconds: active.remaining,
            hintsEnabled: hintsEnabled,
            nextMilestoneWakeDelay: nextMilestoneWake
        ) else {
            return
        }

        let sourceKey = active.source.sourceKey
        countdownHintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wakeDelay))
            guard !Task.isCancelled, let self, self.isSurfaceActive else { return }
            self.model.clockTick = Date()
            // Prune if the source changed while sleeping; sync re-evaluates the current active source.
            if let existing = self.model.activeCountdownHint, existing.source.sourceKey != sourceKey {
                self.clearCountdownHint(animated: true)
            }
            self.syncCountdownHintAndScheduleTick()
        }
    }

    private func scheduleCountdownHintAutoDismiss(forKey key: String) {
        countdownHintDismissTask?.cancel()
        countdownHintDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NotchCountdownHintPlanner.discreteHoldDuration))
            guard !Task.isCancelled, let self,
                  self.model.activeCountdownHint?.milestoneKey == key else { return }
            self.clearCountdownHint(animated: true)
        }
    }

    private func clearCountdownHint(animated: Bool) {
        countdownHintDismissTask?.cancel()
        countdownHintDismissTask = nil
        guard model.activeCountdownHint != nil else { return }
        if animated {
            withAnimation(notchAnimation(SaumMotion.Notch.collapse)) {
                model.activeCountdownHint = nil
            }
        } else {
            model.activeCountdownHint = nil
        }
        syncPanelMousePassThrough()
    }

    /// Low-CPU smart timer scheduler: wakes once per minute while collapsed (>60s),
    /// and ticks at 1Hz only while expanded or during the final 60 seconds.
    func scheduleNextTimerTick() {
        timerTickTask?.cancel()
        timerTickTask = nil
        guard isSurfaceActive, let timer = model.activeTimer, !timer.isPaused else { return }
        let timerID = timer.id
        let totalDuration = timer.totalDuration
        let isBreak = timer.isBreak
        let now = Date()
        let remaining = timer.remainingSeconds(at: now)
        if remaining <= 0.2 {
            model.activeTimer = nil
            clearCountdownHint(animated: false)
            syncPanelMousePassThrough()
            if !isPreviewSurface {
                NSSound(named: NSSound.Name("Glass"))?.play()
            }
            receiveSystemEvent(.timerComplete(id: UUID(), duration: totalDuration, isBreak: isBreak), forceImmediate: true)
            return
        }

        let sleepSeconds: TimeInterval
        if model.phase == .expanded || remaining <= NotchCountdownHintPlanner.continuousFinalSeconds + 0.5 {
            let frac = remaining - floor(remaining)
            sleepSeconds = max(0.15, min(1.0, frac > 0.05 ? frac : 1.0))
        } else if remaining <= 60.5 {
            sleepSeconds = max(0.25, remaining - NotchCountdownHintPlanner.continuousFinalSeconds + 0.05)
        } else {
            let currentMinuteBucket = ceil(remaining / 60.0)
            let nextBoundaryRemaining = max(60.0, (currentMinuteBucket - 1.0) * 60.0)
            sleepSeconds = max(0.5, remaining - nextBoundaryRemaining + 0.05)
        }

        timerTickTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sleepSeconds))
            guard !Task.isCancelled, let self, self.isSurfaceActive, self.model.activeTimer?.id == timerID else { return }
            self.model.clockTick = Date()
            self.scheduleNextTimerTick()
        }
    }

    func receiveAudioEvent(_ notice: NotchAudioNotice) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchShowAudioConnections,
              model.audioNotice?.id != notice.id else { return }
        if settingsPreview == nil, model.phase == .collapsed || model.phase == .hoverPeek || model.phase == .weatherGreeting {
            showAudio(notice, initialPose: notice.previousPlacement, steps: [notice.placement])
        } else {
            pendingAudio = (notice, notice.previousPlacement, [notice.placement], .now)
        }
    }

    func updateAudioEvent(_ notice: NotchAudioNotice) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchShowAudioConnections else { return }
        if model.phase == .airPodsShowcase,
           model.isAirPodsShowcaseHandingOff,
           let pending = pendingAirPodsHandoffNotice,
           (pending.id == notice.id
            || (pending.id.hasPrefix("proximity-")
                && notice.kind == .airPods
                && (notice.model == nil || pending.model == nil || notice.model == pending.model))) {
            let merged = pending.adoptingHALNotice(notice)
            pendingAirPodsHandoffNotice = merged
            model.airPodsShowcaseHandoffPlacement = merged.placement
            return
        }
        if model.phase == .audioConnection, model.audioNotice?.id == notice.id {
            applyUpdatedNoticeToActiveAudioCard(notice)
        } else if var pending = pendingAudio, pending.notice.id == notice.id {
            if notice.placement != pending.steps.last {
                pending.steps.append(notice.placement)
            }
            pendingAudio = (notice, pending.initialPose, pending.steps, pending.receivedAt)
        } else if notice.previousPlacement != nil {
            receiveAudioEvent(notice)
        }
    }

    func adoptHALNoticeIntoActiveShowcaseCard(_ incoming: NotchAudioNotice) {
        guard isSurfaceActive,
              model.phase == .audioConnection,
              let current = model.audioNotice,
              current.id.hasPrefix("proximity-") else { return }
        let merged = current.adoptingHALNotice(incoming)
        applyUpdatedNoticeToActiveAudioCard(merged)
    }

    private func applyUpdatedNoticeToActiveAudioCard(_ notice: NotchAudioNotice) {
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        let isNewPlacementStep = notice.placement != model.audioPlacementSteps.last
        if notice.previousPlacement != nil || isNewPlacementStep {
            let queuedAfterAppend = model.audioPlacementSteps.count + (isNewPlacementStep ? 1 : 0)
            let minHoldMs = notice.showsCaseReturn && queuedAfterAppend >= 2 ? 1150 : 900
            let candidateHold = ContinuousClock.now.advanced(by: .milliseconds(minHoldMs))
            audioHoldUntil = max(audioHoldUntil ?? candidateHold, candidateHold)
            if notice.previousPlacement != nil {
                audioReturning = notice.showsCaseReturn
            }
        }
        let reduceMotion = model.reduceAudioPreviewMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : SaumMotion.Notch.content) {
            if isNewPlacementStep {
                model.audioPlacementSteps.append(notice.placement)
            }
            model.audioNotice = notice
        }
    }

    func removeAudioEvent(id: String) {
        if pendingAudio?.notice.id == id, pendingAudio?.notice.showsCaseReturn != true { pendingAudio = nil }
        if model.phase == .audioConnection, model.audioNotice?.id == id {
            if audioReturning {
                if let audioHoldUntil, audioHoldUntil > .now { return }
                // One ear already returned and the other is still tracked outside: Core Audio often
                // drops the HAL endpoint right as the second ear enters the case, ~150-600ms before
                // powerd confirms charging. Briefly hold the live card so the second ear animates
                // continuously on the same surface instead of collapsing and re-opening.
                if model.audioNotice?.placement.hasOutsideEar == true {
                    scheduleAudioDisconnectGraceCollapse(for: id)
                    return
                }
            }
            collapse()
        }
    }

    func scheduleAudioDisconnectGraceCollapse(for id: String) {
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(950), clock: .continuous)
            guard !Task.isCancelled, let self,
                  model.phase == .audioConnection, model.audioNotice?.id == id else { return }
            audioDisconnectGraceTask = nil
            collapse()
        }
    }

    func showAudio(
        _ notice: NotchAudioNotice,
        initialPose: NotchAudioNotice.Placement? = nil,
        steps: [NotchAudioNotice.Placement]? = nil,
        startDetailsRevealed: Bool = false,
        seamlessFromShowcase: Bool = false
    ) {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        let start = ContinuousClock.now
        audioShownAt = start
        audioReturning = notice.showsCaseReturn
        let resolvedSteps = steps ?? [notice.placement]
        let initialHoldMs = notice.showsCaseReturn && resolvedSteps.count >= 2 ? 1150 : 900
        audioHoldUntil = notice.previousPlacement != nil ? start.advanced(by: .milliseconds(initialHoldMs)) : nil
        let reduceMotion = model.reduceAudioPreviewMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let wingWidth: CGFloat?
        if let geometry = peripheralMenuBarGeometry() {
            wingWidth = NotchAudioConnectionCard.wingWidth(
                cutout: geometry.cutout, bar: geometry.bar, statusFrames: geometry.statusFrames
            )
        } else {
            wingWidth = nil
        }
        let immediateReveal = reduceMotion || startDetailsRevealed
        let sessionID = notice.id
        let transitionAnim: Animation = (reduceMotion || seamlessFromShowcase)
            ? SaumMotion.Notch.reducedFade
            : SaumMotion.Notch.morph
        withAnimation(transitionAnim) {
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.airPodsShowcase = nil
            if !seamlessFromShowcase {
                model.airPodsShowcaseStage = .idle
                model.airPodsShowcaseConnecting = false
                model.airPodsShowcaseTargetWingWidth = nil
                model.airPodsShowcaseHandoffPlacement = nil
            } else {
                model.airPodsShowcaseStage = .idle
            }
            model.audioWingWidth = wingWidth
            model.audioDetailsRevealed = immediateReveal
            model.audioSeamlessFromShowcase = seamlessFromShowcase
            model.audioInitialPose = initialPose ?? notice.previousPlacement
            model.audioPlacementSteps = resolvedSteps
            model.audioCardSessionID = sessionID
            model.audioNotice = notice
            model.phase = .audioConnection
        }
        if !notificationQueue.isEmpty { scheduleNotificationsAfterPeripheral() }
        syncPanelMousePassThrough()
        hudDismissTask = Task { [weak self] in
            if !immediateReveal {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(130)), clock: .continuous)
                guard !Task.isCancelled, let self, model.phase == .audioConnection, model.audioCardSessionID == sessionID else { return }
                withAnimation(SaumMotion.Notch.content) {
                    model.audioDetailsRevealed = true
                }
            }
            if self?.isEmbeddedShowcase == true { return }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(2800)), clock: .continuous)
            guard !Task.isCancelled, let self, model.phase == .audioConnection, model.audioCardSessionID == sessionID else { return }
            while let deadline = audioHoldUntil, deadline > .now {
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled, model.phase == .audioConnection, model.audioCardSessionID == sessionID else { return }
            }
            collapse()
        }
    }

    // MARK: - AirPods Case-Open Proximity Showcase & Seamless Shrink-to-Wing Handoff

    func presentAirPodsShowcase(_ update: AirPodsProximityMonitor.ShowcaseUpdate, forceImmediate: Bool = false) {
        guard isSurfaceActive, isPreviewSurface || forceImmediate || appState.prefs.notchAirPodsCaseOpenPopup else { return }
        guard forceImmediate || model.phase == .collapsed || model.phase == .hoverPeek || model.phase == .airPodsShowcase else { return }
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        pendingAirPodsHandoffNotice = nil
        airPodsMorphStartedAt = nil

        let targetWing: CGFloat? = peripheralMenuBarGeometry().flatMap {
            NotchAudioConnectionCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
        }
        withAnimation(notchAnimation(SaumMotion.Notch.expand)) {
            model.usbNotice = nil
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioSeamlessFromShowcase = false
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.airPodsShowcase = update
            model.airPodsShowcaseStage = .idle
            model.airPodsShowcaseConnecting = false
            model.airPodsShowcaseTargetWingWidth = targetWing
            model.airPodsShowcaseHandoffPlacement = nil
            model.phase = .airPodsShowcase
        }
        syncPanelMousePassThrough()
    }

    func updateAirPodsShowcase(_ update: AirPodsProximityMonitor.ShowcaseUpdate) {
        guard isSurfaceActive, model.phase == .airPodsShowcase, !model.isAirPodsShowcaseHandingOff else { return }
        model.airPodsShowcase = update
    }

    func handoffAirPodsShowcaseToConnected(
        _ update: AirPodsProximityMonitor.ShowcaseUpdate,
        overrideNotice: NotchAudioNotice? = nil
    ) {
        guard isSurfaceActive, model.phase == .airPodsShowcase else { return }
        let bleNotice = NotchAudioNotice(
            id: "proximity-\(update.packet.model.rawValue)-\(update.packet.lidOpenCounter)",
            kind: .airPods,
            model: update.packet.model,
            productID: update.packet.productID,
            displayName: update.displayName ?? defaultDisplayName(for: update.packet.model),
            battery: update.packet.audioBattery,
            placement: update.packet.audioPlacement
        )
        let incomingNotice = overrideNotice ?? bleNotice

        if model.isAirPodsShowcaseHandingOff, let existing = pendingAirPodsHandoffNotice {
            // Do not restart the in-flight preparation or wing glide when CoreAudio HAL
            // confirms the connection mid-handoff.
            let merged = existing.adoptingHALNotice(incomingNotice)
            pendingAirPodsHandoffNotice = merged
            model.airPodsShowcaseHandoffPlacement = merged.placement
            return
        }

        airPodsMorphTask?.cancel()
        hudDismissTask?.cancel()

        let initialNotice = overrideNotice.map { bleNotice.adoptingHALNotice($0) } ?? bleNotice
        let targetWing: CGFloat? = peripheralMenuBarGeometry().flatMap {
            NotchAudioConnectionCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
        }
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Stage 1 + 2: Keep showcase expanded while 3D model rotates front and smoothly lifts worn earbud(s).
        model.airPodsShowcase = update
        model.airPodsShowcaseTargetWingWidth = targetWing
        model.airPodsShowcaseHandoffPlacement = initialNotice.placement
        model.airPodsShowcaseStage = .preparingHero
        syncPanelMousePassThrough()

        pendingAirPodsHandoffNotice = initialNotice
        airPodsMorphStartedAt = ContinuousClock.now

        let prepareFallbackMs = rm ? 100 : 1650
        airPodsMorphTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(prepareFallbackMs), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.beginAirPodsShowcaseWingShrink()
        }
    }

    func handleAirPodsShowcaseFrontAligned() {
        beginAirPodsShowcaseWingShrink()
    }

    func beginAirPodsShowcaseWingShrink() {
        guard isSurfaceActive,
              model.phase == .airPodsShowcase,
              model.airPodsShowcaseStage == .preparingHero,
              pendingAirPodsHandoffNotice != nil else { return }
        airPodsMorphTask?.cancel()
        airPodsMorphStartedAt = ContinuousClock.now

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : .spring(duration: AirPodsTurntableAlignment.morphFlightDuration, bounce: 0.04)) {
            model.airPodsShowcaseStage = .shrinkingToWing
        }
        syncPanelMousePassThrough()

        let settleMs = rm ? 140 : 920
        airPodsMorphTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(settleMs), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.completeAirPodsShowcaseHandoff()
        }
    }

    func completeAirPodsShowcaseHandoff() {
        guard isSurfaceActive,
              model.phase == .airPodsShowcase,
              let notice = pendingAirPodsHandoffNotice else { return }
        pendingAirPodsHandoffNotice = nil
        airPodsMorphStartedAt = nil
        airPodsMorphTask = nil
        showAudio(
            notice,
            initialPose: notice.placement,
            steps: [notice.placement],
            startDetailsRevealed: true,
            seamlessFromShowcase: true
        )
    }

    func dismissAirPodsShowcase() {
        guard model.phase == .airPodsShowcase else { return }
        pendingAirPodsHandoffNotice = nil
        airPodsMorphStartedAt = nil
        collapse()
    }

    func connectAirPodsFromShowcase() {
        guard model.phase == .airPodsShowcase, let showcase = model.airPodsShowcase else { return }
        model.airPodsShowcaseConnecting = true
        if !isPreviewSurface {
            airPodsProximityMonitor.connectPairedDevice(model: showcase.packet.model)
        } else {
            handoffAirPodsShowcaseToConnected(showcase)
        }
    }

    func defaultDisplayName(for model: AirPodsModel) -> String {
        switch model {
        case .airPodsGen1_2: "AirPods"
        case .airPodsGen3: "AirPods (3)"
        case .airPodsGen4: "AirPods 4"
        case .airPodsPro1: "AirPods Pro"
        case .airPodsPro2: "AirPods Pro 2"
        case .airPodsPro3: "AirPods Pro 3"
        case .airPodsMax: "AirPods Max"
        case .powerbeatsPro2: "Powerbeats Pro 2"
        case .powerbeatsFit: "Powerbeats Fit"
        case .beatsSoloBuds: "Beats Solo Buds"
        case .beatsStudioBudsPlus: "Beats Studio Buds +"
        case .beatsStudioPro: "Beats Studio Pro"
        case .beatsSolo4: "Beats Solo 4"
        case .beatsFlex: "Beats Flex"
        case .beatsPill: "Beats Pill"
        case .beatsEarbuds: "Beats"
        case .beatsHeadphones: "Beats"
        }
    }

    @discardableResult
    func showNextPendingUSB() -> Bool {
        guard let entry = pendingUSB.takeNext() else { return false }
        showUSB(entry.first)
        if let ready = entry.ready { presentUSBConnection(ready) }
        return true
    }

    @discardableResult
    func showNextPendingPeripheral() -> Bool {
        if showNextPendingUSB() { return true }
        guard let pendingAudio else { return false }
        self.pendingAudio = nil
        guard isPreviewSurface || appState.prefs.notchShowAudioConnections,
              pendingAudio.receivedAt.duration(to: .now) <= .seconds(5) else { return false }
        showAudio(pendingAudio.notice, initialPose: pendingAudio.initialPose, steps: pendingAudio.steps)
        return true
    }

    func showPendingPeripheralIfPossible() {
        guard settingsPreview == nil, model.phase == .collapsed || model.phase == .hoverPeek else { return }
        showNextPendingPeripheral()
    }

    func clearDeferredEjections() {
        for task in deferredEjections.values { task.cancel() }
        deferredEjections.removeAll()
    }

    func receiveUSBEvent(_ notice: USBConnectionNotice) {
        deferredEjections.removeValue(forKey: notice.id)?.cancel()
        guard notice.kind == .ejected else { presentUSBConnection(notice); return }
        pendingUSB.invalidate(id: notice.id)
        if model.usbNotice?.id == notice.id { usbUpdateTask?.cancel() }
        deferredEjections[notice.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            deferredEjections[notice.id] = nil
            presentUSBConnection(notice)
        }
    }

    func presentUSBConnection(_ notice: USBConnectionNotice) {
        let enabled = notice.kind.isDisplay ? appState.prefs.notchShowDisplayConnections : appState.prefs.notchShowUSBConnections
        guard isSurfaceActive, isPreviewSurface || enabled else { return }
        if !notice.kind.isDeparture {
            pendingUSB.discardDisconnect(on: notice.port)
            if settingsPreview == nil, model.phase == .usbConnection, model.usbNotice?.kind.isDeparture == true {
                showUSB(notice)
                return
            }
        }
        if settingsPreview == nil, model.phase == .usbConnection, model.usbNotice?.id == notice.id {
            guard model.usbNotice != notice else { return }
            usbUpdateTask?.cancel()
            if notice.kind.isDeparture {
                pendingUSB.invalidate(id: notice.id)
                showUSB(notice)
                return
            }
            guard notice.isVolume else { return }
            let earliest = (usbShownAt ?? .now).advanced(by: .milliseconds(1000))
            if ContinuousClock.now < earliest {
                usbUpdateTask = Task { [weak self] in
                    try? await Task.sleep(until: earliest, clock: .continuous)
                    guard !Task.isCancelled, let self else { return }
                    presentUSBConnection(notice)
                }
            } else {
                showUSB(notice)
            }
        } else if settingsPreview == nil, [.collapsed, .hoverPeek, .weatherGreeting].contains(model.phase) {
            showUSB(notice)
        } else {
            pendingUSB.enqueue(notice)
            NotchUSBMonitor.log.notice("Deferred id=\(notice.id) state=\(String(describing: notice.kind), privacy: .public)")
        }
    }

    func showUSB(_ notice: USBConnectionNotice) {
        hudDismissTask?.cancel()
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        usbUpdateTask?.cancel()
        usbShownAt = .now
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let updating = model.phase == .usbConnection && model.usbNotice?.id == notice.id
        let animation = SaumMotion.Notch.adaptive(updating ? SaumMotion.Notch.morph : SaumMotion.Notch.hud, reduceMotion: reduceMotion)
        // One metadata query per presentation; keep the same geometry for all stages of the attachment.
        let layout = updating ? model.usbLayout : peripheralMenuBarGeometry().map {
            NotchUSBLayout(cutout: $0.cutout, menuBar: $0.bar, statusFrames: $0.statusFrames)
        }
        withAnimation(animation) {
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.usbLayout = layout
            model.usbNotice = notice
            model.phase = .usbConnection
        }
        if !notificationQueue.isEmpty { scheduleNotificationsAfterPeripheral() }
        NotchUSBMonitor.log.notice("Shown id=\(notice.id) state=\(String(describing: notice.kind), privacy: .public) updated=\(updating)")
        syncPanelMousePassThrough()
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: notice.kind == .unsafeRemoval ? .seconds(6) : .seconds(5))
            guard !Task.isCancelled, let self, model.phase == .usbConnection, model.usbNotice == notice else { return }
            collapse()
        }
    }

}
