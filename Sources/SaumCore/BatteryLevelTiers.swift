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
