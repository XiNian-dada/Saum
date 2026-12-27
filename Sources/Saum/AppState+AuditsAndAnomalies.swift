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

    var activePortsSection: PortsSubSection {
        selectedPortsSection == .caches && !prefs.showCacheScannerInPorts ? .ports : selectedPortsSection
    }

    var showingCaches: Bool { selectedTab == .ports && activePortsSection == .caches }

    func refreshCurrentPage() {
        switch selectedTab {
        case .overview:
            refreshAllNow()
        case .processes:
            Task { await requestFullProcessRefresh(force: true) }
        case .battery, .fans:
            batteryPresenceTracker.resetForManualRefresh()
            refreshHelperStatusAsync()
            Task { await refreshVitalsOnce() }
            if selectedTab == .battery { Task { await requestFullProcessRefresh(force: true) } }
        case .startup:
            Task { await refreshAuditsOnce([.startup]) }
        case .ports:
            switch activePortsSection {
            case .ports: Task { await refreshAuditsOnce([.ports]) }
            case .logs: Task { await refreshAuditsOnce([.logs]) }
            case .caches: scanDevCachesNow()
            }
        }
    }

    public func refreshAllNow() {
        batteryPresenceTracker.resetForManualRefresh()
        refreshHelperStatusAsync()
        Task {
            async let vitalsWork: Void = refreshVitalsOnce()
            async let processesWork: Void = requestFullProcessRefresh(force: true)
            async let auditsWork: Void = refreshAuditsOnce()
            _ = await (vitalsWork, processesWork, auditsWork)
        }
    }

    enum AuditSection { case startup, ports, logs }
    var isSamplingAudits: Bool { !runningAudits.isEmpty }

    func refreshAuditsOnce(_ sections: Set<AuditSection> = [.startup, .ports, .logs]) async {
        guard motionBindings?.pausesAudits != true else { return }
        let pending = sections.subtracting(runningAudits)
        guard !pending.isEmpty else { return }
        runningAudits.formUnion(pending)

        // Publish each audit branch independently as soon as it finishes so slow `launchctl print` calls
        // never delay listening ports or large-log updates.
        let tasks = pending.map { section in
            Task { await refreshAudit(section) }
        }
        for task in tasks { await task.value }
    }

    private func refreshAudit(_ section: AuditSection) async {
        defer { runningAudits.remove(section) }
        switch section {
        case .startup:
            let generation = helperHealthGeneration
            var result = await LaunchdAuditor.auditSnapshot(printBudgetSeconds: 3.5)
            // A refresh can start this scan and a helper ping together. Recheck stale exits once
            // before publishing, since a second concurrent startup scan is otherwise coalesced.
            if !Task.isCancelled, generation != helperHealthGeneration, result.entries.contains(where: \.hasSMCHelperExitIssue) {
                result = await LaunchdAuditor.auditSnapshot(printBudgetSeconds: 3.5)
            }
            guard !Task.isCancelled else { return }
            self.applyStartupAudit(result)
        case .ports:
            let result = await NetworkLogAuditor.auditListeningPortsSnapshot()
            guard !Task.isCancelled else { return }
            self.portsAuditIncomplete = !result.isComplete
            if (result.isComplete || self.listeningPorts.isEmpty) && self.listeningPorts != result.entries {
                self.listeningPorts = result.entries
                self.refreshPortsLogsWarningCount()
                self.recomputeAuditAnomalies()
            }
            let now = Date()
            self.lastPortsAuditAt = now
            self.lastAuditAt = now
        case .logs:
            let result = await Task.detached(priority: .utility) {
                NetworkLogAuditor.scanUserLargeLogsSnapshot(minSizeBytes: 50 * 1024 * 1024)
            }.value
            guard !Task.isCancelled else { return }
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
    }

    func restoreListedAlerts(_ listedKeys: Set<String>) {
        let currentKeys = listedKeys.intersection(suppressedAnomalies.map(\.muteKey))
        guard !currentKeys.isEmpty else { return }
        var next = prefs
        AnomalyEngine.restoreAlerts(currentKeys, in: &next)
        guard next != prefs else { return }
        prefs = next
        let feedback = currentKeys.count == 1 ? t("feedback.alert_restored") : f("feedback.alerts_restored_fmt", currentKeys.count)
        setActionFeedback(feedback, isError: false)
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
            rapidSwapGrowth: swapGrowth.isRapid,
            runawayThresholdSeconds: prefs.runawayThresholdSeconds,
            highDiskWriteAlertMBPerSec: prefs.highDiskWriteAlertMBPerSec,
            language: language
        )
        publishMergedAnomalies()
    }

    /// Builds the small, path-free snapshot used by the one-click copy action.
    /// Formatting and redaction stay in SaumCore so this method only assembles current state.
    func redactedDiagnosticSnapshot(at now: Date = Date()) -> String {
        let currentVitals = latestSampledVitals ?? vitals
        var recentAnomalies: [String] = []
        for episode in recentActivity.episodes(at: now) {
            var episodeSummary: [String] = []
            if episode.peak.cpu >= 85 {
                episodeSummary.append(f("activity.peak", episode.peak.cpu))
            }
            if episode.memoryPressure {
                episodeSummary.append(t("overview.memory"))
            }
            if let temperature = episode.maxTemp, temperature.isFinite {
                episodeSummary.append(PopoverTemperatureFormatter.format(temperature))
            }
            if episode.diskBurst {
                let read = SaumFormat.rate(episode.maxDiskReadBytesPerSec ?? 0)
                let write = SaumFormat.rate(episode.maxDiskWriteBytesPerSec ?? 0)
                episodeSummary.append(f("activity.disk_burst_fmt", read, write))
            }
            if episode.networkBurst {
                let receive = SaumFormat.rate(episode.maxNetRxBytesPerSec ?? 0)
                let transmit = SaumFormat.rate(episode.maxNetTxBytesPerSec ?? 0)
                episodeSummary.append(f("activity.network_burst_fmt", receive, transmit))
            }
            if !episodeSummary.isEmpty {
                recentAnomalies.append(episodeSummary.joined(separator: " · "))
            }
        }
        let remainingAnomalySlots = max(0, 12 - recentAnomalies.count)
        recentAnomalies.append(contentsOf: anomalies.prefix(remainingAnomalySlots).map { "\($0.title): \($0.detail)" })

        let systemSummary: String
        if let currentVitals {
            systemSummary = f(
                "activity.snapshot_system_fmt",
                ProcessInfo.processInfo.operatingSystemVersionString,
                currentVitals.cpuTotalPercent,
                currentVitals.memoryUsedPercent,
                currentVitals.memoryPressure.localizedLabel(language: language)
            )
        } else {
            systemSummary = ProcessInfo.processInfo.operatingSystemVersionString
        }
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "Unknown"
        let batterySummary = battery.map {
            f("activity.snapshot_battery_fmt", $0.chargePercent, $0.rawHealthPercent, $0.cycleCount)
        }
        let processes = topProcesses
            .sorted { $0.cpuPercent > $1.cpuPercent }
            .prefix(8)
            .map { RecentActivity.SnapshotProcess(name: $0.name, cpuPercent: $0.cpuPercent) }
        return RecentActivity.redactedDiagnosticSummary(.init(
            timestamp: now,
            appVersion: appVersion,
            systemSummary: systemSummary,
            anomalies: recentAnomalies,
            topProcesses: Array(processes),
            startupIssueCount: startupItems.filter { $0.issue.hasProblem }.count,
            listeningPortCount: listeningPorts.count,
            largeLogCount: largeLogs.count,
            batterySummary: batterySummary
        ))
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
        // Keep live readings visible in the benchmark, but only inject controlled alerts into its panels.
        guard !suppressPreferencesPersistence else { return }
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
        for anomaly in notchDelivery.due(anomalies, now: now, cooldown: cooldownSeconds) {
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
