import Foundation

// MARK: - Zero-Permission Global Hotkeys (Carbon RegisterEventHotKey)

/// Global shortcut actions supported via Carbon `RegisterEventHotKey` (requires zero Accessibility permission).
public enum GlobalHotkeyAction: String, CaseIterable, Identifiable, Sendable {
    case togglePopover
    case toggleOverflowShelf
    case toggleFocusTimer
    case toggleCollapsedLyrics
    case captureScreenshot
    case toggleClipboardHistory

    public var id: String { rawValue }

    /// Stable numeric ID passed to Carbon `EventHotKeyID.id`.
    public var hotkeyID: UInt32 {
        switch self {
        case .togglePopover: return 1
        case .toggleOverflowShelf: return 2
        case .toggleFocusTimer: return 3
        case .toggleCollapsedLyrics: return 4
        case .captureScreenshot: return 5
        case .toggleClipboardHistory: return 6
        }
    }

    /// Virtual ANSI key code (`kVK_ANSI_P = 35`, `kVK_ANSI_B = 11`, `kVK_ANSI_T = 17`, `kVK_ANSI_L = 37`, `kVK_ANSI_A = 0`).
    public var virtualKeyCode: UInt32 {
        switch self {
        case .togglePopover: return 35 // P
        case .toggleOverflowShelf: return 11 // B
        case .toggleFocusTimer: return 17 // T
        case .toggleCollapsedLyrics: return 37 // L
        case .captureScreenshot: return 0 // A
        case .toggleClipboardHistory: return 9
        }
    }

    /// Carbon modifier flags (`cmdKey | optionKey = 256 | 2048 = 2304`).
    public var carbonModifiers: UInt32 {
        256 | 2048
    }

    /// Compact Apple-style keycap badge text.
    public var shortcutBadge: String {
        switch self {
        case .togglePopover: return "⌥⌘P"
        case .toggleOverflowShelf: return "⌥⌘B"
        case .toggleFocusTimer: return "⌥⌘T"
        case .toggleCollapsedLyrics: return "⌥⌘L"
        case .captureScreenshot: return "⌥⌘A"
        case .toggleClipboardHistory: return "⌥⌘V"
        }
    }

    public var titleKey: String {
        switch self {
        case .togglePopover: return "settings.hotkeys.toggle_popover"
        case .toggleOverflowShelf: return "settings.hotkeys.toggle_shelf"
        case .toggleFocusTimer: return "settings.hotkeys.toggle_timer"
        case .toggleCollapsedLyrics: return "settings.hotkeys.toggle_collapsed_lyrics"
        case .captureScreenshot: return "settings.hotkeys.capture_screenshot"
        case .toggleClipboardHistory: return "settings.hotkeys.toggle_clipboard"
        }
    }
}

// MARK: - One-Click Power & Thermal Profiles

/// Cohesive system preset combining charge limit, fan thermal policy, and Notch privacy/focus behavior.
public enum SystemProfile: String, CaseIterable, Identifiable, Sendable {
    case balanced
    case quietMeeting
    case performance
    case travel

    public var id: String { rawValue }

    public var titleKey: String {
        "profile.\(rawValue).title"
    }

    public var subtitleKey: String {
        "profile.\(rawValue).subtitle"
    }

    public var symbolName: String {
        switch self {
        case .balanced: return "gauge.with.dots.needle.50percent"
        case .quietMeeting: return "moon.stars.fill"
        case .performance: return "bolt.fill"
        case .travel: return "airplane"
        }
    }
}

/// Pure, side-effect-free planner for applying and recognizing `SystemProfile` presets.
public enum SystemProfilePlanner {
    /// Target hardware/software configuration for a profile.
    public struct ProfileSpec: Equatable, Sendable {
        public let chargeLimitEnabled: Bool
        public let chargeLimitPercent: Int
        public let fanAutoCurveEnabled: Bool
        public let fanCurveStartTempC: Double
        public let fanCurveHighTempC: Double
        public let fanCurveHighPercent: Double
        public let notchMuteInFocus: Bool
        public let notchPrivacyMode: Bool
    }

    public static func spec(for profile: SystemProfile) -> ProfileSpec {
        switch profile {
        case .balanced:
            return ProfileSpec(
                chargeLimitEnabled: true,
                chargeLimitPercent: 80,
                fanAutoCurveEnabled: false,
                fanCurveStartTempC: 65,
                fanCurveHighTempC: 82,
                fanCurveHighPercent: 80,
                notchMuteInFocus: true,
                notchPrivacyMode: false
            )
        case .quietMeeting:
            return ProfileSpec(
                chargeLimitEnabled: true,
                chargeLimitPercent: 80,
                fanAutoCurveEnabled: true,
                fanCurveStartTempC: 75,
                fanCurveHighTempC: 90,
                fanCurveHighPercent: 55,
                notchMuteInFocus: true,
                notchPrivacyMode: true
            )
        case .performance:
            return ProfileSpec(
                chargeLimitEnabled: true,
                chargeLimitPercent: 80,
                fanAutoCurveEnabled: true,
                fanCurveStartTempC: 55,
                fanCurveHighTempC: 75,
                fanCurveHighPercent: 95,
                notchMuteInFocus: false,
                notchPrivacyMode: false
            )
        case .travel:
            return ProfileSpec(
                chargeLimitEnabled: false,
                chargeLimitPercent: 80,
                fanAutoCurveEnabled: false,
                fanCurveStartTempC: 65,
                fanCurveHighTempC: 82,
                fanCurveHighPercent: 80,
                notchMuteInFocus: true,
                notchPrivacyMode: false
            )
        }
    }

    /// Applies profile preferences in place. Callers with SMC helper access should also invoke live
    /// `setChargeLimitEnabled` / `setFanCurveEnabled` to synchronize hardware state.
    public static func apply(_ profile: SystemProfile, to prefs: inout UserPreferences, includeHardwareToggles: Bool = true) {
        let s = spec(for: profile)
        prefs.chargeLimitPercent = s.chargeLimitPercent
        prefs.fanCurveStartTempC = s.fanCurveStartTempC
        prefs.fanCurveHighTempC = s.fanCurveHighTempC
        prefs.fanCurveHighPercent = s.fanCurveHighPercent
        prefs.notchNotificationMuteInFocus = s.notchMuteInFocus
        prefs.notchNotificationPrivacyMode = s.notchPrivacyMode
        if includeHardwareToggles {
            prefs.chargeLimitEnabled = s.chargeLimitEnabled
            prefs.fanAutoCurveEnabled = s.fanAutoCurveEnabled
        }
    }

    /// Detects whether the current preferences match one of the built-in presets.
    public static func detect(from prefs: UserPreferences) -> SystemProfile? {
        for profile in SystemProfile.allCases {
            let s = spec(for: profile)
            let fanMatch: Bool = if s.fanAutoCurveEnabled {
                prefs.fanAutoCurveEnabled
                    && abs(prefs.fanCurveStartTempC - s.fanCurveStartTempC) <= 1
                    && abs(prefs.fanCurveHighTempC - s.fanCurveHighTempC) <= 1
                    && abs(prefs.fanCurveHighPercent - s.fanCurveHighPercent) <= 2
            } else {
                !prefs.fanAutoCurveEnabled
            }
            if prefs.chargeLimitEnabled == s.chargeLimitEnabled
                && fanMatch
                && prefs.notchNotificationPrivacyMode == s.notchPrivacyMode
                && prefs.notchNotificationMuteInFocus == s.notchMuteInFocus {
                return profile
            }
        }
        return nil
    }
}
