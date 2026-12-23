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

    func testSystemProfileDetectionTracksEnabledChargeLimitAndIgnoresDisabledThreshold() {
        for profile in SystemProfile.allCases {
            var prefs = UserPreferences()
            SystemProfilePlanner.apply(profile, to: &prefs, includeHardwareToggles: true)
            XCTAssertEqual(SystemProfilePlanner.detect(from: prefs), profile)

            prefs.chargeLimitPercent = 90
            if SystemProfilePlanner.spec(for: profile).chargeLimitEnabled {
                XCTAssertNil(SystemProfilePlanner.detect(from: prefs), "\(profile) should stop matching at 90%")
                prefs.chargeLimitPercent = 80
                XCTAssertEqual(SystemProfilePlanner.detect(from: prefs), profile)
            } else {
                XCTAssertEqual(SystemProfilePlanner.detect(from: prefs), profile)
            }
        }
    }

    func testPendingProfileEndsWhenHardwareAcknowledgesOrPreferencesAreCustomized() {
        var prefs = UserPreferences()
        SystemProfilePlanner.apply(.performance, to: &prefs)
        XCTAssertFalse(SystemProfilePlanner.awaitsHardwareToggles(.performance, in: prefs))
        prefs.fanAutoCurveEnabled = false
        XCTAssertTrue(SystemProfilePlanner.awaitsHardwareToggles(.performance, in: prefs))
        prefs.chargeLimitEnabled = false
        XCTAssertTrue(SystemProfilePlanner.awaitsHardwareToggles(.performance, in: prefs))
        prefs.chargeLimitPercent = 90
        XCTAssertFalse(SystemProfilePlanner.awaitsHardwareToggles(.performance, in: prefs))
        prefs.chargeLimitPercent = 80
        prefs.notchNotificationPrivacyMode.toggle()
        XCTAssertFalse(SystemProfilePlanner.awaitsHardwareToggles(.performance, in: prefs))
    }

    func testProfileStatusSeparatesStoredPreferencesFromHardwareReadiness() {
        var prefs = UserPreferences()
        SystemProfilePlanner.apply(.performance, to: &prefs)
        func status(hardware: Bool = true, helper: Bool = true, busy: Bool = false,
                    batteryBlocked: Bool = false, fanBlocked: Bool = false) -> SystemProfileStatus {
            .resolve(profile: .performance, preferences: prefs, hardwareEnabled: hardware,
                     helperReady: helper, busy: busy, batteryUnavailable: batteryBlocked, fanUnavailable: fanBlocked)
        }
        XCTAssertEqual(status(hardware: false), .saved)
        XCTAssertEqual(status(helper: false), .waiting)
        XCTAssertEqual(status(busy: true), .applying)
        XCTAssertEqual(status(batteryBlocked: true), .batteryPending)
        XCTAssertEqual(status(fanBlocked: true), .fanPending)
        XCTAssertEqual(status(), .ready)
        prefs.fanAutoCurveEnabled = false
        XCTAssertEqual(status(), .fanPending)
        prefs.chargeLimitEnabled = false
        XCTAssertEqual(status(), .bothPending)
        XCTAssertTrue(status().needsRetry)
        prefs.fanAutoCurveEnabled = true
        XCTAssertEqual(status(), .batteryPending)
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
