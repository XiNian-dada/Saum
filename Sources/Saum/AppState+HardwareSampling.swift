import Foundation
import SaumCore

/// Architecture: Applies sampled battery, fan, and helper results at the observable state boundary.
/// Performance: Closed-popover publication is thresholded to avoid telemetry-driven view invalidation.
/// Troubleshooting: Compare samples with published values and the active probe plan before blaming the UI.
extension AppState {
    // Keep the battery sequence independent of fan-only refreshes and scoped to the owning state.
    @MainActor
    final class BatterySamplingState {
        var generation: UInt64 = 0
        var chargingRestorePending = false
    }

    static let batterySamplingStates = NSMapTable<AppState, BatterySamplingState>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

    var batterySampling: BatterySamplingState {
        if let current = Self.batterySamplingStates.object(forKey: self) { return current }
        let current = BatterySamplingState()
        Self.batterySamplingStates.setObject(current, forKey: self)
        return current
    }

    var chargingRestorePending: Bool {
        get { batterySampling.chargingRestorePending }
        set {
            batterySampling.chargingRestorePending = newValue
            updateActiveBatteryOverrideFlag()
        }
    }

    func invalidateHardwareSampleGeneration(battery: Bool = true, fans: Bool = true) {
        if battery { batterySampling.generation &+= 1 }
        if fans { fanRefreshGeneration &+= 1 }
    }

