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

    func testResolveRGBPreservesColorfulHuesAndLiftsDarkAccentsInsteadOfFlatteningToWhite() {
        // Already legible warm orange stays intact.
        let orange = LyricHighlightColorPolicy.resolveRGB(red: 0.95, green: 0.58, blue: 0.18)
        XCTAssertEqual(orange, LyricHighlightRGB(red: 0.95, green: 0.58, blue: 0.18))

        // Deep crimson, electric blue, and violet lift to legible contrast while preserving their dominant hue.
        let red = LyricHighlightColorPolicy.resolveRGB(red: 0.85, green: 0.10, blue: 0.14)
        XCTAssertNotEqual(red, .white)
        XCTAssertGreaterThan(red.red, red.green + 0.35)
        XCTAssertGreaterThanOrEqual(
            LyricHighlightColorPolicy.relativeLuminance(red: red.red, green: red.green, blue: red.blue),
            LyricHighlightColorPolicy.minimumRelativeLuminance
        )

        let blue = LyricHighlightColorPolicy.resolveRGB(red: 0.12, green: 0.34, blue: 0.96)
        XCTAssertNotEqual(blue, .white)
        XCTAssertGreaterThan(blue.blue, blue.red + 0.35)
        XCTAssertGreaterThanOrEqual(
            LyricHighlightColorPolicy.relativeLuminance(red: blue.red, green: blue.green, blue: blue.blue),
            LyricHighlightColorPolicy.minimumRelativeLuminance
        )

        let purple = LyricHighlightColorPolicy.resolveRGB(red: 0.56, green: 0.18, blue: 0.92)
        XCTAssertNotEqual(purple, .white)
        XCTAssertGreaterThan(purple.blue, purple.green + 0.30)
        XCTAssertGreaterThanOrEqual(
            LyricHighlightColorPolicy.relativeLuminance(red: purple.red, green: purple.green, blue: purple.blue),
            LyricHighlightColorPolicy.minimumRelativeLuminance
        )

        // Truly achromatic / monochrome silver cover resolves cleanly to crisp white.
        XCTAssertEqual(LyricHighlightColorPolicy.resolveRGB(red: 0.84, green: 0.85, blue: 0.88), .white)
        XCTAssertEqual(LyricHighlightColorPolicy.resolveRGB(red: 0.95, green: 0.58, blue: 0.18, alpha: 0.5), .white)
    }
}
