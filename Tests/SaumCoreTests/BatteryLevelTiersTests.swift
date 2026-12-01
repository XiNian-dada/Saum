import XCTest
@testable import SaumCore

final class BatteryLevelTiersTests: XCTestCase {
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
