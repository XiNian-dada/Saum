import XCTest
@testable import SaumCore

final class SystemControlModelsTests: XCTestCase {
    func testCompactMenuBarRateFormatsCleanlyAcrossUnits() {
        XCTAssertEqual(SaumFormat.compactMenuBarRate(0), "0K")
        XCTAssertEqual(SaumFormat.compactMenuBarRate(512), "0K")
        XCTAssertEqual(SaumFormat.compactMenuBarRate(24_576), "24K")
        XCTAssertEqual(SaumFormat.compactMenuBarRate(920_000), "898K")
        XCTAssertEqual(SaumFormat.compactMenuBarRate(4.2 * 1_048_576), "4.2M")
        XCTAssertEqual(SaumFormat.compactMenuBarRate(148 * 1_048_576), "148M")
        XCTAssertEqual(SaumFormat.compactMenuBarRate(1.5 * 1_073_741_824), "1.5G")
    }

    func testSystemProfileApplyAndDetectRoundTrip() {
        for profile in SystemProfile.allCases {
            var prefs = UserPreferences()
            SystemProfilePlanner.apply(profile, to: &prefs, includeHardwareToggles: true)
            XCTAssertEqual(SystemProfilePlanner.detect(from: prefs), profile)
        }

        // Custom fan curve thresholds return nil (no false profile badge)
        var custom = UserPreferences()
        custom.fanAutoCurveEnabled = true
        custom.fanCurveStartTempC = 68
        custom.fanCurveHighTempC = 84
        custom.fanCurveHighPercent = 72
        XCTAssertNil(SystemProfilePlanner.detect(from: custom))
    }

    func testGlobalHotkeyActionsHaveUniqueIDsAndKeyCodes() {
        let ids = Set(GlobalHotkeyAction.allCases.map(\.hotkeyID))
        let codes = Set(GlobalHotkeyAction.allCases.map(\.virtualKeyCode))
        XCTAssertEqual(ids.count, GlobalHotkeyAction.allCases.count)
        XCTAssertEqual(codes.count, GlobalHotkeyAction.allCases.count)
        XCTAssertEqual(GlobalHotkeyAction.togglePopover.shortcutBadge, "⌥⌘P")
        XCTAssertEqual(GlobalHotkeyAction.toggleOverflowShelf.shortcutBadge, "⌥⌘B")
        XCTAssertEqual(GlobalHotkeyAction.toggleFocusTimer.shortcutBadge, "⌥⌘T")
        XCTAssertEqual(GlobalHotkeyAction.toggleCollapsedLyrics.shortcutBadge, "⌥⌘L")
        XCTAssertEqual(GlobalHotkeyAction.toggleClipboardHistory.shortcutBadge, "⌥⌘V")
        XCTAssertEqual(GlobalHotkeyAction.toggleCleaningMode.shortcutBadge, "⌥⌘K")
        XCTAssertEqual(GlobalHotkeyAction.toggleCleaningMode.hotkeyID, 7)
        XCTAssertEqual(GlobalHotkeyAction.toggleCleaningMode.virtualKeyCode, 40)
    }

    func testNetworkAndHotkeyPreferencesDecodeBackwardCompatibly() throws {
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        XCTAssertFalse(prefs.showMenuBarNetwork)
        XCTAssertFalse(prefs.globalHotkeysEnabled)
        XCTAssertTrue(prefs.hotkeyTogglePopover)
        XCTAssertTrue(prefs.hotkeyToggleShelf)
        XCTAssertTrue(prefs.hotkeyToggleFocusTimer)
        XCTAssertTrue(prefs.hotkeyToggleCollapsedLyrics)
        XCTAssertTrue(prefs.hotkeyToggleClipboard)
        XCTAssertFalse(prefs.hotkeyToggleCleaningMode)
    }
}
