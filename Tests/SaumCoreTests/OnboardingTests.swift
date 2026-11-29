import XCTest
@testable import SaumCore

final class OnboardingTests: XCTestCase {
    func testOrderedStepsWithAndWithoutHardwareNotch() {
        let withNotch = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: true)
        XCTAssertEqual(withNotch, [.welcome, .menuBar, .notch, .permissions, .ready])

        let withoutNotch = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: false)
        XCTAssertEqual(withoutNotch, [.welcome, .menuBar, .permissions, .ready])
    }

    func testStepNavigationBoundaries() {
        let steps = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: true)
        XCTAssertNil(OnboardingStepPlanner.previousStep(before: .welcome, in: steps))
        XCTAssertEqual(OnboardingStepPlanner.nextStep(after: .welcome, in: steps), .menuBar)
        XCTAssertEqual(OnboardingStepPlanner.nextStep(after: .menuBar, in: steps), .notch)
        XCTAssertEqual(OnboardingStepPlanner.previousStep(before: .notch, in: steps), .menuBar)
        XCTAssertEqual(OnboardingStepPlanner.nextStep(after: .permissions, in: steps), .ready)
        XCTAssertNil(OnboardingStepPlanner.nextStep(after: .ready, in: steps))

        // Unknown step gracefully returns nil
        let nonNotchSteps = OnboardingStepPlanner.orderedSteps(hasHardwareNotch: false)
        XCTAssertNil(OnboardingStepPlanner.nextStep(after: .notch, in: nonNotchSteps))
        XCTAssertNil(OnboardingStepPlanner.previousStep(before: .notch, in: nonNotchSteps))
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
