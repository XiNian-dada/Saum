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
        case .resting: 0.24
        case .peek, .card, .sheet: 0.46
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

/// Resting peninsula geometry, centered on the physical notch regardless of which badge is visible.
package struct NotchRestingLayout {
    package let wingWidth: CGFloat
    package let earRadius: CGFloat
    package let showsBadgesBelowNotch: Bool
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
        earRadius = min(preferredRadius, sideClearance)
        let availableWing = max(0, sideClearance - earRadius)
        // Keep badges in the same row when the hover transition adds one point to the flare.
        showsBadgesBelowNotch = minimumWing > 0 && sideClearance < minimumWing + 7
        let hoverExpansion: CGFloat = isHovering ? 6 : 0
        wingWidth = min(availableWing, (showsBadgesBelowNotch ? 0 : preferredWing) + hoverExpansion)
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
            let resolvedName = meta.name.isEmpty ? fallbackDisplayName(for: activeID, language: language) : meta.name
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

    private static func fallbackDisplayName(for identifier: String, language: AppLanguage) -> String {
        let lower = identifier.lowercased()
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
        return L10n.string("notch.focus.dnd", language: language)
    }

    private static func fallbackSymbol(for identifier: String) -> String {
        let lower = identifier.lowercased()
        if lower.contains("sleep") { return "bed.double.fill" }
        if lower.contains("work") { return "person.crop.square.fill" }
        if lower.contains("personal") { return "person.fill" }
        if lower.contains("driving") { return "car.fill" }
        if lower.contains("reading") { return "book.fill" }
        return "moon.fill"
    }

    private static func mapTint(_ raw: String, identifier: String) -> FocusTintToken {
        let combined = (raw + " " + identifier).lowercased()
        if combined.contains("teal") || combined.contains("cyan") || combined.contains("sleep") { return .teal }
        if combined.contains("blue") || combined.contains("work") { return .blue }
        if combined.contains("green") || combined.contains("fitness") { return .green }
        if combined.contains("orange") || combined.contains("reading") { return .orange }
        if combined.contains("purple") || combined.contains("personal") { return .purple }
        return .indigo
    }
}