    func refreshBatteryOnlyAsync() async {
        guard !Task.isCancelled, batteryPresence != .absent else { return }
        invalidateHardwareSampleGeneration(fans: false)
        let generation = batterySampling.generation
        let smc = self.smcClient
        let previousVitals = latestSampledVitals
        let previousBattery = latestSampledBattery
        let options: SMCSampleOptions = [.batteryTempAndPower, .batteryControl]
        let readBat = await Task.detached(priority: .userInitiated) {
            let selective = smc.readSelectiveSnapshot(options: options)
            let mergedThermal = BatteryMonitor.mergeSelectiveThermalPower(
                sampled: selective.thermalPower,
                options: options,
                previousVitals: previousVitals,
                previousBattery: previousBattery
            )
            return BatteryMonitor.readTelemetryResult(
                smcClient: smc,
                preloadedThermalPower: mergedThermal,
                preloadedControlState: selective.batteryControl
            )
        }.value
        guard !Task.isCancelled, batterySampling.generation == generation else { return }
        let now = Date()
        lastBatteryPowerSampleAt = now
        lastSystemPowerSampleAt = now
        lastBatteryControlSampleAt = now
        if case .transientError = readBat {
            _ = applySampledBattery(readBat, forcePublish: isPopoverOpen)
        } else {
            lastSmartBatterySampleAt = now
            _ = applySampledBattery(readBat, forcePublish: isPopoverOpen)
        }
    }
    var hardwareConsumerTab: HardwareConsumerTab {
        switch selectedTab {
        case .overview: return .overview
        case .processes: return .processes
        case .battery: return .battery
        case .fans: return .fans
        case .startup: return .startup
        case .ports: return .ports
        }
    }
    func refreshVitalsOnce() async {
        guard telemetryRunMode == .active, motionBindings?.pausesForegroundTelemetry != true else { return }
        guard !isSamplingVitals else {
            if isPopoverOpen {
                pendingVitalsRefresh = true
            }
            return
        }
        isSamplingVitals = true
        defer { isSamplingVitals = false }
        repeat {
            guard telemetryRunMode == .active, !Task.isCancelled,
                  motionBindings?.pausesForegroundTelemetry != true else { return }
            pendingVitalsRefresh = false
            onMusicSamplingTick?()
            let plan = currentVitalsProbePlan
            let sampled: SystemVitals
            let now = Date()
            let closedLightweight = plan.useLightweightClosedVitals
            var batteryFreshlySampled = false
            let readsFans = plan.smcOptions.contains(.fans)
            let readsBattery = plan.readSmartBattery || plan.smcOptions.contains(.batteryControl) || plan.smcOptions.contains(.batteryTempAndPower)
            invalidateHardwareSampleGeneration(battery: readsBattery, fans: readsFans)
            let batteryGeneration = readsBattery ? batterySampling.generation : nil
            let fanGeneration = fanRefreshGeneration
            if plan.requiresAnyHardwareProbe {
                let smc = self.smcClient
                let smcOptions = plan.smcOptions
                let shouldReadBattery = plan.readSmartBattery
                let previousVitals = latestSampledVitals
                let previousBattery = latestSampledBattery
                let hw = await Task.detached(priority: closedLightweight ? .utility : .userInitiated) {
                    let selective = smc.readSelectiveSnapshot(options: smcOptions)
                    let mergedThermal = BatteryMonitor.mergeSelectiveThermalPower(
                        sampled: selective.thermalPower,
                        options: smcOptions,
                        previousVitals: previousVitals,
                        previousBattery: previousBattery
                    )
                    let bat: BatteryReadResult?
                    if shouldReadBattery {
                        bat = BatteryMonitor.readTelemetryResult(
                            smcClient: smc,
                            preloadedThermalPower: mergedThermal,
                            preloadedControlState: selective.batteryControl ?? SMCBatteryControlState(
                                chargingInhibited: previousBattery?.isChargingInhibitedSMC ?? false,
                                dischargeActive: previousBattery?.isAdapterInhibitedSMC ?? false,
                                supportsChargeControl: previousBattery?.supportsChargeControl ?? false,
                                supportsDischargeControl: previousBattery?.supportsDischargeControl ?? false
                            )
                        )
                    } else {
                        bat = nil
                    }
                    return (selective, mergedThermal, bat)
                }.value
                guard telemetryRunMode == .active, !Task.isCancelled else { return }

                sampled = await vitalsSampler.sample(
                    preloadedThermalPower: hw.1,
                    includeThermalPower: true,
                    lightweightClosedMode: closedLightweight,
                    includeGPU: prefs.showMenuBarGPU && !prefs.menuBarDotOnly,
                    includeNetwork: prefs.showMenuBarNetwork && !prefs.menuBarDotOnly
                )
                guard telemetryRunMode == .active, !Task.isCancelled,
                      motionBindings?.pausesForegroundTelemetry != true else { return }
                if smcOptions.contains(.socTemp) {
                    lastHardwareSMCSampleAt = now
                }
                if smcOptions.contains(.systemPower) || smcOptions.contains(.batteryTempAndPower) {
                    lastSystemPowerSampleAt = now
                }
                if let batteryGeneration, batteryGeneration == batterySampling.generation {
                    if smcOptions.contains(.batteryTempAndPower) { lastBatteryPowerSampleAt = now }
                    if smcOptions.contains(.batteryControl) { lastBatteryControlSampleAt = now }
                    if let batResult = hw.2 {
                        batteryFreshlySampled = applySampledBattery(batResult, forcePublish: isPopoverOpen)
                        if case .transientError = batResult {
                            await stopForcedDischargeForInvalidTelemetryIfNeeded()
                            guard !Task.isCancelled else { return }
                        } else {
                            lastSmartBatterySampleAt = now
                        }
                    }
                }
                if fanRefreshGeneration == fanGeneration, let readFans = hw.0.fans {
                    lastFansHardwareSampleAt = now
                    if smcOptions.contains(.fanTargets) {
                        lastFanTargetsSampleAt = now
                    }
                    applySampledFans(readFans, forcePublish: isPopoverOpen)
                }
            } else {
                // No SMC or SmartBattery probe needed on this tick.
                // Only use closed-lightweight vitals when the popover is actually closed, and use full vitals on open non-hardware tabs
                // (or desktop Overview without SMC cards), keep full load/swap/disk/network vitals and preserve last known thermal metrics.
                let preservedThermal: SMCThermalPowerSnapshot? = closedLightweight ? nil : SMCThermalPowerSnapshot(
                    socPeakTempC: latestSampledVitals?.socPeakTempC,
                    batteryTempC: latestSampledBattery?.batteryTempC,
                    systemPowerW: latestSampledVitals?.systemPowerW,
                    adapterPowerW: latestSampledBattery?.adapterPowerW,
                    batteryPowerW: latestSampledBattery?.batteryPowerW
                )
                sampled = await vitalsSampler.sample(
                    preloadedThermalPower: preservedThermal,
                    includeThermalPower: false,
                    lightweightClosedMode: closedLightweight,
                    includeGPU: prefs.showMenuBarGPU && !prefs.menuBarDotOnly,
                    includeNetwork: prefs.showMenuBarNetwork && !prefs.menuBarDotOnly
                )
                guard telemetryRunMode == .active, !Task.isCancelled,
                      motionBindings?.pausesForegroundTelemetry != true else { return }
            }
            lastVitalsSampleAt = now
            if !closedLightweight {
                lastFullVitalsSampleAt = now
            }
            lastCompletedVitalsProbePlan = plan
            latestSampledVitals = sampled
            swapGrowth.observe(sampled.swapUsedBytes, at: sampled.timestamp)
            if isPopoverOpen || shouldPublishClosedVitals(from: self.vitals, to: sampled) {
                self.vitals = sampled
            }
            let networkSampled = !closedLightweight || (prefs.showMenuBarNetwork && !prefs.menuBarDotOnly)
            recentActivity.record(at: sampled.timestamp, cpu: sampled.cpuTotalPercent, memory: sampled.memoryUsedPercent,
                                  pressure: sampled.memoryPressure,
                                  watts: plan.smcOptions.contains(.systemPower) || plan.smcOptions.contains(.batteryTempAndPower) ? sampled.systemPowerW : nil,
                                  temperature: plan.smcOptions.contains(.socTemp) ? sampled.socPeakTempC : nil,
                                  diskReadBytesPerSec: closedLightweight ? nil : sampled.diskReadBytesPerSec,
                                  diskWriteBytesPerSec: closedLightweight ? nil : sampled.diskWriteBytesPerSec,
                                  netRxBytesPerSec: networkSampled ? sampled.netRxBytesPerSec : nil,
                                  netTxBytesPerSec: networkSampled ? sampled.netTxBytesPerSec : nil)
            internalCPUHistory.append(TrendSample(timestamp: sampled.timestamp, value: sampled.cpuTotalPercent))
            if internalCPUHistory.count > 30 { internalCPUHistory.removeFirst(internalCPUHistory.count - 30) }
            internalMemoryHistory.append(TrendSample(timestamp: sampled.timestamp, value: sampled.memoryUsedPercent))
            if internalMemoryHistory.count > 30 { internalMemoryHistory.removeFirst(internalMemoryHistory.count - 30) }
            if isPopoverOpen {
                self.lastUpdated = now
                self.cpuHistory = internalCPUHistory
                self.memoryHistory = internalMemoryHistory
            }
            if batteryFreshlySampled {
                await enforceBatteryPolicyIfNeeded(telemetry: latestSampledBattery)
            }
            if !Task.isCancelled, fanRefreshGeneration == fanGeneration, plan.smcOptions.contains(.socTemp), readsFans {
                await enforceFanCurveIfNeeded(sampledTempC: sampled.socPeakTempC, currentFans: latestSampledFans, at: now)
            }
            recomputeTelemetryAnomalies()
        } while telemetryRunMode == .active && pendingVitalsRefresh && isPopoverOpen
            && motionBindings?.pausesForegroundTelemetry != true && !Task.isCancelled
    }
    @discardableResult
    func applySampledBattery(_ result: BatteryReadResult, forcePublish: Bool) -> Bool {
        let resolution = batteryPresenceTracker.record(result, previousTelemetry: latestSampledBattery)
        if case .transientError = result { return false }
        let batteryChanged = latestSampledBattery != resolution.telemetry
        latestSampledBattery = resolution.telemetry
        updateActiveBatteryOverrideFlag()
        if resolution.shouldPublish,
           forcePublish || shouldPublishClosedBattery(from: self.battery, to: resolution.telemetry) {
            let skipOpenJitter = isPopoverOpen && !prefs.batteryShowDetailedStats
                && batteryEquivalentForSummary(self.battery, resolution.telemetry)
            if !skipOpenJitter && self.battery != resolution.telemetry {
                self.battery = resolution.telemetry
            }
        }
        if resolution.telemetry?.isExternalConnected == true && !prefs.snoozedAnomalyUntilAC.isEmpty {
            prefs.snoozedAnomalyUntilAC = []
        }
        if KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: resolution.telemetry,
            isActive: keepAwakeState != nil
        ) {
            stopKeepAwake(reason: .lowBattery(percent: resolution.telemetry?.chargePercent ?? KeepAwakePolicy.lowBatteryAutoReleasePercent))
        }
        if resolution.isFreshPresent || batteryChanged { onBatteryTelemetrySampled?(resolution.telemetry) }
        return resolution.isFreshPresent
    }

    private func batteryEquivalentForSummary(_ lhs: BatteryTelemetry?, _ rhs: BatteryTelemetry?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        func roundedTenth(_ value: Double?) -> Int? {
            value.map { Int(($0 * 10.0).rounded()) }
        }
        func roundedHalfWatt(_ value: Double?) -> Int? {
            value.map { Int(($0 * 2.0).rounded()) }
        }
        return lhs.isPresent == rhs.isPresent
            && lhs.chargePercent == rhs.chargePercent
            && lhs.isCharging == rhs.isCharging
            && lhs.isExternalConnected == rhs.isExternalConnected
            && lhs.isFullyCharged == rhs.isFullyCharged
            && roundedTenth(lhs.batteryTempC) == roundedTenth(rhs.batteryTempC)
            && roundedHalfWatt(lhs.systemPowerW) == roundedHalfWatt(rhs.systemPowerW)
            && roundedHalfWatt(lhs.adapterPowerW) == roundedHalfWatt(rhs.adapterPowerW)
            && roundedHalfWatt(lhs.batteryPowerW) == roundedHalfWatt(rhs.batteryPowerW)
            && lhs.isChargingInhibitedSMC == rhs.isChargingInhibitedSMC
            && lhs.isAdapterInhibitedSMC == rhs.isAdapterInhibitedSMC
            && lhs.supportsChargeControl == rhs.supportsChargeControl
            && lhs.supportsDischargeControl == rhs.supportsDischargeControl
            && lhs.cycleCount == rhs.cycleCount
            && Int(lhs.rawHealthPercent.rounded()) == Int(rhs.rawHealthPercent.rounded())
            && lhs.adapterWatts == rhs.adapterWatts
            && lhs.timeRemainingMinutes == rhs.timeRemainingMinutes
    }
    func applySampledFans(_ sampled: [FanInfo], forcePublish: Bool) {
        let previousFans = self.fans
        let previousManual = self.hasManualFans
        latestSampledFans = sampled
        let manual = sampled.contains { $0.mode == .manual }
        if self.hasManualFans != manual {
            self.hasManualFans = manual
            reconcileTelemetryMode()
        }
        let icon = prefs.menuBarIcons[.fan]
        let previousItem = previousFans.first.flatMap {
            fanMenuBarItem($0, manual: previousManual, icon: icon)
        }
        let nextItem = sampled.first.flatMap {
            fanMenuBarItem($0, manual: manual, icon: icon)
        }
        let signatureChanged = previousManual != manual || previousItem != nextItem
        let wholeRPMChanged = !fansEquivalentAtWholeRPM(previousFans, sampled)
        let publicationAllowed = forcePublish || shouldPublishClosedFans(from: previousFans, to: sampled)
        if publicationAllowed && (signatureChanged || (forcePublish && wholeRPMChanged)) {
            self.fans = sampled
        }
    }
    private func fansEquivalentAtWholeRPM(_ lhs: [FanInfo], _ rhs: [FanInfo]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { previous, next in
            previous.id == next.id
                && previous.name == next.name
                && Int(previous.actualRPM.rounded()) == Int(next.actualRPM.rounded())
                && Int(previous.targetRPM.rounded()) == Int(next.targetRPM.rounded())
                && Int(previous.minRPM.rounded()) == Int(next.minRPM.rounded())
                && Int(previous.maxRPM.rounded()) == Int(next.maxRPM.rounded())
                && previous.mode == next.mode
        }
    }
    func updateActiveBatteryOverrideFlag() {
        let active = isDischargeActive || chargingRestorePending || (latestSampledBattery?.isAdapterInhibitedSMC == true)
        if hasActiveBatteryOverride != active {
            hasActiveBatteryOverride = active
            reconcileTelemetryMode()
        }
    }
    func shouldPublishClosedBattery(from prev: BatteryTelemetry?, to next: BatteryTelemetry?) -> Bool {
        BatteryTelemetryPublicationPolicy.shouldPublishClosedStatus(
            from: prev,
            to: next,
            prefs: prefs,
            hasHardwareNotchScreen: hasHardwareNotchScreen
        )
    }
    func shouldPublishClosedFans(from prev: [FanInfo], to next: [FanInfo]) -> Bool {
        guard !prefs.menuBarDotOnly && prefs.showMenuBarFanRPM else { return false }
        let icon = prefs.menuBarIcons[.fan]
        let previousManual = prev.contains { $0.mode == .manual }
        let nextManual = next.contains { $0.mode == .manual }
        let previousItem = prev.first.flatMap {
            fanMenuBarItem($0, manual: previousManual, icon: icon)
        }
        let nextItem = next.first.flatMap {
            fanMenuBarItem($0, manual: nextManual, icon: icon)
        }
        return previousManual != nextManual || previousItem != nextItem
    }
    func refreshFansOnly() {
        let smc = self.smcClient
        fanRefreshTask?.cancel()
        invalidateHardwareSampleGeneration(battery: false)
        let generation = fanRefreshGeneration
        fanRefreshTask = Task { [weak self] in
            let readFans = await Task.detached(priority: .userInitiated) {
                try? smc.readFans()
            }.value
            guard !Task.isCancelled, let self, self.fanRefreshGeneration == generation else { return }
            self.fanRefreshTask = nil
            if let readFans {
                let now = Date()
                self.lastFansHardwareSampleAt = now
                self.lastFanTargetsSampleAt = now
                self.applySampledFans(readFans, forcePublish: self.isPopoverOpen)
            }
        }
    }

    func refreshHelperStatusAsync(force: Bool = false) {
        guard hardwareControlEnabled, !isManagingHelper else { return }
        if isCheckingHelper {
            if force {
                pendingHelperRecheck = true
            }
            return
        }
        isCheckingHelper = true
        pendingHelperRecheck = false
        lastHelperCheckAt = Date()
        Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                let installed = SystemActions.isSMCHelperInstalled()
                let version = installed ? SystemActions.checkHelperVersion() : nil
                return (installed, version)
            }.value
            guard let self else { return }
            self.isCheckingHelper = false
            guard !self.isManagingHelper else { return }
            if self.isSMCHelperInstalled != status.0 {
                self.isSMCHelperInstalled = status.0
            }
            if self.helperVersion != status.1 {
                self.helperVersion = status.1
            }
            if !self.hasCheckedHelperVersion {
                self.hasCheckedHelperVersion = true
            }
            if self.pendingHelperRecheck {
                self.pendingHelperRecheck = false
                self.refreshHelperStatusAsync(force: false)
            } else if status.1 != nil {
                self.helperHealthGeneration &+= 1
                if self.startupItems.contains(where: \.hasSMCHelperExitIssue) {
                    await self.refreshAuditsOnce([.startup])
                }
            }
        }
    }

    func refreshHelperStatus() {
        refreshHelperStatusAsync(force: true)
    }

}
