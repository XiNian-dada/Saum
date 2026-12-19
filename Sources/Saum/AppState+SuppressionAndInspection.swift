import Foundation
import SaumCore

/// Architecture: Routes inspections and mutates suppression through preference-copy transactions.
/// Performance: Suppression publishes once after policy evaluation, not once per rule.
/// Troubleshooting: Check the mute key and active snooze policy before treating a hidden anomaly as lost.
extension AppState {
    public func inspectMemoryConsumers() {
        temporarilyRevealedTabs.insert(.processes)
        processSortMode = .ram
        selectedTab = .processes
    }

    public func inspectDiskCaches() {
        temporarilyRevealedTabs.insert(.ports)
        prefs.showCacheScannerInPorts = true
        selectedPortsSection = .caches
        selectedTab = .ports
        if !isScanningCaches && !hasScannedCaches {
            scanDevCachesNow()
        }
    }

    public func inspectStartupItem(id: String) {
        temporarilyRevealedTabs.insert(.startup)
        if let item = startupItems.first(where: { $0.id == id }) {
            showOnlyStartupIssues = item.issue.hasProblem
        }
        focusedStartupItemID = id
        selectedTab = .startup
    }

    public func inspectListeningPort(id: String) {
        temporarilyRevealedTabs.insert(.ports)
        if let port = listeningPorts.first(where: { $0.id == id }), port.isExpectedSystemService {
            hideExpectedSystemPorts = false
        }
        focusedPortID = id
        selectedPortsSection = .ports
        selectedTab = .ports
    }

    // MARK: - Alert Suppression (Mute / Snooze)

    public enum ActiveSnoozeStatus: Equatable, Sendable {
        case timed(remaining: TimeInterval)
        case untilReboot
        case untilPluggedIn
    }

    public func isMuteKeyPermanentlyMuted(_ muteKey: String) -> Bool {
        prefs.mutedAnomalyKeys.contains(muteKey)
    }

    public func isMuteKeySuppressed(_ muteKey: String, now: Date = Date()) -> Bool {
        if prefs.mutedAnomalyKeys.contains(muteKey) {
            return true
        }
        return activeSnoozeStatus(for: muteKey, now: now) != nil
    }

    public func activeSnoozeStatus(for muteKey: String, now: Date = Date()) -> ActiveSnoozeStatus? {
        if let remaining = snoozeRemaining(for: muteKey, now: now) {
            return .timed(remaining: remaining)
        }
        let bootID = AnomalyEngine.currentBootSessionID
        if !bootID.isEmpty && prefs.snoozedAnomalyUntilReboot[muteKey] == bootID {
            return .untilReboot
        }
        let isAC = (latestSampledBattery ?? battery)?.isExternalConnected == true
        if !isAC && prefs.snoozedAnomalyUntilAC.contains(muteKey) {
            return .untilPluggedIn
        }
        return nil
    }

    public func snoozeRemaining(for muteKey: String, now: Date = Date()) -> TimeInterval? {
        guard let until = prefs.snoozedAnomalyUntil[muteKey] else { return nil }
        let remaining = until.timeIntervalSince(now)
        return remaining > 0 ? remaining : nil
    }

    public var totalSavedSuppressionRulesCount: Int {
        let now = Date()
        let bootID = AnomalyEngine.currentBootSessionID
        let isAC = (latestSampledBattery ?? battery)?.isExternalConnected == true
        let activeTimed = prefs.snoozedAnomalyUntil.values.filter { $0 > now }.count
        let activeReboot = bootID.isEmpty ? 0 : prefs.snoozedAnomalyUntilReboot.values.filter { $0 == bootID }.count
        let activeAC = isAC ? 0 : prefs.snoozedAnomalyUntilAC.count
        return prefs.mutedAnomalyKeys.count + activeTimed + activeReboot + activeAC
    }

    public func muteAnomaly(_ anomaly: Anomaly) {
        muteAnomalyKey(anomaly.muteKey, displayName: anomaly.title)
    }

    public func muteAnomalyKey(_ muteKey: String, displayName: String) {
        var nextPrefs = prefs
        if !nextPrefs.mutedAnomalyKeys.contains(muteKey) {
            nextPrefs.mutedAnomalyKeys.append(muteKey)
            nextPrefs.mutedAnomalyKeys.sort()
        }
        clearSnoozeRules(for: muteKey, in: &nextPrefs)
        prefs = nextPrefs
        setActionFeedback(f("feedback.alert_muted_fmt", displayName), isError: false)
    }

    public func snoozeAnomaly(_ anomaly: Anomaly, duration: TimeInterval = 3600) {
        var nextPrefs = prefs
        clearSnoozeRules(for: anomaly.muteKey, in: &nextPrefs)
        nextPrefs.snoozedAnomalyUntil[anomaly.muteKey] = Date().addingTimeInterval(duration)
        prefs = nextPrefs
        let durText = SaumFormat.duration(duration, language: language)
        setActionFeedback(f("feedback.alert_snoozed_fmt", anomaly.title, durText), isError: false)
    }

