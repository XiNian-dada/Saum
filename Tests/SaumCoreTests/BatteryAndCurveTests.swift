import XCTest
@testable import SaumCore
final class BatteryAndCurveTests: XCTestCase {
    private func makeTelemetry(
        chargePercent: Int,
        isExternalConnected: Bool = true,
        isCharging: Bool = false,
        isFullyCharged: Bool = false,
        isChargingInhibitedSMC: Bool = false,
        isAdapterInhibitedSMC: Bool = false
    ) -> BatteryTelemetry {
        BatteryTelemetry(
            isPresent: true,
            chargePercent: chargePercent,
            isExternalConnected: isExternalConnected,
            isCharging: isCharging,
            isFullyCharged: isFullyCharged,
            timeRemainingMinutes: nil,
            designCapacityMah: 8694,
            rawMaxCapacityMah: 6741,
            nominalMaxCapacityMah: 6985,
            rawCurrentCapacityMah: 5400,
            cycleCount: 215,
            batteryTempC: 31.5,
            batteryAmperageMa: 0,
            batteryVoltageMv: 12400,
            batteryPowerW: 0,
            systemPowerW: 25.0,
            adapterPowerW: 26.0,
            adapterWatts: 140,
            adapterVoltageMv: 28000,
            adapterAmperageMa: 1000,
            adapterName: "140W USB-C Power Adapter",
            adapterManufacturer: "Apple Inc.",
            adapterSerial: "TEST123",
            batterySerial: "BAT123",
            isLowPowerModeEnabled: false,
            isChargingInhibitedSMC: isChargingInhibitedSMC,
            isAdapterInhibitedSMC: isAdapterInhibitedSMC,
            supportsChargeControl: true,
            supportsDischargeControl: true
        )
    }
    private func batteryDecision(
        _ telemetry: BatteryTelemetry, limitEnabled: Bool = true, topUp: Bool = false, discharge: Bool = false
    ) -> BatteryChargeController.Action {
        BatteryChargeController.decide(
            telemetry: telemetry, limitEnabled: limitEnabled, limitPercent: 80, hysteresis: 2,
            isTopUpActive: topUp, isDischargeActive: discharge
        )
    }
    func testBatteryChargeControllerLimitAndHysteresis() {
        let t85 = makeTelemetry(chargePercent: 85)
        XCTAssertEqual(batteryDecision(t85, limitEnabled: false), .none)
        XCTAssertEqual(batteryDecision(t85), .pauseCharging)
        // Resume at 78% for limit 80 with hysteresis 2, but remain paused at 79%.
        XCTAssertEqual(batteryDecision(makeTelemetry(chargePercent: 79, isChargingInhibitedSMC: true)), .none)
        XCTAssertEqual(batteryDecision(makeTelemetry(chargePercent: 78, isChargingInhibitedSMC: true)), .allowCharging)
    }
    func testBatteryTopUpAndDischargeSafetyGuards() {
        let t90Paused = makeTelemetry(chargePercent: 90, isChargingInhibitedSMC: true)
        XCTAssertEqual(batteryDecision(t90Paused, topUp: true), .allowCharging)
        let t100 = makeTelemetry(chargePercent: 100, isFullyCharged: true)
        XCTAssertEqual(batteryDecision(t100, topUp: true), .completeTopUp)
        let t15 = makeTelemetry(chargePercent: 15, isAdapterInhibitedSMC: true)
        XCTAssertEqual(batteryDecision(t15, discharge: true), .completeDischarge(allowCharging: true))
        let tUnplugged = makeTelemetry(chargePercent: 90, isExternalConnected: false, isAdapterInhibitedSMC: true)
        XCTAssertEqual(batteryDecision(tUnplugged, discharge: true), .completeDischarge(allowCharging: false))
    }
    func testCurveUsesEachFansRange() {
        func fan(_ index: Int, maximum: Double) -> FanInfo {
            FanInfo(index: index, name: "test", actualRPM: 1800, minRPM: 1499, maxRPM: maximum,
                    targetRPM: 2000, mode: .auto, rpmDataType: "fpe2")
        }
        let fans = [fan(0, maximum: 4296), fan(1, maximum: 4744)]
        let targets = FanCurveController.targets(for: fans, percent: 100)
        XCTAssertEqual(targets.map(\.fanIndex), [0, 1])
        XCTAssertEqual(targets.map(\.rpm), [4296, 4744])
        XCTAssertEqual(FanCurveController.targets(for: [fans[1]], percent: 50).first?.rpm, 3121.5)
        XCTAssertEqual(FanCurveController.targets(for: fans, percent: -1).map(\.rpm), [1499, 1499])
        XCTAssertEqual(FanCurveController.targets(for: [fans[0], fan(1, maximum: 4296)], percent: 50).map(\.rpm), [2897.5, 2897.5])
    }
    func testFanCurveRestoresOnlyItsOwnManualOverrideWhenTemperatureIsUnavailable() {
        XCTAssertTrue(FanCurveController.shouldRestoreAfterTemperatureFailure(
            fanAutoCurveEnabled: true, isCurrentlyManual: true
        ))
        XCTAssertFalse(FanCurveController.shouldRestoreAfterTemperatureFailure(
            fanAutoCurveEnabled: false, isCurrentlyManual: true
        ))
        XCTAssertFalse(FanCurveController.shouldRestoreAfterTemperatureFailure(
            fanAutoCurveEnabled: true, isCurrentlyManual: false
        ))
    }
    func testFanCurveEvaluationAndHysteresis() {
        // Below start & auto -> keepCurrent
        XCTAssertEqual(
            FanCurveController.evaluate(tempC: 55, startTempC: 65, highTempC: 85, highPercent: 85, isCurrentlyManual: false, lastAppliedPercent: nil),
            .keepCurrent
        )
        // Hits start temp -> 25%
        XCTAssertEqual(
            FanCurveController.evaluate(tempC: 65, startTempC: 65, highTempC: 85, highPercent: 85, isCurrentlyManual: false, lastAppliedPercent: nil),
            .setPercent(25)
        )
        // Midpoint 75C -> 55%
        XCTAssertEqual(
            FanCurveController.evaluate(tempC: 75, startTempC: 65, highTempC: 85, highPercent: 85, isCurrentlyManual: true, lastAppliedPercent: 25),
            .setPercent(55)
        )
        // Small delta < 5% -> keepCurrent
        XCTAssertEqual(
            FanCurveController.evaluate(tempC: 76, startTempC: 65, highTempC: 85, highPercent: 85, isCurrentlyManual: true, lastAppliedPercent: 55),
            .keepCurrent
        )
        // Cools to 62C (still > 65 - 5 = 60) -> keepCurrent
        XCTAssertEqual(
            FanCurveController.evaluate(tempC: 62, startTempC: 65, highTempC: 85, highPercent: 85, isCurrentlyManual: true, lastAppliedPercent: 55),
            .keepCurrent
        )
        // Cools to 60C (<= 65 - 5) -> restoreAuto
        XCTAssertEqual(
            FanCurveController.evaluate(tempC: 60, startTempC: 65, highTempC: 85, highPercent: 85, isCurrentlyManual: true, lastAppliedPercent: 55),
            .restoreAuto
        )
    }
    func testFanCurveNormalizesOverlappingTemperatureThresholds() {
        for highTemp in [60.0, 65.0] {
            for (temperature, expected) in [(65.0, 25.0), (67.5, 55.0), (70.0, 85.0)] {
                XCTAssertEqual(FanCurveController.evaluate(
                    tempC: temperature, startTempC: 65, highTempC: highTemp, highPercent: 85,
                    isCurrentlyManual: false, lastAppliedPercent: nil
                ), .setPercent(expected))
            }
        }
    }
    func testUserPreferencesCodableRoundTrip() throws {
        var prefs = UserPreferences()
        prefs.showMenuBarBattery = true
        prefs.showMenuBarPowerWatts = true
        prefs.showBatteryTab = false
        prefs.chargeLimitPercent = 85
        prefs.fanCurveStartTempC = 68
        let encoded = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertEqual(decoded, prefs)
    }
    func testResolveBatteryPowerUsesCurrentVoltageWhenSMCPPBREqualsZero() throws {
        // Charging on Apple Silicon where PPBR returns 0 W
        let chargingW = try XCTUnwrap(
            BatteryMonitor.resolveBatteryPowerW(
                amperageMa: 2550,
                voltageMv: 12417,
                isCharging: true,
                adapterPowerW: 83.0,
                systemPowerW: 51.0,
                smcBatteryPowerW: 0.0
            )
        )
        XCTAssertEqual(chargingW, 31.66335, accuracy: 0.05)
        // Zero reported current while IsCharging = true falls back to Adapter - System
        let inferredW = try XCTUnwrap(
            BatteryMonitor.resolveBatteryPowerW(
                amperageMa: 0,
                voltageMv: 12400,
                isCharging: true,
                adapterPowerW: 83.0,
                systemPowerW: 51.0,
                smcBatteryPowerW: 0.0
            )
        )
        XCTAssertEqual(inferredW, 32.0, accuracy: 0.01)
        // Discharging produces negative watts
        let dischargingW = try XCTUnwrap(
            BatteryMonitor.resolveBatteryPowerW(
                amperageMa: -2000,
                voltageMv: 12000,
                isCharging: false,
                adapterPowerW: 0.0,
                systemPowerW: 24.0,
                smcBatteryPowerW: 0.0
            )
        )
        XCTAssertEqual(dischargingW, -24.0, accuracy: 0.01)

        // Lagging IORegistry (IsCharging = false, Amperage = 0) while uninhibited and Adapter - System = 31.6 W
        let surplusChargingW = try XCTUnwrap(
            BatteryMonitor.resolveBatteryPowerW(
                amperageMa: 0,
                voltageMv: 12420,
                isExternalConnected: true,
                isCharging: false,
                isChargingInhibitedSMC: false,
                adapterPowerW: 66.0,
                systemPowerW: 34.4,
                smcBatteryPowerW: 0.0
            )
        )
        XCTAssertEqual(surplusChargingW, 31.6, accuracy: 0.05)

        // Small USB-C peripheral draw (1.6 W surplus) must NOT trigger false charging split
        let peripheralDrawW = try XCTUnwrap(
            BatteryMonitor.resolveBatteryPowerW(
                amperageMa: 0,
                voltageMv: 12420,
                isExternalConnected: true,
                isCharging: false,
                isChargingInhibitedSMC: false,
                adapterPowerW: 36.0,
                systemPowerW: 34.4,
                smcBatteryPowerW: 0.0
            )
        )
        XCTAssertEqual(peripheralDrawW, 0.0, accuracy: 0.01)
    }

