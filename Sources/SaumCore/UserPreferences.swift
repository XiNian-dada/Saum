import Foundation
import os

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

public struct UserPreferencesLoadResult: Sendable {
    public let preferences: UserPreferences
    public let corruptedKeys: Set<String>
    public let rootWasCorrupted: Bool

    public init(preferences: UserPreferences, corruptedKeys: Set<String> = [], rootWasCorrupted: Bool = false) {
        self.preferences = preferences
        self.corruptedKeys = corruptedKeys
        self.rootWasCorrupted = rootWasCorrupted
    }
}

private typealias UserPreferencesDiagnosticsBox = OSAllocatedUnfairLock<Set<String>>

private extension CodingUserInfoKey {
    static let userPreferencesDiagnostics = CodingUserInfoKey(rawValue: "Saum.userPreferencesDiagnostics")!
}

/// Persisted user customization for menu bar items, visible tabs, overview cards, battery limits, and fan curve.
public struct UserPreferences: Codable, Sendable, Equatable {
    private static let storageKey = "Saum.preferences"
    public static let corruptedBackupStorageKey = "Saum.preferences.corruptedBackup"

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
    public var hotkeyToggleClipboard: Bool = true
    public var hotkeyToggleCleaningMode: Bool = false
    public var customHotkeys: [GlobalHotkeyAction: CustomHotkeyBinding]? = [:]

    public var clipboardHistoryEnabled: Bool = false
    public var clipboardMaxItems: Int = 200
    public var clipboardStoreImages: Bool = true
    public var clipboardAutoPaste: Bool = true
    public var clipboardIgnoreConcealed: Bool = true
    public var clipboardSkipSensitivePatterns: Bool = false
    public var clipboardExcludedBundleIDs: [String] = []
    public var screenRecordingCapturesSystemAudio: Bool = true

    // Menu Bar Shelf / Overflow management (Force Touch & Right-Click)
    public var menuBarShelfMode: MenuBarShelfMode = .yieldSpace
    public var menuBarLayoutStyle: MenuBarLayoutStyle = .append
    public var menuBarOverflowIdleSeconds: Double = 8
    public var menuBarYieldAutoRestoreSeconds: Double = 8
    public var menuBarUseHideBarrier: Bool = false
    public var menuBarOverflowRightZonePt: Double = 640

    public var hapticFeedbackEnabled = true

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
    public var notchQuietFullScreen = false
    public var notchQuietFocus = false
    public var notchPrivateDuringCapture = false
    public var notchExternalFeedback = false
    public var notchShowPrivacyIndicators: Bool = true
    public var notchDropShelfEnabled: Bool = true
    public var notchPinnedTools = NotchRailTool.defaults
    public var notchOnlineArtwork: Bool = false
    public var notchShowLyrics: Bool = false
    public var notchShowCollapsedLyrics: Bool = false
    public var notchShowNowPlaying: Bool = true
    public var notchShowDownloads: Bool = false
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
    public var showTrustedAppleDevices: Bool = false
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
        let diagnostics = decoder.userInfo[.userPreferencesDiagnostics] as? UserPreferencesDiagnosticsBox

        c.decodeLossy(&hasCompletedOnboarding, forKey: .hasCompletedOnboarding, diagnostics: diagnostics)
        c.decodeLossy(&updateChannel, forKey: .updateChannel, diagnostics: diagnostics)
        c.decodeLossy(&autoCheckUpdates, forKey: .autoCheckUpdates, diagnostics: diagnostics)
        c.decodeLossy(&skippedUpdateTag, forKey: .skippedUpdateTag, diagnostics: diagnostics)
        c.decodeLossy(&lastUpdateCheckTimestamp, forKey: .lastUpdateCheckTimestamp, diagnostics: diagnostics)
        c.decodeLossy(&menuBarIcons, forKey: .menuBarIcons, diagnostics: diagnostics)
        c.decodeLossy(&menuBarDotOnly, forKey: .menuBarDotOnly, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarCPU, forKey: .showMenuBarCPU, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarGPU, forKey: .showMenuBarGPU, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarMemory, forKey: .showMenuBarMemory, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarBattery, forKey: .showMenuBarBattery, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarPowerWatts, forKey: .showMenuBarPowerWatts, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarTemp, forKey: .showMenuBarTemp, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarFanRPM, forKey: .showMenuBarFanRPM, diagnostics: diagnostics)
        c.decodeLossy(&showMenuBarNetwork, forKey: .showMenuBarNetwork, diagnostics: diagnostics)

