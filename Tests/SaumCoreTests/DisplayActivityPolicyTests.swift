import XCTest
@testable import SaumCore

final class DisplayActivityPolicyTests: XCTestCase {
    private func state(
        sleeping: Bool = false,
        locked: Bool = false,
        saver: Bool = false,
        session: Bool = true,
        displays: Set<UInt32> = [1]
    ) -> DisplayActivityState {
        DisplayActivityState(
            systemSleeping: sleeping,
            sessionLocked: locked,
            screenSaverActive: saver,
            sessionActive: session,
            awakeDisplayIDs: displays,
            displayEpoch: 7
        )
    }

    func testTwoDisplaysWithOneAwakeRemainActive() {
        XCTAssertEqual(
            DisplayActivityPolicy.resolveMode(state: state(displays: [1]), hasHardwareSafetyConsumer: true),
            .active
        )
    }

    func testAllDisplaysAsleepUseSafetyOnlyWhenNeeded() {
        let asleep = state(displays: [])
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: asleep, hasHardwareSafetyConsumer: false), .suspended)
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: asleep, hasHardwareSafetyConsumer: true), .hardwareSafetyOnly)
    }

    func testClamshellWithAwakeExternalDisplayRemainsActive() {
        XCTAssertEqual(
            DisplayActivityPolicy.resolveMode(state: state(displays: [42]), hasHardwareSafetyConsumer: false),
            .active
        )
    }

    func testDarkWakeDoesNotRestoreActiveWithoutAwakeDisplay() {
        let darkWake = state(sleeping: false, displays: [])
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: darkWake, hasHardwareSafetyConsumer: false), .suspended)
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: darkWake, hasHardwareSafetyConsumer: true), .hardwareSafetyOnly)
    }

    func testSystemSleepHasPriorityOverSafetyConsumer() {
        XCTAssertEqual(
            DisplayActivityPolicy.resolveMode(state: state(sleeping: true, displays: [1]), hasHardwareSafetyConsumer: true),
            .suspended
        )
    }

    func testLockedAwakeSessionUsesSafetyOnlyWhenNeeded() {
        let locked = state(locked: true)
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: locked, hasHardwareSafetyConsumer: false), .suspended)
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: locked, hasHardwareSafetyConsumer: true), .hardwareSafetyOnly)
    }

    func testScreenSaverExitStillRespectsLock() {
        let afterSaver = state(locked: true, saver: false)
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: afterSaver, hasHardwareSafetyConsumer: true), .hardwareSafetyOnly)
    }

    func testInactiveSessionAndNeedsHardwareSafety() {
        let inactive = state(session: false)
        XCTAssertTrue(inactive.needsHardwareSafety)
        XCTAssertEqual(DisplayActivityPolicy.resolveMode(state: inactive, hasHardwareSafetyConsumer: true), .hardwareSafetyOnly)
    }
}
