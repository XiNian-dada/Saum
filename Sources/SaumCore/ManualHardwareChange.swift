import Foundation

public enum ManualHardwareChange: Equatable, Sendable {
    case chargeLimit(enabled: Bool)
    case systemProfile(SystemProfile)

    public var confirmationTitleKey: String {
        switch self {
        case .chargeLimit: "battery.confirm.title"
        case .systemProfile: "settings.profiles.confirm.title"
        }
    }

    public var confirmationMessageKey: String {
        switch self {
        case .chargeLimit(let enabled):
            enabled ? "battery.confirm.enable_limit" : "battery.confirm.disable_limit"
        case .systemProfile: "settings.profiles.confirm.message"
        }
    }

    public var confirmationActionTitleKey: String {
        switch self {
        case .chargeLimit(let enabled):
            enabled ? "battery.limit.enable" : "battery.limit.disable"
        case .systemProfile(let profile): profile.titleKey
        }
    }

    public func performIfConfirmed(_ confirmed: Bool, operation: (Self) -> Void) {
        guard confirmed else { return }
        operation(self)
    }
}

public extension SystemProfilePlanner {
    static func changesHardware(for profile: SystemProfile, from preferences: UserPreferences) -> Bool {
        let spec = spec(for: profile)
        let chargeLimitChanges = preferences.chargeLimitEnabled != spec.chargeLimitEnabled
            || ((preferences.chargeLimitEnabled || spec.chargeLimitEnabled)
                && preferences.chargeLimitPercent != spec.chargeLimitPercent)
        let fanCurveChanges = preferences.fanAutoCurveEnabled != spec.fanAutoCurveEnabled
            || ((preferences.fanAutoCurveEnabled || spec.fanAutoCurveEnabled)
                && (preferences.fanCurveStartTempC != spec.fanCurveStartTempC
                    || preferences.fanCurveHighTempC != spec.fanCurveHighTempC
                    || preferences.fanCurveHighPercent != spec.fanCurveHighPercent))
        return chargeLimitChanges || fanCurveChanges
    }
}