        c.decodeLossy(&globalHotkeysEnabled, forKey: .globalHotkeysEnabled, diagnostics: diagnostics)
        c.decodeLossy(&hotkeyTogglePopover, forKey: .hotkeyTogglePopover, diagnostics: diagnostics)
        c.decodeLossy(&hotkeyToggleShelf, forKey: .hotkeyToggleShelf, diagnostics: diagnostics)
        c.decodeLossy(&hotkeyToggleFocusTimer, forKey: .hotkeyToggleFocusTimer, diagnostics: diagnostics)
        c.decodeLossy(&hotkeyToggleCollapsedLyrics, forKey: .hotkeyToggleCollapsedLyrics, diagnostics: diagnostics)
        c.decodeLossy(&hotkeyCaptureScreenshot, forKey: .hotkeyCaptureScreenshot, diagnostics: diagnostics)
        c.decodeLossy(&hotkeyToggleClipboard, forKey: .hotkeyToggleClipboard, diagnostics: diagnostics)
        c.decodeLossy(&hotkeyToggleCleaningMode, forKey: .hotkeyToggleCleaningMode, diagnostics: diagnostics)
        c.decodeLossy(&customHotkeys, forKey: .customHotkeys, diagnostics: diagnostics)

        c.decodeLossy(&clipboardHistoryEnabled, forKey: .clipboardHistoryEnabled, diagnostics: diagnostics)
        c.decodeLossy(&clipboardMaxItems, forKey: .clipboardMaxItems, diagnostics: diagnostics)
        c.decodeLossy(&clipboardStoreImages, forKey: .clipboardStoreImages, diagnostics: diagnostics)
        c.decodeLossy(&clipboardAutoPaste, forKey: .clipboardAutoPaste, diagnostics: diagnostics)
        c.decodeLossy(&clipboardIgnoreConcealed, forKey: .clipboardIgnoreConcealed, diagnostics: diagnostics)
        c.decodeLossy(&clipboardSkipSensitivePatterns, forKey: .clipboardSkipSensitivePatterns, diagnostics: diagnostics)
        c.decodeLossy(&clipboardExcludedBundleIDs, forKey: .clipboardExcludedBundleIDs, diagnostics: diagnostics)
        c.decodeLossy(&screenRecordingCapturesSystemAudio, forKey: .screenRecordingCapturesSystemAudio, diagnostics: diagnostics)

        c.decodeLossy(&menuBarShelfMode, forKey: .menuBarShelfMode, diagnostics: diagnostics)
        c.decodeLossy(&menuBarLayoutStyle, forKey: .menuBarLayoutStyle, diagnostics: diagnostics)
        c.decodeLossy(&menuBarOverflowIdleSeconds, forKey: .menuBarOverflowIdleSeconds, diagnostics: diagnostics)
        c.decodeLossy(&menuBarYieldAutoRestoreSeconds, forKey: .menuBarYieldAutoRestoreSeconds, diagnostics: diagnostics)
        c.decodeLossy(&menuBarUseHideBarrier, forKey: .menuBarUseHideBarrier, diagnostics: diagnostics)
        c.decodeLossy(&menuBarOverflowRightZonePt, forKey: .menuBarOverflowRightZonePt, diagnostics: diagnostics)

