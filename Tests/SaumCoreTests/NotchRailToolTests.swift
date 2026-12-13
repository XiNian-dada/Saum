import Foundation
import XCTest
import SaumCore

final class NotchRailToolTests: XCTestCase {
    func testExistingPreferencesReceiveThreeDefaultTools() throws {
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(prefs.notchPinnedTools, [.screenshot, .shelf, .timer])
    }

    func testPinnedOrderSurvivesRoundTripAndDropsDuplicatesAndExtras() throws {
        var prefs = UserPreferences()
        prefs.notchPinnedTools = [.timer, .mirror, .timer, .keepAwake, .shelf, .cleaning]
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: data)
        XCTAssertEqual(decoded.notchPinnedTools, [.timer, .mirror, .keepAwake, .shelf])
        XCTAssertEqual(NotchRailTool.normalized([.shelf, .shelf]), [.shelf, .screenshot, .timer])
    }
}
