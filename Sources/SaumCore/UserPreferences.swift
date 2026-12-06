import Foundation

/// Threshold preset for identifying "Apps Using Significant Energy" (aligned with macOS Activity Monitor Energy Impact).
public enum HighEnergyThreshold: String, Codable, CaseIterable, Identifiable, Sendable {
    case low
    case medium
    case high

    public var id: String { rawValue }

    /// Minimum Energy Impact score (`CPU% + idle-wakeup tax`) required to flag an app.
    public var impactThreshold: Double {
        switch self {
        case .low: return 10.0
        case .medium: return 20.0
        case .high: return 40.0
        }
    }
}

/// Behavior triggered by a Stage-2 Force Touch press or right-click on the Saum menu bar item.
public enum MenuBarShelfMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case yieldSpace
    case bartenderBar

    public var id: String { rawValue }
}

/// Top menu bar organization style:
/// - `append`: Keeps existing menu bar icons in place and collects only overflow/obscured icons.
/// - `cleanMinimal`: Auto-anchors Saum + hide barrier beside macOS system icons so only system icons
///   and Saum stay on the top bar while all third-party app icons move cleanly into the floating bar.
public enum MenuBarLayoutStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case append
    case cleanMinimal

    public var id: String { rawValue }
}

/// Data source driving transient Apple-style notifications inside the Notch Island.
public enum NotchNotificationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case saumOnly
    case accessibilityBanner
    case notificationDatabase

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "sysPulseOnly" {
            self = .saumOnly
            return
        }
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown NotchNotificationMode: \(raw)")
            )
        }
        self = value
    }
}

/// Persisted user customization for menu bar items, visible tabs, overview cards, battery limits, and fan curve.
public struct UserPreferences: Codable, Sendable, Equatable {
    private static let storageKey = "Saum.preferences"

    // Onboarding & Software Updates
    public var hasCompletedOnboarding: Bool = false
    public var updateChannel: UpdateChannel = .stable
    public var autoCheckUpdates: Bool = false
    public var skippedUpdateTag: String? = nil
    public var lastUpdateCheckTimestamp: TimeInterval = 0

    // Menu Bar customization
    public var menuBarIcons = MenuBarIconPreferences()
    public var menuBarDotOnly: Bool = false
    public var showMenuBarCPU: Bool = true
    public var showMenuBarGPU = false
    public var showMenuBarMemory: Bool = true
    public var showMenuBarBattery: Bool = false
    public var showMenuBarPowerWatts: Bool = false
    public var showMenuBarTemp: Bool = false
    public var showMenuBarFanRPM: Bool = false
    public var showMenuBarNetwork: Bool = false

    // Zero-Permission Global Hotkeys (Carbon RegisterEventHotKey, OFF by default)
    public var globalHotkeysEnabled: Bool = false
    public var hotkeyTogglePopover: Bool = true
    public var hotkeyToggleShelf: Bool = true
    public var hotkeyToggleFocusTimer: Bool = true
    public var hotkeyToggleCollapsedLyrics: Bool = true
    public var hotkeyCaptureScreenshot: Bool = true

    // Menu Bar Shelf / Overflow management (Force Touch & Right-Click)
    public var menuBarShelfMode: MenuBarShelfMode = .yieldSpace
    public var menuBarLayoutStyle: MenuBarLayoutStyle = .append
    public var menuBarOverflowIdleSeconds: Double = 8
    public var menuBarYieldAutoRestoreSeconds: Double = 8
    public var menuBarUseHideBarrier: Bool = false
    public var menuBarOverflowRightZonePt: Double = 640

