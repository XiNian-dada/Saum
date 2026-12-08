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
            detailsRevealTask = Task { [weak self] in
                try? await Task.sleep(until: start.advanced(by: .milliseconds(SaumChoreography.contentDelayMs)), clock: .continuous)
                guard !Task.isCancelled, let self,
                      self.model.phase == .weatherGreeting,
                      self.model.weatherNotice?.id == noticeID else { return }
                withAnimation(SaumMotion.Notch.content) {
                    self.model.weatherDetailsRevealed = true
                }
            }
        }
        hudDismissTask = Task { [weak self] in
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
        if let primary = notices.first(where: { $0.kind == .screenRecording })
            ?? notices.first(where: { $0.kind == .camera && !shouldSuppressCameraPrivacyNotice() })
            ?? notices.first(where: { $0.kind != .camera || !shouldSuppressCameraPrivacyNotice() }) {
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
            if case .timerComplete = pending.payload {
                return NotchTransientQueuePolicy.timerCompleteMaxAge
            }
            return NotchTransientQueuePolicy.systemEventMaxAge
        }()
        guard NotchTransientQueuePolicy.isFresh(
            receivedAt: pending.receivedAt,
            now: .now,
            maxAge: maxAge
        ) else { return false }
        showSystemEvent(pending.payload)
        return true
    }

    func showSystemEvent(_ payload: NotchSystemEventPayload) {
        cancelHoverAndDismissTasks()
        cancelDetailsRevealTask()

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
            model.clearTransientPayloads(.allTransients, preserving: [.systemEvent, .airPodsShowcase])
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
        if !reduceMotion && !isInPlaceModeMorph {
            detailsRevealTask = Task { [weak self] in
                try? await Task.sleep(until: start.advanced(by: .milliseconds(SaumChoreography.contentDelayMs)), clock: .continuous)
                guard !Task.isCancelled, let self,
                      self.model.phase == .systemEvent,
                      self.model.systemEvent?.stableID == stableID else { return }
                withAnimation(SaumMotion.Notch.content) {
                    self.model.systemEventDetailsRevealed = true
                }
            }
        }
        hudDismissTask = Task { [weak self] in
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

    func scheduleCountdownHintAutoDismiss(forKey key: String) {
        countdownHintDismissTask?.cancel()
        countdownHintDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NotchCountdownHintPlanner.discreteHoldDuration))
            guard !Task.isCancelled, let self,
                  self.model.activeCountdownHint?.milestoneKey == key else { return }
            self.clearCountdownHint(animated: true)
        }
    }

    func clearCountdownHint(animated: Bool) {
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

}