    func testHighEnergyAppEvaluatorFiltersSystemServicesAndAppliesThreshold() {
        let windowServer = ProcessNode(
            entry: ProcessEntry(
                pid: 415,
                ppid: 1,
                uid: 88,
                cpuPercent: 55.0,
                energyImpact: 55.0,
                rssBytes: 300 * 1024 * 1024,
                elapsedText: "10:00",
                name: "WindowServer",
                executablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer",
                isOwnedByCurrentUser: false,
                sustainedHighCPUSeconds: 0
            ),
            children: [],
            totalCPUPercent: 55.0,
            totalEnergyImpact: 55.0,
            totalRSSBytes: 300 * 1024 * 1024,
            totalProcessCount: 1,
            ancestorNames: []
        )

        let edge = ProcessNode(
            entry: ProcessEntry(
                pid: 2675,
                ppid: 1,
                uid: 501,
                cpuPercent: 12.0,
                energyImpact: 12.0,
                rssBytes: 280 * 1024 * 1024,
                elapsedText: "05:00",
                name: "Microsoft Edge",
                executablePath: "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
                appGroupName: "Microsoft Edge",
                isOwnedByCurrentUser: true,
                sustainedHighCPUSeconds: 0
            ),
            children: [],
            totalCPUPercent: 47.0,
            totalEnergyImpact: 48.5,
            totalRSSBytes: 900 * 1024 * 1024,
            totalProcessCount: 6,
            ancestorNames: []
        )

        let antigravity = ProcessNode(
            entry: ProcessEntry(
                pid: 1781,
                ppid: 1,
                uid: 501,
                cpuPercent: 26.0,
                energyImpact: 27.4,
                rssBytes: 500 * 1024 * 1024,
                elapsedText: "05:00",
                name: "Antigravity",
                executablePath: "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
                appGroupName: "Antigravity",
                isOwnedByCurrentUser: true,
                sustainedHighCPUSeconds: 0
            ),
            children: [],
            totalCPUPercent: 26.0,
            totalEnergyImpact: 27.4,
            totalRSSBytes: 500 * 1024 * 1024,
            totalProcessCount: 4,
            ancestorNames: []
        )

        let idleMusic = ProcessNode(
            entry: ProcessEntry(
                pid: 14106,
                ppid: 1,
                uid: 501,
                cpuPercent: 2.7,
                energyImpact: 3.1,
                rssBytes: 350 * 1024 * 1024,
                elapsedText: "05:00",
                name: "QQMusic",
                executablePath: "/Applications/QQMusic.app/Contents/MacOS/QQMusic",
                appGroupName: "QQMusic",
                isOwnedByCurrentUser: true,
                sustainedHighCPUSeconds: 0
            ),
            children: [],
            totalCPUPercent: 2.7,
            totalEnergyImpact: 3.1,
            totalRSSBytes: 350 * 1024 * 1024,
            totalProcessCount: 2,
            ancestorNames: []
        )

        let roots = [windowServer, edge, antigravity, idleMusic]
        let regularPIDs: Set<Int32> = [2675, 1781, 14106]

        // Default: excludes WindowServer, excludes idleMusic (< 20), returns BOTH Edge and Antigravity sorted descending.
        let defaultList = HighEnergyAppEvaluator.evaluate(
            roots: roots,
            regularAppPIDs: regularPIDs,
            threshold: HighEnergyThreshold.medium.impactThreshold,
            includeSystemServices: false
        )
        XCTAssertEqual(defaultList.map(\.pid), [2675, 1781])
        XCTAssertTrue(defaultList.allSatisfy { !$0.isSystemService })

        // Including system services surfaces WindowServer first with isSystemService == true.
        let withSystem = HighEnergyAppEvaluator.evaluate(
            roots: roots,
            regularAppPIDs: regularPIDs,
            threshold: HighEnergyThreshold.medium.impactThreshold,
            includeSystemServices: true
        )
        XCTAssertEqual(withSystem.map(\.pid), [415, 2675, 1781])
        XCTAssertTrue(withSystem[0].isSystemService)
        XCTAssertFalse(withSystem[1].isSystemService)

        // When no app exceeds threshold, returns empty instead of falsely labeling #1.
        let noneAbove = HighEnergyAppEvaluator.evaluate(
            roots: roots,
            regularAppPIDs: regularPIDs,
            threshold: 60.0,
            includeSystemServices: true
        )
        XCTAssertTrue(noneAbove.isEmpty)
    }

