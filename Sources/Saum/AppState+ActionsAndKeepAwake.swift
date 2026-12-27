import AppKit
import Foundation
import SaumCore

enum ActionFeedbackSeverity: Equatable {
    case info
    case success
    case warning
    case error

    var isError: Bool { self == .error }
}

private enum ProcessTerminationObservation: Equatable {
    case running
    case exited
    case identityChanged
}

@MainActor
private enum ActionFeedbackSeverityStore {
    final class Entry {
        let message: String
        let severity: ActionFeedbackSeverity

        init(message: String, severity: ActionFeedbackSeverity) {
            self.message = message
            self.severity = severity
        }
    }

    static let entries = NSMapTable<AppState, Entry>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

    static func set(_ severity: ActionFeedbackSeverity, for state: AppState, message: String) {
        entries.setObject(Entry(message: message, severity: severity), forKey: state)
    }

    static func severity(for state: AppState, message: String?) -> ActionFeedbackSeverity? {
        guard let message, let entry = entries.object(forKey: state), entry.message == message else { return nil }
        return entry.severity
    }
}

/// Architecture: Coordinates process lifecycle, update, startup, and user actions from one main-actor state owner.
/// Performance: Long-running process checks use cancellable tasks. AX, hardware, and display work stays out of this file.
/// Troubleshooting: Missing action feedback usually means an early guard or a cancelled process watcher.
extension AppState {
    var actionFeedbackSeverity: ActionFeedbackSeverity {
        ActionFeedbackSeverityStore.severity(for: self, message: actionFeedback)
            ?? (actionFeedbackIsError ? .error : .success)
    }

    func setActionFeedback(_ message: String, severity: ActionFeedbackSeverity) {
        ActionFeedbackSeverityStore.set(severity, for: self, message: message)
        setActionFeedback(message, isError: severity.isError)
    }

    private func observeTerminationTarget(_ target: SystemActions.ProcessTerminationTarget) -> ProcessTerminationObservation {
        guard let current = SystemActions.processTerminationTarget(pid: target.pid, name: target.name) else {
            return .exited
        }
        return current == target ? .running : .identityChanged
    }

    // MARK: - Actions
    private func reportActionFailure(_ error: Error) { setActionFeedback(error.localizedDescription, severity: .error) }

    public func prepareProcessTermination(pid: Int32, name: String) -> SystemActions.ProcessTerminationTarget? {
        guard let target = SystemActions.processTerminationTarget(pid: pid, name: name) else {
            setActionFeedback(t("error.process.identity_changed"), severity: .error)
            return nil
        }
        return target
    }

