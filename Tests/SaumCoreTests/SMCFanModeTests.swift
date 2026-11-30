import XCTest
@testable import SaumSMC

final class SMCFanModeTests: XCTestCase {
    func testParsesKnownFanModes() throws {
        XCTAssertEqual(try SMCClient.parseFanMode([0], fanIndex: 0), .auto)
        XCTAssertEqual(try SMCClient.parseFanMode([1], fanIndex: 1), .manual)
    }

    func testRejectsMissingOrUnknownFanModeInsteadOfAssumingAutomatic() {
        XCTAssertThrowsError(try SMCClient.parseFanMode([], fanIndex: 0))
        XCTAssertThrowsError(try SMCClient.parseFanMode([2], fanIndex: 1))
    }
}
