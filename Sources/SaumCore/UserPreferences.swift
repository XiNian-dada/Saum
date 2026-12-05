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
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UserPreferences()

        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? d.hasCompletedOnboarding
        self.updateChannel = try c.decodeIfPresent(UpdateChannel.self, forKey: .updateChannel) ?? d.updateChannel
        self.autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? d.autoCheckUpdates
        self.skippedUpdateTag = try c.decodeIfPresent(String.self, forKey: .skippedUpdateTag) ?? d.skippedUpdateTag
        self.lastUpdateCheckTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .lastUpdateCheckTimestamp) ?? d.lastUpdateCheckTimestamp
        self.menuBarIcons = (try? c.decode(MenuBarIconPreferences.self, forKey: .menuBarIcons)) ?? d.menuBarIcons
        self.menuBarDotOnly = try c.decodeIfPresent(Bool.self, forKey: .menuBarDotOnly) ?? d.menuBarDotOnly
        self.showMenuBarCPU = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarCPU) ?? d.showMenuBarCPU
        self.showMenuBarGPU = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarGPU) ?? d.showMenuBarGPU
        self.showMenuBarMemory = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarMemory) ?? d.showMenuBarMemory
        self.showMenuBarBattery = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarBattery) ?? d.showMenuBarBattery
        self.showMenuBarPowerWatts = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarPowerWatts) ?? d.showMenuBarPowerWatts
        self.showMenuBarTemp = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarTemp) ?? d.showMenuBarTemp
        self.showMenuBarFanRPM = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarFanRPM) ?? d.showMenuBarFanRPM
        self.showMenuBarNetwork = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarNetwork) ?? d.showMenuBarNetwork

        self.globalHotkeysEnabled = try c.decodeIfPresent(Bool.self, forKey: .globalHotkeysEnabled) ?? d.globalHotkeysEnabled
        self.hotkeyTogglePopover = try c.decodeIfPresent(Bool.self, forKey: .hotkeyTogglePopover) ?? d.hotkeyTogglePopover
        self.hotkeyToggleShelf = try c.decodeIfPresent(Bool.self, forKey: .hotkeyToggleShelf) ?? d.hotkeyToggleShelf
        self.hotkeyToggleFocusTimer = try c.decodeIfPresent(Bool.self, forKey: .hotkeyToggleFocusTimer) ?? d.hotkeyToggleFocusTimer
        self.hotkeyToggleCollapsedLyrics = try c.decodeIfPresent(Bool.self, forKey: .hotkeyToggleCollapsedLyrics) ?? d.hotkeyToggleCollapsedLyrics
        self.hotkeyCaptureScreenshot = try c.decodeIfPresent(Bool.self, forKey: .hotkeyCaptureScreenshot) ?? d.hotkeyCaptureScreenshot

        self.menuBarShelfMode = try c.decodeIfPresent(MenuBarShelfMode.self, forKey: .menuBarShelfMode) ?? d.menuBarShelfMode
        self.menuBarLayoutStyle = try c.decodeIfPresent(MenuBarLayoutStyle.self, forKey: .menuBarLayoutStyle) ?? d.menuBarLayoutStyle
        self.menuBarOverflowIdleSeconds = try c.decodeIfPresent(Double.self, forKey: .menuBarOverflowIdleSeconds) ?? d.menuBarOverflowIdleSeconds
        self.menuBarYieldAutoRestoreSeconds = try c.decodeIfPresent(Double.self, forKey: .menuBarYieldAutoRestoreSeconds) ?? d.menuBarYieldAutoRestoreSeconds
        self.menuBarUseHideBarrier = try c.decodeIfPresent(Bool.self, forKey: .menuBarUseHideBarrier) ?? d.menuBarUseHideBarrier
        self.menuBarOverflowRightZonePt = try c.decodeIfPresent(Double.self, forKey: .menuBarOverflowRightZonePt) ?? d.menuBarOverflowRightZonePt

        self.notchIslandEnabled = try c.decodeIfPresent(Bool.self, forKey: .notchIslandEnabled) ?? d.notchIslandEnabled
        self.notchHoverToExpand = try c.decodeIfPresent(Bool.self, forKey: .notchHoverToExpand) ?? d.notchHoverToExpand
        self.notchShowFocusPrompts = try c.decodeIfPresent(Bool.self, forKey: .notchShowFocusPrompts) ?? d.notchShowFocusPrompts
        self.notchShowCalendar = try c.decodeIfPresent(Bool.self, forKey: .notchShowCalendar) ?? d.notchShowCalendar
        self.notchShowCountdownHints = try c.decodeIfPresent(Bool.self, forKey: .notchShowCountdownHints) ?? d.notchShowCountdownHints
        if let rawPresets = try c.decodeIfPresent([Int].self, forKey: .focusTimerPresetsMinutes) {
            self.focusTimerPresetsMinutes = Self.sanitizedFocusTimerPresets(rawPresets)
        } else {
            self.focusTimerPresetsMinutes = d.focusTimerPresetsMinutes
        }
        self.keepAwakePreventDisplaySleep = try c.decodeIfPresent(Bool.self, forKey: .keepAwakePreventDisplaySleep) ?? d.keepAwakePreventDisplaySleep
        self.notchShowUSBConnections = try c.decodeIfPresent(Bool.self, forKey: .notchShowUSBConnections) ?? d.notchShowUSBConnections
        self.notchShowDisplayConnections = try c.decodeIfPresent(Bool.self, forKey: .notchShowDisplayConnections) ?? d.notchShowDisplayConnections
        self.notchShowAudioConnections = try c.decodeIfPresent(Bool.self, forKey: .notchShowAudioConnections) ?? d.notchShowAudioConnections
        self.notchAirPodsCaseOpenPopup = try c.decodeIfPresent(Bool.self, forKey: .notchAirPodsCaseOpenPopup) ?? d.notchAirPodsCaseOpenPopup
        self.notchAirPodsUseCustomAssets = try c.decodeIfPresent(Bool.self, forKey: .notchAirPodsUseCustomAssets) ?? d.notchAirPodsUseCustomAssets
        self.notchShowBatteryMilestones = try c.decodeIfPresent(Bool.self, forKey: .notchShowBatteryMilestones) ?? d.notchShowBatteryMilestones
        self.notchShowBluetoothPeripherals = try c.decodeIfPresent(Bool.self, forKey: .notchShowBluetoothPeripherals) ?? d.notchShowBluetoothPeripherals
        self.notchShowVolumeHUD = try c.decodeIfPresent(Bool.self, forKey: .notchShowVolumeHUD) ?? d.notchShowVolumeHUD
        self.notchShowBrightnessHUD = try c.decodeIfPresent(Bool.self, forKey: .notchShowBrightnessHUD) ?? d.notchShowBrightnessHUD
        self.notchShowPrivacyIndicators = try c.decodeIfPresent(Bool.self, forKey: .notchShowPrivacyIndicators) ?? d.notchShowPrivacyIndicators
        self.notchDropShelfEnabled = try c.decodeIfPresent(Bool.self, forKey: .notchDropShelfEnabled) ?? d.notchDropShelfEnabled
        self.notchOnlineArtwork = try c.decodeIfPresent(Bool.self, forKey: .notchOnlineArtwork) ?? d.notchOnlineArtwork
        self.notchShowLyrics = try c.decodeIfPresent(Bool.self, forKey: .notchShowLyrics) ?? d.notchShowLyrics
        self.notchShowCollapsedLyrics = try c.decodeIfPresent(Bool.self, forKey: .notchShowCollapsedLyrics) ?? d.notchShowCollapsedLyrics
        self.notchShowNowPlaying = try c.decodeIfPresent(Bool.self, forKey: .notchShowNowPlaying) ?? d.notchShowNowPlaying
        self.notchShowNetworkStatus = try c.decodeIfPresent(Bool.self, forKey: .notchShowNetworkStatus) ?? d.notchShowNetworkStatus
        self.notchShowWeatherGreeting = try c.decodeIfPresent(Bool.self, forKey: .notchShowWeatherGreeting) ?? d.notchShowWeatherGreeting
        self.weatherLocationMode = try c.decodeIfPresent(WeatherLocationMode.self, forKey: .weatherLocationMode) ?? d.weatherLocationMode
        self.weatherManualCity = try c.decodeIfPresent(SavedWeatherCity.self, forKey: .weatherManualCity) ?? d.weatherManualCity
        self.weatherGreetingCadence = try c.decodeIfPresent(WeatherGreetingCadence.self, forKey: .weatherGreetingCadence) ?? d.weatherGreetingCadence
        self.notchWeatherChangeAlerts = try c.decodeIfPresent(Bool.self, forKey: .notchWeatherChangeAlerts) ?? d.notchWeatherChangeAlerts
        self.notchShowSystemPulse = try c.decodeIfPresent(Bool.self, forKey: .notchShowSystemPulse) ?? d.notchShowSystemPulse
        self.notchNotificationMode = try c.decodeIfPresent(NotchNotificationMode.self, forKey: .notchNotificationMode) ?? d.notchNotificationMode
        self.notchNotificationHidePreview = try c.decodeIfPresent(Bool.self, forKey: .notchNotificationHidePreview) ?? d.notchNotificationHidePreview
        self.notchNotificationPrivacyMode = try c.decodeIfPresent(Bool.self, forKey: .notchNotificationPrivacyMode) ?? d.notchNotificationPrivacyMode
        self.notchNotificationMuteInFocus = try c.decodeIfPresent(Bool.self, forKey: .notchNotificationMuteInFocus) ?? d.notchNotificationMuteInFocus
        self.notchNotificationIncludeMirroredDevices = try c.decodeIfPresent(Bool.self, forKey: .notchNotificationIncludeMirroredDevices) ?? d.notchNotificationIncludeMirroredDevices

        self.showProcessesTab = try c.decodeIfPresent(Bool.self, forKey: .showProcessesTab) ?? d.showProcessesTab
        self.showBatteryTab = try c.decodeIfPresent(Bool.self, forKey: .showBatteryTab) ?? d.showBatteryTab
        self.showFansTab = try c.decodeIfPresent(Bool.self, forKey: .showFansTab) ?? d.showFansTab
        self.showStartupTab = try c.decodeIfPresent(Bool.self, forKey: .showStartupTab) ?? d.showStartupTab
        self.showPortsTab = try c.decodeIfPresent(Bool.self, forKey: .showPortsTab) ?? d.showPortsTab

        self.showOverviewCPU = try c.decodeIfPresent(Bool.self, forKey: .showOverviewCPU) ?? d.showOverviewCPU
        self.showOverviewMemory = try c.decodeIfPresent(Bool.self, forKey: .showOverviewMemory) ?? d.showOverviewMemory
        self.showOverviewDisk = try c.decodeIfPresent(Bool.self, forKey: .showOverviewDisk) ?? d.showOverviewDisk
        self.showOverviewBattery = try c.decodeIfPresent(Bool.self, forKey: .showOverviewBattery) ?? d.showOverviewBattery
        self.showOverviewNetFans = try c.decodeIfPresent(Bool.self, forKey: .showOverviewNetFans) ?? d.showOverviewNetFans
        self.showOverviewTopGroups = try c.decodeIfPresent(Bool.self, forKey: .showOverviewTopGroups) ?? d.showOverviewTopGroups
        self.showOverviewSparklines = try c.decodeIfPresent(Bool.self, forKey: .showOverviewSparklines) ?? d.showOverviewSparklines

        self.chargeLimitEnabled = try c.decodeIfPresent(Bool.self, forKey: .chargeLimitEnabled) ?? d.chargeLimitEnabled
        self.chargeLimitPercent = try c.decodeIfPresent(Int.self, forKey: .chargeLimitPercent) ?? d.chargeLimitPercent
        self.chargeHysteresisPercent = try c.decodeIfPresent(Int.self, forKey: .chargeHysteresisPercent) ?? d.chargeHysteresisPercent
        self.batteryShowDetailedStats = try c.decodeIfPresent(Bool.self, forKey: .batteryShowDetailedStats) ?? d.batteryShowDetailedStats

        self.highEnergyThreshold = try c.decodeIfPresent(HighEnergyThreshold.self, forKey: .highEnergyThreshold) ?? d.highEnergyThreshold
        self.includeSystemInHighEnergy = try c.decodeIfPresent(Bool.self, forKey: .includeSystemInHighEnergy) ?? d.includeSystemInHighEnergy

        self.fanAutoCurveEnabled = try c.decodeIfPresent(Bool.self, forKey: .fanAutoCurveEnabled) ?? d.fanAutoCurveEnabled
        self.fanCurveStartTempC = try c.decodeIfPresent(Double.self, forKey: .fanCurveStartTempC) ?? d.fanCurveStartTempC
        self.fanCurveHighTempC = try c.decodeIfPresent(Double.self, forKey: .fanCurveHighTempC) ?? d.fanCurveHighTempC
        self.fanCurveHighPercent = try c.decodeIfPresent(Double.self, forKey: .fanCurveHighPercent) ?? d.fanCurveHighPercent

        self.notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? d.notificationsEnabled
        self.runawayThresholdSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .runawayThresholdSeconds) ?? d.runawayThresholdSeconds
        self.highDiskWriteAlertMBPerSec = try c.decodeIfPresent(Double.self, forKey: .highDiskWriteAlertMBPerSec) ?? d.highDiskWriteAlertMBPerSec
        self.showCacheScannerInPorts = try c.decodeIfPresent(Bool.self, forKey: .showCacheScannerInPorts) ?? d.showCacheScannerInPorts
        self.mutedAnomalyKeys = try c.decodeIfPresent([String].self, forKey: .mutedAnomalyKeys) ?? d.mutedAnomalyKeys
        self.snoozedAnomalyUntil = try c.decodeIfPresent([String: Date].self, forKey: .snoozedAnomalyUntil) ?? d.snoozedAnomalyUntil
        self.snoozedAnomalyUntilReboot = try c.decodeIfPresent([String: String].self, forKey: .snoozedAnomalyUntilReboot) ?? d.snoozedAnomalyUntilReboot
        self.snoozedAnomalyUntilAC = try c.decodeIfPresent([String].self, forKey: .snoozedAnomalyUntilAC) ?? d.snoozedAnomalyUntilAC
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
        for suite in legacySuiteNames {
            guard let legacy = UserDefaults(suiteName: suite) else { continue }
            let rawData = legacy.data(forKey: storageKey) ?? legacy.data(forKey: "SysPulse.preferences")
            guard let rawData,
                  let decoded = try? JSONDecoder().decode(UserPreferences.self, from: rawData) else {
                continue
            }
            decoded.save(to: target)
            let keyPairs: [(String, String)] = [
                ("Saum.language", "Saum.language"),
                ("SysPulse.language", "Saum.language"),
                ("Saum.weatherDeliveredSlots", "Saum.weatherDeliveredSlots"),
                ("SysPulse.weatherDeliveredSlots", "Saum.weatherDeliveredSlots"),
                ("Saum.qqMusicPrefersTraditionalLyrics", "Saum.qqMusicPrefersTraditionalLyrics"),
                ("SysPulse.qqMusicPrefersTraditionalLyrics", "Saum.qqMusicPrefersTraditionalLyrics"),
                ("Saum.savedAppendPrimaryPosition", "Saum.savedAppendPrimaryPosition"),
                ("SysPulse.savedAppendPrimaryPosition", "Saum.savedAppendPrimaryPosition")
            ]
            for (oldKey, newKey) in keyPairs where target.object(forKey: newKey) == nil {
                if let value = legacy.object(forKey: oldKey) {
                    target.set(value, forKey: newKey)
                }
            }
            return true
        }
        return false
    }
}
