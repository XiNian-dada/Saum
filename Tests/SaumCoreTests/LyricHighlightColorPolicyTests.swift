import XCTest
@testable import SaumCore

final class LyricHighlightColorPolicyTests: XCTestCase {
    func testAccentSelectionRequiresOpaqueHighContrastColor() {
        XCTAssertTrue(LyricHighlightColorPolicy.shouldUseAccent(red: 0.95, green: 0.58, blue: 0.18))
        XCTAssertFalse(LyricHighlightColorPolicy.shouldUseAccent(red: 0.18, green: 0.06, blue: 0.10))
        XCTAssertFalse(LyricHighlightColorPolicy.shouldUseAccent(red: 0.95, green: 0.58, blue: 0.18, alpha: 0.5))
        XCTAssertFalse(LyricHighlightColorPolicy.shouldUseAccent(red: .nan, green: 0, blue: 0))
        XCTAssertFalse(LyricHighlightColorPolicy.shouldUseAccent(red: 1.1, green: 0, blue: 0))
    }
}
