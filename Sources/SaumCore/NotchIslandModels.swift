import CoreGraphics
import Foundation

/// Sizes both USB wings from the cutout to the nearest visible top-bar item on this display.
public struct NotchUSBLayout: Sendable {
    public let wing: CGFloat
    public let usesWings: Bool

    public init(cutout: CGRect, menuBar: CGRect, statusFrames: [CGRect]) {
        var available = min(cutout.minX - menuBar.minX, menuBar.maxX - cutout.maxX)
        for frame in statusFrames where menuBar.intersects(frame) && (14...48).contains(frame.height) {
            // The transparent hide barrier can extend thousands of points across the display.
            guard frame.width > 1, frame.width <= menuBar.width else { continue }
            let distance = max(frame.minX - cutout.maxX, cutout.minX - frame.maxX)
            available = min(available, max(0, distance))
        }
        wing = min(86, max(0, floor(available) - 4))
        usesWings = wing >= 42
    }
}

/// Canonical width tiers for non-clearance-bounded Notch Island cards and HUD strips.
/// Grouping sibling phases onto shared tiers prevents lateral silhouette jitter during handoffs.
public enum NotchWidthTier: Sendable {
    /// Compact HUD & imminent-schedule strip (Focus HUD, Caps Lock HUD, Schedule Peek).
    case compact
    /// Standard card width (Notification Stack, Now Playing, Volume/Brightness HUD).
    case regular
    /// Full workspace width (Expanded Calendar Workspace, Drop Shelf).
    case wide

    public func width(forNotchWidth notchWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        let target: CGFloat = switch self {
        case .compact: max(368, notchWidth + 192)
        case .regular: max(418, notchWidth + 228)
        case .wide: max(492, notchWidth + 298)
        }
        return min(maxWidth, target)
    }
}

/// Monotonic shadow and bottom-edge rim elevation tiers for the Notch Island silhouette.
public enum NotchElevation: Sendable, Equatable {
    /// Flush against the hardware notch with no chin content (0 shadow, 0 rim).
    case flush
    /// Collapsed notch with a subtle chin strip (lyrics / countdown hint).
    case resting
    /// Transient HUDs, hover peek, and single-row peripheral cards.
    case peek
    /// Sub-notch interactive cards (Schedule Peek, Notification Stack).
    case card
    /// Full workspace sheets (Expanded Calendar, Drop Shelf, Now Playing, AirPods Showcase).
    case sheet

    public var shadowOpacity: Double {
        switch self {
        case .flush: 0.0
        case .resting: 0.18
        case .peek: 0.30
        case .card: 0.34
        case .sheet: 0.38
        }
    }

    public var shadowRadius: CGFloat {
        switch self {
        case .flush: 0
        case .resting: 7
        case .peek: 10
        case .card: 15
        case .sheet: 18
        }
    }

    public var shadowY: CGFloat {
        switch self {
        case .flush: 0
        case .resting: 2
        case .peek: 4
        case .card: 5
        case .sheet: 6
        }
    }

    public var rimOpacity: Double {
        switch self {
        case .flush: 0.0
        case .resting: 0.06
        case .peek: 0.10
        case .card: 0.12
        case .sheet: 0.14
        }
    }
}

/// Pure logarithmic rubber-band damper for expanded Notch Island vertical overscroll.
/// Asymptotically bounds downward pull within `[0, maxStretch]` so the pure-black silhouette
/// responds with tactile silicone tension while staying safely inside panel canvas bounds.
public enum NotchRubberBand {
    public static let defaultMaxStretch: CGFloat = 5.0
    public static let defaultResistance: CGFloat = 46.0

    public static func stretch(
        forAccumulatedPull pull: CGFloat,
        maxStretch: CGFloat = defaultMaxStretch,
        resistance: CGFloat = defaultResistance
    ) -> CGFloat {
        guard pull.isFinite, maxStretch.isFinite, resistance.isFinite,
              pull > 0, maxStretch > 0, resistance > 0 else {
            return 0
        }
        return maxStretch * (1.0 - exp(-pull / resistance))
    }
}

