import AppKit
import Foundation
import Observation
import os
import ServiceManagement
import SaumCore

extension AppState {
    // MARK: - Private Polling & Enforcement

    func startLoops() {
        vitalsTask = Task { [weak self] in
            guard let self else { return }
            // Zero-SMC CPU tick baseline warmup.
            _ = await self.vitalsSampler.sample(includeThermalPower: false, lightweightClosedMode: true)
            try? await Task.sleep(for: .milliseconds(250))

            while !Task.isCancelled {
                await self.refreshVitalsOnce()
                let interval: Duration = self.isPopoverOpen ? .milliseconds(2500) : .seconds(4)
                try? await Task.sleep(for: interval)
            }
        }

        rescheduleProcessLoop()

        auditTask = Task { [weak self] in
            // Stagger initial audit 1.5s after launch so startup never stacks vitals + processes + audits simultaneously.
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self else { return }
            while !Task.isCancelled {
                await self.refreshAuditsOnce()
                try? await Task.sleep(for: .seconds(180))
            }
        }
    }

    func rescheduleProcessLoop() {
        processTask?.cancel()
        processTask = Task { [weak self] in
            guard let self else { return }
            if self.isPopoverOpen {
                // Always let the 0.20s popover entrance animation settle, and respect a 5s freshness cooldown
                // (unless the UI process list was reclaimed while idle-closed).
                if !self.processTreeRoots.isEmpty, let last = self.lastFullProcessSampleAt {
                    let age = Date().timeIntervalSince(last)
                    let waitMs = age < 5.0 ? max(360, Int((5.0 - age) * 1000)) : 360
                    try? await Task.sleep(for: .milliseconds(waitMs))
                } else {
                    try? await Task.sleep(for: .milliseconds(220))
                }
                while !Task.isCancelled && self.isPopoverOpen {
                    if self.hasActiveFullProcessConsumer {
                        await self.requestFullProcessRefresh(force: false)
                    }
                    let interval: Duration = (self.selectedTab == .processes) ? .seconds(4) : .seconds(6)
                    try? await Task.sleep(for: interval)
                }
            } else {
                // Background closed state: lightweight zero-fork `proc_pid_rusage` check
                // every 8s so runaway CPU tracking and Mach-timebase rusage baselines stay fresh on open.
                while !Task.isCancelled && !self.isPopoverOpen {
                    try? await Task.sleep(for: .seconds(8))
                    guard !Task.isCancelled && !self.isPopoverOpen else { break }
                    await self.refreshLightweightProcessesOnce()
                }
            }
        }
    }

    func refreshBatteryOnlyAsync() async {
        guard batteryPresence != .absent else { return }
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
        let now = Date()
        lastBatteryHardwareSampleAt = now
        lastBatteryPowerSampleAt = now
        _ = applySampledBattery(readBat, forcePublish: isPopoverOpen)
    }

