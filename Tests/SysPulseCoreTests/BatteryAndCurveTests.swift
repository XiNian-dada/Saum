import XCTest
@testable import SysPulseCore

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

    func testBatteryChargeControllerLimitAndHysteresis() {
        // Disabled limit returns .none
        let t85 = makeTelemetry(chargePercent: 85)
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: t85,
                limitEnabled: false,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: false,
                isDischargeActive: false
            ),
            .none
        )

        // Above limit & not inhibited -> pauseCharging
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: t85,
                limitEnabled: true,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: false,
                isDischargeActive: false
            ),
            .pauseCharging
        )

        // Between limit and hysteresis (79% with limit 80, hyst 2 -> resume <= 78) stays paused
        let t79Paused = makeTelemetry(chargePercent: 79, isChargingInhibitedSMC: true)
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: t79Paused,
                limitEnabled: true,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: false,
                isDischargeActive: false
            ),
            .none
        )

        // At or below hysteresis (78%) while inhibited -> allowCharging
        let t78Paused = makeTelemetry(chargePercent: 78, isChargingInhibitedSMC: true)
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: t78Paused,
                limitEnabled: true,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: false,
                isDischargeActive: false
            ),
            .allowCharging
        )
    }

    func testBatteryTopUpAndDischargeSafetyGuards() {
        // TopUp active at 90% while inhibited -> allowCharging
        let t90Paused = makeTelemetry(chargePercent: 90, isChargingInhibitedSMC: true)
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: t90Paused,
                limitEnabled: true,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: true,
                isDischargeActive: false
            ),
            .allowCharging
        )

        // TopUp reaches 100% -> completeTopUp
        let t100 = makeTelemetry(chargePercent: 100, isFullyCharged: true)
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: t100,
                limitEnabled: true,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: true,
                isDischargeActive: false
            ),
            .completeTopUp
        )

        // Discharge drops to 15% floor -> auto completeDischarge (allowCharging = true since 15 < 80)
        let t15 = makeTelemetry(chargePercent: 15, isAdapterInhibitedSMC: true)
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: t15,
                limitEnabled: true,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: false,
                isDischargeActive: true
            ),
            .completeDischarge(allowCharging: true)
        )

        // Discharge unplugged -> auto completeDischarge
        let tUnplugged = makeTelemetry(chargePercent: 90, isExternalConnected: false, isAdapterInhibitedSMC: true)
        XCTAssertEqual(
            BatteryChargeController.decide(
                telemetry: tUnplugged,
                limitEnabled: true,
                limitPercent: 80,
                hysteresis: 2,
                isTopUpActive: false,
                isDischargeActive: true
            ),
            .completeDischarge(allowCharging: false)
        )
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
}
