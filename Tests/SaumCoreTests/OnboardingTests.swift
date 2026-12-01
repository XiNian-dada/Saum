import XCTest
@testable import SaumCore

final class OnboardingTests: XCTestCase {
    func testOrderedStepsStreamlinedThreeStepFlow() {
        let withNotch = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: true)
        XCTAssertEqual(withNotch, [.welcome, .permissions, .ready])

        let withoutNotch = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: false)
        XCTAssertEqual(withoutNotch, [.welcome, .permissions, .ready])
    }

    func testStepNavigationBoundaries() {
        let steps = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: true)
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
