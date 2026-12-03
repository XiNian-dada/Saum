import XCTest
@testable import SaumSMC

final class SMCFanModeTests: XCTestCase {
    func testParsesKnownFanModes() throws {
        XCTAssertEqual(try SMCClient.parseFanMode([0], fanIndex: 0), .auto)
        XCTAssertEqual(try SMCClient.parseFanMode([3], fanIndex: 0), .auto)
        XCTAssertEqual(try SMCClient.parseFanMode([1], fanIndex: 1), .manual)
    }

    func testAutomaticFanModeBytesHelper() {
        XCTAssertTrue(SMCClient.isAutomaticFanModeBytes([0]))
        XCTAssertTrue(SMCClient.isAutomaticFanModeBytes([3]))
        XCTAssertFalse(SMCClient.isAutomaticFanModeBytes([]))
        XCTAssertFalse(SMCClient.isAutomaticFanModeBytes([1]))
        XCTAssertFalse(SMCClient.isAutomaticFanModeBytes([2]))
        XCTAssertFalse(SMCClient.isAutomaticFanModeBytes([0, 0]))
        XCTAssertFalse(SMCClient.isAutomaticFanModeBytes([3, 0]))
    }

    func testRejectsMissingOrUnknownFanModeInsteadOfAssumingAutomatic() {
        XCTAssertThrowsError(try SMCClient.parseFanMode([], fanIndex: 0))
        XCTAssertThrowsError(try SMCClient.parseFanMode([2], fanIndex: 1))
        XCTAssertThrowsError(try SMCClient.parseFanMode([4], fanIndex: 0))
        XCTAssertThrowsError(try SMCClient.parseFanMode([255], fanIndex: 1))
        XCTAssertThrowsError(try SMCClient.parseFanMode([0, 0], fanIndex: 0))
        XCTAssertThrowsError(try SMCClient.parseFanMode([3, 0], fanIndex: 1))
    }
}