/// Lightweight calendar event summary displayed inside the Notch Island.
public struct CalendarEventSummary: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let calendarTitle: String
    public let colorRed: Double
    public let colorGreen: Double
    public let colorBlue: Double
    public let location: String?
    public let meetingURL: String?
    /// Exact trigger timestamps synced from Apple Calendar / iCalendar `EKAlarm` entries (sorted ascending).
    public let alarmDates: [Date]

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        calendarTitle: String,
        colorRed: Double = 0.25,
        colorGreen: Double = 0.56,
        colorBlue: Double = 0.96,
        location: String? = nil,
        meetingURL: String? = nil,
        alarmDates: [Date] = []
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.calendarTitle = calendarTitle
        self.colorRed = colorRed
        self.colorGreen = colorGreen
        self.colorBlue = colorBlue
        self.location = location
        self.meetingURL = meetingURL
        self.alarmDates = alarmDates
    }

    /// Clean single-line human-readable location (omitting raw URLs already surfaced as a Join action,
    /// normalizing hierarchical separators like `>>` / `>` / `->` / `|` into ` · `, and trimming overly long
    /// leading campus prefixes so building + room stay readable).
    public var displayLocation: String? {
        guard let raw = location else { return nil }
        let firstLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        guard let loc = firstLine, !loc.isEmpty else { return nil }
        let lower = loc.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return nil
        }

        let normalized = loc
            .replacingOccurrences(of: ">>", with: " · ")
            .replacingOccurrences(of: "->", with: " · ")
            .replacingOccurrences(of: ">", with: " · ")
            .replacingOccurrences(of: "|", with: " · ")
        let segments = normalized
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !segments.isEmpty else { return nil }

        let joined = segments.joined(separator: " · ")
        if joined.count > 24 && segments.count >= 3 {
            return segments.suffix(2).joined(separator: " · ")
        }
        return joined
    }

    public func isInProgress(at now: Date) -> Bool {
        !isAllDay && startDate <= now && endDate > now
    }

    public func minutesUntilStart(at now: Date) -> Int {
        Int(ceil(startDate.timeIntervalSince(now) / 60.0))
    }

    /// Remaining seconds until the event ends (0 if already finished).
    public func remainingSeconds(at now: Date) -> TimeInterval {
        max(0, endDate.timeIntervalSince(now))
    }

    /// Elapsed fraction in `[0, 1]` for an in-progress timed event.
    public func elapsedFraction(at now: Date) -> Double {
        guard !isAllDay else { return 0 }
        let total = endDate.timeIntervalSince(startDate)
        guard total > 1 else { return now >= endDate ? 1 : 0 }
        let elapsed = now.timeIntervalSince(startDate)
        return min(max(elapsed / total, 0), 1)
    }

    /// Remaining fraction in `[0, 1]` for drawing a countdown ring.
    public func remainingFraction(at now: Date) -> Double {
        1.0 - elapsedFraction(at: now)
    }

    /// Compact countdown text suited for expanded notch rings (e.g. `1h12`, `42m`, `<1m` in EN; `1时12`, `42分`, `<1分` in ZH).
    public func compactRemainingLabel(at now: Date, language: AppLanguage = .en) -> String {
        let secs = Int(ceil(remainingSeconds(at: now)))
        if secs <= 60 {
            return L10n.string("duration.compact_under_one_min", language: language)
        }
        let totalMins = (secs + 59) / 60
        return SaumFormat.compactCountdown(minutes: totalMins, language: language)
    }

    /// Value + explicit unit tuple designed to sit cleanly inside the collapsed `24pt` notch countdown ring
    /// (e.g. `("42", "分")` / `("2", "时")` in ZH, `("42", "m")` / `("2", "h")` in EN) so units are never ambiguous.
    public func ringInsideRemainingComponents(at now: Date, language: AppLanguage = .en) -> (value: String, unit: String) {
        let minUnit = L10n.string("duration.compact_min_unit", language: language)
        let hourUnit = L10n.string("duration.compact_hour_unit", language: language)
        let secs = Int(ceil(remainingSeconds(at: now)))
        if secs <= 60 {
            return ("<1", minUnit)
        }
        let totalMins = (secs + 59) / 60
        if totalMins < 60 {
            return ("\(totalMins)", minUnit)
        }
        let roundedHours = max(1, Int((Double(totalMins) / 60.0).rounded()))
        return ("\(roundedHours)", hourUnit)
    }

    /// Combined compact label with explicit unit for collapsed notch remaining ring (e.g. `42m`, `2h`, `<1m`).
    public func ringInsideRemainingLabel(at now: Date, language: AppLanguage = .en) -> String {
        let comps = ringInsideRemainingComponents(at: now, language: language)
        return comps.value + comps.unit
    }

    /// Value + explicit unit tuple for an imminent upcoming event inside the collapsed `24pt` notch ring.
    public func ringInsideUpcomingComponents(at now: Date, language: AppLanguage = .en) -> (value: String, unit: String) {
        let minUnit = L10n.string("duration.compact_min_unit", language: language)
        let hourUnit = L10n.string("duration.compact_hour_unit", language: language)
        let mins = max(0, minutesUntilStart(at: now))
        if mins <= 1 {
            return ("1", minUnit)
        }
        if mins < 60 {
            return ("\(mins)", minUnit)
        }
        let hours = max(1, Int((Double(mins) / 60.0).rounded()))
        return ("\(hours)", hourUnit)
    }

    /// Combined compact label with explicit unit for collapsed notch upcoming badge (e.g. `8m`, `15m`, `1h`).
    public func ringInsideUpcomingLabel(at now: Date, language: AppLanguage = .en) -> String {
        let comps = ringInsideUpcomingComponents(at: now, language: language)
        return comps.value + comps.unit
    }
}

/// A concrete due calendar reminder (synced from an iCalendar `EKAlarm` or fallback lead window).
public struct NotchScheduleReminder: Sendable, Equatable {
    public let event: CalendarEventSummary
    /// Unique per-(event, alarm) key so events with multiple iCalendar alarms trigger cleanly once per alarm.
    public let triggerKey: String
    public let triggerDate: Date
    public let fromCalendarAlarm: Bool

