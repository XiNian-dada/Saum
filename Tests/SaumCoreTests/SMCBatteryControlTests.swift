import XCTest
@testable import SaumSMC

final class SMCBatteryControlTests: XCTestCase {
    func testParsesSupportedControlFlags() throws {
        let state = try SMCClient.parseBatteryControlState(chargingBytes: [0, 0, 0, 1], dischargeBytes: [8])
        XCTAssertTrue(state.chargingInhibited)
        XCTAssertTrue(state.dischargeActive)
        XCTAssertTrue(state.supportsChargeControl)
        XCTAssertTrue(state.supportsDischargeControl)
    }

    func testMissingControlKeysMeanUnsupportedButMalformedValuesFail() throws {
        let unsupported = try SMCClient.parseBatteryControlState(chargingBytes: nil, dischargeBytes: nil)
        XCTAssertFalse(unsupported.chargingInhibited)
        XCTAssertFalse(unsupported.dischargeActive)
        XCTAssertFalse(unsupported.supportsChargeControl)
        XCTAssertFalse(unsupported.supportsDischargeControl)

        XCTAssertThrowsError(try SMCClient.parseBatteryControlState(chargingBytes: [], dischargeBytes: nil))
        XCTAssertThrowsError(try SMCClient.parseBatteryControlState(chargingBytes: nil, dischargeBytes: []))
    }
}
