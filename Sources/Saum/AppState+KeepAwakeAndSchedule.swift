import Foundation
import SaumCore

/// Architecture: Owns keep-awake assertion state, expiry, process binding, and release notices.
/// Performance: Only timed sessions schedule a wake task. Process-bound sessions use the shared exit watcher.
/// Troubleshooting: Check battery policy, assertion activation, and watcher tokens before diagnosing a missing release.
extension AppState {
    // MARK: - Keep Awake (IOPMAssertion + Optional Process Binding)

    public func isKeepingAwakeForProcess(pid: Int32) -> Bool {
        guard let active = keepAwakeState,
              case .untilProcessExits(let activePID, _, _, _, _, _) = active.mode else {
            return false
        }
        return activePID == pid
    }

    private func canStartKeepAwakeOnCurrentBattery() -> Bool {
        guard !KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: latestSampledBattery ?? battery,
            isActive: true
        ) else {
            setActionFeedback(f("keep_awake.low_battery_blocked", KeepAwakePolicy.lowBatteryAutoReleasePercent), severity: .warning)
            return false
        }
        return true
    }

    private func activateKeepAwakeAssertion(kind: KeepAwakeAssertionKind, reason: String) -> Bool {
        guard keepAwakeAssertionsEnabled else { return true }
        guard keepAwakeAssertionManager.activate(kind: kind, reason: reason) else {
            setActionFeedback(t("feedback.keep_awake_failed"), severity: .error)
            return false
        }
        return true
    }

    private func activateConfiguredKeepAwakeAssertion(reason: String) -> Bool {
        guard canStartKeepAwakeOnCurrentBattery() else { return false }
        let kind: KeepAwakeAssertionKind = prefs.keepAwakePreventDisplaySleep
            ? .preventDisplayAndSystemSleep
            : .preventSystemSleepOnly
        return activateKeepAwakeAssertion(kind: kind, reason: reason)
    }

    public func startKeepAwake(duration: TimeInterval) {
        let clamped = max(60, duration)
        guard activateConfiguredKeepAwakeAssertion(reason: "Saum Keep Awake (\(Int(round(clamped / 60)))m)") else { return }

        clearKeepAwakeTimersAndWatchers()
        let now = Date()
        let endDate = now.addingTimeInterval(clamped)
        let state = KeepAwakeState(
            mode: .timed(duration: clamped, startedAt: now, endDate: endDate),
            preventsDisplaySleep: prefs.keepAwakePreventDisplaySleep
        )
        let sessionID = state.id
        keepAwakeState = state
        onKeepAwakeStateChanged?(state)

        keepAwakeExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(clamped))
            guard !Task.isCancelled, let self, self.keepAwakeState?.id == sessionID else { return }
            self.stopKeepAwake(reason: .timedCompleted(duration: clamped))
        }

        let durText = SaumFormat.duration(clamped, language: language)
        setActionFeedback(f("feedback.keep_awake_timed_fmt", durText), severity: .info)
    }

    public func startKeepAwakeIndefinitely() {
        guard activateConfiguredKeepAwakeAssertion(reason: "Saum Keep Awake (Indefinite)") else { return }

        clearKeepAwakeTimersAndWatchers()
        let state = KeepAwakeState(
            mode: .indefinite(startedAt: Date()),
            preventsDisplaySleep: prefs.keepAwakePreventDisplaySleep
        )
        keepAwakeState = state
        onKeepAwakeStateChanged?(state)
        setActionFeedback(t("feedback.keep_awake_indefinite"), severity: .info)
    }

    public func startKeepAwakeUntilProcessExits(pid: Int32, name: String) {
        guard canStartKeepAwakeOnCurrentBattery() else { return }

        let appInfo = resolveActivatableParentApp(for: pid)
        let watchToken = UUID()
        let result = processExitWatcher.watch(pid: pid, token: watchToken) { [weak self] exitedAt in
            Task { @MainActor [weak self] in
                self?.handleKeepAwakeProcessExited(pid: pid, token: watchToken, exitedAt: exitedAt)
            }
        }

        let identity: ProcessIdentity
        switch result {
        case .watching(_, let id):
            identity = id
        case .alreadyExited:
            setActionFeedback(f("feedback.process_watch_already_exited_fmt", name, pid), severity: .warning)
            return
        case .permissionDenied, .failed:
            setActionFeedback(f("feedback.process_watch_failed_fmt", name, pid), severity: .error)
            return
        }

        if keepAwakeAssertionsEnabled {
            let reason = "Saum Keep Awake until \(name) (\(pid)) exits"
            guard keepAwakeAssertionManager.activate(kind: .preventSystemSleepOnly, reason: reason) else {
                processExitWatcher.cancel(token: watchToken)
                setActionFeedback(t("feedback.keep_awake_failed"), severity: .error)
                return
            }
        }

        clearKeepAwakeTimersAndWatchers()
        keepAwakeProcessWatchToken = watchToken
        let state = KeepAwakeState(
            id: watchToken,
            mode: .untilProcessExits(
                pid: pid,
                name: name,
                startedAt: Date(),
                processStartedAt: identity.startedAt,
                appBundlePID: appInfo?.pid,
                appDisplayName: appInfo.flatMap { $0.name.isEmpty ? nil : $0.name }
            )
        )
        keepAwakeState = state
        onKeepAwakeStateChanged?(state)
        setActionFeedback(f("feedback.keep_awake_process_fmt", name, pid), severity: .info)
    }

    public func setKeepAwakePreventDisplaySleep(_ preventDisplaySleep: Bool) {
        let previous = prefs.keepAwakePreventDisplaySleep
        prefs.keepAwakePreventDisplaySleep = preventDisplaySleep
        guard let active = keepAwakeState else { return }
        switch active.mode {
        case .timed, .indefinite:
            let kind: KeepAwakeAssertionKind = preventDisplaySleep
                ? .preventDisplayAndSystemSleep
                : .preventSystemSleepOnly
            if keepAwakeAssertionsEnabled {
                guard keepAwakeAssertionManager.activate(kind: kind, reason: "Saum Keep Awake") else {
                    prefs.keepAwakePreventDisplaySleep = previous
                    setActionFeedback(t("feedback.keep_awake_failed"), severity: .error)
                    return
                }
            }
            let updated = KeepAwakeState(
                id: active.id,
                mode: active.mode,
                preventsDisplaySleep: preventDisplaySleep
            )
            keepAwakeState = updated
            onKeepAwakeStateChanged?(updated)
        case .untilProcessExits:
            break
        }
    }

    public func stopKeepAwake(reason: KeepAwakeReleaseReason = .manual, silent: Bool = false) {
        let wasActive = (keepAwakeState != nil)
        clearKeepAwakeTimersAndWatchers()
        keepAwakeAssertionManager.deactivate()
        if wasActive {
            keepAwakeState = nil
            onKeepAwakeStateChanged?(nil)
        }
        guard wasActive && !silent else { return }

        switch reason {
        case .manual:
            setActionFeedback(t("feedback.keep_awake_stopped"), severity: .success)
        case .timedCompleted:
            setActionFeedback(t("feedback.keep_awake_completed"), severity: .success)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        case .lowBattery(let percent):
            setActionFeedback(f("feedback.keep_awake_low_battery_fmt", percent), severity: .warning)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        case .processExited(let name, let elapsed, _, _):
            let durText = SaumFormat.duration(elapsed, language: language)
            setActionFeedback(f("feedback.keep_awake_process_done_fmt", name, durText), severity: .success)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        }
    }

    func handleKeepAwakeProcessExited(pid: Int32, token: UUID, exitedAt: Date) {
        guard let active = keepAwakeState,
              active.id == token,
              case .untilProcessExits(_, let name, let startedAt, let procStartedAt, let appPID, let appName) = active.mode else {
            return
        }
        keepAwakeProcessWatchToken = nil
        if let separateWatch = watchedExitProcessesByPID.removeValue(forKey: pid) {
            processExitWatcher.cancel(token: separateWatch.id)
        }
        let elapsed = max(0, exitedAt.timeIntervalSince(procStartedAt ?? startedAt))
        stopKeepAwake(reason: .processExited(
            name: name,
            elapsedSeconds: elapsed,
            appToActivatePID: appPID,
            appDisplayName: appName
        ))
    }

    func emitKeepAwakeReleaseNotice(_ notice: KeepAwakeReleaseNotice) {
        if prefs.notchIslandEnabled && hasHardwareNotchScreen {
            onKeepAwakeReleased?(notice)
        } else if prefs.notificationsEnabled,
                  case .processExited(let name, let elapsed, let appPID, let appName) = notice.reason {
            let exitNotice = ProcessExitNotice(
                id: notice.id,
                pid: 0,
                name: name,
                elapsedSeconds: elapsed,
                appToActivatePID: appPID,
                appDisplayName: appName
            )
            NotificationManager.shared.notifyProcessExited(exitNotice, language: language)
        }
    }

    func clearKeepAwakeTimersAndWatchers() {
        keepAwakeExpiryTask?.cancel()
        keepAwakeExpiryTask = nil
        if let token = keepAwakeProcessWatchToken {
            keepAwakeProcessWatchToken = nil
            processExitWatcher.cancel(token: token)
        }
    }
}