    public init(
        event: CalendarEventSummary,
        triggerKey: String,
        triggerDate: Date,
        fromCalendarAlarm: Bool
    ) {
        self.event = event
        self.triggerKey = triggerKey
        self.triggerDate = triggerDate
        self.fromCalendarAlarm = fromCalendarAlarm
    }
}

/// Calendar highlight summary produced by `NotchSchedulePlanner`.
public struct NotchScheduleDigest: Sendable, Equatable {
    /// Up to 3 upcoming or in-progress events for the expanded Notch Island view.
    public let displayEvents: [CalendarEventSummary]
    /// An in-progress or imminent event (within `imminentLeadMinutes`) shown subtly in the collapsed ear wing.
    public let urgentEvent: CalendarEventSummary?
    /// A due iCalendar alarm, milestone (1h/30m/15m/10m/5m), or fallback upcoming reminder to announce below the notch.
    public let dueReminder: NotchScheduleReminder?
    /// Upcoming timed event currently within the final continuous pre-start countdown window (e.g. last 3 minutes).
    public let continuousCountdownEvent: CalendarEventSummary?
    /// Earliest future alarm trigger, milestone, countdown boundary, or event boundary for exact one-shot timer wakeups.
    public let nextWakeDate: Date?

    /// Convenience accessor returning the event associated with `dueReminder`.
    public var reminderEvent: CalendarEventSummary? {
        dueReminder?.event
    }

    public init(
        displayEvents: [CalendarEventSummary],
        urgentEvent: CalendarEventSummary?,
        dueReminder: NotchScheduleReminder? = nil,
        continuousCountdownEvent: CalendarEventSummary? = nil,
        nextWakeDate: Date? = nil
    ) {
        self.displayEvents = displayEvents
        self.urgentEvent = urgentEvent
        self.dueReminder = dueReminder
        self.continuousCountdownEvent = continuousCountdownEvent
        self.nextWakeDate = nextWakeDate
    }

    public static let empty = NotchScheduleDigest(
        displayEvents: [],
        urgentEvent: nil,
        dueReminder: nil,
        continuousCountdownEvent: nil,
        nextWakeDate: nil
    )
}

/// Complete single-day schedule slice for browsing full-day events & swiping across recent days in Notch Island.
public struct NotchDayAgenda: Sendable, Equatable, Identifiable {
    /// Day offset relative to today (`-1` = yesterday, `0` = today, `+1` = tomorrow, etc.).
    public let dayOffset: Int
    /// Start-of-day timestamp in the active calendar.
    public let date: Date
    /// Upcoming / in-progress events for today (or all events chronologically for non-today days).
    public let primaryEvents: [CalendarEventSummary]
    /// Earlier completed events on today (`dayOffset == 0`), empty for other days.
    public let completedEvents: [CalendarEventSummary]

    public var id: Int { dayOffset }
    public var totalCount: Int { primaryEvents.count + completedEvents.count }
    public var isEmpty: Bool { totalCount == 0 }

    public init(
        dayOffset: Int,
        date: Date,
        primaryEvents: [CalendarEventSummary],
        completedEvents: [CalendarEventSummary] = []
    ) {
        self.dayOffset = dayOffset
        self.date = date
        self.primaryEvents = primaryEvents
        self.completedEvents = completedEvents
    }
}

/// Pure, AppKit-free display descriptor used to evaluate multi-screen hardware notch placement and pointer ownership.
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
public enum NotchSchedulePlanner {
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static let meetingHosts = [
        "zoom.us",
        "meet.google.com",
        "teams.microsoft.com",
        "meeting.tencent.com",
        "vc.feishu.cn",
        "meetings.feishu.cn",
        "meeting.dingtalk.com",
        "webex.com",
        "facetime.apple.com"
    ]

    /// Extracts the first recognizable video-meeting URL from event URL, location, or notes.
    public static func extractMeetingURL(eventURL: String?, location: String?, notes: String?) -> String? {
        for candidate in [eventURL, location, notes] {
            guard let text = candidate, !text.isEmpty else { continue }
            if let found = firstMeetingLink(in: text) {
                return found
            }
        }
        return nil
    }