/// Keep the power source and charge at fixed centers even when the title or digit count changes.
package struct NotchPowerLayout {
    package let bodyWidth: CGFloat
    package let width: CGFloat
    package let height: CGFloat
    package let wing: CGFloat
    package let cutoutHeight: CGFloat
    package let centeredWingWidth: CGFloat

    package init(
        hasNotch: Bool,
        notchWidth: CGFloat,
        notchHeight: CGFloat,
        sideClearance: CGFloat,
        earRadius: CGFloat,
        centeredWingWidth: CGFloat = 64
    ) {
        cutoutHeight = hasNotch ? notchHeight : 0
        self.centeredWingWidth = max(0, centeredWingWidth)
        let available = sideClearance - earRadius
        // A three-digit percentage needs 36pt plus 14pt outer clearance to match NotchLayout.wingOuterInset.
        wing = hasNotch && available >= self.centeredWingWidth ? self.centeredWingWidth : 0
        if hasNotch {
            bodyWidth = notchWidth + 2 * wing
            height = notchHeight + (wing > 0 ? 28 : 50)
        } else {
            bodyWidth = 204
            height = max(38, notchHeight + 4)
        }
        width = bodyWidth + 2 * earRadius
    }
}

/// Resting peninsula geometry, centered on the physical notch regardless of which badge is visible.
package struct NotchRestingLayout {
    package let wingWidth: CGFloat
    package let earRadius: CGFloat
    /// True when the menu bar flanking the physical notch lacks enough room for side wings,
    /// so left/right ear badges tuck away cleanly into the pure hardware notch silhouette (never extending below).
    package let hidesEarBadges: Bool
    private let notchWidth: CGFloat

    package init(
        notchWidth: CGFloat,
        hasSchedule: Bool,
        hasSystemHint: Bool,
        isHovering: Bool,
        sideClearance: CGFloat,
        compactLeftBadge: Bool = false,
        notchHeight: CGFloat = 32
    ) {
        self.notchWidth = notchWidth
        let preferredRadius: CGFloat = isHovering ? 7 : 6
        // Reserve generous Apple concentric breathing room (>= 9pt outer/inner margin on a 20pt cover,
        // >= 11pt on the right spectrum, and >= 7.5pt on solo Focus/Caps Lock icons).
        let compactWing = max(36, min(42, notchHeight.rounded() + 6))
        let preferredWing: CGFloat = hasSchedule ? (compactLeftBadge ? compactWing : 40) : (hasSystemHint ? 30 : 0)
        let minimumWing: CGFloat = hasSchedule ? 30 : (hasSystemHint ? 24 : 0)
        // Keep badges in the same row when the hover transition adds one point to the flare;
        // when tighter, tuck ear badges inside the physical notch rather than extending below it.
        let tucked = minimumWing > 0 && sideClearance < minimumWing + 7
        hidesEarBadges = tucked
        earRadius = min(preferredRadius, sideClearance)
        let availableWing = max(0, sideClearance - earRadius)
        let hoverExpansion: CGFloat = isHovering ? 6 : 0
        wingWidth = min(availableWing, (tucked ? 0 : preferredWing) + hoverExpansion)
    }

    package var bodyWidth: CGFloat { notchWidth + 2 * wingWidth }
    package var shapeWidth: CGFloat { bodyWidth + 2 * earRadius }

    package static func sideClearance(cutout: CGRect, menuBar: CGRect, statusFrames: [CGRect]) -> CGFloat {
        var available = min(cutout.minX - menuBar.minX, menuBar.maxX - cutout.maxX)
        for frame in statusFrames where menuBar.intersects(frame) && (14...48).contains(frame.height) {
            guard frame.width > 1, frame.width <= menuBar.width else { continue }
            let distance = max(frame.minX - cutout.maxX, cutout.minX - frame.maxX)
            available = min(available, max(0, distance))
        }
        return max(0, floor(available) - 4)
    }
}

/// Semantic tint token for Focus modes in the Notch Island.
public enum FocusTintToken: String, Sendable, Equatable {
    case indigo
    case blue
    case purple
    case teal
    case green
    case orange
}

/// Current macOS Focus / Do Not Disturb mode snapshot.
public struct FocusModeState: Sendable, Equatable {
    public let isActive: Bool
    public let modeIdentifier: String?
    public let displayName: String
    public let symbolName: String
    public let tint: FocusTintToken

    public init(
        isActive: Bool,
        modeIdentifier: String? = nil,
        displayName: String = "",
        symbolName: String = "moon.fill",
        tint: FocusTintToken = .indigo
    ) {
        self.isActive = isActive
        self.modeIdentifier = modeIdentifier
        self.displayName = displayName
        self.symbolName = symbolName
        self.tint = tint
    }

    public static let inactive = FocusModeState(
        isActive: false,
        modeIdentifier: nil,
        displayName: "",
        symbolName: "moon.fill",
        tint: .indigo
    )
}

