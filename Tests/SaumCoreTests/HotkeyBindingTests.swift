import XCTest
@testable import SaumCore

final class HotkeyBindingTests: XCTestCase {
    func testBadgeModifierOrderAndKeys() {
        XCTAssertEqual(CustomHotkeyBinding(keyCode: 9, carbonModifiers: 2304).shortcutBadge, "⌥⌘V")
        XCTAssertEqual(CustomHotkeyBinding(keyCode: 0, carbonModifiers: 256 | 512 | 2048 | 4096).shortcutBadge, "⌃⌥⇧⌘A")
        XCTAssertEqual(CustomHotkeyBinding(keyCode: 123, carbonModifiers: 4096).shortcutBadge, "⌃←")
        XCTAssertEqual(CustomHotkeyBinding(keyCode: 122, carbonModifiers: 256).shortcutBadge, "⌘F1")
    }

    func testValidationRequiresPrimaryModifierAndNonModifierKey() {
        XCTAssertFalse(CustomHotkeyBinding(keyCode: 9, carbonModifiers: 0).isValid)
        XCTAssertFalse(CustomHotkeyBinding(keyCode: 9, carbonModifiers: 512).isValid)
        for code: UInt32 in [54, 55, 56, 57, 58, 59, 60, 61, 62, 63, UInt32.max] {
            XCTAssertFalse(CustomHotkeyBinding(keyCode: code, carbonModifiers: 2304).isValid)
        }
        XCTAssertTrue(CustomHotkeyBinding(keyCode: 9, carbonModifiers: 256).isValid)
        XCTAssertTrue(CustomHotkeyBinding(keyCode: 9, carbonModifiers: 2048).isValid)
        XCTAssertTrue(CustomHotkeyBinding(keyCode: 9, carbonModifiers: 4096).isValid)
    }

    func testLegacyPreferencesDecodeUsesDefaults() throws {
        let preferences = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        XCTAssertTrue(preferences.customHotkeys?.isEmpty ?? true)
        XCTAssertEqual(preferences.effectiveHotkeyBinding(for: .toggleClipboardHistory), GlobalHotkeyAction.toggleClipboardHistory.defaultBinding)
    }

    func testCustomBindingsRoundTripAndDuplicates() throws {
        var preferences = UserPreferences()
        let binding = GlobalHotkeyAction.toggleClipboardHistory.defaultBinding
        XCTAssertEqual(preferences.duplicateHotkeyActions(for: binding, excluding: .togglePopover), [.toggleClipboardHistory])
        preferences.customHotkeys = [.togglePopover: binding]
        XCTAssertEqual(preferences.duplicateHotkeyActions(for: binding, excluding: .toggleFocusTimer), [.togglePopover, .toggleClipboardHistory])
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(decoded.customHotkeys, preferences.customHotkeys)
        preferences.customHotkeys = [.togglePopover: CustomHotkeyBinding(keyCode: 55, carbonModifiers: 256)]
        XCTAssertEqual(preferences.effectiveHotkeyBinding(for: .togglePopover), GlobalHotkeyAction.togglePopover.defaultBinding)
    }
}