    private static func firstMeetingLink(in text: String) -> String? {
        guard let detector = linkDetector else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"),
                  let host = url.host?.lowercased() else {
                continue
            }
            if meetingHosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
                return url.absoluteString
            }
        }
        return nil
    }

    /// Default discrete pre-start milestone reminders: 1h, 30m, 15m, 10m, and 5m before start.
    public static let defaultMilestoneLeadMinutes: [Int] = [60, 30, 15, 10, 5]
    /// Default continuous pre-start sub-notch countdown window: entire 3 minutes right before start.
    public static let defaultContinuousCountdownSeconds: TimeInterval = 180
    /// Default 7-day recent agenda window: yesterday (-1), today (0), and the next 5 days (+1...+5).
    public static let defaultDayOffsetRange: ClosedRange<Int> = -1...5

    /// Groups all events across a recent multi-day window (default `-1...5`: yesterday through +5 days).
    /// - For today (`dayOffset == 0`), active/upcoming events appear first in `primaryEvents` so the current
    ///   or next event is immediately visible, while earlier finished events remain scrollable in `completedEvents`.
    /// - For other days, all events overlapping that calendar day appear chronologically in `primaryEvents`
    ///   (all-day banners first, then timed events by start time).
    public static func buildDayAgendas(
        from events: [CalendarEventSummary],
        now: Date,
        dayRange: ClosedRange<Int> = NotchSchedulePlanner.defaultDayOffsetRange,
        calendar: Calendar = .current
    ) -> [NotchDayAgenda] {
        let todayStart = calendar.startOfDay(for: now)

        return dayRange.map { offset in
            let dayStart = calendar.date(byAdding: .day, value: offset, to: todayStart)
                ?? todayStart.addingTimeInterval(TimeInterval(offset) * 86_400)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
                ?? dayStart.addingTimeInterval(86_400)

            let overlapping = events.filter { ev in
                if ev.isAllDay {
                    // EventKit all-day events span startOfDay .. 23:59:59 (or next 00:00:00).
                    let effectiveEnd = max(ev.endDate, ev.startDate.addingTimeInterval(60))
                    return ev.startDate < dayEnd && effectiveEnd > dayStart
                }
                return ev.startDate < dayEnd && ev.endDate > dayStart
            }

            if offset == 0 {
                let activeOrUpcoming = overlapping
                    .filter { $0.isAllDay || $0.endDate > now }
                    .sorted { lhs, rhs in
                        // Keep timed in-progress/upcoming events ahead of all-day banners on Today
                        // so the hero countdown row sits immediately at the top.
                        if lhs.isAllDay != rhs.isAllDay {
                            return !lhs.isAllDay
                        }
                        if lhs.startDate != rhs.startDate {
                            return lhs.startDate < rhs.startDate
                        }
                        return lhs.title < rhs.title
                    }
                let completed = overlapping
                    .filter { !$0.isAllDay && $0.endDate <= now }
                    .sorted { lhs, rhs in
                        if lhs.startDate != rhs.startDate {
                            return lhs.startDate < rhs.startDate
                        }
                        return lhs.title < rhs.title
                    }
                return NotchDayAgenda(
                    dayOffset: offset,
                    date: dayStart,
                    primaryEvents: activeOrUpcoming,
                    completedEvents: completed
                )
            } else {
                let chronological = overlapping.sorted { lhs, rhs in
                    if lhs.isAllDay != rhs.isAllDay {
                        return lhs.isAllDay
                    }
                    if lhs.startDate != rhs.startDate {
                        return lhs.startDate < rhs.startDate
                    }
                    return lhs.title < rhs.title
                }
                return NotchDayAgenda(
                    dayOffset: offset,
                    date: dayStart,
                    primaryEvents: chronological,
                    completedEvents: []
                )
            }
        }
    }

    /// Selects upcoming events for display, the urgent collapsed-wing badge, continuous final-3-minute
    /// countdown event, due milestone/iCalendar reminders, and the exact next wake timestamp.
    public static func evaluate(
        events: [CalendarEventSummary],
        now: Date,
        imminentLeadMinutes: Int = 15,
        reminderLeadMinutes: Int = 10,
        milestoneLeadMinutes: [Int] = NotchSchedulePlanner.defaultMilestoneLeadMinutes,
        continuousCountdownSeconds: TimeInterval = NotchSchedulePlanner.defaultContinuousCountdownSeconds,
        alarmGraceWindowSeconds: TimeInterval = 90,
        alreadyRemindedIDs: Set<String> = [],
        dismissedCountdownEventIDs: Set<String> = []
    ) -> NotchScheduleDigest {
        let activeOrFuture = events
            .filter { $0.endDate > now }
            .sorted { lhs, rhs in
                if lhs.isAllDay != rhs.isAllDay {
                    return !lhs.isAllDay // Timed events always outrank all-day banners
                }
                if lhs.startDate != rhs.startDate {
                    return lhs.startDate < rhs.startDate
                }
                return lhs.title < rhs.title
            }

        let timed = activeOrFuture.filter { !$0.isAllDay }
        let urgent = timed.first { event in
            if event.isInProgress(at: now) { return true }
            let delta = event.startDate.timeIntervalSince(now)
            return delta >= 0 && delta <= TimeInterval(imminentLeadMinutes * 60)
        }

        // Continuous sub-notch countdown owns the final N seconds (default 3 minutes) right before start.
        let continuousCountdown: CalendarEventSummary? = {
            guard continuousCountdownSeconds > 0 else { return nil }
            return timed.first { event in
                guard !dismissedCountdownEventIDs.contains(event.id) else { return false }
                let delta = event.startDate.timeIntervalSince(now)
                return delta > 0 && delta <= continuousCountdownSeconds
            }
        }()

        var dueReminder: NotchScheduleReminder?
        var nextWake: Date?

        func considerWake(_ candidate: Date) {
            guard candidate > now else { return }
            if let existing = nextWake {
                if candidate < existing { nextWake = candidate }
            } else {
                nextWake = candidate
            }
        }

        let sortedMilestones = milestoneLeadMinutes.filter { $0 > 0 }.sorted(by: >)

        for event in activeOrFuture {
            if !event.isAllDay {
                considerWake(event.startDate)
                considerWake(event.endDate)
                let imminentStart = event.startDate.addingTimeInterval(-TimeInterval(imminentLeadMinutes * 60))
                considerWake(imminentStart)
                if continuousCountdownSeconds > 0 {
                    considerWake(event.startDate.addingTimeInterval(-continuousCountdownSeconds))
                }
            }

            let isOwnedByContinuousBanner = (continuousCountdown?.id == event.id)

            // 1. Synced explicit Apple Calendar / iCalendar EKAlarm trigger times (supports multiple & all-day alarms).
            if !event.alarmDates.isEmpty {
                for alarmDate in event.alarmDates.sorted() {
                    if alarmDate > now {
                        considerWake(alarmDate)
                        continue
                    }
                    let elapsed = now.timeIntervalSince(alarmDate)
                    guard elapsed >= 0 && elapsed <= alarmGraceWindowSeconds else { continue }
                    let key = "\(event.id)@\(Int(alarmDate.timeIntervalSince1970))"
                    if dueReminder == nil
                        && !isOwnedByContinuousBanner
                        && !alreadyRemindedIDs.contains(key)
                        && !alreadyRemindedIDs.contains(event.id) {
                        dueReminder = NotchScheduleReminder(
                            event: event,
                            triggerKey: key,
                            triggerDate: alarmDate,
                            fromCalendarAlarm: true
                        )
                    }
                }
            }

            // 2. Built-in pre-start milestone cadence (1h, 30m, 15m, 10m, 5m) for timed events,
            // deduplicated against any explicit EKAlarm within ±alarmGraceWindowSeconds.
            if !event.isAllDay {
                for leadMin in sortedMilestones {
                    let leadSec = TimeInterval(leadMin * 60)
                    guard leadSec > continuousCountdownSeconds else { continue }
                    let fireDate = event.startDate.addingTimeInterval(-leadSec)
                    let duplicatedByExplicitAlarm = event.alarmDates.contains {
                        abs($0.timeIntervalSince(fireDate)) <= alarmGraceWindowSeconds
                    }
                    if duplicatedByExplicitAlarm { continue }

                    if fireDate > now {
                        considerWake(fireDate)
                        continue
                    }
                    let elapsed = now.timeIntervalSince(fireDate)
                    guard elapsed >= 0 && elapsed <= alarmGraceWindowSeconds else { continue }
                    let key = "\(event.id)@milestone-\(leadMin)m"
                    if dueReminder == nil
                        && !isOwnedByContinuousBanner
                        && !alreadyRemindedIDs.contains(key)
                        && !alreadyRemindedIDs.contains(event.id) {
                        dueReminder = NotchScheduleReminder(
                            event: event,
                            triggerKey: key,
                            triggerDate: fireDate,
                            fromCalendarAlarm: false
                        )
                    }
                }

                // 3. Graceful mid-window catch-up fallback for timed events without explicit alarms
                // (e.g. app launched 7m before start after the 10m milestone already passed).
                // Skipped once any milestone for this event has already fired to prevent duplicate popups.
                if event.alarmDates.isEmpty {
                    let milestonePrefix = "\(event.id)@milestone-"
                    let alreadyHadMilestone = alreadyRemindedIDs.contains { $0.hasPrefix(milestonePrefix) }
                    let fallbackFire = event.startDate.addingTimeInterval(-TimeInterval(reminderLeadMinutes * 60))
                    considerWake(fallbackFire)
                    let delta = event.startDate.timeIntervalSince(now)
                    let key = "\(event.id)@fallback"
                    if dueReminder == nil
                        && !isOwnedByContinuousBanner
                        && !alreadyHadMilestone
                        && delta > continuousCountdownSeconds
                        && delta <= TimeInterval(reminderLeadMinutes * 60)
                        && !alreadyRemindedIDs.contains(key)
                        && !alreadyRemindedIDs.contains(event.id) {
                        dueReminder = NotchScheduleReminder(
                            event: event,
                            triggerKey: key,
                            triggerDate: fallbackFire,
                            fromCalendarAlarm: false
                        )
                    }
                }
            }
        }

        return NotchScheduleDigest(
            displayEvents: Array(activeOrFuture.prefix(3)),
            urgentEvent: urgent,
            dueReminder: dueReminder,
            continuousCountdownEvent: continuousCountdown,
            nextWakeDate: nextWake
        )
    }

    /// Computes exact notch cutout dimensions on a MacBook display (or a clean compact pill on non-notched screens).
    public static func notchGeometry(
        screenFrame: CGRect,
        auxiliaryTopLeft: CGRect?,
        auxiliaryTopRight: CGRect?
    ) -> (hasHardwareNotch: Bool, notchWidth: CGFloat, notchHeight: CGFloat) {
        if let left = auxiliaryTopLeft,
           let right = auxiliaryTopRight,
           right.minX > left.maxX {
            let rawWidth = right.minX - left.maxX
            let rawHeight = max(left.height, right.height)
            if rawWidth >= 100 && rawWidth <= 360 && rawHeight >= 22 && rawHeight <= 50 {
                return (true, ceil(rawWidth), ceil(rawHeight))
            }
        }
        return (false, 136, 28)
    }

    /// Computes the exact horizontal center of the physical hardware notch in global screen coordinates
    /// (`(auxTopLeft.maxX + auxTopRight.minX) / 2`), avoiding 0.5pt skew when auxiliary top areas differ by 1pt.
    public static func notchCenterX(
        screenFrame: CGRect,
        auxiliaryTopLeft: CGRect?,
        auxiliaryTopRight: CGRect?
    ) -> CGFloat {
        if let left = auxiliaryTopLeft,
           let right = auxiliaryTopRight,
           right.minX > left.maxX {
            let rawWidth = right.minX - left.maxX
            if rawWidth >= 100 && rawWidth <= 360 {
                return (left.maxX + right.minX) * 0.5
            }
        }
        return screenFrame.midX
    }

    /// Computes a Cocoa global-screen hit rect for the active Notch Island silhouette with generous
    /// top overhang above `panelTopY` so pointers pinned at `NSEvent.mouseLocation.y == screen.frame.maxY`
    /// (top screen bezel) are ALWAYS strictly contained despite `CGRect.contains` half-open `maxY` semantics.
    public static func interactiveScreenRect(
        panelMidX: CGFloat,
        panelTopY: CGFloat,
        islandWidth: CGFloat,
        islandHeight: CGFloat,
        horizontalMargin: CGFloat,
        bottomMargin: CGFloat,
        topOverhang: CGFloat = 16
    ) -> CGRect {
        let width = islandWidth + horizontalMargin * 2
        let height = islandHeight + bottomMargin + topOverhang
        let minX = panelMidX - width * 0.5
        let minY = panelTopY - islandHeight - bottomMargin
        return CGRect(x: minX, y: minY, width: width, height: height)
    }

    /// Returns true ONLY when the display exposes an active physical camera housing notch
    /// (valid auxiliary top-left/top-right split AND active top safe-area inset).
    public static func hasPhysicalNotch(_ screen: DisplayScreenDescriptor) -> Bool {
        guard screen.safeAreaTop >= 22 && screen.safeAreaTop <= 50 else {
            return false
        }
        return notchGeometry(
            screenFrame: screen.frame,
            auxiliaryTopLeft: screen.auxiliaryTopLeft,
            auxiliaryTopRight: screen.auxiliaryTopRight
        ).hasHardwareNotch
    }

    /// Selects the hardware-notched display that should host Notch Island, or `nil` when no connected display
    /// has a physical notch (external-only clamshell mode, desktop Mac, or non-notched letterboxed resolution).
    public static func selectNotchedScreen(from screens: [DisplayScreenDescriptor]) -> DisplayScreenDescriptor? {
        let candidates = screens.filter { hasPhysicalNotch($0) }
        return candidates.first(where: { $0.isBuiltIn }) ?? candidates.first
    }

    /// Returns true when a global Cocoa pointer coordinate lies inside another connected display's frame,
    /// preventing false top-overhang triggers when an external monitor is arranged directly above the notched screen.
    public static func isPointerOnOtherScreen(_ point: CGPoint, otherScreenFrames: [CGRect]) -> Bool {
        otherScreenFrames.contains { $0.contains(point) }
    }

    /// Evaluates whether a global Cocoa pointer coordinate lies inside the Notch Island using
    /// asymmetric enter/stay hysteresis to prevent boundary jitter and preserve menu bar pass-through.
    public static func isPointerInsideIsland(
        point: CGPoint,
        panelMidX: CGFloat,
        panelTopY: CGFloat,
        islandWidth: CGFloat,
        islandHeight: CGFloat,
        currentlyInside: Bool,
        isCollapsed: Bool,
        otherScreenFrames: [CGRect] = []
    ) -> Bool {
        if isPointerOnOtherScreen(point, otherScreenFrames: otherScreenFrames) {
            return false
        }
        let hMargin: CGFloat = currentlyInside ? 14 : (isCollapsed ? 2 : 6)
        let bMargin: CGFloat = currentlyInside ? 14 : (isCollapsed ? 3 : 6)
        let rect = interactiveScreenRect(
            panelMidX: panelMidX,
            panelTopY: panelTopY,
            islandWidth: islandWidth,
            islandHeight: islandHeight,
            horizontalMargin: hMargin,
            bottomMargin: bMargin,
            topOverhang: 16
        )
        return rect.contains(point)
    }

    /// Preserves an interactive hover anchor when transitioning from a taller/wider Notch card
    /// (such as `.expanded`) into a shorter card (such as `.nowPlaying` or `.dropShelf`) so
    /// a stationary cursor resting on the old button footprint does not trigger premature auto-collapse.
    public static func resolveCardShrinkHover(
        pointer: CGPoint,
        isInsideCurrentIsland: Bool,
        shrinkAnchorRect: CGRect?
    ) -> (effectiveInside: Bool, nextAnchorRect: CGRect?) {
        if isInsideCurrentIsland {
            return (true, nil)
        }
        if let anchor = shrinkAnchorRect, anchor.contains(pointer) {
            return (true, anchor)
        }
        return (false, nil)
    }
}