/// Pure parsers for macOS Focus databases (`~/Library/DoNotDisturb/DB/Assertions.json` & `ModeConfigurations.json`).
public enum FocusDatabaseParser {
    public struct ModeMetadata: Sendable, Equatable {
        public let identifier: String
        public let name: String
        public let symbolName: String
        public let tint: FocusTintToken

        public init(identifier: String, name: String, symbolName: String, tint: FocusTintToken) {
            self.identifier = identifier
            self.name = name
            self.symbolName = symbolName
            self.tint = tint
        }
    }

    /// Parses active Focus mode identifier from `Assertions.json` payload. Returns `nil` when no Focus mode is active.
    public static func parseActiveModeIdentifier(fromAssertionsData data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            return nil
        }
        for entry in entries {
            guard let records = entry["storeAssertionRecords"] as? [[String: Any]], !records.isEmpty else {
                continue
            }
            for record in records {
                if let details = record["assertionDetails"] as? [String: Any],
                   let modeID = details["assertionDetailsModeIdentifier"] as? String,
                   !modeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return modeID
                }
            }
        }
        return nil
    }

    /// Parses configured Focus modes (name, SF Symbol, tint) from `ModeConfigurations.json`.
    public static func parseModeConfigurations(from data: Data) -> [String: ModeMetadata] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            return [:]
        }
        var result: [String: ModeMetadata] = [:]
        for entry in entries {
            guard let configs = entry["modeConfigurations"] as? [String: Any] else { continue }
            for (key, rawConfig) in configs {
                guard let cfg = rawConfig as? [String: Any],
                      let mode = cfg["mode"] as? [String: Any] else {
                    continue
                }
                let identifier = (mode["modeIdentifier"] as? String) ?? key
                let name = (mode["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let symbol = (mode["symbolImageName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "moon.fill"
                let tintName = (mode["tintColorName"] as? String) ?? ""
                result[identifier] = ModeMetadata(
                    identifier: identifier,
                    name: name,
                    symbolName: symbol.isEmpty ? "moon.fill" : symbol,
                    tint: mapTint(tintName, identifier: identifier)
                )
            }
        }
        return result
    }

    /// Resolves a complete `FocusModeState` given an active identifier and optional configuration dictionary.
    public static func resolveState(
        activeIdentifier: String?,
        configurations: [String: ModeMetadata],
        language: AppLanguage = .system
    ) -> FocusModeState {
        guard let activeID = activeIdentifier, !activeID.isEmpty else {
            return .inactive
        }
        if let meta = configurations[activeID] {
            let resolvedName = localizedDisplayName(rawName: meta.name, identifier: activeID, language: language)
            return FocusModeState(
                isActive: true,
                modeIdentifier: activeID,
                displayName: resolvedName,
                symbolName: meta.symbolName,
                tint: meta.tint
            )
        }
        return FocusModeState(
            isActive: true,
            modeIdentifier: activeID,
            displayName: fallbackDisplayName(for: activeID, language: language),
            symbolName: fallbackSymbol(for: activeID),
            tint: mapTint("", identifier: activeID)
        )
    }

    private static let builtInDisplayNameKeys: [String: String] = [
        "do not disturb": "notch.focus.dnd",
        "reduce interruptions": "notch.focus.reduce_interruptions",
        "sleep": "notch.focus.sleep",
        "work": "notch.focus.work",
        "personal": "notch.focus.personal",
        "driving": "notch.focus.driving",
        "reading": "notch.focus.reading",
        "fitness": "notch.focus.fitness",
        "gaming": "notch.focus.gaming",
        "mindfulness": "notch.focus.mindfulness"
    ]

    private static func localizedDisplayName(rawName: String, identifier: String, language: AppLanguage) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return fallbackDisplayName(for: identifier, language: language)
        }
        if let key = builtInDisplayNameKeys[trimmed.lowercased()] {
            return L10n.string(key, language: language)
        }
        return trimmed
    }

    private static func fallbackDisplayName(for identifier: String, language: AppLanguage) -> String {
        let lower = identifier.lowercased()
        if lower.contains("reduce-interruptions") || lower.contains("reduceinterruptions") {
            return L10n.string("notch.focus.reduce_interruptions", language: language)
        }
        if lower.contains("sleep") {
            return L10n.string("notch.focus.sleep", language: language)
        }
        if lower.contains("work") {
            return L10n.string("notch.focus.work", language: language)
        }
        if lower.contains("personal") {
            return L10n.string("notch.focus.personal", language: language)
        }
        if lower.contains("driving") {
            return L10n.string("notch.focus.driving", language: language)
        }
        if lower.contains("reading") {
            return L10n.string("notch.focus.reading", language: language)
        }
        if lower.contains("fitness") {
            return L10n.string("notch.focus.fitness", language: language)
        }
        if lower.contains("gaming") {
            return L10n.string("notch.focus.gaming", language: language)
        }
        if lower.contains("mindfulness") {
            return L10n.string("notch.focus.mindfulness", language: language)
        }
        return L10n.string("notch.focus.dnd", language: language)
    }

    private static func fallbackSymbol(for identifier: String) -> String {
        let lower = identifier.lowercased()
        if lower.contains("reduce-interruptions") || lower.contains("reduceinterruptions") { return "sparkles" }
        if lower.contains("sleep") { return "bed.double.fill" }
        if lower.contains("work") { return "person.crop.square.fill" }
        if lower.contains("personal") { return "person.fill" }
        if lower.contains("driving") { return "car.fill" }
        if lower.contains("reading") { return "book.fill" }
        if lower.contains("fitness") { return "figure.run" }
        if lower.contains("gaming") { return "gamecontroller.fill" }
        if lower.contains("mindfulness") { return "figure.mind.and.body" }
        return "moon.fill"
    }

    private static func mapTint(_ raw: String, identifier: String) -> FocusTintToken {
        let combined = (raw + " " + identifier).lowercased()
        if combined.contains("reduce-interruptions") || combined.contains("reduceinterruptions") { return .purple }
        if combined.contains("teal") || combined.contains("cyan") || combined.contains("sleep") || combined.contains("mindfulness") { return .teal }
        if combined.contains("blue") || combined.contains("work") { return .blue }
        if combined.contains("green") || combined.contains("fitness") { return .green }
        if combined.contains("orange") || combined.contains("reading") { return .orange }
        if combined.contains("purple") || combined.contains("personal") { return .purple }
        return .indigo
    }
}

