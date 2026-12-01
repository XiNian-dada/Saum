import Foundation

/// Sequential steps in Saum's first-run onboarding wizard.
public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable, Equatable {
    case welcome = 0
    case permissions = 1
    case ready = 2

    public var id: Int { rawValue }
}

/// Pure step navigation and launch gating rules for onboarding.
public enum OnboardingStepPlanner {
    /// Returns the streamlined 3-step macOS onboarding flow (`Welcome -> Permissions -> Ready`).
    public static func orderedSteps(hasHardwareNotch: Bool) -> [OnboardingStep] {
        _ = hasHardwareNotch
        return [.welcome, .permissions, .ready]
    }

    public static func nextStep(after current: OnboardingStep, in steps: [OnboardingStep]) -> OnboardingStep? {
        guard let idx = steps.firstIndex(of: current), idx + 1 < steps.count else { return nil }
        return steps[idx + 1]
    }

    public static func previousStep(before current: OnboardingStep, in steps: [OnboardingStep]) -> OnboardingStep? {
        guard let idx = steps.firstIndex(of: current), idx > 0 else { return nil }
        return steps[idx - 1]
    }

    /// Never interrupts automated UI benchmarks; shows once on genuine first launch.
    public static func shouldPresentOnLaunch(hasCompletedOnboarding: Bool, isBenchMode: Bool) -> Bool {
        !hasCompletedOnboarding && !isBenchMode
    }
}
