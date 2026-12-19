import Foundation
import SaumCore

extension AppState {
    func triggerForegroundVitalsRefreshIfNeeded(delayMs: Int) {
        guard needsForegroundVitalsRefresh() else { return }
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
        guard isPopoverOpen, !showSettings else { return false }
        guard let lastCompletedVitalsProbePlan,
              lastCompletedVitalsProbePlan.covers(currentVitalsProbePlan) else { return true }
        let vitalsStale = lastVitalsSampleAt.map { now.timeIntervalSince($0) > 2.0 } ?? true
        let needsBatteryPower = (selectedTab == .battery || (selectedTab == .overview && prefs.showOverviewBattery))
            && batteryPresence != .absent
            && (lastBatteryPowerSampleAt.map { now.timeIntervalSince($0) > 2.2 } ?? true)
        let needsFans = (selectedTab == .fans || (selectedTab == .overview && prefs.showOverviewNetFans))
            && (lastFansHardwareSampleAt.map { now.timeIntervalSince($0) > 2.2 } ?? true)
        let needsSocTemp = (selectedTab == .fans || (selectedTab == .overview && prefs.showOverviewCPU))
            && (lastHardwareSMCSampleAt.map { now.timeIntervalSince($0) > 2.5 } ?? true)
        return vitalsStale || needsBatteryPower || needsFans || needsSocTemp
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
