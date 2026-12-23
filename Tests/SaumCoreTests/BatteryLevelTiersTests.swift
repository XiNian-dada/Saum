import XCTest
@testable import SaumCore

final class BatteryLevelTiersTests: XCTestCase {
    func testPanelColorsDistinguishNormalPowerFromChargingAndLowBattery() {
        XCTAssertNil(BatteryPowerStatus.onBattery.indicatorLevel(percent: 81))
        XCTAssertNil(BatteryPowerStatus.onAC.indicatorLevel(percent: 81))
        XCTAssertNil(BatteryPowerStatus.atLimit.indicatorLevel(percent: 80))
        XCTAssertEqual(BatteryPowerStatus.inhibited.indicatorLevel(percent: 60), .warning)
        XCTAssertEqual(BatteryPowerStatus.charging.indicatorLevel(percent: 5), .healthy)
        XCTAssertEqual(BatteryPowerStatus.toppingUp.indicatorLevel(percent: 80), .healthy)
        XCTAssertEqual(BatteryPowerStatus.onBattery.indicatorLevel(percent: 20), .warning)
        XCTAssertEqual(BatteryPowerStatus.discharging.indicatorLevel(percent: 10), .critical)
    }

    func testTierBoundaries() {
        XCTAssertEqual(HealthLevel.battery(percent: 0), .critical)
        XCTAssertEqual(HealthLevel.battery(percent: 10), .critical)
        XCTAssertEqual(HealthLevel.battery(percent: 11), .warning)
        XCTAssertEqual(HealthLevel.battery(percent: 20), .warning)
        XCTAssertEqual(HealthLevel.battery(percent: 21), .healthy)
        XCTAssertEqual(HealthLevel.battery(percent: 100), .healthy)
    }

    func testChargingIsNeverFlagged() {
        XCTAssertEqual(HealthLevel.battery(percent: 5, isCharging: true), .healthy)
        XCTAssertEqual(HealthLevel.battery(percent: 15, isCharging: true), .healthy)
    }
}
