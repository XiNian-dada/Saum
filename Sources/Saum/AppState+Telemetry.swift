import AppKit
import Foundation
import Observation
import os
import ServiceManagement
import SaumCore
extension AppState {
    // MARK: - Private Polling & Enforcement
    func startLoops() {
        registerSleepWakeObservers()
        rescheduleVitalsLoop(warmUp: true)
        rescheduleProcessLoop()
        rescheduleAuditLoop()
    }

    func rescheduleAuditLoop() {
        auditTask?.cancel()
        auditTask = Task { [weak self] in
            guard let self else { return }
            if !self.hasAttemptedInitialAudit && self.lastAuditAt == nil {
                // Stagger initial audit 1.5s after launch so startup never stacks vitals + processes + audits simultaneously.
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                self.hasAttemptedInitialAudit = true
                self.lastAuditLoopAttemptAt = Date()
                if !self.isDisplaySleeping { await self.refreshAuditsOnce() }
            } else {
                self.hasAttemptedInitialAudit = true
            }
            while !Task.isCancelled {
                let cadence: TimeInterval = self.isPopoverOpen ? 180 : 600
                let anchor = [self.lastAuditAt, self.lastAuditLoopAttemptAt].compactMap { $0 }.max()
                let sleepSeconds: TimeInterval = anchor.map { max(1.5, cadence - Date().timeIntervalSince($0)) } ?? cadence
                try? await Task.sleep(for: .seconds(sleepSeconds))
                guard !Task.isCancelled else { return }
                let activeCadence: TimeInterval = self.isPopoverOpen ? 180 : 600
                let latestAnchor = [self.lastAuditAt, self.lastAuditLoopAttemptAt].compactMap { $0 }.max()
                if let latestAnchor, Date().timeIntervalSince(latestAnchor) + 0.5 < activeCadence {
                    continue
                }
                self.lastAuditLoopAttemptAt = Date()
                if !self.isDisplaySleeping { await self.refreshAuditsOnce() }
            }
        }
    }
    func rescheduleProcessLoop(afterWake: Bool = false) {
        processTask?.cancel()
        guard !isDisplaySleeping else { return }
        let earliestSample = afterWake ? Date() : Date.distantPast
        processTask = Task { [weak self] in
            guard let self, !self.isDisplaySleeping else { return }
            if self.isPopoverOpen {
                let entranceDelay = afterWake || self.processTreeRoots.isEmpty ? 0.22 : max(0.36, self.fullProcessDelay(cadence: 5))
                try? await Task.sleep(for: .seconds(entranceDelay))
                while !Task.isCancelled && self.isPopoverOpen && !self.isDisplaySleeping {
                    let cadence: TimeInterval = self.selectedTab == .processes ? 4 : 6
                    if self.hasActiveFullProcessConsumer {
                        // A tab or explicit refresh may have completed while the periodic loop slept.
                        let remaining = self.fullProcessDelay(cadence: cadence, since: earliestSample)
                        if remaining > 0 {
                            try? await Task.sleep(for: .seconds(remaining))
                            continue
                        }
                        if !self.processTreeRoots.isEmpty && self.isProcessSearchActivelyEditing {
                            try? await Task.sleep(for: .milliseconds(500))
                            continue
                        }
                        await self.requestFullProcessRefresh(force: false)
                    }
                    try? await Task.sleep(for: .seconds(cadence))
                }
            } else {
                // Background closed state: lightweight zero-fork `proc_pid_rusage` check
                // stays responsive to hot processes while reducing idle scans.
                while !Task.isCancelled && !self.isPopoverOpen && !self.isDisplaySleeping {
                    let interval: Duration = self.backgroundUserProcesses.isEmpty ? .seconds(12) : .seconds(8)
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled && !self.isPopoverOpen else { break }
                    if !self.isDisplaySleeping { await self.refreshLightweightProcessesOnce() }
                }
            }
        }
    }
    private func fullProcessDelay(cadence: TimeInterval, since earliest: Date = .distantPast) -> TimeInterval {
        guard !processTreeRoots.isEmpty, let lastFullProcessSampleAt, lastFullProcessSampleAt >= earliest else { return 0 }
        let age = Date().timeIntervalSince(lastFullProcessSampleAt)
        return age >= 0 ? max(0, cadence - age) : 0
    }
    var requiresSleepHardwareSafetyCheck: Bool {
        hardwareControlEnabled && (prefs.fanAutoCurveEnabled || hasManualFans || prefs.chargeLimitEnabled
            || isTopUpActive || isDischargeActive || hasActiveBatteryOverride || keepAwakeState != nil)
    }
    private func registerSleepWakeObservers() {
        guard sleepWakeObservers.isEmpty else { return }
        isDisplaySleeping = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let center = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, Bool)] = [(NSWorkspace.screensDidSleepNotification, false),
            (NSWorkspace.willSleepNotification, false), (NSWorkspace.screensDidWakeNotification, true),
            (NSWorkspace.didWakeNotification, true)]
        sleepWakeObservers = events.map { name, wake in center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                if name == NSWorkspace.didWakeNotification && CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return }
                self?.handleDisplaySleepChange(isWake: wake)
            }
        } }
    }

    private func handleDisplaySleepChange(isWake: Bool) {
        let sleeping = !isWake
        guard isDisplaySleeping != sleeping else { return }
        isDisplaySleeping = sleeping
        guard isWake else {
            processTask?.cancel()
            pendingTabRefreshTask?.cancel()
            pendingVitalsRefreshTask?.cancel()
            pendingVitalsRefresh = false
            inFlightFullProcessTask?.cancel()
            inFlightFullProcessTask = nil
            return
        }
        guard vitalsTask?.isCancelled == false else { return }
        rescheduleVitalsLoop(warmUp: false)
        rescheduleProcessLoop(afterWake: true)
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
        guard action != .none else {
            if isRefreshingSystemProfile, limitEnabled, batteryActionIsError, bat.supportsChargeControl, !isAlDenteRunning {
                batteryActionMessage = nil
                batteryActionIsError = false
            }
            return
        }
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
        guard action != .none else { return true }
        invalidateHardwareSampleGeneration()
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

        guard decision != .keepCurrent else {
            if isRefreshingSystemProfile, fanActionIsError {
                fanActionMessage = nil
                fanActionIsError = false
            }
            return
        }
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
            let fanNow = Date()
            lastFansHardwareSampleAt = fanNow
            lastFanTargetsSampleAt = fanNow
            applySampledFans(readFans, forcePublish: isPopoverOpen)
        }
    }

    var isProcessSearchActivelyEditing: Bool {
        if ProcessDisplayDerivationFlight.isActive(for: self) { return true }
        guard let lastEdit = lastProcessSearchEditAt else { return false }
        return (ContinuousClock.now - lastEdit) < .milliseconds(500)
    }

    func reconcileProcessDisplayIfDirty() {
        guard isPopoverOpen, !showSettings, selectedTab == .processes else { return }
        guard !processTreeRoots.isEmpty || !topProcesses.isEmpty else { return }
        guard committedDisplayInputRevision < currentDisplayInputRevision else { return }
        deriveProcessDisplaySynchronouslyIfFast()
    }

    func scheduleFullProcessRefreshIfStale(delayMs: Int) {
        guard !isDisplaySleeping, motionBindings?.pausesForegroundTelemetry != true else { return }
        if selectedTab == .battery { recomputeHighEnergyApps() }
        guard fullProcessDelay(cadence: 5.5) == 0 else { return }

        pendingTabRefreshTask?.cancel()
        pendingTabRefreshTask = Task { [weak self] in
            if delayMs > 0 { try? await Task.sleep(for: .milliseconds(delayMs)) }
            guard !Task.isCancelled, let self, !self.isDisplaySleeping,
                  self.motionBindings?.pausesForegroundTelemetry != true,
                  self.hasActiveFullProcessConsumer, self.fullProcessDelay(cadence: 5) == 0 else { return }
            await self.requestFullProcessRefresh(force: false)
        }
    }

    func requestFullProcessRefresh(force: Bool, bypassPopoverGuard: Bool = false) async {
        guard !Task.isCancelled else { return }
        if !bypassPopoverGuard && (isDisplaySleeping || !isPopoverOpen || motionBindings?.pausesForegroundTelemetry == true) { return }
        if !force && !bypassPopoverGuard && !processTreeRoots.isEmpty && isProcessSearchActivelyEditing { return }
        if !force, let inFlight = inFlightFullProcessTask {
            await inFlight.value
            return
        }
        if force { inFlightFullProcessTask?.cancel() }

        let token = commitGuard.beginFullSample()
        inFlightFullProcessRequestID = token.requestID
        let task = Task { [weak self] in
            guard let self, self.inFlightFullProcessRequestID == token.requestID else { return }
            self.isSamplingProcesses = true
            defer {
                if self.inFlightFullProcessRequestID == token.requestID {
                    self.isSamplingProcesses = false
                    self.inFlightFullProcessTask = nil
                }
            }

            guard !Task.isCancelled, bypassPopoverGuard || !self.isDisplaySleeping else { return }
            let outcome = await self.processMonitor.sampleFullProcessesOutcome()
            guard !Task.isCancelled,
                  bypassPopoverGuard || self.motionBindings?.pausesForegroundTelemetry != true else { return }

            switch outcome {
            case .complete(let full):
                var computed: BuiltProcessTree?
                var builtSortRevision: UInt64 = 0
                var builtDisplayInputRevision: UInt64 = 0
                var builtHoverOrder: ProcessHoverOrder?

                for _ in 0..<3 {
                    let sortRev = self.commitGuard.sortRevision
                    let displayRev = self.commitGuard.displayInputRevision
                    let inputs = self.captureProcessDisplayInputs()
                    let shouldDeriveDisplay = bypassPopoverGuard || (self.selectedTab == .processes)
                    let built = await Self.buildTreeAndDeriveDisplay(from: full, inputs: inputs, includeDisplay: shouldDeriveDisplay)
                    guard let built, !Task.isCancelled,
                          bypassPopoverGuard || self.motionBindings?.pausesForegroundTelemetry != true else { return }

                    computed = built
                    builtSortRevision = sortRev
                    builtDisplayInputRevision = displayRev
                    builtHoverOrder = inputs.hoverOrder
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

                self.inFlightTreeRebuildTask?.cancel()
                self.inFlightTreeRebuildTask = nil

                self.topProcesses = finalComputed.sortedFlat
                self.backgroundUserProcesses = full
                self.backgroundProcessSnapshot = .sampled(full, Date())
                self.recentActivity.recordProcesses(full, at: Date())
                self.processTreeRoots = finalComputed.tree.roots
                self.ancestorChainByPID = finalComputed.tree.ancestorChainByPID
                self.lastFullProcessSampleAt = Date()
                let livePIDs = Set(full.lazy.map(\.pid))
                self.pruneExitedForceKillTargets(livePIDs: livePIDs)
                let hoverStillCurrent = builtHoverOrder == self.processHoverOrder
                self.pruneProcessHoverOrder(livePIDs: livePIDs)

                if !sortStillCurrent {
                    // Sort mode kept flipping during retries: schedule a clean rebuild against the committed snapshot.
                    self.rebuildProcessTree()
                } else if let derived = finalComputed.derived {
                    if hoverStillCurrent, self.commitGuard.canCommitBundledDisplay(displayInputRevision: builtDisplayInputRevision) {
                        self.commitBundledProcessDisplay(derived, revision: builtDisplayInputRevision)
                    } else {
                        self.scheduleProcessDisplayDerivation(debounceMs: 0)
                    }
                } else {
                    self.commitGuard.noteDisplayInputChanged()
                    self.reconcileProcessDisplayIfDirty()
                }

                if self.selectedTab == .battery { self.recomputeHighEnergyApps() }
                self.recomputeTelemetryAnomalies()

            case .degradedLightweight(let light):
                // Preserve the previous full process tree & timestamp when `/bin/ps` fails or times out.
                self.backgroundUserProcesses = light
                self.backgroundProcessSnapshot = .sampled(light, Date())
                self.recentActivity.recordProcesses(light, at: Date())
                self.recomputeTelemetryAnomalies()
            }
        }
        inFlightFullProcessTask = task
        await task.value
    }

    func refreshLightweightProcessesOnce() async {
        guard !Task.isCancelled, !isDisplaySleeping, !isPopoverOpen, motionBindings?.pausesForegroundTelemetry != true,
              !isSamplingProcesses, inFlightFullProcessTask == nil else { return }
        let requestID = inFlightFullProcessRequestID
        isSamplingProcesses = true
        defer {
            if requestID == inFlightFullProcessRequestID { isSamplingProcesses = false }
        }

        let light = await processMonitor.sampleLightweightUserProcesses()
        guard !Task.isCancelled, !isDisplaySleeping, !isPopoverOpen, requestID == inFlightFullProcessRequestID,
              motionBindings?.pausesForegroundTelemetry != true else { return }
        self.backgroundUserProcesses = light
        self.backgroundProcessSnapshot = .sampled(light, Date())
        self.recentActivity.recordProcesses(light, at: Date())
        recomputeTelemetryAnomalies()
    }

    private struct ProcessDisplayInputs: Sendable {
        let hoverOrder: ProcessHoverOrder?
        let sortByCPU: Bool
        let isTreeMode: Bool
        let query: String
        let expandedPIDs: Set<Int32>
        let inspectedPID: Int32?
        let runawayThresholdSeconds: TimeInterval
        let language: AppLanguage
    }

    private func captureProcessDisplayInputs() -> ProcessDisplayInputs {
        ProcessDisplayInputs(
            hoverOrder: processHoverOrder,
            sortByCPU: processSortMode == .cpu,
            isTreeMode: processViewMode == .tree,
            query: processSearchQuery,
            expandedPIDs: expandedProcessPIDs,
            inspectedPID: inspectedProcessPID,
            runawayThresholdSeconds: prefs.runawayThresholdSeconds,
            language: language
        )
    }

    private nonisolated static func deriveProcessDisplay(
        inputs: ProcessDisplayInputs,
        roots: [ProcessNode],
        flatEntries: [ProcessEntry],
        flatEntriesArePresorted: Bool = true,
        ancestorChainByPID: [Int32: [ProcessEntry]],
        shouldCancel: @Sendable () -> Bool = { false }
    ) -> DerivedProcessDisplay {
        ProcessDisplayDeriver.derive(
            isTreeMode: inputs.isTreeMode,
            sortByCPU: inputs.sortByCPU,
            query: inputs.query,
            roots: roots,
            flatEntries: flatEntries,
            flatEntriesArePresorted: flatEntriesArePresorted,
            ancestorChainByPID: ancestorChainByPID,
            expandedPIDs: inputs.expandedPIDs,
            inspectedPID: inputs.inspectedPID,
            runawayThresholdSeconds: inputs.runawayThresholdSeconds,
            language: inputs.language,
            hoverOrder: inputs.hoverOrder,
            shouldCancel: shouldCancel
        )
    }

    private typealias BuiltProcessTree = (
        tree: (roots: [ProcessNode], ancestorChainByPID: [Int32: [ProcessEntry]]),
        sortedFlat: [ProcessEntry],
        derived: DerivedProcessDisplay?
    )

    private nonisolated static func buildTreeAndDeriveDisplay(
        from entries: [ProcessEntry],
        inputs: ProcessDisplayInputs,
        includeDisplay: Bool = true
    ) async -> BuiltProcessTree? {
        guard !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: .userInitiated) { () -> BuiltProcessTree? in
            guard !Task.isCancelled else { return nil }
            let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: inputs.sortByCPU)
            guard !Task.isCancelled else { return nil }
            let sortedFlat = ProcessTreeBuilder.sortFlatEntries(entries, sortByCPU: inputs.sortByCPU)
            guard !Task.isCancelled else { return nil }
            let derived = includeDisplay ? deriveProcessDisplay(
                inputs: inputs,
                roots: tree.roots,
                flatEntries: sortedFlat,
                ancestorChainByPID: tree.ancestorChainByPID,
                shouldCancel: { Task.isCancelled }
            ) : nil
            guard !Task.isCancelled else { return nil }
            return (tree, sortedFlat, derived)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func milliseconds(from duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) * 1000.0 + Double(attoseconds) / 1e15
    }

    private func commitBundledProcessDisplay(_ display: DerivedProcessDisplay, revision: UInt64) {
        ProcessDisplayDerivationFlight.cancel(for: self)
        inFlightProcessDeriveTask?.cancel()
        inFlightProcessDeriveTask = nil
        commitGuard.markBundledDisplayCommitted(displayInputRevision: revision)
        if derivedProcessDisplay != display {
            derivedProcessDisplay = display
        }
    }

    func rebuildProcessTree() {
        inFlightTreeRebuildTask?.cancel()
        ProcessDisplayDerivationFlight.cancel(for: self)
        let entries = topProcesses
        guard !entries.isEmpty else {
            inFlightTreeRebuildTask = nil
            let token = commitGuard.beginSortRebuild()
            _ = commitGuard.commitSortRebuild(token: token)
            commitGuard.markBundledDisplayCommitted(displayInputRevision: token.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        let inputs = captureProcessDisplayInputs()
        let token = commitGuard.beginSortRebuild()

        inFlightTreeRebuildTask = Task { [weak self] in
            let computed = await Self.buildTreeAndDeriveDisplay(from: entries, inputs: inputs)
            guard let computed, !Task.isCancelled,
                  let self,
                  self.commitGuard.commitSortRebuild(token: token) else {
                return
            }
            self.inFlightTreeRebuildTask = nil
            self.topProcesses = computed.sortedFlat
            self.processTreeRoots = computed.tree.roots
            self.ancestorChainByPID = computed.tree.ancestorChainByPID
            if let derived = computed.derived, inputs.hoverOrder == self.processHoverOrder,
               self.commitGuard.canCommitBundledDisplay(displayInputRevision: token.displayInputRevision) {
                self.commitBundledProcessDisplay(derived, revision: token.displayInputRevision)
            } else {
                // Search query, view mode, expand/inspect, language, or runaway threshold changed mid-sort:
                // re-derive against the freshly sorted tree instead of committing stale pre-change rows.
                self.scheduleProcessDisplayDerivation(debounceMs: 0)
            }
            if self.selectedTab == .battery { self.recomputeHighEnergyApps() }
        }
    }

    func deriveProcessDisplaySynchronouslyIfFast() {
        guard !topProcesses.isEmpty || !processTreeRoots.isEmpty else {
            ProcessDisplayDerivationFlight.cancel(for: self)
            let currentRev = commitGuard.displayInputRevision
            commitGuard.markBundledDisplayCommitted(displayInputRevision: currentRev)
            derivedProcessDisplay = .empty
            lastProcessDisplayTiming = ProcessDisplayCommitTiming(revision: currentRev, debounceMs: 0, modelMs: 0)
            return
        }
        let trimmed = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { ProcessDisplayDerivationFlight.cancel(for: self) }
        // If a sort rebuild is in flight, defer to it so we never derive rows against an about-to-be-replaced sort order.
        guard inFlightTreeRebuildTask == nil else { return }
        if trimmed.isEmpty {
            // Fast path: flattening top 50 tree roots or pre-sorted top 60 flat entries (even with O(N) hover order)
            // takes <0.1ms and avoids flicker on chevron click, mode switch, or instant clear.
            let deriveStart = ContinuousClock.now
            let currentRev = commitGuard.displayInputRevision
            let inputs = captureProcessDisplayInputs()
            let next = Self.deriveProcessDisplay(
                inputs: inputs, roots: processTreeRoots, flatEntries: topProcesses,
                flatEntriesArePresorted: true, ancestorChainByPID: ancestorChainByPID
            )
            commitBundledProcessDisplay(next, revision: currentRev)
            let modelMs = max(0.0, Self.milliseconds(from: ContinuousClock.now - deriveStart))
            lastProcessDisplayTiming = ProcessDisplayCommitTiming(revision: currentRev, debounceMs: 0, modelMs: modelMs)
        } else {
            scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }

    private struct ProcessDisplayDerivationRequest: Sendable {
        let token: ProcessSnapshotCommitGuard.DisplayDeriveToken
        let submittedAt: ContinuousClock.Instant
        let deadline: ContinuousClock.Instant
        let derive: @Sendable (@Sendable () -> Bool) -> DerivedProcessDisplay
    }
    @MainActor
    private enum ProcessDisplayDerivationFlight {
        private static var flights = (
            running: Set<ObjectIdentifier>(),
            pending: [ObjectIdentifier: ProcessDisplayDerivationRequest](),
            active: [ObjectIdentifier: Task<DerivedProcessDisplay, Never>]()
        )
        static func isActive(for state: AppState) -> Bool {
            let id = ObjectIdentifier(state)
            return flights.running.contains(id) || flights.pending[id] != nil || flights.active[id] != nil
        }
        static func submit(_ request: ProcessDisplayDerivationRequest, for state: AppState) {
            let id = ObjectIdentifier(state)
            flights.pending[id] = request
            flights.active[id]?.cancel()
            if request.deadline <= ContinuousClock.now { state.inFlightProcessDeriveTask?.cancel() }
            guard flights.running.insert(id).inserted else { return }
            Task { @MainActor [weak state] in await drain(id, state: state) }
        }
        static func cancel(for state: AppState) {
            let id = ObjectIdentifier(state)
            flights.pending[id] = nil
            flights.active[id]?.cancel()
            state.inFlightProcessDeriveTask?.cancel()
            state.inFlightProcessDeriveTask = nil
        }
        private static func drain(_ id: ObjectIdentifier, state: AppState?) async {
            defer { flights.pending[id] = nil }
            defer { flights.running.remove(id) }
            guard let state, var request = flights.pending.removeValue(forKey: id) else { return }
            while true {
                if request.deadline > ContinuousClock.now {
                    let deadline = request.deadline
                    let wait = Task<Void, Never> { try? await Task.sleep(until: deadline, clock: .continuous) }
                    state.inFlightProcessDeriveTask = wait
                    await wait.value
                    state.inFlightProcessDeriveTask = nil
                    if let latest = flights.pending.removeValue(forKey: id) {
                        request = latest
                        continue
                    }
                    guard !wait.isCancelled else { return }
                }
                let current = request
                let deriveStart = ContinuousClock.now
                let debounceMs = max(0.0, AppState.milliseconds(from: deriveStart - current.submittedAt))
                let derivation = Task.detached(priority: .userInitiated) {
                    current.derive { Task.isCancelled }
                }
                flights.active[id] = derivation
                let derived = await derivation.value
                flights.active[id] = nil
                if !derivation.isCancelled, state.commitGuard.commitDisplayDerivation(token: current.token) {
                    if state.derivedProcessDisplay != derived { state.derivedProcessDisplay = derived }
                    let modelMs = max(0.0, AppState.milliseconds(from: ContinuousClock.now - deriveStart))
                    state.lastProcessDisplayTiming = ProcessDisplayCommitTiming(
                        revision: current.token.displayInputRevision, debounceMs: debounceMs, modelMs: modelMs
                    )
                }
                guard let latest = flights.pending.removeValue(forKey: id) else { return }
                request = latest
            }
        }
    }

    func refreshPendingDerivationForHover() {
        if ProcessDisplayDerivationFlight.isActive(for: self) {
            scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }

    func scheduleProcessDisplayDerivation(debounceMs: Int) {
        guard !processTreeRoots.isEmpty || !topProcesses.isEmpty else {
            ProcessDisplayDerivationFlight.cancel(for: self)
            commitGuard.markBundledDisplayCommitted(displayInputRevision: commitGuard.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        guard inFlightTreeRebuildTask == nil else { return }
        let token = commitGuard.beginDisplayDerivation(), inputs = captureProcessDisplayInputs()
        let snapshot = (roots: processTreeRoots, flat: topProcesses, chains: ancestorChainByPID)
        let submittedAt = ContinuousClock.now
        let request = ProcessDisplayDerivationRequest(
            token: token,
            submittedAt: submittedAt,
            deadline: submittedAt.advanced(by: .milliseconds(max(0, debounceMs))),
            derive: { shouldCancel in
                Self.deriveProcessDisplay(
                    inputs: inputs, roots: snapshot.roots, flatEntries: snapshot.flat,
                    flatEntriesArePresorted: true, ancestorChainByPID: snapshot.chains, shouldCancel: shouldCancel
                )
            }
        )
        ProcessDisplayDerivationFlight.submit(request, for: self)
    }

    func shouldPublishClosedVitals(from prev: SystemVitals?, to next: SystemVitals) -> Bool {
        guard let prev else { return true }
        if prefs.menuBarDotOnly || !prefs.showMenuBarCPU && !prefs.showMenuBarGPU
            && !prefs.showMenuBarMemory && !prefs.showMenuBarPowerWatts
            && !prefs.showMenuBarTemp && !prefs.showMenuBarNetwork && !prefs.showMenuBarFanRPM && !prefs.showMenuBarBattery {
            return AppDelegate.gaugeNeedleSymbol(vitals: prev) != AppDelegate.gaugeNeedleSymbol(vitals: next)
        }
        // Compare the renderer's text, tone and quantized mark together, including the 20 W bolt and thermal tiers.
        func item(_ reading: MenuBarReading) -> MenuBarRenderer.MetricItem {
            reading.item(icon: prefs.menuBarIcons[reading.metric])
        }
        if prefs.showMenuBarCPU, item(.cpu(prev.cpuTotalPercent)) != item(.cpu(next.cpuTotalPercent)) { return true }
        if prefs.showMenuBarGPU, prev.gpuUtilizationPercent.map({ item(.gpu($0)) }) != next.gpuUtilizationPercent.map({ item(.gpu($0)) }) { return true }
        if prefs.showMenuBarMemory, item(.memory(prev.memoryUsedPercent, prev.memoryPressure)) != item(.memory(next.memoryUsedPercent, next.memoryPressure)) { return true }
        if prefs.showMenuBarPowerWatts, prev.systemPowerW.map({ item(.power($0)) }) != next.systemPowerW.map({ item(.power($0)) }) { return true }
        if prefs.showMenuBarTemp, prev.socPeakTempC.map({ item(.temperature($0)) }) != next.socPeakTempC.map({ item(.temperature($0)) }) { return true }
        return prefs.showMenuBarNetwork && (SaumFormat.compactMenuBarRate(prev.netRxBytesPerSec) != SaumFormat.compactMenuBarRate(next.netRxBytesPerSec)
            || SaumFormat.compactMenuBarRate(prev.netTxBytesPerSec) != SaumFormat.compactMenuBarRate(next.netTxBytesPerSec))
    }

}