    func testUserPreferencesDecodesLegacyJSONWithoutNewKeys() throws {
        let legacyJSON = #"{"showMenuBarBattery":true,"chargeLimitPercent":85}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertTrue(decoded.showMenuBarBattery)
        XCTAssertEqual(decoded.chargeLimitPercent, 85)
        XCTAssertEqual(decoded.highEnergyThreshold, .medium)
        XCTAssertFalse(decoded.includeSystemInHighEnergy)
    }

    func testHardwareProbePlannerMinimalDomainsPerScenario() {
        let basePrefs = UserPreferences()

        // 1. Default closed CPU/RAM-only: zero SMC and zero SmartBattery probes even when batteryPresence is unknown.
        let closedDefault = HardwareProbePlanner.plan(
            isPopoverOpen: false,
            showSettings: false,
            selectedTab: .overview,
            prefs: basePrefs,
            batteryPresence: .unknown,
            isTopUpActive: false,
            isDischargeActive: false,
            hasManualFans: false,
            hasActiveBatteryOverride: false
        )
        XCTAssertFalse(closedDefault.requiresAnyHardwareProbe)
        XCTAssertEqual(closedDefault.smcOptions, [])
        XCTAssertFalse(closedDefault.readSmartBattery)

        for (keepAwake, backgroundHints) in [(true, false), (false, true)] {
            let plan = HardwareProbePlanner.plan(
                isPopoverOpen: false, showSettings: false, selectedTab: .overview, prefs: basePrefs,
                batteryPresence: .present, isTopUpActive: false, isDischargeActive: false,
                hasManualFans: false, hasActiveBatteryOverride: false,
                isKeepAwakeActive: keepAwake, needsBackgroundBatteryHints: backgroundHints
            )
            XCTAssertTrue(plan.readSmartBattery)
            XCTAssertFalse(plan.smcOptions.contains(.batteryControl))
            XCTAssertTrue(plan.smcOptions.isEmpty)
        }

        // 2. Closed RPM-only menu bar: only `.fans` (no temp, power, battery, or fan target keys).
        var rpmPrefs = basePrefs
        rpmPrefs.showMenuBarFanRPM = true
        let closedRPM = HardwareProbePlanner.plan(
            isPopoverOpen: false,
            showSettings: false,
            selectedTab: .overview,
            prefs: rpmPrefs,
            batteryPresence: .present,
            isTopUpActive: false,
            isDischargeActive: false,
            hasManualFans: false,
            hasActiveBatteryOverride: false
        )
        XCTAssertEqual(closedRPM.smcOptions, [.fans])
        XCTAssertFalse(closedRPM.readSmartBattery)

        // 3. Closed battery-only menu bar: SmartBattery + batteryControl only (no SoC temp, fans, or watts).
        var batPrefs = basePrefs
        batPrefs.showMenuBarBattery = true
        let closedBat = HardwareProbePlanner.plan(
            isPopoverOpen: false,
            showSettings: false,
            selectedTab: .overview,
            prefs: batPrefs,
            batteryPresence: .present,
            isTopUpActive: false,
            isDischargeActive: false,
            hasManualFans: false,
            hasActiveBatteryOverride: false
        )
        XCTAssertEqual(closedBat.smcOptions, [.batteryControl])
        XCTAssertTrue(closedBat.readSmartBattery)

        // 4. Desktop Mac with no battery (`batteryPresence == .absent`): never probes battery even when open on Battery tab.
        let desktopBatTab = HardwareProbePlanner.plan(
            isPopoverOpen: true,
            showSettings: false,
            selectedTab: .battery,
            prefs: batPrefs,
            batteryPresence: .absent,
            isTopUpActive: false,
            isDischargeActive: false,
            hasManualFans: false,
            hasActiveBatteryOverride: false
        )
        XCTAssertFalse(desktopBatTab.readSmartBattery)
        XCTAssertFalse(desktopBatTab.smcOptions.contains(.batteryControl))
        XCTAssertFalse(desktopBatTab.smcOptions.contains(.batteryTempAndPower))

        // 5. Open Fans tab: probes socTemp + fans + fanTargets, skips battery.
        let openFans = HardwareProbePlanner.plan(
            isPopoverOpen: true,
            showSettings: false,
            selectedTab: .fans,
            prefs: basePrefs,
            batteryPresence: .present,
            isTopUpActive: false,
            isDischargeActive: false,
            hasManualFans: false,
            hasActiveBatteryOverride: false
        )
        XCTAssertEqual(openFans.smcOptions, [.socTemp, .fans, .fanTargets])
        XCTAssertFalse(openFans.readSmartBattery)

        // 6. Open Settings overlay: suppresses tab-driven hardware probes.
        let openSettings = HardwareProbePlanner.plan(
            isPopoverOpen: true,
            showSettings: true,
            selectedTab: .overview,
            prefs: basePrefs,
            batteryPresence: .present,
            isTopUpActive: false,
            isDischargeActive: false,
            hasManualFans: false,
            hasActiveBatteryOverride: false
        )
        XCTAssertFalse(openSettings.requiresAnyHardwareProbe)
        XCTAssertFalse(openSettings.useLightweightClosedVitals)
        XCTAssertTrue(closedDefault.useLightweightClosedVitals)

        // 7. Open non-hardware tab (Processes) must NOT enable lightweightClosedMode even though no SMC/battery probes run.
        let openProcesses = HardwareProbePlanner.plan(
            isPopoverOpen: true,
            showSettings: false,
            selectedTab: .processes,
            prefs: basePrefs,
            batteryPresence: .present,
            isTopUpActive: false,
            isDischargeActive: false,
            hasManualFans: false,
            hasActiveBatteryOverride: false
        )
        XCTAssertFalse(openProcesses.requiresAnyHardwareProbe)
        XCTAssertFalse(openProcesses.useLightweightClosedVitals)
    }

