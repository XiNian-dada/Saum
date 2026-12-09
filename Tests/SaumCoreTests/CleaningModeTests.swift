import XCTest
@testable import SaumCore

final class CleaningModeTests: XCTestCase {
    private func key(_ code: UInt16 = 53, repeatKey: Bool = false) -> CleaningUnlockStateMachine.Input {
        .keyDown(keyCode: code, isAutoRepeat: repeatKey, modifiers: [])
    }

    func testShortPressReleaseClearsProgress() {
        var machine = CleaningUnlockStateMachine()
        XCTAssertEqual(machine.handle(key(), at: 10), .locked)
        XCTAssertEqual(machine.progress(at: 11), 0.5)
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 53), at: 11), .locked)
        XCTAssertEqual(machine.progress(at: 12), 0)
        XCTAssertEqual(machine.tick(at: 20), .locked)
    }

    func testFullHoldAndAutorepeatDoNotRestartClock() {
        var machine = CleaningUnlockStateMachine()
        machine.handle(key(), at: 10)
        machine.handle(key(repeatKey: true), at: 11)
        XCTAssertEqual(machine.holdStartedAt, 10)
        XCTAssertEqual(machine.tick(at: 11.999), .locked)
        XCTAssertEqual(machine.tick(at: 12), .unlocked)
    }

    func testWipingKeysCancelUntilEscapeReleased() {
        var machine = CleaningUnlockStateMachine()
        machine.handle(key(), at: 0)
        machine.handle(key(18), at: 1)
        machine.handle(key(19), at: 1.1)
        XCTAssertNil(machine.holdStartedAt)
        machine.handle(.keyUp(keyCode: 18), at: 1.2)
        machine.handle(.keyUp(keyCode: 19), at: 1.3)
        machine.handle(key(repeatKey: true), at: 2)
        machine.handle(key(), at: 3)
        XCTAssertEqual(machine.tick(at: 10), .locked)
        machine.handle(.keyUp(keyCode: 53), at: 11)
        machine.handle(key(), at: 12)
        XCTAssertEqual(machine.tick(at: 14), .unlocked)
    }

    func testOtherKeyHeldBeforeEscapePreventsHold() {
        var machine = CleaningUnlockStateMachine()
        machine.handle(key(18), at: 0)
        machine.handle(key(), at: 1)
        XCTAssertNil(machine.holdStartedAt)
        XCTAssertEqual(machine.tick(at: 5), .locked)
    }

    func testEmergencyChordUnlocksImmediately() {
        var machine = CleaningUnlockStateMachine()
        XCTAssertEqual(machine.handle(.keyDown(keyCode: 53, isAutoRepeat: false, modifiers: .emergency), at: 0), .unlocked)
        machine.reset()
        machine.handle(key(), at: 1)
        machine.handle(key(18), at: 1.1)
        XCTAssertEqual(machine.handle(.modifiersChanged(.emergency), at: 1.2), .unlocked)
    }

    func testModifiersAndMediaKeysCancelHold() {
        for input: CleaningUnlockStateMachine.Input in [.modifiersChanged(.shift), .otherKey] {
            var machine = CleaningUnlockStateMachine()
            machine.handle(key(), at: 0)
            machine.handle(input, at: 1)
            XCTAssertEqual(machine.progress(at: 2), 0)
            XCTAssertEqual(machine.tick(at: 3), .locked)
        }
    }

    func testBlockedEventCountResetAndPointerInput() {
        var machine = CleaningUnlockStateMachine()
        machine.handle(key(), at: 0)
        machine.handle(.pointer, at: 1)
        XCTAssertEqual(machine.blockedEventCount, 2)
        XCTAssertEqual(machine.progress(at: 1), 0.5)
        machine.reset()
        XCTAssertEqual(machine.blockedEventCount, 0)
        XCTAssertNil(machine.holdStartedAt)
        XCTAssertEqual(machine.tick(at: 10), .locked)
    }

    func testCustomDurationAndClockBounds() {
        var machine = CleaningUnlockStateMachine(holdDuration: 3)
        machine.handle(key(), at: 10)
        XCTAssertEqual(machine.progress(at: 9), 0)
        XCTAssertEqual(machine.progress(at: .nan), 0)
        XCTAssertEqual(machine.tick(at: 12), .locked)
        XCTAssertEqual(machine.tick(at: 13), .unlocked)
        XCTAssertEqual(CleaningUnlockStateMachine(holdDuration: 0).holdDuration, 2)
    }

    func testCleaningPreferenceRoundTripsAndMissingKeyDefaultsOff() throws {
        XCTAssertFalse(try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8)).hotkeyToggleCleaningMode)
        var prefs = UserPreferences()
        prefs.hotkeyToggleCleaningMode = true
        let data = try JSONEncoder().encode(prefs)
        XCTAssertTrue(try JSONDecoder().decode(UserPreferences.self, from: data).hotkeyToggleCleaningMode)
    }
}
