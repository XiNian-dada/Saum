import Foundation

/// Persisted user customization for menu bar items, visible tabs, overview cards, battery limits, and fan curve.
public struct UserPreferences: Codable, Sendable, Equatable {
    private static let storageKey = "SysPulse.preferences"

    // Menu Bar customization
    public var menuBarDotOnly: Bool = false
    public var showMenuBarCPU: Bool = true
    public var showMenuBarMemory: Bool = true
    public var showMenuBarBattery: Bool = false
    public var showMenuBarPowerWatts: Bool = false
    public var showMenuBarTemp: Bool = false
    public var showMenuBarFanRPM: Bool = false

    // Visible Tabs customization (Overview is always shown)
    public var showProcessesTab: Bool = true
    public var showBatteryTab: Bool = true
    public var showFansTab: Bool = true
    public var showStartupTab: Bool = true
    public var showPortsTab: Bool = true

    // Overview Cards customization
    public var showOverviewCPU: Bool = true
    public var showOverviewMemory: Bool = true
    public var showOverviewDisk: Bool = true
    public var showOverviewBattery: Bool = true
    public var showOverviewNetFans: Bool = true
    public var showOverviewTopGroups: Bool = true
    public var showOverviewSparklines: Bool = true

    // Battery Charge Control (AlDente-style, OFF by default to prevent conflicts)
    public var chargeLimitEnabled: Bool = false
    public var chargeLimitPercent: Int = 80
    public var chargeHysteresisPercent: Int = 2
    public var batteryShowDetailedStats: Bool = false

    // Simple Auto Fan Curve
    public var fanAutoCurveEnabled: Bool = false
    public var fanCurveStartTempC: Double = 65
    public var fanCurveHighTempC: Double = 82
    public var fanCurveHighPercent: Double = 80

    // Alerts & Ops
    public var notificationsEnabled: Bool = false
    public var runawayThresholdSeconds: TimeInterval = 180
    public var highDiskWriteAlertMBPerSec: Double = 120
    public var showCacheScannerInPorts: Bool = true

    public init() {}

    public static func load(from defaults: UserDefaults = .standard) -> UserPreferences {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(UserPreferences.self, from: data) else {
            return UserPreferences()
        }
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