    func testHardwareProbePlanCoverageIncludesRequiredDomainsAndFullVitals() {
        let fullFansPlan = HardwareProbePlan(smcOptions: [.socTemp, .fans, .fanTargets], readSmartBattery: true)
        let overviewPlan = HardwareProbePlan(smcOptions: [.socTemp, .fans], readSmartBattery: false)
        let lightweightPlan = HardwareProbePlan(
            smcOptions: [.socTemp, .fans, .fanTargets], readSmartBattery: true, useLightweightClosedVitals: true
        )

        XCTAssertTrue(fullFansPlan.covers(overviewPlan))
        XCTAssertTrue(overviewPlan.covers(overviewPlan))
        XCTAssertFalse(overviewPlan.covers(HardwareProbePlan(smcOptions: [.socTemp, .fans, .fanTargets], readSmartBattery: false)))
        XCTAssertFalse(overviewPlan.covers(HardwareProbePlan(smcOptions: [.socTemp, .fans], readSmartBattery: true)))
        XCTAssertFalse(overviewPlan.covers(fullFansPlan))
        XCTAssertFalse(lightweightPlan.covers(overviewPlan))
    }

    func testBatteryPresenceTrackerRecoversFromTransientFailures() {
        let sample = makeTelemetry(chargePercent: 82)

        // 1. Transient error on initial unknown state must NOT latch absent; next valid read succeeds.
        var tracker = BatteryPresenceTracker()
        let firstErr = tracker.record(.transientError, previousTelemetry: nil)
        XCTAssertEqual(tracker.presence, .unknown)
        XCTAssertNil(firstErr.telemetry)
        XCTAssertFalse(firstErr.shouldPublish)
        XCTAssertFalse(firstErr.isFreshPresent)

        let recovered = tracker.record(.present(sample), previousTelemetry: firstErr.telemetry)
        XCTAssertEqual(tracker.presence, .present)
        XCTAssertEqual(recovered.telemetry, sample)
        XCTAssertTrue(recovered.shouldPublish)
        XCTAssertTrue(recovered.isFreshPresent)

        // 2. Transient error while already present preserves presence and cached telemetry.
        let midErr = tracker.record(.transientError, previousTelemetry: sample)
        XCTAssertEqual(tracker.presence, .present)
        XCTAssertEqual(midErr.telemetry, sample)
        XCTAssertFalse(midErr.shouldPublish)
        XCTAssertFalse(midErr.isFreshPresent)

        // 3. Single or double absent glitches on a known battery preserve state; 3 consecutive absent reads transition to absent.
        let glitch1 = tracker.record(.absent, previousTelemetry: sample)
        XCTAssertEqual(tracker.presence, .present)
        XCTAssertEqual(glitch1.telemetry, sample)
        let glitch2 = tracker.record(.absent, previousTelemetry: sample)
        XCTAssertEqual(tracker.presence, .present)
        XCTAssertEqual(glitch2.telemetry, sample)
        let confirmedAbsent = tracker.record(.absent, previousTelemetry: sample)
        XCTAssertEqual(tracker.presence, .absent)
        XCTAssertNil(confirmedAbsent.telemetry)
        XCTAssertTrue(confirmedAbsent.shouldPublish)

        // 4. Manual refresh resets latched absent back to unknown for re-probing.
        tracker.resetForManualRefresh()
        XCTAssertEqual(tracker.presence, .unknown)

        // 5. Desktop Mac from unknown latches absent after consecutive confirmation threshold.
        var desktop = BatteryPresenceTracker()
        let d1 = desktop.record(.absent, previousTelemetry: nil)
        XCTAssertEqual(desktop.presence, .unknown)
        XCTAssertNil(d1.telemetry)
        let d2 = desktop.record(.absent, previousTelemetry: nil)
        XCTAssertEqual(desktop.presence, .absent)
        XCTAssertNil(d2.telemetry)
    }

