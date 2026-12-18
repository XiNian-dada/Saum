import Foundation

/// Sequential steps in Saum's first-run onboarding wizard.
public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable, Equatable {
    case welcome = 0
    case permissions = 1
    case ready = 2

    public var id: Int { rawValue }
}

public enum OnboardingPermission: Hashable, Sendable {
    case screenRecording, accessibility, calendar, location

    public static func relevant(to preferences: UserPreferences, hasHardwareNotch: Bool) -> Set<Self> {
        var permissions = Set<Self>()
        if preferences.menuBarShelfMode == .bartenderBar {
            permissions.formUnion([.screenRecording, .accessibility])
        }
        if preferences.clipboardHistoryEnabled && preferences.clipboardAutoPaste {
            permissions.insert(.accessibility)
        }
        guard hasHardwareNotch, preferences.notchIslandEnabled else { return permissions }
        if preferences.notchNotificationMode == .accessibilityBanner { permissions.insert(.accessibility) }
        if preferences.notchShowCalendar { permissions.insert(.calendar) }
        if preferences.notchShowWeatherGreeting && preferences.weatherLocationMode == .automatic {
            permissions.insert(.location)
        }
        return permissions
    }
}

/// Pure step navigation and launch gating rules for onboarding.
public enum OnboardingStepPlanner {
    public static func orderedSteps(pendingPermissions: Set<OnboardingPermission>) -> [OnboardingStep] {
        pendingPermissions.isEmpty ? [.welcome, .ready] : [.welcome, .permissions, .ready]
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
