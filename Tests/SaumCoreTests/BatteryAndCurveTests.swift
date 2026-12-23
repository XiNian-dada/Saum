import XCTest
@testable import SaumCore
final class BatteryAndCurveTests: XCTestCase {
    func makeTelemetry(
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
    func testBatteryPowerStatusUsesTheSupplyAndCurrentLimit() {
        var prefs = UserPreferences()
        prefs.chargeLimitEnabled = true
        prefs.chargeLimitPercent = 80
        prefs.chargeHysteresisPercent = 2
        func status(_ percent: Int, pluggedIn: Bool = true, topUp: Bool = false) -> BatteryPowerStatus {
            let sample = makeTelemetry(chargePercent: percent, isExternalConnected: pluggedIn, isChargingInhibitedSMC: true)
            return BatteryPowerStatus(telemetry: sample, preferences: prefs, isTopUpActive: topUp, isDischargeActive: false)
        }
        XCTAssertEqual(status(81, pluggedIn: false), .onBattery)
        XCTAssertEqual(status(79), .atLimit)
        XCTAssertEqual(status(78), .inhibited)
        XCTAssertEqual(status(80, topUp: true), .toppingUp)
        prefs.chargeLimitEnabled = false
        XCTAssertEqual(status(81), .inhibited)
    }

    func batteryDecision(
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



    func testUserPreferencesDecodesLegacyJSONWithoutNewKeys() throws {
        let legacyJSON = #"{"showMenuBarBattery":true,"chargeLimitPercent":85}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertTrue(decoded.showMenuBarBattery)
        XCTAssertEqual(decoded.chargeLimitPercent, 85)
        XCTAssertEqual(decoded.highEnergyThreshold, .medium)
        XCTAssertFalse(decoded.includeSystemInHighEnergy)
    }













}
