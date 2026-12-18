import XCTest
@testable import SaumCore

final class OnboardingTests: XCTestCase {
    func testDefaultAndFullyGrantedConfigurationsSkipPermissionsInBothDirections() {
        let defaults = UserPreferences()
        XCTAssertTrue(OnboardingPermission.relevant(to: defaults, hasHardwareNotch: true).isEmpty)
        XCTAssertTrue(OnboardingPermission.relevant(to: defaults, hasHardwareNotch: false).isEmpty)
        let steps = OnboardingStepPlanner.orderedSteps(pendingPermissions: [])
        XCTAssertEqual(steps, [.welcome, .ready])
        XCTAssertEqual(OnboardingStepPlanner.nextStep(after: .welcome, in: steps), .ready)
        XCTAssertEqual(OnboardingStepPlanner.previousStep(before: .ready, in: steps), .welcome)
    }

    func testReplayOnlyIncludesEnabledFeaturesOnAvailableHardware() {
        var prefs = UserPreferences()
        prefs.notchIslandEnabled = true
        prefs.weatherLocationMode = .automatic
        XCTAssertEqual(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: true), [.calendar])
        prefs.notchShowCalendar = false
        XCTAssertTrue(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: true).isEmpty)
        prefs.notchShowWeatherGreeting = true
        prefs.notchNotificationMode = .accessibilityBanner
        XCTAssertEqual(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: true), [.accessibility, .location])
        XCTAssertTrue(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: false).isEmpty)
        prefs.weatherLocationMode = .manual
        prefs.notchNotificationMode = .off
        XCTAssertTrue(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: true).isEmpty)
    }

    func testClipboardAndShelfShareOneAccessibilityRequestEvenWithoutANotch() {
        var prefs = UserPreferences()
        prefs.clipboardHistoryEnabled = true
        XCTAssertEqual(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: false), [.accessibility])
        prefs.clipboardAutoPaste = false
        XCTAssertTrue(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: false).isEmpty)
        prefs.menuBarShelfMode = .bartenderBar
        prefs.clipboardAutoPaste = true
        XCTAssertEqual(OnboardingPermission.relevant(to: prefs, hasHardwareNotch: false), [.screenRecording, .accessibility])
    }

    func testStepNavigationBoundaries() {
        let steps = OnboardingStepPlanner.orderedSteps(pendingPermissions: [.calendar])
        XCTAssertEqual(steps, [.welcome, .permissions, .ready])
        XCTAssertNil(OnboardingStepPlanner.previousStep(before: .welcome, in: steps))
        XCTAssertEqual(OnboardingStepPlanner.nextStep(after: .welcome, in: steps), .permissions)
        XCTAssertEqual(OnboardingStepPlanner.previousStep(before: .permissions, in: steps), .welcome)
        XCTAssertEqual(OnboardingStepPlanner.nextStep(after: .permissions, in: steps), .ready)
        XCTAssertEqual(OnboardingStepPlanner.previousStep(before: .ready, in: steps), .permissions)
        XCTAssertNil(OnboardingStepPlanner.nextStep(after: .ready, in: steps))
    }

    func testShouldPresentOnLaunchMatrix() {
        XCTAssertTrue(OnboardingStepPlanner.shouldPresentOnLaunch(hasCompletedOnboarding: false, isBenchMode: false))
        XCTAssertFalse(OnboardingStepPlanner.shouldPresentOnLaunch(hasCompletedOnboarding: true, isBenchMode: false))
        XCTAssertFalse(OnboardingStepPlanner.shouldPresentOnLaunch(hasCompletedOnboarding: false, isBenchMode: true))
        XCTAssertFalse(OnboardingStepPlanner.shouldPresentOnLaunch(hasCompletedOnboarding: true, isBenchMode: true))
    }

    func testUserPreferencesHasCompletedOnboardingBackwardCompatibility() throws {
        // Legacy preferences JSON without `hasCompletedOnboarding` must decode cleanly as `false`.
        let legacyJSON = Data("{\"showMenuBarCPU\":true}".utf8)
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertFalse(decodedLegacy.hasCompletedOnboarding)

        // Round-trip preserves `true`.
        var updated = decodedLegacy
        updated.hasCompletedOnboarding = true
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertTrue(roundTripped.hasCompletedOnboarding)
    }
}
