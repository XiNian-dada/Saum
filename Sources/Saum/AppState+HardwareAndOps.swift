import AppKit
import Foundation
import Observation
import os
import ServiceManagement
import SaumCore

extension AppState {
    // MARK: - Battery Control Actions

    public func setChargeLimitEnabled(_ enabled: Bool) {
        guard hardwareControlEnabled, !isApplyingBattery, !isManagingHelper,
              prefs.chargeLimitEnabled != enabled else { return }
        refreshAlDenteStatus()
        if isAlDenteRunning {
            if !enabled { prefs.chargeLimitEnabled = false }
            setBatteryError(t("battery.aldente_conflict"))
            return
        }
        guard helperIsReady else {
            setBatteryError(t("battery.msg.limit_requires_helper"))
            return
        }
        guard let bat = latestSampledBattery ?? battery else {
            setBatteryError(t("battery.not_present"))
            return
        }

        invalidateHardwareSampleGeneration()
        isApplyingBattery = true
        batteryActionMessage = nil
        Task {
            defer { isApplyingBattery = false }
            let applied: Bool
            if !enabled && !isTopUpActive && !isDischargeActive && !bat.isAdapterInhibitedSMC {
                applied = batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                    true, allowInteractiveFallback: false, language: language
                ))
            } else {
                applied = await applyBatteryDecision(batteryDecision(for: bat, limitEnabled: enabled), limitEnabled: enabled)
            }
            if applied {
                batteryActionIsError = false
                prefs.chargeLimitEnabled = enabled
                lastBatteryEnforceAt = nil
            }
            await refreshBatteryOnlyAsync()
        }
    }

    public func toggleTopUp() {
        guard canStartBatteryAction(), let bat = latestSampledBattery ?? battery else { return }
        let starting = !isTopUpActive
        guard !starting || bat.isExternalConnected else {
            setBatteryError(t("battery.msg.topup_requires_adapter"))
            return
        }
        invalidateHardwareSampleGeneration()
        isApplyingBattery = true
        batteryActionMessage = nil

        Task {
            defer { isApplyingBattery = false }
            if starting {
                if bat.supportsDischargeControl && (isDischargeActive || bat.isAdapterInhibitedSMC) {
                    guard batteryCommandSucceeded(await SystemActions.applyBatteryDischarge(false, language: language)) else {
                        await refreshBatteryOnlyAsync()
                        return
                    }
                    isDischargeActive = false
                }
                if batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(true, language: language)) {
                    isTopUpActive = true
                    batteryActionMessage = t("battery.msg.topup_started")
                    batteryActionIsError = false
                }
            } else {
                let action = batteryDecision(for: bat, limitEnabled: prefs.chargeLimitEnabled, topUp: false)
                if await applyBatteryDecision(action, limitEnabled: prefs.chargeLimitEnabled) {
                    isTopUpActive = false
                }
            }
            await refreshBatteryOnlyAsync()
        }
    }

    public func toggleDischargeMode() {
        guard canStartBatteryAction(), let bat = latestSampledBattery ?? battery else { return }
        let starting = !isDischargeActive && !bat.isAdapterInhibitedSMC
        let limit = prefs.chargeLimitPercent
        let limitEnabled = prefs.chargeLimitEnabled
        guard !starting || (bat.isExternalConnected && bat.chargePercent > max(15, limit)) else {
            setBatteryError(f("battery.msg.discharge_requires_level_fmt", max(15, limit)))
            return
        }

        invalidateHardwareSampleGeneration()
        isApplyingBattery = true
        batteryActionMessage = nil
        Task {
            defer { isApplyingBattery = false }
            let applied: Bool
            if starting {
                let result = await SystemActions.applyBatteryDischarge(true, language: language)
                if case .failure(let error) = result,
                   error.localizedDescription.contains(SystemActions.dischargeRollbackFailedMarker) {
                    setBatteryError(t("battery.msg.discharge_rollback_failed"))
                    await refreshBatteryOnlyAsync()
                    applied = false
                } else if case .failure(let error) = result,
                          error.localizedDescription.contains(SystemActions.dischargeEnableFailedMarker) {
                    setBatteryError(t("battery.msg.discharge_enable_failed"))
                    applied = false
                } else {
                    applied = batteryCommandSucceeded(result)
                    if applied {
                        isDischargeActive = true
                        isTopUpActive = false
                    }
                }
            } else {
                applied = await applyBatteryDecision(
                    .disableDischarge(allowCharging: isTopUpActive || !limitEnabled || bat.chargePercent < limit),
                    limitEnabled: limitEnabled,
                    interactive: true
                )
            }
            if applied {
                batteryActionMessage = t(starting ? "battery.msg.discharge_on" : "battery.msg.discharge_off")
                batteryActionIsError = false
            }
            await refreshBatteryOnlyAsync()
        }
    }

    func canStartBatteryAction() -> Bool {
        guard hardwareControlEnabled, !isApplyingBattery, !isManagingHelper else { return false }
        refreshAlDenteStatus()
        guard !isAlDenteRunning else {
            setBatteryError(t("battery.aldente_conflict"))
            return false
        }
        return true
    }

    func setBatteryError(_ message: String) {
        batteryActionMessage = message
        batteryActionIsError = true
    }

    func batteryCommandSucceeded(_ result: Result<String, ActionError>) -> Bool {
        if case .failure(let error) = result {
            setBatteryError(error.localizedDescription)
            return false
        }
        return true
    }

    // MARK: - Helper & Cache & Notifications

    public func installSMCHelper() {
        guard hardwareControlEnabled, !systemProfileBusy else { return }
        isManagingHelper = true
        fanActionMessage = nil
        batteryActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.installSMCHelper(language: language)
            self.isManagingHelper = false
            self.refreshHelperStatus()
            switch result {
            case .success:
                self.fanActionMessage = self.t("fans.msg.helper_installed")
                self.fanActionIsError = false
                self.batteryActionMessage = self.t("fans.msg.helper_installed")
                self.batteryActionIsError = false
                await self.refreshAuditsOnce()
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
                self.batteryActionMessage = error.localizedDescription
                self.batteryActionIsError = true
            }
        }
    }

    public func uninstallSMCHelper() {
        guard hardwareControlEnabled, !systemProfileBusy else { return }
        isManagingHelper = true
        fanActionMessage = nil
        batteryActionMessage = nil
        fanActionIsError = false
        batteryActionIsError = false

        Task {
            let smc = self.smcClient
            let initial: (fans: [FanInfo], battery: SMCBatteryControlState)
            do {
                initial = try await Task.detached(priority: .userInitiated) {
                    (try smc.readFans(), try smc.readBatteryControlStateStrict())
                }.value
            } catch {
                self.abortSMCHelperUninstall(error.localizedDescription)
                return
            }

            if initial.fans.contains(where: { $0.mode == .manual }) {
                let result = await SystemActions.applyFanControl(
                    request: .restoreAuto(fanIndex: nil), allowInteractiveFallback: false, language: language
                )
                if case .failure(let error) = result {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
                do {
                    let restoredFans = try await Task.detached(priority: .userInitiated) { try smc.readFans() }.value
                    guard restoredFans.allSatisfy({ $0.mode == .auto }) else {
                        self.abortSMCHelperUninstall(self.t("fans.msg.helper_uninstall_restore_failed"))
                        return
                    }
                    self.applySampledFans(restoredFans, forcePublish: self.isPopoverOpen)
                } catch {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
            }

            if initial.battery.dischargeActive {
                let result = await SystemActions.applyBatteryDischarge(
                    false, allowInteractiveFallback: false, language: language
                )
                if case .failure(let error) = result {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
            }
            if initial.battery.chargingInhibited {
                let result = await SystemActions.applyBatteryChargeAllowed(
                    true, allowInteractiveFallback: false, language: language
                )
                if case .failure(let error) = result {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
            }
            do {
                let restored = try await Task.detached(priority: .userInitiated) {
                    try smc.readBatteryControlStateStrict()
                }.value
                guard !restored.dischargeActive, !restored.chargingInhibited else {
                    self.abortSMCHelperUninstall(self.t("fans.msg.helper_uninstall_restore_failed"))
                    return
                }
            } catch {
                self.abortSMCHelperUninstall(error.localizedDescription)
                return
            }

            let result = await SystemActions.uninstallSMCHelper(language: language)
            self.isManagingHelper = false
            self.refreshHelperStatus()
            switch result {
            case .success:
                self.prefs.chargeLimitEnabled = false
                self.prefs.fanAutoCurveEnabled = false
                self.isTopUpActive = false
                self.isDischargeActive = false
                self.lastCurveAppliedPercent = nil
                self.fanActionMessage = self.t("fans.msg.helper_uninstalled")
                self.fanActionIsError = false
                self.batteryActionMessage = self.t("fans.msg.helper_uninstalled")
                self.batteryActionIsError = false
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
                self.batteryActionMessage = error.localizedDescription
                self.batteryActionIsError = true
            }
            await self.refreshAuditsOnce()
        }
    }

    func abortSMCHelperUninstall(_ message: String) {
        isManagingHelper = false
        fanActionMessage = message
        fanActionIsError = true
        batteryActionMessage = message
        batteryActionIsError = true
    }

    public func scanDevCachesNow() {
        guard !isScanningCaches else { return }
        isScanningCaches = true
        cacheScanProgress = nil
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)
        cacheScanCancelFlag = cancelFlag
        let scanID = UUID()
        cacheScanID = scanID

        let onProgress: @Sendable (Int, Int, String) -> Void = { [weak self] current, total, _ in
            Task { @MainActor [weak self] in
                guard let self, self.cacheScanID == scanID else { return }
                self.cacheScanProgress = "\(current)/\(total)"
            }
        }

        cacheScanTask = Task { [weak self] in
            let entries = await Task.detached(priority: .utility) {
                NetworkLogAuditor.scanDevCaches(
                    minSizeBytes: 50 * 1024 * 1024,
                    isCancelled: { cancelFlag.withLock { $0 } || Task.isCancelled },
                    onProgress: onProgress
                )
            }.value

            guard let self, self.cacheScanID == scanID else { return }
            let wasCancelled = cancelFlag.withLock { $0 } || Task.isCancelled
            self.cacheScanID = nil
            self.cacheScanTask = nil
            self.cacheScanCancelFlag = nil
            self.cacheScanProgress = nil
            self.isScanningCaches = false
            if !wasCancelled {
                self.devCaches = entries
                self.hasScannedCaches = true
                self.lastCacheAuditAt = Date()
            }
        }
    }

    public func cancelDevCacheScan() {
        cacheScanID = nil
        cacheScanCancelFlag?.withLock { $0 = true }
        cacheScanTask?.cancel()
        cacheScanTask = nil
        cacheScanCancelFlag = nil
        cacheScanProgress = nil
        isScanningCaches = false
    }

    func verifyDevCacheScanRestart() async -> Bool {
        guard !isScanningCaches, selectedTab == .ports else { return false }
        let previousSection = selectedPortsSection
        let wasEnabled = prefs.showCacheScannerInPorts
        defer {
            selectedPortsSection = previousSection
            prefs.showCacheScannerInPorts = wasEnabled
        }
        selectedPortsSection = .caches
        prefs.showCacheScannerInPorts = false
        guard activePortsSection == .ports else { return false }
        prefs.showCacheScannerInPorts = true
        let previous = lastCacheAuditAt
        refreshCurrentPage()
        let cancelled = cacheScanTask
        cancelDevCacheScan()
        guard !isScanningCaches, lastCacheAuditAt == previous else { return false }
        refreshCurrentPage()
        guard let replacement = cacheScanTask, isScanningCaches, cancelled != nil else { return false }
        await cancelled?.value
        await replacement.value
        return hasScannedCaches && !isScanningCaches && cacheScanProgress == nil && lastCacheAuditAt != previous
    }

    public func setNotificationsEnabled(_ enabled: Bool) {
        guard !isRequestingNotificationAuthorization, !suppressPreferencesPersistence else { return }
        notificationAuthorizationMessage = nil
        guard enabled else {
            prefs.notificationsEnabled = false
            return
        }
        isRequestingNotificationAuthorization = true
        Task {
            defer { isRequestingNotificationAuthorization = false }
            do {
                prefs.notificationsEnabled = try await NotificationManager.shared.requestAuthorizationIfNeeded()
                if !prefs.notificationsEnabled {
                    notificationAuthorizationMessage = t("settings.notification_permission_required")
                }
            } catch {
                prefs.notificationsEnabled = false
                notificationAuthorizationMessage = error.localizedDescription
            }
        }
    }

    public func refreshNotificationAuthorization() async {
        guard prefs.notificationsEnabled, !isRequestingNotificationAuthorization,
              !suppressPreferencesPersistence else { return }
        let authorized = await NotificationManager.shared.isAuthorized()
        if !authorized, !isRequestingNotificationAuthorization, prefs.notificationsEnabled {
            prefs.notificationsEnabled = false
            notificationAuthorizationMessage = t("settings.notification_permission_required")
        }
    }

    public func diagnosticReport(redacted: Bool) -> String {
        SystemActions.buildDiagnosticReport(
            vitals: vitals,
            healthLevel: healthLevel,
            anomalies: anomalies,
            topProcesses: topProcesses,
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            fans: fans,
            battery: battery,
            language: language,
            redacted: redacted
        )
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginMessage = nil
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            launchAtLogin = false
            launchAtLoginMessage = t("feedback.login_only_app")
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = Self.readLaunchAtLoginStatus()
            if enabled && !launchAtLogin {
                launchAtLoginMessage = t("settings.login_requires_approval")
            }
        } catch {
            launchAtLogin = Self.readLaunchAtLoginStatus()
            launchAtLoginMessage = f("feedback.login_failed_fmt", error.localizedDescription)
        }
    }

    public func refreshConflictAppsStatus() {
        let running = NSWorkspace.shared.runningApplications
        let atollActive = running.contains { app in
            if let bid = app.bundleIdentifier, bid.localizedCaseInsensitiveContains("atoll") {
                return true
            }
            if let name = app.localizedName, name.caseInsensitiveCompare("Atoll") == .orderedSame {
                return true
            }
            return false
        }
        if isAtollRunning != atollActive {
            isAtollRunning = atollActive
        }
        updateAlDenteStatus(running)
    }

    func refreshAlDenteStatus() {
        updateAlDenteStatus(NSWorkspace.shared.runningApplications)
    }

    func updateAlDenteStatus(_ running: [NSRunningApplication]) {
        let active = Self.containsAlDente(running)
        if isAlDenteRunning != active { isAlDenteRunning = active }
    }

    static func containsAlDente(_ running: [NSRunningApplication]) -> Bool {
        running.contains { app in
            app.bundleIdentifier?.localizedCaseInsensitiveContains("aldente") == true ||
                app.localizedName?.localizedCaseInsensitiveContains("aldente") == true
        }
    }

    public func requestQuit() { AppDelegate.sharedDelegate.requestQuit() }

    public func restoreSafeOverridesAndQuit() {
        guard hardwareControlEnabled, !isApplyingFan, !isApplyingBattery else { return }
        invalidateHardwareSampleGeneration()
        isApplyingFan = true
        isApplyingBattery = true
        defer {
            isApplyingFan = false
            isApplyingBattery = false
        }
        let result = restoreTransientHardwareOverridesOnQuit()
        if result.allRequestedSucceeded {
            NSApp.terminate(nil)
            return
        }
        showQuitFanGuard = false
        selectedTab = result.fan.succeeded ? .battery : .fans
        if !AppDelegate.sharedDelegate.isPopoverVisible {
            Task { @MainActor in
                AppDelegate.sharedDelegate.requestQuit()
            }
        }
    }

    public func quitKeepingOverrides() {
        keepOverridesOnTermination = true
        NSApp.terminate(nil)
    }

    /// Best-effort synchronous cleanup of transient overrides (forced discharge & active fan overrides) on graceful quit.
    /// Persistent charge limits and explicit "Keep Overrides & Quit" requests are respected.
    @discardableResult
    func restoreTransientHardwareOverridesOnQuit() -> SystemActions.TransientHardwareRestoreResult {
        let disableDischarge = isDischargeActive || hasActiveBatteryOverride
        let restoreFans = hasManualFans || lastCurveAppliedPercent != nil
        let restoreCharging = disableDischarge ? chargingAllowedForQuit() : nil
        guard !keepOverridesOnTermination else {
            return .init(fan: .notRequested, discharge: .notRequested, charging: .notRequested)
        }
        guard hardwareControlEnabled else {
            return .init(
                fan: restoreFans ? .failure("Hardware restoration is disabled") : .notRequested,
                discharge: disableDischarge ? .failure("Hardware restoration is disabled") : .notRequested,
                charging: restoreCharging == nil ? .notRequested : .failure("Hardware restoration is disabled")
            )
        }
        guard disableDischarge || restoreFans else {
            return .init(fan: .notRequested, discharge: .notRequested, charging: .notRequested)
        }
        let result = SystemActions.restoreTransientHardwareOverridesSync(
            disableDischarge: disableDischarge,
            restoreFansAuto: restoreFans,
            restoreChargingAllowed: restoreCharging,
            timeoutSeconds: 0.75
        )
        if restoreCharging != nil {
            chargingRestorePending = !result.charging.succeeded
        }
        if disableDischarge && result.discharge.succeeded {
            isDischargeActive = false
            // The last sampled SMC flag can remain stale until the next telemetry tick. Keep the
            // guard only when the requested charging restoration still needs attention.
            hasActiveBatteryOverride = restoreCharging != nil && !result.charging.succeeded
        }
        if result.charging.attempted && !result.charging.succeeded {
            hasActiveBatteryOverride = true
        } else if result.charging.attempted && result.charging.succeeded {
            batteryActionMessage = nil
            batteryActionIsError = false
        }
        if restoreFans && result.fan.succeeded {
            hasManualFans = false
            lastCurveAppliedPercent = nil
            fanActionMessage = nil
            fanActionIsError = false
        }
        if let error = [result.discharge, result.charging].first(where: { $0.attempted && !$0.succeeded })?.errorDescription {
            setBatteryError(error)
        }
        if let error = result.fan.errorDescription, !result.fan.succeeded {
            fanActionMessage = error
            fanActionIsError = true
        }
        if !result.discharge.succeeded { updateActiveBatteryOverrideFlag() }
        return result
    }

    private func chargingAllowedForQuit() -> Bool {
        guard let bat = latestSampledBattery ?? battery else { return !prefs.chargeLimitEnabled }
        switch batteryDecision(for: bat, limitEnabled: prefs.chargeLimitEnabled, topUp: false) {
        case .allowCharging:
            return true
        case .disableDischarge(let allow), .completeDischarge(let allow):
            return allow
        case .pauseCharging, .completeTopUp:
            return false
        case .enableDischarge, .none:
            return SystemActions.chargingAllowedAfterDischarge(
                chargePercent: bat.chargePercent,
                limitEnabled: prefs.chargeLimitEnabled,
                limitPercent: prefs.chargeLimitPercent,
                topUp: false
            )
        }
    }

    /// Stops active forced discharge when battery telemetry becomes malformed or unreadable
    /// so forced discharge can never run blind past the 15% safety floor.
    func stopForcedDischargeForInvalidTelemetryIfNeeded() async {
        guard hardwareControlEnabled, helperIsReady, !isApplyingBattery, !isManagingHelper,
              isDischargeActive || (latestSampledBattery?.isAdapterInhibitedSMC == true) else { return }
        refreshAlDenteStatus()
        guard !isAlDenteRunning else { return }
        isApplyingBattery = true
        defer { isApplyingBattery = false }
        _ = await applyBatteryDecision(
            .disableDischarge(allowCharging: !prefs.chargeLimitEnabled),
            limitEnabled: prefs.chargeLimitEnabled
        )
    }

    func finishManualFanAction(_ result: Result<String, ActionError>, successMessage: String? = nil) {
        isApplyingFan = false
        switch result {
        case .success:
            prefs.fanAutoCurveEnabled = false
            lastCurveAppliedPercent = nil
            if let successMessage {
                fanActionMessage = successMessage
                fanActionIsError = false
            }
        case .failure(let error):
            fanActionMessage = error.localizedDescription
            fanActionIsError = true
        }
        refreshFansOnly()
    }

}