/// Lightweight calendar event summary displayed inside the Notch Island.
public struct DisplayScreenDescriptor: Sendable, Equatable {
    public let id: String
    public let frame: CGRect
    public let auxiliaryTopLeft: CGRect?
    public let auxiliaryTopRight: CGRect?
    public let safeAreaTop: CGFloat
    public let isBuiltIn: Bool

    public init(
        id: String,
        frame: CGRect,
        auxiliaryTopLeft: CGRect?,
        auxiliaryTopRight: CGRect?,
        safeAreaTop: CGFloat,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.frame = frame
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
        self.safeAreaTop = safeAreaTop
        self.isBuiltIn = isBuiltIn
    }
}

package struct NotchCalendarWindow: Equatable, Sendable {
    package let start: Date
    package let end: Date

    package init(now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let range = NotchSchedulePlanner.defaultDayOffsetRange
        start = calendar.date(byAdding: .day, value: range.lowerBound, to: today)
            ?? today.addingTimeInterval(TimeInterval(range.lowerBound) * 86_400)
        end = calendar.date(byAdding: .day, value: range.upperBound + 1, to: today)
            ?? today.addingTimeInterval(TimeInterval(range.upperBound + 1) * 86_400)
    }
}

package struct NotchCalendarSnapshot: Sendable {
    package let window: NotchCalendarWindow
    package let events: [CalendarEventSummary]

    package init(window: NotchCalendarWindow, events: [CalendarEventSummary]) {
        self.window = window
        self.events = events
    }

    package func cachedEvents(in requestedWindow: NotchCalendarWindow, reload: Bool) -> [CalendarEventSummary]? {
        guard !reload, window == requestedWindow else { return nil }
        return events
    }
}

package struct NotchMeetingLinkCache {
    private struct Fields: Equatable {
        let eventURL: String?
        let location: String?
        let notes: String?
    }

    private var linksByEvent: [String: (fields: Fields, link: String?)] = [:]
    private let extract: (String?, String?, String?) -> String?

    package init(extract: @escaping (String?, String?, String?) -> String? = NotchSchedulePlanner.extractMeetingURL) {
        self.extract = extract
    }

    package mutating func link(for id: String, eventURL: String?, location: String?, notes: String?) -> String? {
        let fields = Fields(eventURL: eventURL, location: location, notes: notes)
        if let cached = linksByEvent[id], cached.fields == fields {
            return cached.link
        }
        let link = extract(eventURL, location, notes)
        linksByEvent[id] = (fields, link)
        return link
    }

    package mutating func retainEvents(withIDs ids: Set<String>) {
        linksByEvent = linksByEvent.filter { ids.contains($0.key) }
    }
}

/// Pure calendar filtering, meeting-link extraction, and hardware notch geometry calculator.
