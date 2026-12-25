import Foundation
import SaumCore

extension AppState {
    func triggerForegroundVitalsRefreshIfNeeded(delayMs: Int) {
        guard motionBindings?.pausesForegroundTelemetry != true, needsForegroundVitalsRefresh() else {
            pendingVitalsRefreshTask?.cancel()
            pendingVitalsRefreshTask = nil
            return
        }
        pendingVitalsRefreshTask?.cancel()
        pendingVitalsRefreshTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.needsForegroundVitalsRefresh() else { return }
            await self.refreshVitalsOnce()
        }
    }

    private func needsForegroundVitalsRefresh(at now: Date = Date()) -> Bool {
        guard isPopoverOpen, !showSettings, motionBindings?.pausesForegroundTelemetry != true else { return false }
        let plan = currentVitalsProbePlan
        let staleThreshold: TimeInterval = 2.0

        func isStale(_ timestamp: Date?) -> Bool {
            timestamp.map { now.timeIntervalSince($0) >= staleThreshold } ?? true
        }

        if !plan.useLightweightClosedVitals && isStale(lastFullVitalsSampleAt) {
            return true
        }
        if isStale(lastVitalsSampleAt) {
            return true
        }
        if plan.smcOptions.contains(.socTemp) && isStale(lastHardwareSMCSampleAt) {
            return true
        }
        if plan.smcOptions.contains(.systemPower) && isStale(lastSystemPowerSampleAt) {
            return true
        }
        if plan.smcOptions.contains(.batteryTempAndPower) && isStale(lastBatteryPowerSampleAt) {
            return true
        }
        if plan.smcOptions.contains(.batteryControl) && isStale(lastBatteryControlSampleAt) {
            return true
        }
        if plan.readSmartBattery && isStale(lastSmartBatterySampleAt) {
            return true
        }
        if plan.smcOptions.contains(.fans) && isStale(lastFansHardwareSampleAt) {
            return true
        }
        if plan.smcOptions.contains(.fanTargets) && isStale(lastFanTargetsSampleAt) {
            return true
        }
        return false
    }

    var currentVitalsProbePlan: HardwareProbePlan {
        HardwareProbePlanner.plan(
            isPopoverOpen: isPopoverOpen,
            showSettings: showSettings,
            selectedTab: hardwareConsumerTab,
            prefs: prefs,
            batteryPresence: batteryPresence,
            isTopUpActive: isTopUpActive,
            isDischargeActive: isDischargeActive,
            hasManualFans: hasManualFans,
            hasActiveBatteryOverride: hasActiveBatteryOverride,
            isKeepAwakeActive: keepAwakeState != nil,
            needsBackgroundBatteryHints: (prefs.notchIslandEnabled && (hasHardwareNotchScreen || prefs.notchExternalFeedback))
                || !prefs.snoozedAnomalyUntilAC.isEmpty
        )
    }
}