        c.decodeLossy(&hapticFeedbackEnabled, forKey: .hapticFeedbackEnabled, diagnostics: diagnostics)
        c.decodeLossy(&notchIslandEnabled, forKey: .notchIslandEnabled, diagnostics: diagnostics)
        c.decodeLossy(&notchHoverToExpand, forKey: .notchHoverToExpand, diagnostics: diagnostics)
        c.decodeLossy(&notchShowFocusPrompts, forKey: .notchShowFocusPrompts, diagnostics: diagnostics)
        c.decodeLossy(&notchShowCalendar, forKey: .notchShowCalendar, diagnostics: diagnostics)
        c.decodeLossy(&notchShowCountdownHints, forKey: .notchShowCountdownHints, diagnostics: diagnostics)
        var rawPresets: [Int]?
        c.decodeLossy(&rawPresets, forKey: .focusTimerPresetsMinutes, diagnostics: diagnostics)
        if let rawPresets {
            focusTimerPresetsMinutes = Self.sanitizedFocusTimerPresets(rawPresets)
        }
        c.decodeLossy(&keepAwakePreventDisplaySleep, forKey: .keepAwakePreventDisplaySleep, diagnostics: diagnostics)
        c.decodeLossy(&notchShowUSBConnections, forKey: .notchShowUSBConnections, diagnostics: diagnostics)
        c.decodeLossy(&notchShowDisplayConnections, forKey: .notchShowDisplayConnections, diagnostics: diagnostics)
        c.decodeLossy(&notchShowAudioConnections, forKey: .notchShowAudioConnections, diagnostics: diagnostics)
        c.decodeLossy(&notchAirPodsCaseOpenPopup, forKey: .notchAirPodsCaseOpenPopup, diagnostics: diagnostics)
        c.decodeLossy(&notchAirPodsUseCustomAssets, forKey: .notchAirPodsUseCustomAssets, diagnostics: diagnostics)
        c.decodeLossy(&notchShowBatteryMilestones, forKey: .notchShowBatteryMilestones, diagnostics: diagnostics)
        c.decodeLossy(&notchShowBluetoothPeripherals, forKey: .notchShowBluetoothPeripherals, diagnostics: diagnostics)
        c.decodeLossy(&notchShowVolumeHUD, forKey: .notchShowVolumeHUD, diagnostics: diagnostics)
        c.decodeLossy(&notchShowBrightnessHUD, forKey: .notchShowBrightnessHUD, diagnostics: diagnostics)
        c.decodeLossy(&notchQuietFullScreen, forKey: .notchQuietFullScreen, diagnostics: diagnostics)
        c.decodeLossy(&notchQuietFocus, forKey: .notchQuietFocus, diagnostics: diagnostics)
        c.decodeLossy(&notchPrivateDuringCapture, forKey: .notchPrivateDuringCapture, diagnostics: diagnostics)
        c.decodeLossy(&notchExternalFeedback, forKey: .notchExternalFeedback, diagnostics: diagnostics)
        c.decodeLossy(&notchShowPrivacyIndicators, forKey: .notchShowPrivacyIndicators, diagnostics: diagnostics)
        c.decodeLossy(&notchDropShelfEnabled, forKey: .notchDropShelfEnabled, diagnostics: diagnostics)
        c.decodeLossy(&notchPinnedTools, forKey: .notchPinnedTools, diagnostics: diagnostics)
        notchPinnedTools = NotchRailTool.normalized(notchPinnedTools)
        c.decodeLossy(&notchOnlineArtwork, forKey: .notchOnlineArtwork, diagnostics: diagnostics)
        c.decodeLossy(&notchShowLyrics, forKey: .notchShowLyrics, diagnostics: diagnostics)
        c.decodeLossy(&notchShowCollapsedLyrics, forKey: .notchShowCollapsedLyrics, diagnostics: diagnostics)
        c.decodeLossy(&notchShowNowPlaying, forKey: .notchShowNowPlaying, diagnostics: diagnostics)
        c.decodeLossy(&notchShowDownloads, forKey: .notchShowDownloads, diagnostics: diagnostics)
        c.decodeLossy(&notchShowNetworkStatus, forKey: .notchShowNetworkStatus, diagnostics: diagnostics)
        c.decodeLossy(&notchShowWeatherGreeting, forKey: .notchShowWeatherGreeting, diagnostics: diagnostics)
        c.decodeLossy(&weatherLocationMode, forKey: .weatherLocationMode, diagnostics: diagnostics)
        c.decodeLossy(&weatherManualCity, forKey: .weatherManualCity, diagnostics: diagnostics)
        c.decodeLossy(&weatherGreetingCadence, forKey: .weatherGreetingCadence, diagnostics: diagnostics)
        c.decodeLossy(&notchWeatherChangeAlerts, forKey: .notchWeatherChangeAlerts, diagnostics: diagnostics)
        c.decodeLossy(&notchShowSystemPulse, forKey: .notchShowSystemPulse, diagnostics: diagnostics)
        c.decodeLossy(&notchNotificationMode, forKey: .notchNotificationMode, diagnostics: diagnostics)
        c.decodeLossy(&notchNotificationHidePreview, forKey: .notchNotificationHidePreview, diagnostics: diagnostics)
        c.decodeLossy(&notchNotificationPrivacyMode, forKey: .notchNotificationPrivacyMode, diagnostics: diagnostics)
        c.decodeLossy(&notchNotificationMuteInFocus, forKey: .notchNotificationMuteInFocus, diagnostics: diagnostics)
        c.decodeLossy(&notchNotificationIncludeMirroredDevices, forKey: .notchNotificationIncludeMirroredDevices, diagnostics: diagnostics)

        c.decodeLossy(&showProcessesTab, forKey: .showProcessesTab, diagnostics: diagnostics)
        c.decodeLossy(&showBatteryTab, forKey: .showBatteryTab, diagnostics: diagnostics)
        c.decodeLossy(&showFansTab, forKey: .showFansTab, diagnostics: diagnostics)
        c.decodeLossy(&showStartupTab, forKey: .showStartupTab, diagnostics: diagnostics)
        c.decodeLossy(&showPortsTab, forKey: .showPortsTab, diagnostics: diagnostics)