    func testBatteryMonitorParseTelemetryResultDistinguishesAbsentVsTransient() {
        let zeroThermal = SMCThermalPowerSnapshot(socPeakTempC: nil, batteryTempC: nil, systemPowerW: nil, adapterPowerW: nil, batteryPowerW: nil)
        let zeroControl = SMCBatteryControlState(chargingInhibited: false, dischargeActive: false, supportsChargeControl: false, supportsDischargeControl: false)

        // Missing BatteryInstalled key is treated as incomplete/transient, not permanent absence.
        XCTAssertEqual(BatteryMonitor.parseTelemetryResult(from: [:]), .transientError)

        // Explicit BatteryInstalled = false means definitively absent.
        XCTAssertEqual(BatteryMonitor.parseTelemetryResult(from: ["BatteryInstalled": false]), .absent)

        // Valid dictionary produces .present with parsed fields.
        let valid = BatteryMonitor.parseTelemetryResult(
            from: [
                "BatteryInstalled": true,
                "CurrentCapacity": 77,
                "ExternalConnected": true,
                "IsCharging": false,
                "FullyCharged": false,
                "CycleCount": 42,
            ],
            preloadedThermalPower: zeroThermal,
            preloadedControlState: zeroControl
        )
        if case .present(let telemetry) = valid {
            XCTAssertEqual(telemetry.chargePercent, 77)
            XCTAssertEqual(telemetry.cycleCount, 42)
            XCTAssertTrue(telemetry.isExternalConnected)
        } else {
            XCTFail("Expected .present battery telemetry, got \(valid)")
        }
    }
    func testMalformedBatteryCapacityPreservesSnapshotAndSkipsChargingPolicy() {
        let malformed: [Any?] = [
            nil, "80", 55.5, 55.0, 0.0, 1.0, 100.0, Float(55), true, false, NSNull(), -1, 101,
            NSNumber(value: true), NSNumber(value: false), NSNumber(value: 55.0), NSNumber(value: 55.5),
            NSNumber(value: 0.0), NSNumber(value: 1.0), NSNumber(value: 100.0)
        ]
        let previous = makeTelemetry(chargePercent: 85, isChargingInhibitedSMC: true)
        XCTAssertEqual(batteryDecision(makeTelemetry(chargePercent: 0, isChargingInhibitedSMC: true)), .allowCharging)
        let zeroThermal = SMCThermalPowerSnapshot(socPeakTempC: nil, batteryTempC: nil, systemPowerW: nil, adapterPowerW: nil, batteryPowerW: nil)
        let control = SMCBatteryControlState(chargingInhibited: true, dischargeActive: false, supportsChargeControl: true, supportsDischargeControl: true)
        for rawCapacity in malformed {
            var properties: [String: Any] = ["BatteryInstalled": true, "ExternalConnected": true]
            properties["CurrentCapacity"] = rawCapacity
            let result = BatteryMonitor.parseTelemetryResult(from: properties, preloadedThermalPower: zeroThermal, preloadedControlState: control)
            XCTAssertEqual(result, .transientError, "Rejected capacity: \(String(describing: rawCapacity))")
            for cached in [nil, previous] {
                var tracker = BatteryPresenceTracker(initialPresence: cached == nil ? .unknown : .present)
                let resolution = tracker.record(result, previousTelemetry: cached)
                XCTAssertEqual(resolution.telemetry, cached)
                XCTAssertFalse(resolution.shouldPublish)
                XCTAssertFalse(resolution.isFreshPresent)
                // Match AppState's fresh-only enforcement boundary, including an initial read with no cached snapshot.
                var actions: [BatteryChargeController.Action] = []
                if resolution.isFreshPresent, let telemetry = resolution.telemetry {
                    actions.append(batteryDecision(telemetry))
                }
                XCTAssertTrue(actions.isEmpty)
            }
            XCTAssertEqual(batteryDecision(previous), .none)
        }
    }
    func testBatteryCapacityAcceptsIntegerPercentageEdgesWithoutUsingRawMah() {
        let zeroThermal = SMCThermalPowerSnapshot(socPeakTempC: nil, batteryTempC: nil, systemPowerW: nil, adapterPowerW: nil, batteryPowerW: nil)
        let control = SMCBatteryControlState(chargingInhibited: true, dischargeActive: false, supportsChargeControl: true, supportsDischargeControl: true)
        for rawCapacity in [0, 100, NSNumber(value: 0), NSNumber(value: 1), NSNumber(value: 80), NSNumber(value: 100)] as [Any] {
            let result = BatteryMonitor.parseTelemetryResult(
                from: ["BatteryInstalled": true, "CurrentCapacity": rawCapacity, "AppleRawCurrentCapacity": 5400, "MaxCapacity": 100],
                preloadedThermalPower: zeroThermal, preloadedControlState: control
            )
            guard case .present(let telemetry) = result else {
                XCTFail("Expected valid percentage: \(rawCapacity)")
                continue
            }
            XCTAssertEqual(telemetry.chargePercent, rawCapacity as? Int)
            XCTAssertEqual(telemetry.rawCurrentCapacityMah, 5400)
        }
    }
    func testSelectiveSMCSnapshotRespectsEmptyAndFanOnlyOptions() {
        let client = SMCClient()
        let empty = client.readSelectiveSnapshot(options: [])
        XCTAssertNil(empty.thermalPower.socPeakTempC)
        XCTAssertNil(empty.thermalPower.systemPowerW)
        XCTAssertNil(empty.batteryControl)
        XCTAssertNil(empty.fans)

        let fanOnly = client.readSelectiveSnapshot(options: [.fans])
        XCTAssertNil(fanOnly.thermalPower.socPeakTempC)
        XCTAssertNil(fanOnly.thermalPower.systemPowerW)
        XCTAssertNil(fanOnly.batteryControl)
    }