    public func snoozeAnomaly(_ anomaly: Anomaly, preset: AnomalySnoozePreset) {
        let now = Date()
        var nextPrefs = prefs
        clearSnoozeRules(for: anomaly.muteKey, in: &nextPrefs)
        let feedback: String
        switch preset {
        case .oneHour:
            let deadline = AnomalyEngine.snoozeDeadline(for: .oneHour, now: now) ?? now.addingTimeInterval(3600)
            nextPrefs.snoozedAnomalyUntil[anomaly.muteKey] = deadline
            let durText = SaumFormat.duration(deadline.timeIntervalSince(now), language: language)
            feedback = f("feedback.alert_snoozed_fmt", anomaly.title, durText)
        case .restOfToday:
            let deadline = AnomalyEngine.snoozeDeadline(for: .restOfToday, now: now) ?? now.addingTimeInterval(12 * 3600)
            nextPrefs.snoozedAnomalyUntil[anomaly.muteKey] = deadline
            feedback = f("feedback.alert_snoozed_today_fmt", anomaly.title)
        case .untilReboot:
            nextPrefs.snoozedAnomalyUntilReboot[anomaly.muteKey] = AnomalyEngine.currentBootSessionID
            feedback = f("feedback.alert_snoozed_reboot_fmt", anomaly.title)
        case .untilPluggedIn:
            if (latestSampledBattery ?? battery)?.isExternalConnected == true {
                prefs = nextPrefs
                return
            }
            nextPrefs.snoozedAnomalyUntilAC.append(anomaly.muteKey)
            nextPrefs.snoozedAnomalyUntilAC = Array(Set(nextPrefs.snoozedAnomalyUntilAC)).sorted()
            feedback = f("feedback.alert_snoozed_ac_fmt", anomaly.title)
        }
        prefs = nextPrefs
        setActionFeedback(feedback, isError: false)
    }

    public func unmuteAnomalyKey(_ muteKey: String) {
        var nextPrefs = prefs
        nextPrefs.mutedAnomalyKeys.removeAll { $0 == muteKey }
        clearSnoozeRules(for: muteKey, in: &nextPrefs)
        if nextPrefs != prefs {
            prefs = nextPrefs
            setActionFeedback(t("feedback.alert_restored"), isError: false)
        }
    }

    public func restoreAllSuppressedAnomalies() {
        guard !prefs.mutedAnomalyKeys.isEmpty
            || !prefs.snoozedAnomalyUntil.isEmpty
            || !prefs.snoozedAnomalyUntilReboot.isEmpty
            || !prefs.snoozedAnomalyUntilAC.isEmpty else { return }
        var nextPrefs = prefs
        nextPrefs.mutedAnomalyKeys = []
        nextPrefs.snoozedAnomalyUntil = [:]
        nextPrefs.snoozedAnomalyUntilReboot = [:]
        nextPrefs.snoozedAnomalyUntilAC = []
        prefs = nextPrefs
        setActionFeedback(t("feedback.alert_restored_all"), isError: false)
    }

    func clearSnoozeRules(for muteKey: String, in targetPrefs: inout UserPreferences) {
        targetPrefs.snoozedAnomalyUntil.removeValue(forKey: muteKey)
        targetPrefs.snoozedAnomalyUntilReboot.removeValue(forKey: muteKey)
        targetPrefs.snoozedAnomalyUntilAC.removeAll { $0 == muteKey }
    }

    public func disableStartupItemByID(_ id: String) {
        guard let item = startupItems.first(where: { $0.id == id }), item.enablement == .enabled else { return }
        toggleStartupItem(item)
    }

    public func inspectProcessTree(pid: Int32) {
        temporarilyRevealedTabs.insert(.processes)
        focusedProcessPID = pid
        processViewMode = .tree
        selectedTab = .processes
    }
    public func routeToAnomaly(_ anomaly: Anomaly) {
        switch anomaly.target {
        case .process(let pid, _, _):
            inspectProcessTree(pid: pid)
        case .memory:
            inspectMemoryConsumers()
        case .diskSpace:
            inspectDiskCaches()
        case .diskWrite:
            setActionFeedback(t("alerts.disk_write.no_attribution"), isError: false)
        case .startupItem(let id, _, _, _):
            inspectStartupItem(id: id)
        case .listeningPort(let id, _, _, _, _, _):
            inspectListeningPort(id: id)
        case .largeLog:
            temporarilyRevealedTabs.insert(.ports)
            selectedPortsSection = .logs
            selectedTab = .ports
        case .none:
            switch anomaly.category {
            case .cpu:
                temporarilyRevealedTabs.insert(.processes)
                selectedTab = .processes
                processSortMode = .cpu
            case .memory:
                inspectMemoryConsumers()
            case .disk:
                inspectDiskCaches()
            case .startup:
                temporarilyRevealedTabs.insert(.startup)
                selectedTab = .startup
                showOnlyStartupIssues = true
            case .network:
                temporarilyRevealedTabs.insert(.ports)
                selectedPortsSection = .ports
                selectedTab = .ports
            case .logs:
                temporarilyRevealedTabs.insert(.ports)
                selectedPortsSection = .logs
                selectedTab = .ports
            case .fans:
                temporarilyRevealedTabs.insert(.fans)
                selectedTab = .fans
            case .battery:
                temporarilyRevealedTabs.insert(.battery)
                selectedTab = .battery
            }
        }
    }

}