        c.decodeLossy(&showOverviewCPU, forKey: .showOverviewCPU, diagnostics: diagnostics)
        c.decodeLossy(&showOverviewMemory, forKey: .showOverviewMemory, diagnostics: diagnostics)
        c.decodeLossy(&showOverviewDisk, forKey: .showOverviewDisk, diagnostics: diagnostics)
        c.decodeLossy(&showOverviewBattery, forKey: .showOverviewBattery, diagnostics: diagnostics)
        c.decodeLossy(&showTrustedAppleDevices, forKey: .showTrustedAppleDevices, diagnostics: diagnostics)
        c.decodeLossy(&showOverviewNetFans, forKey: .showOverviewNetFans, diagnostics: diagnostics)
        c.decodeLossy(&showOverviewTopGroups, forKey: .showOverviewTopGroups, diagnostics: diagnostics)
        c.decodeLossy(&showOverviewSparklines, forKey: .showOverviewSparklines, diagnostics: diagnostics)

        c.decodeLossy(&chargeLimitEnabled, forKey: .chargeLimitEnabled, diagnostics: diagnostics)
        c.decodeLossy(&chargeLimitPercent, forKey: .chargeLimitPercent, diagnostics: diagnostics)
        c.decodeLossy(&chargeHysteresisPercent, forKey: .chargeHysteresisPercent, diagnostics: diagnostics)
        c.decodeLossy(&batteryShowDetailedStats, forKey: .batteryShowDetailedStats, diagnostics: diagnostics)

        c.decodeLossy(&highEnergyThreshold, forKey: .highEnergyThreshold, diagnostics: diagnostics)
        c.decodeLossy(&includeSystemInHighEnergy, forKey: .includeSystemInHighEnergy, diagnostics: diagnostics)

        c.decodeLossy(&fanAutoCurveEnabled, forKey: .fanAutoCurveEnabled, diagnostics: diagnostics)
        c.decodeLossy(&fanCurveStartTempC, forKey: .fanCurveStartTempC, diagnostics: diagnostics)
        c.decodeLossy(&fanCurveHighTempC, forKey: .fanCurveHighTempC, diagnostics: diagnostics)
        c.decodeLossy(&fanCurveHighPercent, forKey: .fanCurveHighPercent, diagnostics: diagnostics)

        c.decodeLossy(&notificationsEnabled, forKey: .notificationsEnabled, diagnostics: diagnostics)
        c.decodeLossy(&runawayThresholdSeconds, forKey: .runawayThresholdSeconds, diagnostics: diagnostics)
        c.decodeLossy(&highDiskWriteAlertMBPerSec, forKey: .highDiskWriteAlertMBPerSec, diagnostics: diagnostics)
        c.decodeLossy(&showCacheScannerInPorts, forKey: .showCacheScannerInPorts, diagnostics: diagnostics)
        c.decodeLossy(&mutedAnomalyKeys, forKey: .mutedAnomalyKeys, diagnostics: diagnostics)
        c.decodeLossy(&snoozedAnomalyUntil, forKey: .snoozedAnomalyUntil, diagnostics: diagnostics)
        c.decodeLossy(&snoozedAnomalyUntilReboot, forKey: .snoozedAnomalyUntilReboot, diagnostics: diagnostics)
        c.decodeLossy(&snoozedAnomalyUntilAC, forKey: .snoozedAnomalyUntilAC, diagnostics: diagnostics)
    }

    public static func load(from defaults: UserDefaults = .standard) -> UserPreferences {
        loadWithDiagnostics(from: defaults).preferences
    }

    public static func loadWithDiagnostics(from defaults: UserDefaults = .standard) -> UserPreferencesLoadResult {
        guard let data = defaults.data(forKey: storageKey) else {
            return UserPreferencesLoadResult(preferences: UserPreferences())
        }

        let diagnostics = UserPreferencesDiagnosticsBox(initialState: Set<String>())
        let decoder = JSONDecoder()
        decoder.userInfo[.userPreferencesDiagnostics] = diagnostics
        do {
            let preferences = try decoder.decode(UserPreferences.self, from: data)
            let corruptedKeys = diagnostics.withLock { $0 }
            return UserPreferencesLoadResult(preferences: preferences, corruptedKeys: corruptedKeys)
        } catch {
            // Keep the opaque blob available for recovery/diagnosis instead of silently discarding it.
            defaults.set(data, forKey: corruptedBackupStorageKey)
            return UserPreferencesLoadResult(preferences: UserPreferences(), corruptedKeys: ["<root>"], rootWasCorrupted: true)
        }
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
    func decodeLossy<T: Decodable>(
        _ target: inout T,
        forKey key: Key,
        diagnostics: UserPreferencesDiagnosticsBox?
    ) {
        do {
            if let value = try decodeIfPresent(T.self, forKey: key) {
                target = value
            }
        } catch {
            diagnostics?.withLock { _ = $0.insert(key.stringValue) }
        }
    }
}
