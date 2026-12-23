import Foundation

// MARK: - Zero-Permission Global Hotkeys (Carbon RegisterEventHotKey)

/// Global shortcut actions supported via Carbon `RegisterEventHotKey` (requires zero Accessibility permission).
public enum GlobalHotkeyAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case togglePopover
    case toggleOverflowShelf
    case toggleFocusTimer
    case toggleCollapsedLyrics
    case captureScreenshot
    case toggleClipboardHistory
    case toggleCleaningMode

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
        case .toggleCleaningMode: return 7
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
        case .toggleCleaningMode: return 40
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
        case .toggleCleaningMode: return "⌥⌘K"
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
        case .toggleCleaningMode: return "settings.hotkeys.toggle_cleaning_mode"
        }
    }
}

public struct CustomHotkeyBinding: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public var isValid: Bool {
        carbonModifiers & (256 | 2048 | 4096) != 0
            && carbonModifiers & ~UInt32(256 | 512 | 2048 | 4096) == 0
            && Self.keyLabels[keyCode] != nil
    }

    public var shortcutBadge: String {
        [(4096, "⌃"), (2048, "⌥"), (512, "⇧"), (256, "⌘")]
            .filter { carbonModifiers & UInt32($0.0) != 0 }
            .map(\.1).joined() + (Self.keyLabels[keyCode] ?? "?")
    }

    private static let keyLabels: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
        12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
        22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "−", 28: "8", 29: "0", 30: "]", 31: "O",
        32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "␣", 50: "`", 51: "⌫",
        53: "⎋", 65: ".", 67: "*", 69: "+", 75: "/", 76: "⌤", 78: "−", 81: "=", 82: "0", 83: "1",
        84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 109: "F10",
        111: "F12", 115: "↖", 116: "⇞", 117: "⌦", 118: "F4", 119: "↘", 120: "F2", 121: "⇟",
        122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]
}

extension GlobalHotkeyAction {
    public var defaultBinding: CustomHotkeyBinding {
        CustomHotkeyBinding(keyCode: virtualKeyCode, carbonModifiers: carbonModifiers)
    }
}

extension UserPreferences {
    public func effectiveHotkeyBinding(for action: GlobalHotkeyAction) -> CustomHotkeyBinding {
        guard let binding = customHotkeys?[action], binding.isValid else { return action.defaultBinding }
        return binding
    }

    public func duplicateHotkeyActions(for binding: CustomHotkeyBinding, excluding action: GlobalHotkeyAction) -> Set<GlobalHotkeyAction> {
        Set(GlobalHotkeyAction.allCases.filter { $0 != action && effectiveHotkeyBinding(for: $0) == binding })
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

/// A matched preference set is not an acknowledgement from the SMC helper.
public enum SystemProfileStatus: String, Sendable {
    case saved, waiting, applying, ready, batteryPending, fanPending, bothPending

    public var titleKey: String { "settings.profiles.status.\(rawValue)" }

    public var needsRetry: Bool {
        self == .batteryPending || self == .fanPending || self == .bothPending
    }

    public static func resolve(
        profile: SystemProfile, preferences: UserPreferences,
        hardwareEnabled: Bool, helperReady: Bool, busy: Bool,
        batteryUnavailable: Bool, fanUnavailable: Bool
    ) -> Self {
        guard hardwareEnabled else { return .saved }
        if busy { return .applying }
        guard helperReady else { return .waiting }
        let spec = SystemProfilePlanner.spec(for: profile)
        let batteryPending = preferences.chargeLimitEnabled != spec.chargeLimitEnabled || batteryUnavailable
        let fanPending = preferences.fanAutoCurveEnabled != spec.fanAutoCurveEnabled || fanUnavailable
        switch (batteryPending, fanPending) {
        case (true, true): return .bothPending
        case (true, false): return .batteryPending
        case (false, true): return .fanPending
        case (false, false): return .ready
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

    /// A profile can remain selected during partial application only while its switches are outstanding.
    public static func awaitsHardwareToggles(_ profile: SystemProfile, in prefs: UserPreferences) -> Bool {
        let target = spec(for: profile)
        guard prefs.chargeLimitEnabled != target.chargeLimitEnabled
            || prefs.fanAutoCurveEnabled != target.fanAutoCurveEnabled else { return false }
        var resolved = prefs
        resolved.chargeLimitEnabled = target.chargeLimitEnabled
        resolved.fanAutoCurveEnabled = target.fanAutoCurveEnabled
        return detect(from: resolved) == profile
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
                && (!s.chargeLimitEnabled || prefs.chargeLimitPercent == s.chargeLimitPercent)
                && fanMatch
                && prefs.notchNotificationPrivacyMode == s.notchPrivacyMode
                && prefs.notchNotificationMuteInFocus == s.notchMuteInFocus {
                return profile
            }
        }
        return nil
    }
}
