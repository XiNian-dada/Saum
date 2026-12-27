import AppKit
import SwiftUI
import SaumCore

/// Countdown tasks are event-driven: schedule only the next visible boundary and cancel stale wakes on state changes.
/// Troubleshooting: a missed tick is recovered from the model's absolute deadline on the next scheduled wake.
extension NotchIslandController {
    func armHoverAutoExpandIfNeeded() {
        hoverAutoExpandTask?.cancel()
        hoverAutoExpandTask = nil
        guard appState.prefs.notchHoverToExpand,
              isSurfaceActive,
              isPointerInsideIsland,
              model.phase == .hoverPeek else { return }
        hoverAutoExpandTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.isSurfaceActive,
                  self.isPointerInsideIsland, self.model.phase == .hoverPeek else { return }
            self.expand()
        }
    }

    func syncKeepAwakeState(_ state: KeepAwakeState?) {
        cancelTask(&keepAwakeTickTask)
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
        cancelTask(&keepAwakeTickTask)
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
        performNotchHaptic(.alignment)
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
        cancelTask(&timerTickTask)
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
        cancelTask(&countdownHintTask)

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
                    cancelTask(&countdownHintDismissTask)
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
            // Prune if the source changed while sleeping. Sync re-evaluates the current active source.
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
        cancelTask(&countdownHintDismissTask)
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
        cancelTask(&timerTickTask)
        guard isSurfaceActive, let timer = model.activeTimer, !timer.isPaused else { return }
        let timerID = timer.id
        let now = Date()
        let remaining = timer.remainingSeconds(at: now)
        if remaining <= 0.2 {
            finishTimer(timer, at: now)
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

    func finishTimer(_ timer: NotchTimerState, at date: Date) {
        guard model.activeTimer?.id == timer.id else { return }
        cancelTask(&timerTickTask)
        let completion = NotchSystemEventPayload.timerComplete(
            id: UUID(),
            duration: timer.totalDuration,
            isBreak: timer.isBreak
        )
        model.clockTick = date
        model.activeTimer = nil
        countdownHintTask?.cancel()
        countdownHintTask = nil
        countdownHintDismissTask?.cancel()
        countdownHintDismissTask = nil
        model.activeCountdownHint = nil
        guard presentationPolicy.permits(.timer) else {
            syncCountdownHintAndScheduleTick()
            syncPanelMousePassThrough()
            return
        }
        showSystemEvent(completion, completingTimerAt: date)
        if !isPreviewSurface && !appState.suppressPreferencesPersistence {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }

    private func cancelTask(_ task: inout Task<Void, Never>?) {
        task?.cancel()
        task = nil
    }

}
