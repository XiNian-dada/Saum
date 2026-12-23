import XCTest
@testable import SaumCore

final class ManualHardwareChangeConfirmationTests: XCTestCase {
    func testCancelledHardwareChangePerformsNoOperation() {
        var operationCount = 0

        ManualHardwareChange.chargeLimit(enabled: true).performIfConfirmed(false) { _ in
            operationCount += 1
        }

        XCTAssertEqual(operationCount, 0)
    }

    func testConfirmedHardwareChangePerformsOneOperation() {
        var operationCount = 0

        ManualHardwareChange.chargeLimit(enabled: true).performIfConfirmed(true) { _ in
            operationCount += 1
        }

        XCTAssertEqual(operationCount, 1)
    }

    func testProfileHardwareDeltaIgnoresInactiveControlSettings() {
        var preferences = UserPreferences()
        preferences.chargeLimitPercent = 90
        preferences.fanCurveHighPercent = 95

        XCTAssertFalse(SystemProfilePlanner.changesHardware(for: .travel, from: preferences))
        XCTAssertTrue(SystemProfilePlanner.changesHardware(for: .balanced, from: preferences))
    }
}