    public func terminateProcess(_ process: SystemActions.ProcessTerminationTarget) {
        let result = SystemActions.requestGracefulTermination(process, language: language)
        switch result {
        case .success(let method):
            let key = (method == .gracefulAppQuit) ? "feedback.app_quit_fmt" : "feedback.sigterm_fmt"
            setActionFeedback(f(key, process.name, process.pid), severity: .info)
            terminatingPIDs.insert(process.pid)
            forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
            terminationMonitorTasks[process.pid]?.cancel()
            nextTerminationMonitorToken &+= 1
            let monitorToken = nextTerminationMonitorToken
            let requestedAt = Date()
            terminationMonitorTokens[process.pid] = monitorToken
            terminationMonitorTasks[process.pid] = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.terminationMonitorTokens[process.pid] == monitorToken {
                        self.terminationMonitorTokens.removeValue(forKey: process.pid)
                        self.terminationMonitorTasks.removeValue(forKey: process.pid)
                    }
                }

                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, self.terminationMonitorTokens[process.pid] == monitorToken else { return }
                await self.requestFullProcessRefresh(force: true)
                await self.refreshAuditsOnce()
                guard self.terminationMonitorTokens[process.pid] == monitorToken else { return }

                let firstObservation = self.observeTerminationTarget(process)
                if firstObservation == .exited {
                    self.terminatingPIDs.remove(process.pid)
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
                    let elapsed = SaumFormat.duration(Date().timeIntervalSince(requestedAt), language: self.language)
                    self.setActionFeedback(self.f("feedback.process_finished_fmt", process.name, elapsed), severity: .success)
                    return
                }
                if firstObservation == .identityChanged {
                    self.terminatingPIDs.remove(process.pid)
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
                    self.setActionFeedback(self.t("error.process.identity_changed"), severity: .warning)
                    return
                }

                try? await Task.sleep(for: .milliseconds(2650))
                guard !Task.isCancelled, self.terminationMonitorTokens[process.pid] == monitorToken else { return }
                self.terminatingPIDs.remove(process.pid)

                let observation = self.observeTerminationTarget(process)
                self.forceKillEligibleTargetsByPID[process.pid] = observation == .running ? process : nil
                await self.requestFullProcessRefresh(force: true)
                await self.refreshAuditsOnce()
                guard self.terminationMonitorTokens[process.pid] == monitorToken else { return }
                if observation == .running {
                    self.setActionFeedback(self.f("feedback.process_still_running_fmt", process.name, process.pid), severity: .error)
                } else if observation == .exited {
                    let elapsed = SaumFormat.duration(Date().timeIntervalSince(requestedAt), language: self.language)
                    self.setActionFeedback(self.f("feedback.process_finished_fmt", process.name, elapsed), severity: .success)
                } else {
                    self.setActionFeedback(self.t("error.process.identity_changed"), severity: .warning)
                }
            }
        case .failure(let error):
            reportActionFailure(error)
        }
    }

    public func forceTerminateProcess(_ process: SystemActions.ProcessTerminationTarget) {
        terminationMonitorTasks[process.pid]?.cancel()
        terminationMonitorTasks.removeValue(forKey: process.pid)
        terminationMonitorTokens.removeValue(forKey: process.pid)
        terminatingPIDs.remove(process.pid)
        forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)

        let result = SystemActions.forceTerminateUserProcess(process, language: language)
        switch result {
        case .success:
            setActionFeedback(f("feedback.sigkill_fmt", process.name, process.pid), severity: .info)
            let requestedAt = Date()
            nextTerminationMonitorToken &+= 1
            let monitorToken = nextTerminationMonitorToken
            terminationMonitorTokens[process.pid] = monitorToken
            terminationMonitorTasks[process.pid] = Task { [weak self] in
                defer {
                    if self?.terminationMonitorTokens[process.pid] == monitorToken {
                        self?.terminationMonitorTokens.removeValue(forKey: process.pid)
                        self?.terminationMonitorTasks.removeValue(forKey: process.pid)
                    }
                }
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled, self.terminationMonitorTokens[process.pid] == monitorToken else { return }
                await self.requestFullProcessRefresh(force: true)
                await self.refreshAuditsOnce()
                guard self.terminationMonitorTokens[process.pid] == monitorToken else { return }
                switch self.observeTerminationTarget(process) {
                case .running:
                    self.setActionFeedback(self.f("feedback.process_still_running_fmt", process.name, process.pid), severity: .error)
                case .exited:
                    let elapsed = SaumFormat.duration(Date().timeIntervalSince(requestedAt), language: self.language)
                    self.setActionFeedback(self.f("feedback.process_finished_fmt", process.name, elapsed), severity: .success)
                case .identityChanged:
                    self.setActionFeedback(self.t("error.process.identity_changed"), severity: .warning)
                }
            }
        case .failure(let error):
            reportActionFailure(error)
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

    public func isWatchingProcessExit(pid: Int32) -> Bool { watchedExitProcessesByPID[pid] != nil }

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
            setActionFeedback(f("feedback.process_watch_started_fmt", name, pid), severity: .info)
        case .alreadyExited:
            setActionFeedback(f("feedback.process_watch_already_exited_fmt", name, pid), severity: .warning)
        case .permissionDenied, .failed:
            setActionFeedback(f("feedback.process_watch_failed_fmt", name, pid), severity: .error)
        }
    }

    public func cancelWatchProcessExit(pid: Int32) {
        guard let info = watchedExitProcessesByPID.removeValue(forKey: pid) else { return }
        processExitWatcher.cancel(token: info.id)
        setActionFeedback(f("feedback.process_watch_cancelled_fmt", info.name, pid), severity: .info)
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
        setActionFeedback(f("feedback.process_finished_fmt", info.name, durText), severity: .success)

        if prefs.notchIslandEnabled && hasHardwareNotchScreen {
            onProcessExitCompleted?(notice)
        } else if prefs.notificationsEnabled {
            NotificationManager.shared.notifyProcessExited(notice, language: language)
        }
    }

    func unregisterSleepWakeObservers() {
        guard !sleepWakeObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in sleepWakeObservers { center.removeObserver(observer) }
        sleepWakeObservers.removeAll()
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
        terminationMonitorTokens.removeAll(keepingCapacity: false)
        fanRefreshTask?.cancel()
        fanRefreshTask = nil
        invalidateHardwareSampleGeneration()
        unregisterSleepWakeObservers()
        watchedExitProcessesByPID.removeAll(keepingCapacity: false)
        stopKeepAwake(reason: .manual, silent: true)
        processExitWatcher.cancelAll()
    }

    // MARK: - Software Updates (GitHub Releases)

    public func scheduleAutomaticUpdateCheckIfNeeded() {
        guard !suppressPreferencesPersistence else { return }
        autoUpdateStartupTask?.cancel()
        autoUpdateStartupTask = nil
        guard shouldCheckForUpdatesAutomatically else { return }
        autoUpdateStartupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, !self.suppressPreferencesPersistence,
                  self.prefs.autoCheckUpdates, self.updateCheckState != .checking else {
                return
            }
            guard self.shouldCheckForUpdatesAutomatically else { return }
            self.checkForUpdates(userInitiated: false)
        }
    }

    private var shouldCheckForUpdatesAutomatically: Bool {
        AppUpdateEvaluator.shouldPerformAutomaticCheck(
            enabled: prefs.autoCheckUpdates,
            lastCheckedAt: prefs.lastUpdateCheckTimestamp > 0 ? Date(timeIntervalSince1970: prefs.lastUpdateCheckTimestamp) : nil
        )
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

    public func downloadUpdate(_ candidate: AppUpdateCandidate) { NSWorkspace.shared.open(candidate.dmgDownloadURL ?? candidate.releasePageURL) }

    public func openReleasePage(_ candidate: AppUpdateCandidate) { NSWorkspace.shared.open(candidate.releasePageURL) }

    public func openGitHubReleasesPage() { NSWorkspace.shared.open(AppUpdateEvaluator.releasesPageURL) }

    private static var startupTogglesInFlight: Set<String> = []

    public func toggleStartupItem(_ item: StartupItem) {
        guard Self.startupTogglesInFlight.insert(item.id).inserted else { return }
        let targetEnabled = item.isDisabled
        Task {
            defer { Self.startupTogglesInFlight.remove(item.id) }
            guard let latest = startupItems.first(where: { $0.id == item.id }),
                  latest.enablement == item.enablement, latest.label == item.label,
                  latest.scope == item.scope, latest.plistPath == item.plistPath else {
                return
            }
            let result = await SystemActions.setUserLaunchAgentEnabled(item: latest, enabled: targetEnabled, language: language)
            switch result {
            case .success:
                let key = targetEnabled ? "feedback.enabled_fmt" : "feedback.disabled_fmt"
                setActionFeedback(f(key, item.label), severity: .success)
            case .failure(let error):
                reportActionFailure(error)
            }
            await refreshAuditsOnce()
        }
    }

    public func applyFanRequest(_ request: FanControlRequest) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper else { return }
        invalidateHardwareSampleGeneration()
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanControl(request: request, language: language)
            let successMessage: String
            switch request {
            case .restoreAuto:
                successMessage = t("fans.msg.restored")
            case .setTargetRPM(_, let rpm):
                successMessage = f("fans.msg.applied_rpm_fmt", Int(rpm.rounded()))
            }
            finishManualFanAction(result, successMessage: successMessage)
        }
    }

    public func applyFanTargets(_ targets: [(fanIndex: Int, rpm: Double)]) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper, !targets.isEmpty else { return }
        invalidateHardwareSampleGeneration()
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanBatch(targets, language: language)
            let summary = targets.map { "#\($0.fanIndex)=\(Int($0.rpm.rounded()))" }.joined(separator: ", ")
            finishManualFanAction(result, successMessage: f("fans.msg.applied_batch_fmt", summary))
        }
    }

    public var activeSystemProfile: SystemProfile? {
        pendingSystemProfile ?? SystemProfilePlanner.detect(from: prefs)
    }

    var systemProfileBusy: Bool { isApplyingBattery || isApplyingFan || isManagingHelper || isRefreshingSystemProfile }

    var systemProfileStatus: SystemProfileStatus? {
        guard let profile = activeSystemProfile else { return nil }
        let spec = SystemProfilePlanner.spec(for: profile)
        let batteryBlocked = spec.chargeLimitEnabled && (isAlDenteRunning || batteryActionIsError
            || (latestSampledBattery ?? battery)?.supportsChargeControl != true)
        let fanBlocked = spec.fanAutoCurveEnabled && (fanActionIsError || (latestSampledFans.isEmpty && fans.isEmpty))
        return .resolve(
            profile: profile, preferences: prefs, hardwareEnabled: hardwareControlEnabled,
            helperReady: helperIsReady, busy: systemProfileBusy,
            batteryUnavailable: batteryBlocked, fanUnavailable: fanBlocked
        )
    }

    public func requiresHardwareConfirmation(for profile: SystemProfile) -> Bool {
        SystemProfilePlanner.changesHardware(for: profile, from: prefs)
            || (activeSystemProfile == profile && systemProfileStatus?.needsRetry == true)
    }

    public func applySystemProfile(_ profile: SystemProfile, confirmedHardwareChange: Bool = false) {
        guard !systemProfileBusy, confirmedHardwareChange || !requiresHardwareConfirmation(for: profile) else { return }
        let spec = SystemProfilePlanner.spec(for: profile)
        let canToggleHardware = hardwareControlEnabled && helperIsReady
        let previous = prefs
        let retry = activeSystemProfile == profile ? systemProfileStatus : nil
        let hardwareNeedsApply = SystemProfilePlanner.changesHardware(for: profile, from: prefs)
            || retry?.needsRetry == true
        SystemProfilePlanner.apply(profile, to: &prefs, includeHardwareToggles: !canToggleHardware)
        pendingSystemProfile = canToggleHardware && SystemProfilePlanner.awaitsHardwareToggles(profile, in: prefs) ? profile : nil
        if canToggleHardware {
            if prefs.chargeLimitEnabled != spec.chargeLimitEnabled {
                setChargeLimitEnabled(spec.chargeLimitEnabled)
            } else if spec.chargeLimitEnabled && (previous.chargeLimitPercent != spec.chargeLimitPercent
                || retry == .batteryPending || retry == .bothPending) {
                lastBatteryEnforceAt = nil
            }
            if prefs.fanAutoCurveEnabled != spec.fanAutoCurveEnabled {
                setFanCurveEnabled(spec.fanAutoCurveEnabled)
            } else if spec.fanAutoCurveEnabled && (previous.fanCurveStartTempC != spec.fanCurveStartTempC
                || previous.fanCurveHighTempC != spec.fanCurveHighTempC || previous.fanCurveHighPercent != spec.fanCurveHighPercent
                || retry == .fanPending || retry == .bothPending) {
                lastFanCurveCheckAt = nil
                lastCurveAppliedPercent = nil
            }
            if hardwareNeedsApply {
                isRefreshingSystemProfile = true
                Task {
                    defer { isRefreshingSystemProfile = false }
                    await refreshVitalsOnce()
                }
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
