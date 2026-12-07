import AppKit
import Foundation
import Observation
import os
import ServiceManagement
import SaumCore

extension AppState {
    // MARK: - Actions

    public func prepareProcessTermination(pid: Int32, name: String) -> SystemActions.ProcessTerminationTarget? {
        guard let target = SystemActions.processTerminationTarget(pid: pid, name: name) else {
            setActionFeedback(t("error.process.identity_changed"), isError: true)
            return nil
        }
        return target
    }

    public func terminateProcess(_ process: SystemActions.ProcessTerminationTarget) {
        let result = SystemActions.requestGracefulTermination(process, language: language)
        switch result {
        case .success(let method):
            let key = (method == .gracefulAppQuit) ? "feedback.app_quit_fmt" : "feedback.sigterm_fmt"
            setActionFeedback(f(key, process.name, process.pid), isError: false)
            terminatingPIDs.insert(process.pid)
            forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
            terminationMonitorTasks[process.pid]?.cancel()
            terminationMonitorTasks[process.pid] = Task { [weak self] in
                guard let self else { return }
                defer { self.terminationMonitorTasks.removeValue(forKey: process.pid) }

                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await self.requestFullProcessRefresh(force: true)
                await self.refreshAuditsOnce()

                if !SystemActions.isProcessStillRunning(process) {
                    self.terminatingPIDs.remove(process.pid)
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
                    return
                }

                try? await Task.sleep(for: .milliseconds(2650))
                guard !Task.isCancelled else { return }
                self.terminatingPIDs.remove(process.pid)

                if SystemActions.isProcessStillRunning(process) {
                    self.forceKillEligibleTargetsByPID[process.pid] = process
                    await self.requestFullProcessRefresh(force: true)
                    await self.refreshAuditsOnce()
                    self.setActionFeedback(self.f("feedback.process_still_running_fmt", process.name, process.pid), isError: true)
                } else {
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
                    await self.requestFullProcessRefresh(force: true)
                    await self.refreshAuditsOnce()
                }
            }
        case .failure(let error):
            setActionFeedback(error.localizedDescription, isError: true)
        }
    }

    public func forceTerminateProcess(_ process: SystemActions.ProcessTerminationTarget) {
        terminationMonitorTasks[process.pid]?.cancel()
        terminationMonitorTasks.removeValue(forKey: process.pid)
        terminatingPIDs.remove(process.pid)
        forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)

