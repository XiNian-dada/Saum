import AppKit
import Foundation
import Observation
import os
import ServiceManagement
import SaumCore

@MainActor
private enum ActionFeedbackDismissal {
    static var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
}

extension AppState {
    func recomputeHighEnergyApps() {
        let snap: RunningAppsSnapshot
        if let cached = cachedRunningApps {
            snap = cached
        } else {
            let running = NSWorkspace.shared.runningApplications
            var regularPIDs = Set<Int32>()
            var regularBundleNames = Set<String>()
            var localizedByPID: [Int32: String] = [:]
            for app in running {
                let pid = app.processIdentifier
                if let name = app.localizedName, !name.isEmpty {
                    localizedByPID[pid] = name
                }
                if app.activationPolicy == .regular {
                    regularPIDs.insert(pid)
                    if let bundleFile = app.bundleURL?.deletingPathExtension().lastPathComponent, !bundleFile.isEmpty {
                        regularBundleNames.insert(bundleFile)
                    }
                    if let name = app.localizedName, !name.isEmpty {
                        regularBundleNames.insert(name)
                    }
                }
            }
            let built = RunningAppsSnapshot(
                regularPIDs: regularPIDs,
                regularBundleNames: regularBundleNames,
                localizedByPID: localizedByPID,
                isAlDenteRunning: Self.containsAlDente(running)
            )
            cachedRunningApps = built
            snap = built
        }

        if self.isAlDenteRunning != snap.isAlDenteRunning {
            self.isAlDenteRunning = snap.isAlDenteRunning
        }

        let evaluated = HighEnergyAppEvaluator.evaluate(
            roots: processTreeRoots,
            regularAppPIDs: snap.regularPIDs,
            regularAppBundleNames: snap.regularBundleNames,
            localizedNameByPID: snap.localizedByPID,
            threshold: prefs.highEnergyThreshold.impactThreshold,
            includeSystemServices: prefs.includeSystemInHighEnergy,
            limit: 5
        )
        if self.highEnergyApps != evaluated {
            self.highEnergyApps = evaluated
        }
    }

    func refreshAuditsOnce() async {
        guard motionBindings?.pausesAudits != true else { return }
        guard !isSamplingAudits else { return }
        isSamplingAudits = true
        defer { isSamplingAudits = false }

        // Publish each audit branch independently as soon as it finishes so slow `launchctl print` calls
        // never delay listening ports or large-log updates.
        let startupTask = Task { [weak self] in
            let result = await LaunchdAuditor.auditSnapshot(printBudgetSeconds: 3.5)
            guard !Task.isCancelled, let self else { return }
            self.applyStartupAudit(result)
        }

        let portsTask = Task { [weak self] in
            let result = await NetworkLogAuditor.auditListeningPortsSnapshot()
            guard !Task.isCancelled, let self else { return }
            self.portsAuditIncomplete = !result.isComplete
            if (result.isComplete || self.listeningPorts.isEmpty) && self.listeningPorts != result.entries {
                self.listeningPorts = result.entries
                self.refreshPortsLogsWarningCount()
                self.recomputeAuditAnomalies()
            }
            let now = Date()
            self.lastPortsAuditAt = now
            self.lastAuditAt = now
        }

        let logsTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                NetworkLogAuditor.scanUserLargeLogsSnapshot(minSizeBytes: 50 * 1024 * 1024)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.logsAuditIncomplete = !result.isComplete
            if (result.isComplete || self.largeLogs.isEmpty) && self.largeLogs != result.entries {
                self.largeLogs = result.entries
                self.refreshPortsLogsWarningCount()
                self.recomputeAuditAnomalies()
            }
            let now = Date()
            self.lastLogsAuditAt = now
            self.lastAuditAt = now
        }