    // Minimalist Notch Island (Dynamic Peninsula)
    public var notchIslandEnabled: Bool = false
    public var notchHoverToExpand: Bool = false
    public var notchShowFocusPrompts: Bool = true
    public var notchShowCalendar: Bool = true
    /// Subtly extends the collapsed notch chin on countdown milestones (quarter/half/whole hours, 1m, final 15s).
    public var notchShowCountdownHints: Bool = true
    public static let defaultFocusTimerPresetsMinutes: [Int] = [5, 15, 25]
    public var focusTimerPresetsMinutes: [Int] = UserPreferences.defaultFocusTimerPresetsMinutes
    public var keepAwakePreventDisplaySleep: Bool = false
    public var notchShowUSBConnections = true
    public var notchShowDisplayConnections = true
    public var notchShowAudioConnections = true
    public var notchAirPodsCaseOpenPopup = false
    public var notchAirPodsUseCustomAssets = false
    public var notchShowBatteryMilestones: Bool = true
    public var notchShowBluetoothPeripherals: Bool = true
    public var notchShowVolumeHUD: Bool = true
    public var notchShowBrightnessHUD: Bool = true
    public var notchShowPrivacyIndicators: Bool = true
    public var notchDropShelfEnabled: Bool = true
    public var notchOnlineArtwork: Bool = false
    public var notchShowLyrics: Bool = false
    public var notchShowCollapsedLyrics: Bool = false
    public var notchShowNowPlaying: Bool = true
    public var notchShowNetworkStatus: Bool = true
    public var notchShowWeatherGreeting: Bool = false
    public var weatherLocationMode: WeatherLocationMode = .manual
    public var weatherManualCity: SavedWeatherCity? = nil
    public var weatherGreetingCadence: WeatherGreetingCadence = .threeTimesDaily
    public var notchWeatherChangeAlerts: Bool = true
    public var notchShowSystemPulse: Bool = true
    public var notchNotificationMode: NotchNotificationMode = .off
    public var notchNotificationHidePreview: Bool = false
    public var notchNotificationPrivacyMode: Bool = false
    public var notchNotificationMuteInFocus: Bool = true
    public var notchNotificationIncludeMirroredDevices: Bool = true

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

    // High-energy apps filter (aligned with macOS Battery Menu & AlDente Pro)
    public var highEnergyThreshold: HighEnergyThreshold = .medium
    public var includeSystemInHighEnergy: Bool = false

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
    public var mutedAnomalyKeys: [String] = []
    public var snoozedAnomalyUntil: [String: Date] = [:]
    public var snoozedAnomalyUntilReboot: [String: String] = [:]
    public var snoozedAnomalyUntilAC: [String] = []

    public var primaryFocusTimerMinutes: Int {
        Self.sanitizedFocusTimerPresets(focusTimerPresetsMinutes).last ?? 25
    }