    func testMergeSelectiveThermalPowerPreservesPowerFlowAcrossClosedTicks() {
        let prevVitals = SystemVitals(
            timestamp: Date(),
            cpuTotalPercent: 12,
            cpuUserPercent: 8,
            cpuSystemPercent: 4,
            load1: 1.5,
            load5: 1.4,
            load15: 1.3,
            logicalCores: 10,
            memoryTotalBytes: 16_000_000_000,
            memoryUsedBytes: 8_000_000_000,
            memoryAppBytes: 4_000_000_000,
            memoryWiredBytes: 2_000_000_000,
            memoryCompressedBytes: 500_000_000,
            memoryCachedBytes: 1_500_000_000,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            memoryPressure: .normal,
            diskTotalBytes: 500_000_000_000,
            diskFreeBytes: 100_000_000_000,
            diskImportantFreeBytes: 120_000_000_000,
            diskMountPath: "/",
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            netRxBytesPerSec: 0,
            netTxBytesPerSec: 0,
            uptimeSeconds: 3600,
            socPeakTempC: 48.0,
            systemPowerW: 16.5,
            gpuUtilizationPercent: nil
        )
        let prevBattery = BatteryTelemetry(
            isPresent: true,
            chargePercent: 80,
            isExternalConnected: true,
            isCharging: false,
            isFullyCharged: false,
            timeRemainingMinutes: nil,
            designCapacityMah: 5000,
            rawMaxCapacityMah: 4800,
            nominalMaxCapacityMah: 4800,
            rawCurrentCapacityMah: 3840,
            cycleCount: 30,
            batteryTempC: 31.2,
            batteryAmperageMa: 0,
            batteryVoltageMv: 12400,
            batteryPowerW: 0.0,
            systemPowerW: 16.5,
            adapterPowerW: 64.0,
            adapterWatts: 96,
            adapterVoltageMv: nil,
            adapterAmperageMa: nil,
            adapterName: nil,
            adapterManufacturer: nil,
            adapterSerial: nil,
            batterySerial: nil,
            isLowPowerModeEnabled: false,
            isChargingInhibitedSMC: true,
            isAdapterInhibitedSMC: false,
            supportsChargeControl: true,
            supportsDischargeControl: true
        )

        // Closed-mode tick only requests `.batteryControl`, returning nil thermal/power fields.
        let closedSampled = SMCThermalPowerSnapshot(
            socPeakTempC: nil,
            batteryTempC: nil,
            systemPowerW: nil,
            adapterPowerW: nil,
            batteryPowerW: nil
        )
        let mergedClosed = BatteryMonitor.mergeSelectiveThermalPower(
            sampled: closedSampled,
            options: [.batteryControl],
            previousVitals: prevVitals,
            previousBattery: prevBattery
        )
        XCTAssertEqual(mergedClosed.socPeakTempC, 48.0)
        XCTAssertEqual(mergedClosed.batteryTempC, 31.2)
        XCTAssertEqual(mergedClosed.systemPowerW, 16.5)
        XCTAssertEqual(mergedClosed.adapterPowerW, 64.0)
        XCTAssertEqual(mergedClosed.batteryPowerW, 0.0)

        let control = SMCBatteryControlState(
            chargingInhibited: true,
            dischargeActive: false,
            supportsChargeControl: true,
            supportsDischargeControl: true
        )
        let parsedClosed = BatteryMonitor.parseTelemetryResult(
            from: [
                "BatteryInstalled": true,
                "CurrentCapacity": 80,
                "ExternalConnected": true,
                "IsCharging": false,
                "FullyCharged": false,
                "CycleCount": 30,
            ],
            preloadedThermalPower: mergedClosed,
            preloadedControlState: control
        )
        guard case .present(let preservedTelemetry) = parsedClosed else {
            return XCTFail("Expected .present battery telemetry")
        }
        XCTAssertEqual(preservedTelemetry.adapterPowerW, 64.0)
        XCTAssertEqual(preservedTelemetry.systemPowerW, 16.5)
        XCTAssertEqual(preservedTelemetry.batteryTempC, 31.2)

        // Open-mode tick requesting `.batteryTempAndPower` overwrites with fresh values (including nil on unplug).
        let openSampled = SMCThermalPowerSnapshot(
            socPeakTempC: nil,
            batteryTempC: 30.4,
            systemPowerW: 11.2,
            adapterPowerW: nil,
            batteryPowerW: -11.2
        )
        let mergedOpen = BatteryMonitor.mergeSelectiveThermalPower(
            sampled: openSampled,
            options: [.batteryTempAndPower, .batteryControl],
            previousVitals: prevVitals,
            previousBattery: prevBattery
        )
        XCTAssertEqual(mergedOpen.socPeakTempC, 48.0)
        XCTAssertEqual(mergedOpen.batteryTempC, 30.4)
        XCTAssertEqual(mergedOpen.systemPowerW, 11.2)
        XCTAssertNil(mergedOpen.adapterPowerW)
        XCTAssertEqual(mergedOpen.batteryPowerW, -11.2)
    }
}