        await startupTask.value
        await portsTask.value
        await logsTask.value
    }

    func applyStartupAudit(_ result: AuditSnapshot<StartupItem>) {
        startupAuditIncomplete = !result.isComplete
        if startupItems != result.entries {
            startupItems = result.entries
            startupWarningCount = result.entries.filter { $0.issue.hasProblem }.count
            recomputeAuditAnomalies()
        }
        let now = Date()
        lastStartupAuditAt = now
        lastAuditAt = now
    }

    func refreshPortsLogsWarningCount() {
        let exposed = listeningPorts.filter(\.needsNetworkWarning).count
        let bloated = largeLogs.filter { $0.sizeBytes >= 100 * 1024 * 1024 }.count
        let next = exposed + bloated
        if portsLogsWarningCount != next {
            portsLogsWarningCount = next
        }
    }

    func recomputeAuditAnomalies() {
        cachedAuditAnomalies = AnomalyEngine.evaluateAuditAnomalies(
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            language: language
        )
        publishMergedAnomalies()
    }

    func recomputeTelemetryAnomalies() {
        let procsForEval = selectTelemetryProcesses(snapshot: backgroundProcessSnapshot, topProcesses: topProcesses)
        cachedTelemetryAnomalies = AnomalyEngine.evaluateTelemetryAnomalies(
            vitals: latestSampledVitals ?? vitals,
            processes: procsForEval,
            runawayThresholdSeconds: prefs.runawayThresholdSeconds,
            highDiskWriteAlertMBPerSec: prefs.highDiskWriteAlertMBPerSec,
            language: language
        )
        publishMergedAnomalies()
    }

    func publishMergedAnomalies() {
        let now = Date()
        let isAC = (latestSampledBattery ?? battery)?.isExternalConnected == true
        let bootID = AnomalyEngine.currentBootSessionID

        var nextPrefs = prefs
        if nextPrefs.snoozedAnomalyUntil.values.contains(where: { $0 <= now }) {
            nextPrefs.snoozedAnomalyUntil = nextPrefs.snoozedAnomalyUntil.filter { $0.value > now }
        }
        if nextPrefs.snoozedAnomalyUntilReboot.values.contains(where: { $0 != bootID }) {
            nextPrefs.snoozedAnomalyUntilReboot = nextPrefs.snoozedAnomalyUntilReboot.filter { $0.value == bootID }
        }
        if isAC && !nextPrefs.snoozedAnomalyUntilAC.isEmpty {
            nextPrefs.snoozedAnomalyUntilAC = []
        }
        if nextPrefs != prefs {
            prefs = nextPrefs
            return
        }

        let evaluation = AnomalyEngine.merge(
            telemetry: cachedTelemetryAnomalies,
            audit: cachedAuditAnomalies
        )
        let filtered = AnomalyEngine.filter(
            anomalies: evaluation.anomalies,
            mutedKeys: Set(prefs.mutedAnomalyKeys),
            snoozedUntil: prefs.snoozedAnomalyUntil,
            snoozedUntilReboot: prefs.snoozedAnomalyUntilReboot,
            currentBootSessionID: bootID,
            snoozedUntilAC: Set(prefs.snoozedAnomalyUntilAC),
            isExternalPowerConnected: isAC,
            now: now
        )

        applyAnomalySnapshot(filtered)
        if prefs.notificationsEnabled {
            NotificationManager.shared.notifyIfNeeded(anomalies: filtered.active)
        }
        if prefs.notchIslandEnabled && prefs.notchNotificationMode != .off {
            forwardNotchAlertsIfNeeded(anomalies: filtered.active)
        }
    }

    func applyAnomalySnapshot(_ filtered: FilteredAnomalies) {
        if self.healthLevel != filtered.level {
            self.healthLevel = filtered.level
        }
        if self.criticalAnomalyCount != filtered.criticalCount {
            self.criticalAnomalyCount = filtered.criticalCount
        }
        if self.warningAnomalyCount != filtered.warningCount {
            self.warningAnomalyCount = filtered.warningCount
        }
        if self.anomalies != filtered.active {
            self.anomalies = filtered.active
        }
        if self.suppressedAnomalies != filtered.suppressed {
            self.suppressedAnomalies = filtered.suppressed
        }

        let nextProcessesLevel = filtered.active
            .filter { $0.category == .cpu }
            .map(\.severity)
            .max()
        let nextStartupLevel = filtered.active
            .filter { $0.category == .startup }
            .map(\.severity)
            .max()
        let nextPortsLogsLevel = filtered.active
            .filter { $0.category == .network || $0.category == .logs }
            .map(\.severity)
            .max()

        if self.processesAlertLevel != nextProcessesLevel {
            self.processesAlertLevel = nextProcessesLevel
        }
        if self.startupAlertLevel != nextStartupLevel {
            self.startupAlertLevel = nextStartupLevel
        }
        if self.portsLogsAlertLevel != nextPortsLogsLevel {
            self.portsLogsAlertLevel = nextPortsLogsLevel
        }
    }

    func forwardNotchAlertsIfNeeded(anomalies: [Anomaly], cooldownSeconds: TimeInterval = 600, now: Date = Date()) {
        lastNotchAlertAt = lastNotchAlertAt.filter { now.timeIntervalSince($0.value) < max(cooldownSeconds, 60) }
        for anomaly in anomalies where anomaly.severity >= .warning {
            if let prev = lastNotchAlertAt[anomaly.id], now.timeIntervalSince(prev) < cooldownSeconds {
                continue
            }
            lastNotchAlertAt[anomaly.id] = now
            onNotchAlertNotification?(anomaly)
        }
    }

    func ensureSelectedTabVisible() {
        if !visibleTabs.contains(selectedTab) {
            selectedTab = .overview
        }
    }

    func setActionFeedback(_ message: String, isError: Bool) {
        clearTransientActionFeedback()
        actionFeedback = message
        actionFeedbackIsError = isError
        let identifier = ObjectIdentifier(self)
        ActionFeedbackDismissal.tasks[identifier] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(isError ? 6 : 3)) } catch { return }
            self?.clearTransientActionFeedback()
            ActionFeedbackDismissal.tasks[identifier] = nil
        }
    }

    func clearTransientActionFeedback() {
        ActionFeedbackDismissal.tasks.removeValue(forKey: ObjectIdentifier(self))?.cancel()
        actionFeedback = nil
        actionFeedbackIsError = false
    }

    static func readLaunchAtLoginStatus() -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        return SMAppService.mainApp.status == .enabled
    }
}
