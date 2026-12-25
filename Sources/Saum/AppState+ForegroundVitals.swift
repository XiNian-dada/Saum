import Foundation
import SaumCore

extension AppState {
    private static let foregroundVitalsFreshness: TimeInterval = 2

    func rescheduleVitalsLoop(warmUp: Bool) {
        let earliestSample = warmUp ? Date.distantPast : Date()
        let previous = vitalsTask
        previous?.cancel()
        vitalsTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            if warmUp && !self.isDisplaySleeping {
                // Zero-SMC CPU tick baseline warmup.
                _ = await self.vitalsSampler.sample(includeThermalPower: false, lightweightClosedMode: true)
                try? await Task.sleep(for: .milliseconds(250))
            } else {
                await self.waitForActiveVitalsSample()
            }
            while !Task.isCancelled {
                // A refresh started since wake can cover this tick. Pre-sleep samples cannot.
                let cadence: TimeInterval = self.isPopoverOpen ? 2.5 : 4
                if !self.isDisplaySleeping, let last = self.lastVitalsSampleAt, last >= earliestSample,
                   let age = self.freshVitalsAge(at: Date()) {
                    try? await Task.sleep(for: .seconds(cadence - age))
                    continue
                }
                if !self.isSamplingVitals && (!self.isDisplaySleeping || self.requiresSleepHardwareSafetyCheck) {
                    await self.refreshVitalsOnce()
                }
                let interval: Duration = self.isDisplaySleeping ? (self.requiresSleepHardwareSafetyCheck ? .seconds(30) : .seconds(15))
                    : .seconds(cadence)
                try? await Task.sleep(for: interval)
            }
        }
    }

    // Concurrent calls to refreshVitalsOnce request an unconditional extra pass. Let the
    // active plan finish first, with a bounded wait if a benchmark holds the sampling gate.
    private func waitForActiveVitalsSample() async {
        for delay in [25, 50, 100, 200, 400, 800] {
            guard isSamplingVitals, !Task.isCancelled, !isDisplaySleeping else { return }
            try? await Task.sleep(for: .milliseconds(delay))
        }
    }

    private func freshVitalsAge(for requestedPlan: HardwareProbePlan? = nil, at now: Date) -> TimeInterval? {
        guard let lastVitalsSampleAt else { return nil }
        let age = now.timeIntervalSince(lastVitalsSampleAt)
        guard (0..<Self.foregroundVitalsFreshness).contains(age) else { return nil }
        let plan = requestedPlan ?? currentVitalsProbePlan
        guard lastCompletedVitalsProbePlan?.covers(plan) == true,
              !plan.readSmartBattery || (lastSmartBatterySampleAt ?? .distantPast) >= lastVitalsSampleAt,
              !plan.smcOptions.contains(.fans) || (lastFansHardwareSampleAt ?? .distantPast) >= lastVitalsSampleAt else { return nil }
        return age
    }

    func triggerForegroundVitalsRefreshIfNeeded(delayMs: Int) {
        guard needsForegroundVitalsRefresh() else {
            pendingVitalsRefreshTask?.cancel()
            pendingVitalsRefreshTask = nil
            return
        }
        pendingVitalsRefreshTask?.cancel()
        pendingVitalsRefreshTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self else { return }
            await self.waitForActiveVitalsSample()
            guard !Task.isCancelled, !self.isSamplingVitals, self.needsForegroundVitalsRefresh() else { return }
            await self.refreshVitalsOnce()
        }
    }

    private func needsForegroundVitalsRefresh(at now: Date = Date()) -> Bool {
        guard !isDisplaySleeping, isPopoverOpen, !showSettings, motionBindings?.pausesForegroundTelemetry != true else { return false }
        let plan = currentVitalsProbePlan
        if freshVitalsAge(for: plan, at: now) != nil { return false }
        let staleThreshold = Self.foregroundVitalsFreshness

        func isStale(_ timestamp: Date?) -> Bool {
            timestamp.map { !(0..<staleThreshold).contains(now.timeIntervalSince($0)) } ?? true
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
        var probePrefs = prefs
        if isDisplaySleeping { probePrefs.menuBarDotOnly = true }
        return HardwareProbePlanner.plan(
            isPopoverOpen: isPopoverOpen && !isDisplaySleeping,
            showSettings: showSettings,
            selectedTab: hardwareConsumerTab,
            prefs: probePrefs,
            batteryPresence: batteryPresence,
            isTopUpActive: isTopUpActive,
            isDischargeActive: isDischargeActive,
            hasManualFans: hasManualFans,
            hasActiveBatteryOverride: hasActiveBatteryOverride,
            isKeepAwakeActive: keepAwakeState != nil,
            needsBackgroundBatteryHints: !isDisplaySleeping && (
                (prefs.notchIslandEnabled && (hasHardwareNotchScreen || prefs.notchExternalFeedback))
                || !prefs.snoozedAnomalyUntilAC.isEmpty
            )
        )
    }
}
