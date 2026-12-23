import Foundation

extension HealthLevel {
    /// Shared tiers for coloring any battery level (Mac, AirPods, peripherals):
    /// 10 % or less is critical, 20 % or less is a warning. A battery that is
    /// charging is never flagged, matching the system battery indicator.
    public static func battery(percent: Int, isCharging: Bool = false) -> HealthLevel {
        if isCharging { return .healthy }
        if percent <= 10 { return .critical }
        if percent <= 20 { return .warning }
        return .healthy
    }
}

/// The supply currently powering the Mac takes precedence over a retained charge-inhibit flag.
public enum BatteryPowerStatus: Equatable, Sendable {
    case onBattery, discharging, charging, toppingUp, atLimit, inhibited, onAC

    public init(telemetry: BatteryTelemetry, preferences: UserPreferences, isTopUpActive: Bool, isDischargeActive: Bool) {
        if !telemetry.isExternalConnected {
            self = .onBattery
        } else if telemetry.isAdapterInhibitedSMC || isDischargeActive {
            self = .discharging
        } else if isTopUpActive {
            self = .toppingUp
        } else if telemetry.isCharging {
            self = .charging
        } else if telemetry.isChargingInhibitedSMC {
            let resumeThreshold = max(20, preferences.chargeLimitPercent - preferences.chargeHysteresisPercent)
            self = preferences.chargeLimitEnabled && telemetry.chargePercent > resumeThreshold ? .atLimit : .inhibited
        } else {
            self = .onAC
        }
    }

    /// A neutral state carries no health signal. Green indicates active charging.
    public func indicatorLevel(percent: Int) -> HealthLevel? {
        switch self {
        case .charging, .toppingUp: return .healthy
        case .atLimit, .onAC: return nil
        case .inhibited: return .warning
        case .onBattery, .discharging:
            let level = HealthLevel.battery(percent: percent)
            return level == .healthy ? nil : level
        }
    }
}
