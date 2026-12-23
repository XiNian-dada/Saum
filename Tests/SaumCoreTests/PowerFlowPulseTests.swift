import XCTest
@testable import SaumCore

final class PowerFlowPulseTests: XCTestCase {
    func testMissingOrNegligiblePowerStopsOnlyItsBranch() {
        let watts: [Double?] = [nil, .nan, .infinity, -1, 0, 0.49, 0.5, 15]
        XCTAssertEqual(watts.map { PowerFlowPulse(watts: $0).duration != nil }, [false, false, false, false, false, false, true, true])
    }

    func testSpeedBucketsAndLimit() throws {
        let slow = try XCTUnwrap(PowerFlowPulse(watts: 10).duration)
        XCTAssertEqual(slow, 1.2, accuracy: 0.0001)
        XCTAssertEqual(PowerFlowPulse(watts: 10.1).duration, slow)
        XCTAssertEqual(try XCTUnwrap(PowerFlowPulse(watts: 200).duration), 0.6, accuracy: 0.0001)
    }

    func testSpeedChangePreservesVisibleDashPositionAcrossCycles() {
        XCTAssertEqual(PowerFlowPulse.startingPhase(presentation: nil), 38)
        XCTAssertEqual(PowerFlowPulse.startingPhase(presentation: .nan), 38)
        for phase in [12.5, -25.5, -63.5, 50.5] {
            XCTAssertEqual(PowerFlowPulse.startingPhase(presentation: phase), 12.5)
        }
    }
}