    func triggerForegroundVitalsRefreshIfNeeded(delayMs: Int) {
        guard isPopoverOpen, !showSettings else { return }
        let now = Date()
        let vitalsStale = lastVitalsSampleAt.map { now.timeIntervalSince($0) > 2.0 } ?? true
        let needsBatteryPower = (selectedTab == .battery || (selectedTab == .overview && prefs.showOverviewBattery))
            && batteryPresence != .absent
            && (lastBatteryPowerSampleAt.map { now.timeIntervalSince($0) > 2.2 } ?? true)
        let needsFans = (selectedTab == .fans || (selectedTab == .overview && prefs.showOverviewNetFans))
            && (lastFansHardwareSampleAt.map { now.timeIntervalSince($0) > 2.2 } ?? true)
        let needsSocTemp = (selectedTab == .fans || (selectedTab == .overview && prefs.showOverviewCPU))
            && (lastHardwareSMCSampleAt.map { now.timeIntervalSince($0) > 2.5 } ?? true)
        guard vitalsStale || needsBatteryPower || needsFans || needsSocTemp else { return }

        pendingVitalsRefreshTask?.cancel()
        pendingVitalsRefreshTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.isPopoverOpen, !self.showSettings else { return }
            await self.refreshVitalsOnce()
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
        guard !isSamplingVitals else {
            if isPopoverOpen {
                pendingVitalsRefresh = true
            }
            return
        }
        isSamplingVitals = true
        defer { isSamplingVitals = false }

        repeat {
            pendingVitalsRefresh = false
            onMusicSamplingTick?()

            let plan = HardwareProbePlanner.plan(
                isPopoverOpen: isPopoverOpen,
                showSettings: showSettings,
                selectedTab: hardwareConsumerTab,
                prefs: prefs,
                batteryPresence: batteryPresence,
                isTopUpActive: isTopUpActive,
                isDischargeActive: isDischargeActive,
                hasManualFans: hasManualFans,
                hasActiveBatteryOverride: hasActiveBatteryOverride
            )

            let sampled: SystemVitals
            let now = Date()
            let closedLightweight = plan.useLightweightClosedVitals
            var batteryFreshlySampled = false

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
                            preloadedControlState: selective.batteryControl
                        )
                    } else {
                        bat = nil
                    }
                    return (selective, mergedThermal, bat)
                }.value

                sampled = await vitalsSampler.sample(
                    preloadedThermalPower: hw.1,
                    includeThermalPower: true,
                    lightweightClosedMode: closedLightweight,
                    includeGPU: prefs.showMenuBarGPU && !prefs.menuBarDotOnly,
                    includeNetwork: prefs.showMenuBarNetwork && !prefs.menuBarDotOnly
                )
                lastHardwareSMCSampleAt = now
                if smcOptions.contains(.batteryTempAndPower) {
                    lastBatteryPowerSampleAt = now
                }

                if let batResult = hw.2 {
                    lastBatteryHardwareSampleAt = now
                    batteryFreshlySampled = applySampledBattery(batResult, forcePublish: isPopoverOpen)
                }
                if let readFans = hw.0.fans {
                    lastFansHardwareSampleAt = now
                    applySampledFans(readFans, forcePublish: isPopoverOpen)
                }
            } else {
                // No SMC or SmartBattery probe needed on this tick.
                // Only use closed-lightweight vitals when the popover is actually closed; when open on non-hardware tabs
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
            }

            lastVitalsSampleAt = now
            latestSampledVitals = sampled
            if isPopoverOpen || shouldPublishClosedVitals(from: self.vitals, to: sampled) {
                self.vitals = sampled
            }

            internalCPUHistory.append(sampled.cpuTotalPercent)
            if internalCPUHistory.count > 30 { internalCPUHistory.removeFirst(internalCPUHistory.count - 30) }
            internalMemoryHistory.append(sampled.memoryUsedPercent)
            if internalMemoryHistory.count > 30 { internalMemoryHistory.removeFirst(internalMemoryHistory.count - 30) }

            // Only push UI-only observed fields (`lastUpdated`, sparklines) while popover is visible
            // so the 12s warm-mounted popover never runs hidden layout passes when closed.
            if isPopoverOpen {
                self.lastUpdated = now
                self.cpuHistory = internalCPUHistory
                self.memoryHistory = internalMemoryHistory
            }

            if batteryFreshlySampled {
                await enforceBatteryPolicyIfNeeded(telemetry: latestSampledBattery)
            }
            if plan.smcOptions.contains(.socTemp) && plan.smcOptions.contains(.fans) {
                await enforceFanCurveIfNeeded(sampledTempC: sampled.socPeakTempC, currentFans: latestSampledFans, at: now)
            }
            recomputeTelemetryAnomalies()
        } while pendingVitalsRefresh && isPopoverOpen && !Task.isCancelled
    }

    @discardableResult
    func applySampledBattery(_ result: BatteryReadResult, forcePublish: Bool) -> Bool {
        let resolution = batteryPresenceTracker.record(result, previousTelemetry: latestSampledBattery)
        latestSampledBattery = resolution.telemetry
        updateActiveBatteryOverrideFlag()
        if resolution.shouldPublish,
           forcePublish || shouldPublishClosedBattery(from: self.battery, to: resolution.telemetry) {
            if self.battery != resolution.telemetry {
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
        return resolution.isFreshPresent
    }

    func applySampledFans(_ sampled: [FanInfo], forcePublish: Bool) {
        latestSampledFans = sampled
        let manual = sampled.contains { $0.mode == .manual }
        if self.hasManualFans != manual {
            self.hasManualFans = manual
        }
        if forcePublish || shouldPublishClosedFans(from: self.fans, to: sampled) {
            if self.fans != sampled {
                self.fans = sampled
            }
        }
    }

    func updateActiveBatteryOverrideFlag() {
        let active = isDischargeActive || (latestSampledBattery?.isAdapterInhibitedSMC == true)
        if hasActiveBatteryOverride != active {
            hasActiveBatteryOverride = active
        }
    }

    func shouldPublishClosedBattery(from prev: BatteryTelemetry?, to next: BatteryTelemetry?) -> Bool {
        guard !prefs.menuBarDotOnly && prefs.showMenuBarBattery else { return false }
        guard let prev, let next else { return prev != next }
        return prev.chargePercent != next.chargePercent
            || prev.isCharging != next.isCharging
            || prev.isExternalConnected != next.isExternalConnected
            || prev.isChargingInhibitedSMC != next.isChargingInhibitedSMC
            || prev.isAdapterInhibitedSMC != next.isAdapterInhibitedSMC
    }

    func shouldPublishClosedFans(from prev: [FanInfo], to next: [FanInfo]) -> Bool {
        guard !prefs.menuBarDotOnly && prefs.showMenuBarFanRPM else { return false }
        guard let p0 = prev.first, let n0 = next.first else { return prev.isEmpty != next.isEmpty }
        return Int(p0.actualRPM.rounded()) != Int(n0.actualRPM.rounded()) || p0.mode != n0.mode
    }

    func batteryDecision(
        for battery: BatteryTelemetry, limitEnabled: Bool, topUp: Bool? = nil
    ) -> BatteryChargeController.Action {
        BatteryChargeController.decide(
            telemetry: battery,
            limitEnabled: limitEnabled,
            limitPercent: prefs.chargeLimitPercent,
            hysteresis: prefs.chargeHysteresisPercent,
            isTopUpActive: topUp ?? isTopUpActive,
            isDischargeActive: isDischargeActive
        )
    }

    func enforceBatteryPolicyIfNeeded(telemetry: BatteryTelemetry? = nil) async {
        guard hardwareControlEnabled, helperIsReady, !isApplyingBattery,
              !isManagingHelper,
              let bat = telemetry ?? latestSampledBattery ?? battery else { return }
        guard prefs.chargeLimitEnabled || isTopUpActive || isDischargeActive || bat.isAdapterInhibitedSMC else { return }

        let now = Date()
        if let last = lastBatteryEnforceAt, now.timeIntervalSince(last) < 10 { return }
        lastBatteryEnforceAt = now

        let limitEnabled = prefs.chargeLimitEnabled
        let action = batteryDecision(for: bat, limitEnabled: limitEnabled)
        guard action != .none else { return }
        refreshAlDenteStatus()
        guard !isAlDenteRunning else { return }
        isApplyingBattery = true
        defer { isApplyingBattery = false }
        if await applyBatteryDecision(action, limitEnabled: limitEnabled) {
            if batteryActionIsError { batteryActionMessage = nil }
            batteryActionIsError = false
        }
        await refreshBatteryOnlyAsync()
    }

    func applyBatteryDecision(
        _ action: BatteryChargeController.Action, limitEnabled: Bool, interactive: Bool = false
    ) async -> Bool {
        switch action {
        case .none:
            return true
        case .allowCharging, .pauseCharging:
            return batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                action == .allowCharging, allowInteractiveFallback: interactive, language: language
            ))
        case .enableDischarge:
            return batteryCommandSucceeded(await SystemActions.applyBatteryDischarge(
                true, allowInteractiveFallback: interactive, language: language
            ))
        case .disableDischarge(let allow), .completeDischarge(let allow):
            guard batteryCommandSucceeded(await SystemActions.applyBatteryDischarge(
                false, allowInteractiveFallback: interactive, language: language
            )) else { return false }
            isDischargeActive = false
            return batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                allow, allowInteractiveFallback: interactive, language: language
            ))
        case .completeTopUp:
            if limitEnabled {
                guard batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                    false, allowInteractiveFallback: interactive, language: language
                )) else { return false }
            }
            isTopUpActive = false
            return true
        }
    }

    func enforceFanCurveIfNeeded(
        sampledTempC: Double? = nil,
        currentFans: [FanInfo]? = nil,
        at now: Date = Date()
    ) async {
        // Always consume the freshest raw sampled temperature & fans rather than debounced closed-UI `vitals`.
        // Use only this tick's temperature. `vitals` can intentionally retain a previously published value.
        let resolvedTempC = sampledTempC
        let resolvedFans = currentFans ?? (latestSampledFans.isEmpty ? fans : latestSampledFans)
        guard hardwareControlEnabled, prefs.fanAutoCurveEnabled, !isApplyingFan, !isManagingHelper,
              helperIsReady, !resolvedFans.isEmpty else {
            return
        }

        if let last = lastFanCurveCheckAt, now.timeIntervalSince(last) < 6 {
            return
        }
        lastFanCurveCheckAt = now

        guard let tempC = resolvedTempC else {
            let isCurrentlyManual = resolvedFans.contains { $0.mode == .manual }
            guard FanCurveController.shouldRestoreAfterTemperatureFailure(
                fanAutoCurveEnabled: prefs.fanAutoCurveEnabled,
                isCurrentlyManual: isCurrentlyManual
            ) else { return }

            isApplyingFan = true
            let result = await SystemActions.applyFanControl(
                request: .restoreAuto(fanIndex: nil), allowInteractiveFallback: false, language: language
            )
            isApplyingFan = false
            switch result {
            case .success:
                lastCurveAppliedPercent = nil
                fanActionMessage = t("fans.msg.restored")
                fanActionIsError = false
                refreshFansOnly()
            case .failure(let error):
                fanActionMessage = error.localizedDescription
                fanActionIsError = true
            }
            return
        }

        let decision = FanCurveController.evaluate(
            tempC: tempC,
            startTempC: prefs.fanCurveStartTempC,
            highTempC: prefs.fanCurveHighTempC,
            highPercent: prefs.fanCurveHighPercent,
            isCurrentlyManual: hasManualFans,
            lastAppliedPercent: lastCurveAppliedPercent
        )

        guard decision != .keepCurrent else { return }
        isApplyingFan = true
        defer { isApplyingFan = false }
        let result: Result<String, ActionError>
        let appliedPercent: Double?
        switch decision {
        case .keepCurrent:
            return
        case .restoreAuto:
            result = await SystemActions.applyFanControl(
                request: .restoreAuto(fanIndex: nil), allowInteractiveFallback: false, language: language
            )
            appliedPercent = nil
        case .setPercent(let pct):
            let targets = FanCurveController.targets(for: resolvedFans, percent: pct)
            result = await SystemActions.applyFanBatch(targets, allowInteractiveFallback: false, language: language)
            appliedPercent = pct
        }
        switch result {
        case .success:
            lastCurveAppliedPercent = appliedPercent
            if fanActionIsError { fanActionMessage = nil }
            fanActionIsError = false
        case .failure(let error):
            fanActionMessage = error.localizedDescription
            fanActionIsError = true
        }
        let smc = self.smcClient
        if let readFans = await Task.detached(priority: .userInitiated, operation: { try? smc.readFans() }).value {
            applySampledFans(readFans, forcePublish: isPopoverOpen)
        }
    }

    func refreshFansOnly() {
        let smc = self.smcClient
        Task { [weak self] in
            let readFans = await Task.detached(priority: .userInitiated) {
                try? smc.readFans()
            }.value
            if let self, let readFans {
                self.applySampledFans(readFans, forcePublish: self.isPopoverOpen)
            }
        }
    }

    func refreshHelperStatusAsync(force: Bool = false) {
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
            }
        }
    }

    func refreshHelperStatus() {
        refreshHelperStatusAsync(force: true)
    }

    func scheduleFullProcessRefreshIfStale(delayMs: Int) {
        let stale = processTreeRoots.isEmpty
            || (lastFullProcessSampleAt.map { Date().timeIntervalSince($0) > 5.5 } ?? true)
        guard stale else { return }

        pendingTabRefreshTask?.cancel()
        pendingTabRefreshTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.hasActiveFullProcessConsumer else { return }
            let stillStale = self.processTreeRoots.isEmpty
                || (self.lastFullProcessSampleAt.map { Date().timeIntervalSince($0) > 5.0 } ?? true)
            if stillStale {
                await self.requestFullProcessRefresh(force: false)
            }
        }
    }

    func requestFullProcessRefresh(force: Bool, bypassPopoverGuard: Bool = false) async {
        if !bypassPopoverGuard && !isPopoverOpen {
            return
        }
        if !force, let inFlight = inFlightFullProcessTask {
            await inFlight.value
            return
        }
        if force {
            inFlightFullProcessTask?.cancel()
        }

        let token = commitGuard.beginFullSample()
        inFlightFullProcessRequestID = token.requestID
        let task = Task { [weak self] in
            guard let self else { return }
            self.isSamplingProcesses = true
            defer {
                if self.inFlightFullProcessRequestID == token.requestID {
                    self.isSamplingProcesses = false
                    self.inFlightFullProcessTask = nil
                }
            }

            let outcome = await self.processMonitor.sampleFullProcessesOutcome()
            guard !Task.isCancelled else { return }

            switch outcome {
            case .complete(let full):
                var computed: ((roots: [ProcessNode], ancestorChainByPID: [Int32: [ProcessEntry]]), DerivedProcessDisplay)?
                var builtSortRevision: UInt64 = 0
                var builtDisplayInputRevision: UInt64 = 0

                // Build tree + display off-main-thread; if sort mode flips mid-build, retry against the newest sort revision.
                for _ in 0..<3 {
                    let sortRev = self.commitGuard.sortRevision
                    let displayRev = self.commitGuard.displayInputRevision
                    let sortByCPU = (self.processSortMode == .cpu)
                    let isTree = (self.processViewMode == .tree)
                    let query = self.processSearchQuery
                    let expanded = self.expandedProcessPIDs
                    let inspected = self.inspectedProcessPID
                    let runaway = self.prefs.runawayThresholdSeconds
                    let lang = self.language

                    let built = await Task.detached(priority: .userInitiated) {
                        let tree = ProcessTreeBuilder.buildTree(from: full, sortByCPU: sortByCPU)
                        let derived = ProcessDisplayDeriver.derive(
                            isTreeMode: isTree,
                            sortByCPU: sortByCPU,
                            query: query,
                            roots: tree.roots,
                            flatEntries: full,
                            ancestorChainByPID: tree.ancestorChainByPID,
                            expandedPIDs: expanded,
                            inspectedPID: inspected,
                            runawayThresholdSeconds: runaway,
                            language: lang
                        )
                        return (tree, derived)
                    }.value
                    guard !Task.isCancelled else { return }

                    computed = built
                    builtSortRevision = sortRev
                    builtDisplayInputRevision = displayRev
                    if self.commitGuard.sortRevision == sortRev {
                        break
                    }
                }

                guard let finalComputed = computed else { return }
                let sortStillCurrent = (self.commitGuard.sortRevision == builtSortRevision)

                guard self.commitGuard.commitFullSample(
                    token: token,
                    isPopoverOpen: bypassPopoverGuard || self.isPopoverOpen,
                    builtSortRevision: builtSortRevision
                ) else {
                    return
                }

                // Cancel any older sort-only rebuild targeting a superseded snapshot.
                self.inFlightTreeRebuildTask?.cancel()
                self.inFlightTreeRebuildTask = nil

                self.topProcesses = full
                self.backgroundUserProcesses = full
                self.processTreeRoots = finalComputed.0.roots
                self.ancestorChainByPID = finalComputed.0.ancestorChainByPID
                self.lastFullProcessSampleAt = Date()
                self.pruneExitedForceKillTargets(livePIDs: Set(full.map(\.pid)))

                if !sortStillCurrent {
                    // Sort mode kept flipping during retries: schedule a clean rebuild against the committed snapshot.
                    self.rebuildProcessTree()
                } else if self.commitGuard.canCommitBundledDisplay(displayInputRevision: builtDisplayInputRevision) {
                    self.inFlightProcessDeriveTask?.cancel()
                    self.inFlightProcessDeriveTask = nil
                    self.commitGuard.markBundledDisplayCommitted(displayInputRevision: builtDisplayInputRevision)
                    if self.derivedProcessDisplay != finalComputed.1 {
                        self.derivedProcessDisplay = finalComputed.1
                    }
                } else {
                    self.scheduleProcessDisplayDerivation(debounceMs: 0)
                }

                self.recomputeHighEnergyApps()
                self.recomputeTelemetryAnomalies()

            case .degradedLightweight(let light):
                // Preserve the previous full process tree & timestamp when `/bin/ps` fails or times out.
                self.backgroundUserProcesses = light
                self.recomputeTelemetryAnomalies()
            }
        }
        inFlightFullProcessTask = task
        await task.value
    }

    func refreshLightweightProcessesOnce() async {
        guard !isSamplingProcesses else { return }
        isSamplingProcesses = true
        defer { isSamplingProcesses = false }

        let light = await processMonitor.sampleLightweightUserProcesses()
        self.backgroundUserProcesses = light
        recomputeTelemetryAnomalies()
    }

    func rebuildProcessTree() {
        inFlightTreeRebuildTask?.cancel()
        let entries = topProcesses
        guard !entries.isEmpty else {
            let token = commitGuard.beginSortRebuild()
            _ = commitGuard.commitSortRebuild(token: token)
            commitGuard.markBundledDisplayCommitted(displayInputRevision: token.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        let sortByCPU = (processSortMode == .cpu)
        let isTree = (processViewMode == .tree)
        let query = processSearchQuery
        let expanded = expandedProcessPIDs
        let inspected = inspectedProcessPID
        let runaway = prefs.runawayThresholdSeconds
        let lang = language
        let token = commitGuard.beginSortRebuild()

        inFlightTreeRebuildTask = Task { [weak self] in
            let computed = await Task.detached(priority: .userInitiated) {
                let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: sortByCPU)
                let derived = ProcessDisplayDeriver.derive(
                    isTreeMode: isTree,
                    sortByCPU: sortByCPU,
                    query: query,
                    roots: tree.roots,
                    flatEntries: entries,
                    ancestorChainByPID: tree.ancestorChainByPID,
                    expandedPIDs: expanded,
                    inspectedPID: inspected,
                    runawayThresholdSeconds: runaway,
                    language: lang
                )
                return (tree, derived)
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.commitGuard.commitSortRebuild(token: token) else {
                return
            }
            self.inFlightTreeRebuildTask = nil
            self.processTreeRoots = computed.0.roots
            self.ancestorChainByPID = computed.0.ancestorChainByPID
            if self.commitGuard.canCommitBundledDisplay(displayInputRevision: token.displayInputRevision) {
                self.inFlightProcessDeriveTask?.cancel()
                self.inFlightProcessDeriveTask = nil
                self.commitGuard.markBundledDisplayCommitted(displayInputRevision: token.displayInputRevision)
                if self.derivedProcessDisplay != computed.1 {
                    self.derivedProcessDisplay = computed.1
                }
            } else {
                // Search query, view mode, expand/inspect, language, or runaway threshold changed mid-sort:
                // re-derive against the freshly sorted tree instead of committing stale pre-change rows.
                self.scheduleProcessDisplayDerivation(debounceMs: 0)
            }
            self.recomputeHighEnergyApps()
        }
    }

    func deriveProcessDisplaySynchronouslyIfFast() {
        guard !topProcesses.isEmpty || !processTreeRoots.isEmpty else {
            commitGuard.markBundledDisplayCommitted(displayInputRevision: commitGuard.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        // If a sort rebuild is in flight, defer to it so we never derive rows against an about-to-be-replaced sort order.
        guard inFlightTreeRebuildTask == nil else {
            return
        }
        let isTree = (processViewMode == .tree)
        let trimmed = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if isTree && trimmed.isEmpty {
            // Fast path: flattening top 50 tree roots with no search takes <0.1ms and avoids flicker on chevron click.
            inFlightProcessDeriveTask?.cancel()
            inFlightProcessDeriveTask = nil
            let currentRev = commitGuard.displayInputRevision
            let next = ProcessDisplayDeriver.derive(
                isTreeMode: true,
                sortByCPU: processSortMode == .cpu,
                query: "",
                roots: processTreeRoots,
                flatEntries: topProcesses,
                ancestorChainByPID: ancestorChainByPID,
                expandedPIDs: expandedProcessPIDs,
                inspectedPID: inspectedProcessPID,
                runawayThresholdSeconds: prefs.runawayThresholdSeconds,
                language: language
            )
            commitGuard.markBundledDisplayCommitted(displayInputRevision: currentRev)
            if derivedProcessDisplay != next {
                derivedProcessDisplay = next
            }
        } else {
            scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }

    func scheduleProcessDisplayDerivation(debounceMs: Int) {
        inFlightProcessDeriveTask?.cancel()
        guard !processTreeRoots.isEmpty || !topProcesses.isEmpty else {
            commitGuard.markBundledDisplayCommitted(displayInputRevision: commitGuard.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        // If a sort rebuild is currently running, it will detect the bumped displayInputRevision upon commit
        // and immediately re-derive against the newly sorted roots.
        guard inFlightTreeRebuildTask == nil else {
            inFlightProcessDeriveTask = nil
            return
        }

        let token = commitGuard.beginDisplayDerivation()
        let isTree = (processViewMode == .tree)
        let sortByCPU = (processSortMode == .cpu)
        let query = processSearchQuery
        let roots = processTreeRoots
        let flat = topProcesses
        let chains = ancestorChainByPID
        let expanded = expandedProcessPIDs
        let inspected = inspectedProcessPID
        let runaway = prefs.runawayThresholdSeconds
        let lang = language

        inFlightProcessDeriveTask = Task { [weak self] in
            if debounceMs > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMs))
                guard !Task.isCancelled else { return }
            }
            let derived = await Task.detached(priority: .userInitiated) {
                ProcessDisplayDeriver.derive(
                    isTreeMode: isTree,
                    sortByCPU: sortByCPU,
                    query: query,
                    roots: roots,
                    flatEntries: flat,
                    ancestorChainByPID: chains,
                    expandedPIDs: expanded,
                    inspectedPID: inspected,
                    runawayThresholdSeconds: runaway,
                    language: lang
                )
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.commitGuard.commitDisplayDerivation(token: token) else {
                return
            }
            self.inFlightProcessDeriveTask = nil
            if self.derivedProcessDisplay != derived {
                self.derivedProcessDisplay = derived
            }
        }
    }

    func shouldPublishClosedVitals(from prev: SystemVitals?, to next: SystemVitals) -> Bool {
        guard let prev else { return true }
        if prefs.menuBarDotOnly { return false }
        if prefs.showMenuBarCPU && Int(prev.cpuTotalPercent.rounded()) != Int(next.cpuTotalPercent.rounded()) {
            return true
        }
        if prefs.showMenuBarGPU, prev.gpuUtilizationPercent?.rounded() != next.gpuUtilizationPercent?.rounded() { return true }
        if prefs.showMenuBarMemory {
            if Int(prev.memoryUsedPercent.rounded()) != Int(next.memoryUsedPercent.rounded()) {
                return true
            }
            if prev.memoryPressure != next.memoryPressure {
                return true
            }
        }
        if prefs.showMenuBarPowerWatts {
            let p0 = prev.systemPowerW.map { Int($0.rounded()) }
            let p1 = next.systemPowerW.map { Int($0.rounded()) }
            if p0 != p1 { return true }
        }
        if prefs.showMenuBarTemp {
            let t0 = prev.socPeakTempC.map { Int($0.rounded()) }
            let t1 = next.socPeakTempC.map { Int($0.rounded()) }
            if t0 != t1 { return true }
        }
        if prefs.showMenuBarNetwork {
            if SaumFormat.compactMenuBarRate(prev.netRxBytesPerSec) != SaumFormat.compactMenuBarRate(next.netRxBytesPerSec)
                || SaumFormat.compactMenuBarRate(prev.netTxBytesPerSec) != SaumFormat.compactMenuBarRate(next.netTxBytesPerSec) {
                return true
            }
        }
        return false
    }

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
        let procsForEval = backgroundUserProcesses.isEmpty ? topProcesses : backgroundUserProcesses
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

        if prefs.notificationsEnabled {
            NotificationManager.shared.notifyIfNeeded(anomalies: filtered.active)
        }
        if prefs.notchIslandEnabled && prefs.notchNotificationMode != .off {
            forwardNotchAlertsIfNeeded(anomalies: filtered.active)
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
        actionFeedback = message
        actionFeedbackIsError = isError
    }

    static func readLaunchAtLoginStatus() -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        return SMAppService.mainApp.status == .enabled
    }
}