        let result = SystemActions.forceTerminateUserProcess(process, language: language)
        switch result {
        case .success:
            setActionFeedback(f("feedback.sigkill_fmt", process.name, process.pid), isError: false)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                await self.requestFullProcessRefresh(force: true)
                await self.refreshAuditsOnce()
            }
        case .failure(let error):
            setActionFeedback(error.localizedDescription, isError: true)
        }
    }

    func pruneExitedForceKillTargets(livePIDs: Set<Int32>? = nil) {
        guard !forceKillEligibleTargetsByPID.isEmpty else { return }
        for (pid, target) in forceKillEligibleTargetsByPID {
            if let livePIDs, !livePIDs.contains(pid) {
                forceKillEligibleTargetsByPID.removeValue(forKey: pid)
                continue
            }
            if !SystemActions.isProcessStillRunning(target) {
                forceKillEligibleTargetsByPID.removeValue(forKey: pid)
            }
        }
    }

    public func isWatchingProcessExit(pid: Int32) -> Bool {
        watchedExitProcessesByPID[pid] != nil
    }

    public func toggleWatchProcessExit(pid: Int32, name: String) {
        if watchedExitProcessesByPID[pid] != nil {
            cancelWatchProcessExit(pid: pid)
        } else {
            watchProcessExit(pid: pid, name: name)
        }
    }

    public func watchProcessExit(pid: Int32, name: String) {
        guard watchedExitProcessesByPID[pid] == nil else { return }
        let appInfo = resolveActivatableParentApp(for: pid)
        let watchToken = UUID()
        let result = processExitWatcher.watch(pid: pid, token: watchToken) { [weak self] exitedAt in
            Task { @MainActor [weak self] in
                self?.handleWatchedProcessExited(pid: pid, token: watchToken, exitedAt: exitedAt)
            }
        }
        switch result {
        case .watching(let token, let identity):
            let info = WatchedProcessInfo(
                id: token,
                pid: pid,
                name: name,
                appBundlePID: appInfo?.pid,
                appDisplayName: appInfo.flatMap { $0.name.isEmpty ? nil : $0.name },
                startedWatchingAt: Date(),
                processStartedAt: identity.startedAt
            )
            watchedExitProcessesByPID[pid] = info
            setActionFeedback(f("feedback.process_watch_started_fmt", name, pid), isError: false)
        case .alreadyExited:
            setActionFeedback(f("feedback.process_watch_already_exited_fmt", name, pid), isError: true)
        case .permissionDenied, .failed:
            setActionFeedback(f("feedback.process_watch_failed_fmt", name, pid), isError: true)
        }
    }

    public func cancelWatchProcessExit(pid: Int32) {
        guard let info = watchedExitProcessesByPID.removeValue(forKey: pid) else { return }
        processExitWatcher.cancel(token: info.id)
        setActionFeedback(f("feedback.process_watch_cancelled_fmt", info.name, pid), isError: false)
    }

    func resolveActivatableParentApp(for pid: Int32) -> (pid: Int32, name: String)? {
        if let chain = ancestorChainByPID[pid] {
            for ancestor in chain.reversed() {
                if let app = NSRunningApplication(processIdentifier: ancestor.pid),
                   app.activationPolicy == .regular {
                    return (app.processIdentifier, app.localizedName ?? ancestor.name)
                }
            }
        }
        if let app = NSRunningApplication(processIdentifier: pid),
           app.activationPolicy == .regular {
            return (app.processIdentifier, app.localizedName ?? "")
        }
        return nil
    }

    func handleWatchedProcessExited(pid: Int32, token: UUID, exitedAt: Date) {
        guard let info = watchedExitProcessesByPID[pid], info.id == token else { return }
        watchedExitProcessesByPID.removeValue(forKey: pid)

        let elapsed = info.effectiveDuration(at: exitedAt)
        let notice = ProcessExitNotice(
            id: token,
            pid: pid,
            name: info.name,
            elapsedSeconds: elapsed,
            appToActivatePID: info.appBundlePID,
            appDisplayName: info.appDisplayName
        )
        let durText = SaumFormat.duration(elapsed, language: language)
        setActionFeedback(f("feedback.process_finished_fmt", info.name, durText), isError: false)

        if prefs.notchIslandEnabled && hasHardwareNotchScreen {
            onProcessExitCompleted?(notice)
        } else if prefs.notificationsEnabled {
            NotificationManager.shared.notifyProcessExited(notice, language: language)
        }
    }

    public func shutdownBackgroundResources() {
        updateCheckTask?.cancel()
        updateCheckTask = nil
        autoUpdateStartupTask?.cancel()
        autoUpdateStartupTask = nil
        for task in terminationMonitorTasks.values {
            task.cancel()
        }
        terminationMonitorTasks.removeAll(keepingCapacity: false)
        watchedExitProcessesByPID.removeAll(keepingCapacity: false)
        stopKeepAwake(reason: .manual, silent: true)
        processExitWatcher.cancelAll()
    }

    // MARK: - Software Updates (GitHub Releases)

    public func scheduleAutomaticUpdateCheckIfNeeded() {
        guard !suppressPreferencesPersistence else { return }
        autoUpdateStartupTask?.cancel()
        autoUpdateStartupTask = nil
        let lastChecked = prefs.lastUpdateCheckTimestamp > 0
            ? Date(timeIntervalSince1970: prefs.lastUpdateCheckTimestamp)
            : nil
        guard AppUpdateEvaluator.shouldPerformAutomaticCheck(
            enabled: prefs.autoCheckUpdates,
            lastCheckedAt: lastChecked
        ) else {
            return
        }
        autoUpdateStartupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, !self.suppressPreferencesPersistence,
                  self.prefs.autoCheckUpdates, self.updateCheckState != .checking else {
                return
            }
            let checkedAt = self.prefs.lastUpdateCheckTimestamp > 0
                ? Date(timeIntervalSince1970: self.prefs.lastUpdateCheckTimestamp)
                : nil
            guard AppUpdateEvaluator.shouldPerformAutomaticCheck(
                enabled: self.prefs.autoCheckUpdates,
                lastCheckedAt: checkedAt
            ) else { return }
            self.checkForUpdates(userInitiated: false)
        }
    }

    public func openSettingsForUpdateCheck() {
        openSettings(section: .general)
        checkForUpdates(userInitiated: true)
    }

    public func checkForUpdates(userInitiated: Bool) {
        guard !suppressPreferencesPersistence else { return }
        if userInitiated {
            autoUpdateStartupTask?.cancel()
            autoUpdateStartupTask = nil
        }
        updateCheckTask?.cancel()
        if userInitiated {
            updateCheckState = .checking
        }
        let channel = prefs.updateChannel
        let skippedTag = prefs.skippedUpdateTag
        let installed = installedReleaseInfo

        updateCheckTask = Task { @MainActor [weak self] in
            let result = await AppUpdateChecker.fetchReleases(userAgentVersion: installed.version.semanticVersion)
            guard !Task.isCancelled, let self else { return }

            switch result {
            case .success(let releases):
                let now = Date()
                self.prefs.lastUpdateCheckTimestamp = now.timeIntervalSince1970
                if let candidate = AppUpdateEvaluator.selectUpdate(
                    from: releases,
                    currentVersion: installed.version,
                    channel: channel,
                    skippedTag: skippedTag,
                    ignoreSkipped: userInitiated
                ) {
                    self.updateCheckState = .available(candidate)
                } else if userInitiated {
                    self.updateCheckState = .upToDate(now)
                } else if case .available = self.updateCheckState {
                    self.updateCheckState = .idle
                }
            case .failure(let error):
                guard userInitiated else { return }
                switch error {
                case .rateLimited:
                    self.updateCheckState = .failed(self.t("settings.updates.error.rate_limited"))
                case .invalidResponse, .responseTooLarge, .decodeFailed, .httpStatus:
                    self.updateCheckState = .failed(self.t("settings.updates.error.invalid"))
                case .networkFailed:
                    self.updateCheckState = .failed(self.t("settings.updates.error.network"))
                }
            }
        }
    }

    public func handleUpdateChannelChanged() {
        updateCheckTask?.cancel()
        updateCheckTask = nil
        updateCheckState = .idle
    }

    public func skipUpdate(_ candidate: AppUpdateCandidate) {
        prefs.skippedUpdateTag = candidate.tagName
        if case .available(let current) = updateCheckState, current.tagName == candidate.tagName {
            updateCheckState = .idle
        }
    }

    public func clearSkippedUpdate() {
        prefs.skippedUpdateTag = nil
        if case .upToDate = updateCheckState {
            updateCheckState = .idle
        }
    }

    public func downloadUpdate(_ candidate: AppUpdateCandidate) {
        NSWorkspace.shared.open(candidate.dmgDownloadURL ?? candidate.releasePageURL)
    }

    public func openReleasePage(_ candidate: AppUpdateCandidate) {
        NSWorkspace.shared.open(candidate.releasePageURL)
    }

    public func openGitHubReleasesPage() {
        NSWorkspace.shared.open(AppUpdateEvaluator.releasesPageURL)
    }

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
            setActionFeedback(f("keep_awake.low_battery_blocked", KeepAwakePolicy.lowBatteryAutoReleasePercent), isError: true)
            return false
        }
        return true
    }

    private func activateKeepAwakeAssertion(kind: KeepAwakeAssertionKind, reason: String) -> Bool {
        guard keepAwakeAssertionsEnabled else { return true }
        guard keepAwakeAssertionManager.activate(kind: kind, reason: reason) else {
            setActionFeedback(t("feedback.keep_awake_failed"), isError: true)
            return false
        }
        return true
    }

    public func startKeepAwake(duration: TimeInterval) {
        let clamped = max(60, duration)
        guard canStartKeepAwakeOnCurrentBattery() else { return }

        let keepDisplay = prefs.keepAwakePreventDisplaySleep
        let kind: KeepAwakeAssertionKind = keepDisplay ? .preventDisplayAndSystemSleep : .preventSystemSleepOnly
        guard activateKeepAwakeAssertion(kind: kind, reason: "Saum Keep Awake (\(Int(round(clamped / 60)))m)") else { return }

        clearKeepAwakeTimersAndWatchers()
        let now = Date()
        let endDate = now.addingTimeInterval(clamped)
        let state = KeepAwakeState(
            mode: .timed(duration: clamped, startedAt: now, endDate: endDate),
            preventsDisplaySleep: keepDisplay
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
        setActionFeedback(f("feedback.keep_awake_timed_fmt", durText), isError: false)
    }

    public func startKeepAwakeIndefinitely() {
        guard canStartKeepAwakeOnCurrentBattery() else { return }

        let keepDisplay = prefs.keepAwakePreventDisplaySleep
        let kind: KeepAwakeAssertionKind = keepDisplay ? .preventDisplayAndSystemSleep : .preventSystemSleepOnly
        guard activateKeepAwakeAssertion(kind: kind, reason: "Saum Keep Awake (Indefinite)") else { return }

        clearKeepAwakeTimersAndWatchers()
        let state = KeepAwakeState(mode: .indefinite(startedAt: Date()), preventsDisplaySleep: keepDisplay)
        keepAwakeState = state
        onKeepAwakeStateChanged?(state)
        setActionFeedback(t("feedback.keep_awake_indefinite"), isError: false)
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
            setActionFeedback(f("feedback.process_watch_already_exited_fmt", name, pid), isError: true)
            return
        case .permissionDenied, .failed:
            setActionFeedback(f("feedback.process_watch_failed_fmt", name, pid), isError: true)
            return
        }

        if keepAwakeAssertionsEnabled {
            let reason = "Saum Keep Awake until \(name) (\(pid)) exits"
            guard keepAwakeAssertionManager.activate(kind: .preventSystemSleepOnly, reason: reason) else {
                processExitWatcher.cancel(token: watchToken)
                setActionFeedback(t("feedback.keep_awake_failed"), isError: true)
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
        setActionFeedback(f("feedback.keep_awake_process_fmt", name, pid), isError: false)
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
                    setActionFeedback(t("feedback.keep_awake_failed"), isError: true)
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
            setActionFeedback(t("feedback.keep_awake_stopped"), isError: false)
        case .timedCompleted:
            setActionFeedback(t("feedback.keep_awake_completed"), isError: false)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        case .lowBattery(let percent):
            setActionFeedback(f("feedback.keep_awake_low_battery_fmt", percent), isError: true)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        case .processExited(let name, let elapsed, _, _):
            let durText = SaumFormat.duration(elapsed, language: language)
            setActionFeedback(f("feedback.keep_awake_process_done_fmt", name, durText), isError: false)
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

    public func toggleStartupItem(_ item: StartupItem) {
        let targetEnabled = item.isDisabled
        Task {
            let result = await SystemActions.setUserLaunchAgentEnabled(item: item, enabled: targetEnabled, language: language)
            switch result {
            case .success:
                let key = targetEnabled ? "feedback.enabled_fmt" : "feedback.disabled_fmt"
                setActionFeedback(f(key, item.label), isError: false)
            case .failure(let error):
                setActionFeedback(error.localizedDescription, isError: true)
            }
            await refreshAuditsOnce()
        }
    }

    public func applyFanRequest(_ request: FanControlRequest) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper else { return }
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanControl(request: request, language: language)
            self.isApplyingFan = false
            switch result {
            case .success:
                self.prefs.fanAutoCurveEnabled = false
                self.lastCurveAppliedPercent = nil
                switch request {
                case .restoreAuto:
                    self.fanActionMessage = self.t("fans.msg.restored")
                case .setTargetRPM(_, let rpm):
                    self.fanActionMessage = self.f("fans.msg.applied_rpm_fmt", Int(rpm.rounded()))
                }
                self.fanActionIsError = false
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
            self.refreshFansOnly()
        }
    }

    public func applyFanTargets(_ targets: [(fanIndex: Int, rpm: Double)]) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper, !targets.isEmpty else { return }
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanBatch(targets, language: language)
            self.isApplyingFan = false
            switch result {
            case .success:
                self.prefs.fanAutoCurveEnabled = false
                self.lastCurveAppliedPercent = nil
                let summary = targets.map { "#\($0.fanIndex)=\(Int($0.rpm.rounded()))" }.joined(separator: ", ")
                self.fanActionMessage = self.f("fans.msg.applied_batch_fmt", summary)
                self.fanActionIsError = false
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
            self.refreshFansOnly()
        }
    }

    public var activeSystemProfile: SystemProfile? {
        SystemProfilePlanner.detect(from: prefs)
    }

    public func applySystemProfile(_ profile: SystemProfile) {
        let spec = SystemProfilePlanner.spec(for: profile)
        let canToggleHardware = hardwareControlEnabled && helperIsReady
        SystemProfilePlanner.apply(profile, to: &prefs, includeHardwareToggles: !canToggleHardware)
        if canToggleHardware {
            if prefs.chargeLimitEnabled != spec.chargeLimitEnabled {
                setChargeLimitEnabled(spec.chargeLimitEnabled)
            }
            if prefs.fanAutoCurveEnabled != spec.fanAutoCurveEnabled {
                setFanCurveEnabled(spec.fanAutoCurveEnabled)
            } else if spec.fanAutoCurveEnabled {
                lastFanCurveCheckAt = nil
                lastCurveAppliedPercent = nil
            }
        }
    }

    public func setFanCurveEnabled(_ enabled: Bool) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper,
              prefs.fanAutoCurveEnabled != enabled else { return }
        if enabled {
            guard helperIsReady else { return }
            lastFanCurveCheckAt = nil
            lastCurveAppliedPercent = nil
            fanActionMessage = nil
            fanActionIsError = false
            prefs.fanAutoCurveEnabled = true
        } else {
            applyFanRequest(.restoreAuto(fanIndex: nil))
        }
    }

}
