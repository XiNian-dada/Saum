import XCTest
@testable import SaumCore

final class NotchPowerLayoutTests: XCTestCase {
    func testBothWingsFitInsideTheSideWalls() {
        for clearance in [62, 65, 72, 120] as [CGFloat] {
            let layout = NotchPowerLayout(hasNotch: true, notchWidth: 184, notchHeight: 32, sideClearance: clearance, earRadius: 8)
            XCTAssertEqual(layout.width, 184 + 2 * (8 + layout.wing))
            XCTAssertLessThanOrEqual(layout.wing + 8, clearance)
            XCTAssertGreaterThanOrEqual(layout.wing, 54)
            XCTAssertLessThanOrEqual(layout.wing, 64)
            XCTAssertEqual(layout.height, 60)
        }
    }

    func testTightMenuBarMovesBothReadingsBelowTheCamera() {
        for clearance in [0, 61] as [CGFloat] {
            let layout = NotchPowerLayout(hasNotch: true, notchWidth: 184, notchHeight: 32, sideClearance: clearance, earRadius: 8)
            XCTAssertEqual(layout.wing, 0)
            XCTAssertEqual(layout.width, 200)
            XCTAssertEqual(layout.height, 82)
        }
    }

    func testExternalDisplayUsesOneRowWithoutAPhantomCutout() {
        let layout = NotchPowerLayout(hasNotch: false, notchWidth: 136, notchHeight: 28, sideClearance: 100, earRadius: 8)
        XCTAssertEqual(layout.cutoutHeight, 0)
        XCTAssertEqual(layout.width, 220)
        XCTAssertEqual(layout.height, 38)
    }
}
