import Foundation

/// Sequential steps in Saum's first-run onboarding wizard.
public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable, Equatable {
    case welcome = 0
    case menuBar = 1
    case notch = 2
    case permissions = 3
    case ready = 4

    public var id: Int { rawValue }
}

/// Interactive preview scenarios available inside the onboarding Notch Island stage.
public enum OnboardingNotchShowcase: String, CaseIterable, Identifiable, Sendable, Equatable {
    case music
    case airpods
    case volume
    case weather
    case dropShelf

    public var id: String { rawValue }
}

/// Pure step navigation and launch gating rules for onboarding.
public enum OnboardingStepPlanner {
    /// Includes the Notch Island step only on Macs with an active hardware-notched display.
    public static func orderedSteps(hasHardwareNotch: Bool) -> [OnboardingStep] {
        if hasHardwareNotch {
            return [.welcome, .menuBar, .notch, .permissions, .ready]
        }
        return [.welcome, .menuBar, .permissions, .ready]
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