    /// Clamps custom focus timer presets to `1...180` minutes and guarantees 3 valid slots.
    public static func sanitizedFocusTimerPresets(_ raw: [Int]) -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(3)
        for value in raw.prefix(3) {
            result.append(min(max(value, 1), 180))
        }
        while result.count < 3 {
            result.append(defaultFocusTimerPresetsMinutes[result.count])
        }
        return result
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)

        try c.decode(&hasCompletedOnboarding, forKey: .hasCompletedOnboarding)
        try c.decode(&updateChannel, forKey: .updateChannel)
        try c.decode(&autoCheckUpdates, forKey: .autoCheckUpdates)
        try c.decode(&skippedUpdateTag, forKey: .skippedUpdateTag)
        try c.decode(&lastUpdateCheckTimestamp, forKey: .lastUpdateCheckTimestamp)
        c.decodeLossy(&menuBarIcons, forKey: .menuBarIcons)
        try c.decode(&menuBarDotOnly, forKey: .menuBarDotOnly)
        try c.decode(&showMenuBarCPU, forKey: .showMenuBarCPU)
        try c.decode(&showMenuBarGPU, forKey: .showMenuBarGPU)
        try c.decode(&showMenuBarMemory, forKey: .showMenuBarMemory)
        try c.decode(&showMenuBarBattery, forKey: .showMenuBarBattery)
        try c.decode(&showMenuBarPowerWatts, forKey: .showMenuBarPowerWatts)
        try c.decode(&showMenuBarTemp, forKey: .showMenuBarTemp)
        try c.decode(&showMenuBarFanRPM, forKey: .showMenuBarFanRPM)
        try c.decode(&showMenuBarNetwork, forKey: .showMenuBarNetwork)

        try c.decode(&globalHotkeysEnabled, forKey: .globalHotkeysEnabled)
        try c.decode(&hotkeyTogglePopover, forKey: .hotkeyTogglePopover)
        try c.decode(&hotkeyToggleShelf, forKey: .hotkeyToggleShelf)
        try c.decode(&hotkeyToggleFocusTimer, forKey: .hotkeyToggleFocusTimer)
        try c.decode(&hotkeyToggleCollapsedLyrics, forKey: .hotkeyToggleCollapsedLyrics)
        try c.decode(&hotkeyCaptureScreenshot, forKey: .hotkeyCaptureScreenshot)

        try c.decode(&menuBarShelfMode, forKey: .menuBarShelfMode)
        try c.decode(&menuBarLayoutStyle, forKey: .menuBarLayoutStyle)
        try c.decode(&menuBarOverflowIdleSeconds, forKey: .menuBarOverflowIdleSeconds)
        try c.decode(&menuBarYieldAutoRestoreSeconds, forKey: .menuBarYieldAutoRestoreSeconds)
        try c.decode(&menuBarUseHideBarrier, forKey: .menuBarUseHideBarrier)
        try c.decode(&menuBarOverflowRightZonePt, forKey: .menuBarOverflowRightZonePt)

        try c.decode(&notchIslandEnabled, forKey: .notchIslandEnabled)
        try c.decode(&notchHoverToExpand, forKey: .notchHoverToExpand)
        try c.decode(&notchShowFocusPrompts, forKey: .notchShowFocusPrompts)
        try c.decode(&notchShowCalendar, forKey: .notchShowCalendar)
        try c.decode(&notchShowCountdownHints, forKey: .notchShowCountdownHints)
        if let rawPresets = try c.decodeIfPresent([Int].self, forKey: .focusTimerPresetsMinutes) {
            focusTimerPresetsMinutes = Self.sanitizedFocusTimerPresets(rawPresets)
        }
        try c.decode(&keepAwakePreventDisplaySleep, forKey: .keepAwakePreventDisplaySleep)
        try c.decode(&notchShowUSBConnections, forKey: .notchShowUSBConnections)
        try c.decode(&notchShowDisplayConnections, forKey: .notchShowDisplayConnections)
        try c.decode(&notchShowAudioConnections, forKey: .notchShowAudioConnections)
        try c.decode(&notchAirPodsCaseOpenPopup, forKey: .notchAirPodsCaseOpenPopup)
        try c.decode(&notchAirPodsUseCustomAssets, forKey: .notchAirPodsUseCustomAssets)
        try c.decode(&notchShowBatteryMilestones, forKey: .notchShowBatteryMilestones)
        try c.decode(&notchShowBluetoothPeripherals, forKey: .notchShowBluetoothPeripherals)
        try c.decode(&notchShowVolumeHUD, forKey: .notchShowVolumeHUD)
        try c.decode(&notchShowBrightnessHUD, forKey: .notchShowBrightnessHUD)
        try c.decode(&notchShowPrivacyIndicators, forKey: .notchShowPrivacyIndicators)
        try c.decode(&notchDropShelfEnabled, forKey: .notchDropShelfEnabled)
        try c.decode(&notchOnlineArtwork, forKey: .notchOnlineArtwork)
        try c.decode(&notchShowLyrics, forKey: .notchShowLyrics)
        try c.decode(&notchShowCollapsedLyrics, forKey: .notchShowCollapsedLyrics)
        try c.decode(&notchShowNowPlaying, forKey: .notchShowNowPlaying)
        try c.decode(&notchShowNetworkStatus, forKey: .notchShowNetworkStatus)
        try c.decode(&notchShowWeatherGreeting, forKey: .notchShowWeatherGreeting)
        try c.decode(&weatherLocationMode, forKey: .weatherLocationMode)
        try c.decode(&weatherManualCity, forKey: .weatherManualCity)
        try c.decode(&weatherGreetingCadence, forKey: .weatherGreetingCadence)
        try c.decode(&notchWeatherChangeAlerts, forKey: .notchWeatherChangeAlerts)
        try c.decode(&notchShowSystemPulse, forKey: .notchShowSystemPulse)
        try c.decode(&notchNotificationMode, forKey: .notchNotificationMode)
        try c.decode(&notchNotificationHidePreview, forKey: .notchNotificationHidePreview)
        try c.decode(&notchNotificationPrivacyMode, forKey: .notchNotificationPrivacyMode)
        try c.decode(&notchNotificationMuteInFocus, forKey: .notchNotificationMuteInFocus)
        try c.decode(&notchNotificationIncludeMirroredDevices, forKey: .notchNotificationIncludeMirroredDevices)

        try c.decode(&showProcessesTab, forKey: .showProcessesTab)
        try c.decode(&showBatteryTab, forKey: .showBatteryTab)
        try c.decode(&showFansTab, forKey: .showFansTab)
        try c.decode(&showStartupTab, forKey: .showStartupTab)
        try c.decode(&showPortsTab, forKey: .showPortsTab)

        try c.decode(&showOverviewCPU, forKey: .showOverviewCPU)
        try c.decode(&showOverviewMemory, forKey: .showOverviewMemory)
        try c.decode(&showOverviewDisk, forKey: .showOverviewDisk)
        try c.decode(&showOverviewBattery, forKey: .showOverviewBattery)
        try c.decode(&showOverviewNetFans, forKey: .showOverviewNetFans)
        try c.decode(&showOverviewTopGroups, forKey: .showOverviewTopGroups)
        try c.decode(&showOverviewSparklines, forKey: .showOverviewSparklines)

        try c.decode(&chargeLimitEnabled, forKey: .chargeLimitEnabled)
        try c.decode(&chargeLimitPercent, forKey: .chargeLimitPercent)
        try c.decode(&chargeHysteresisPercent, forKey: .chargeHysteresisPercent)
        try c.decode(&batteryShowDetailedStats, forKey: .batteryShowDetailedStats)

        try c.decode(&highEnergyThreshold, forKey: .highEnergyThreshold)
        try c.decode(&includeSystemInHighEnergy, forKey: .includeSystemInHighEnergy)

        try c.decode(&fanAutoCurveEnabled, forKey: .fanAutoCurveEnabled)
        try c.decode(&fanCurveStartTempC, forKey: .fanCurveStartTempC)
        try c.decode(&fanCurveHighTempC, forKey: .fanCurveHighTempC)
        try c.decode(&fanCurveHighPercent, forKey: .fanCurveHighPercent)

        try c.decode(&notificationsEnabled, forKey: .notificationsEnabled)
        try c.decode(&runawayThresholdSeconds, forKey: .runawayThresholdSeconds)
        try c.decode(&highDiskWriteAlertMBPerSec, forKey: .highDiskWriteAlertMBPerSec)
        try c.decode(&showCacheScannerInPorts, forKey: .showCacheScannerInPorts)
        try c.decode(&mutedAnomalyKeys, forKey: .mutedAnomalyKeys)
        try c.decode(&snoozedAnomalyUntil, forKey: .snoozedAnomalyUntil)
        try c.decode(&snoozedAnomalyUntilReboot, forKey: .snoozedAnomalyUntilReboot)
        try c.decode(&snoozedAnomalyUntilAC, forKey: .snoozedAnomalyUntilAC)
    }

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

    /// One-time migration from earlier defaults domains (`com.bernard.Saum` / `com.bernard.SysPulse`)
    /// into `com.leeinx.saum`, preserving saved preferences, language, weather history, and desktop lyrics settings.
    @discardableResult
    public static func migrateLegacyDefaultsIfNeeded(
        target: UserDefaults = .standard,
        legacySuiteNames: [String] = ["com.bernard.Saum", "com.bernard.SysPulse"]
    ) -> Bool {
        guard target.data(forKey: storageKey) == nil else { return false }
        let migratedSuffixes = [
            "language",
            "weatherDeliveredSlots",
            "qqMusicPrefersTraditionalLyrics",
            "savedAppendPrimaryPosition"
        ]
        for suite in legacySuiteNames {
            guard let legacy = UserDefaults(suiteName: suite) else { continue }
            let rawData = legacy.data(forKey: storageKey) ?? legacy.data(forKey: "SysPulse.preferences")
            guard let rawData,
                  let decoded = try? JSONDecoder().decode(UserPreferences.self, from: rawData) else {
                continue
            }
            decoded.save(to: target)
            for suffix in migratedSuffixes {
                let targetKey = "Saum.\(suffix)"
                guard target.object(forKey: targetKey) == nil else { continue }
                if let value = legacy.object(forKey: targetKey) ?? legacy.object(forKey: "SysPulse.\(suffix)") {
                    target.set(value, forKey: targetKey)
                }
            }
            return true
        }
        return false
    }
}

private extension KeyedDecodingContainer {
    func decode<T: Decodable>(_ target: inout T, forKey key: Key) throws {
        if let value = try decodeIfPresent(T.self, forKey: key) {
            target = value
        }
    }

    func decode<T: Decodable>(_ target: inout T?, forKey key: Key) throws {
        if let value = try decodeIfPresent(T.self, forKey: key) {
            target = value
        }
    }

    func decodeLossy<T: Decodable>(_ target: inout T, forKey key: Key) {
        if let value = try? decode(T.self, forKey: key) {
            target = value
        }
    }
}
