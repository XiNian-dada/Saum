import CoreGraphics
import Foundation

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

    /// Clean single-line human-readable location (omitting raw URLs already surfaced as a Join action).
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
        return loc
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

    /// Compact countdown text suited for notch rings & ear wings (e.g. `1h12`, `42m`, `<1m`).
    public func compactRemainingLabel(at now: Date) -> String {
        let secs = Int(ceil(remainingSeconds(at: now)))
        if secs <= 60 {
            return "<1m"
        }
        let totalMins = (secs + 59) / 60
        if totalMins < 60 {
            return "\(totalMins)m"
        }
        let hours = totalMins / 60
        let mins = totalMins % 60
        return mins == 0 ? "\(hours)h" : "\(hours)h\(mins)"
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
    /// A due iCalendar alarm or fallback upcoming reminder to announce in the sub-notch preview card.
    public let dueReminder: NotchScheduleReminder?
    /// Earliest future alarm trigger or event boundary for exact one-shot timer wakeups (zero polling).
    public let nextWakeDate: Date?

    /// Convenience accessor returning the event associated with `dueReminder`.
    public var reminderEvent: CalendarEventSummary? {
        dueReminder?.event
    }

    public init(
        displayEvents: [CalendarEventSummary],
        urgentEvent: CalendarEventSummary?,
        dueReminder: NotchScheduleReminder? = nil,
        nextWakeDate: Date? = nil
    ) {
        self.displayEvents = displayEvents
        self.urgentEvent = urgentEvent
        self.dueReminder = dueReminder
        self.nextWakeDate = nextWakeDate
    }

    public static let empty = NotchScheduleDigest(displayEvents: [], urgentEvent: nil, dueReminder: nil, nextWakeDate: nil)
}

/// Pure calendar filtering, meeting-link extraction, and hardware notch geometry calculator.
public enum NotchSchedulePlanner {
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
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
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

    /// Selects upcoming events for display, the urgent collapsed-wing badge, due iCalendar alarm reminders,
    /// and the exact next wake timestamp so the monitor fires in lockstep with Apple Calendar alerts.
    public static func evaluate(
        events: [CalendarEventSummary],
        now: Date,
        imminentLeadMinutes: Int = 15,
        reminderLeadMinutes: Int = 10,
        alarmGraceWindowSeconds: TimeInterval = 90,
        alreadyRemindedIDs: Set<String> = []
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

        for event in activeOrFuture {
            if !event.isAllDay {
                considerWake(event.startDate)
                considerWake(event.endDate)
                let imminentStart = event.startDate.addingTimeInterval(-TimeInterval(imminentLeadMinutes * 60))
                considerWake(imminentStart)
            }

            if !event.alarmDates.isEmpty {
                // Sync directly with real Apple Calendar / iCalendar EKAlarm trigger times (supports multiple alarms & all-day alarms).
                for alarmDate in event.alarmDates.sorted() {
                    if alarmDate > now {
                        considerWake(alarmDate)
                        continue
                    }
                    let elapsed = now.timeIntervalSince(alarmDate)
                    guard elapsed >= 0 && elapsed <= alarmGraceWindowSeconds else { continue }
                    let key = "\(event.id)@\(Int(alarmDate.timeIntervalSince1970))"
                    if dueReminder == nil && !alreadyRemindedIDs.contains(key) && !alreadyRemindedIDs.contains(event.id) {
                        dueReminder = NotchScheduleReminder(
                            event: event,
                            triggerKey: key,
                            triggerDate: alarmDate,
                            fromCalendarAlarm: true
                        )
                    }
                }
            } else if !event.isAllDay {
                // Graceful fallback for timed events without explicit iCalendar alarms.
                let fallbackFire = event.startDate.addingTimeInterval(-TimeInterval(reminderLeadMinutes * 60))
                considerWake(fallbackFire)
                let delta = event.startDate.timeIntervalSince(now)
                let key = "\(event.id)@fallback"
                if dueReminder == nil
                    && delta >= -60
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

        return NotchScheduleDigest(
            displayEvents: Array(activeOrFuture.prefix(3)),
            urgentEvent: urgent,
            dueReminder: dueReminder,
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

    /// Evaluates whether a global Cocoa pointer coordinate lies inside the Notch Island using
    /// asymmetric enter/stay hysteresis to prevent boundary jitter and preserve menu bar pass-through.
    public static func isPointerInsideIsland(
        point: CGPoint,
        panelMidX: CGFloat,
        panelTopY: CGFloat,
        islandWidth: CGFloat,
        islandHeight: CGFloat,
        currentlyInside: Bool,
        isCollapsed: Bool
    ) -> Bool {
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

    /// Computes self-collision avoidance between SysPulse's menu bar item and its collapsed Notch Island right ear.
    ///
    /// Strategy:
    /// 1. First trims trailing metric items from the right (e.g. Battery) to make room naturally.
    /// 2. If macOS's packed menu bar pulls hidden icons in to the right of SysPulse (`statusMaxX` shifts left after trimming),
    ///    stops trimming metrics (preserving core CPU/RAM visibility) and applies a transparent `leadingClearancePadding`
    ///    inside SysPulse's own status image so visible alerts and metrics stay cleanly to the right of the Notch Island.
    /// 3. Uses asymmetric restore hysteresis so small text width jitter never causes flapping.
    public static func planMenuBarNotchFit(
        candidateWindowWidths: [CGFloat],
        statusMinX: CGFloat,
        statusMaxX: CGFloat,
        notchCollapsedRightX: CGFloat,
        previousDecision: MenuBarNotchFitDecision?,
        previousStatusMaxX: CGFloat?,
        safeGap: CGFloat = 6,
        restoreHysteresis: CGFloat = 14,
        maxLeadingPadding: CGFloat = 84
    ) -> MenuBarNotchFitDecision {
        guard candidateWindowWidths.count > 1 else {
            return MenuBarNotchFitDecision(keptItemCount: 0, leadingClearancePadding: 0, isAdjustedForNotch: false)
        }
        let fullCount = candidateWindowWidths.count - 1
        let currentKept = min(fullCount, previousDecision?.keptItemCount ?? fullCount)
        let currentPad = previousDecision?.leadingClearancePadding ?? 0
        let visibleMinX = statusMinX + currentPad
        let targetMinX = notchCollapsedRightX + safeGap

        // 1. Not adjusted yet and already clear -> keep full strip untouched.
        if previousDecision == nil && visibleMinX >= targetMinX {
            return MenuBarNotchFitDecision(keptItemCount: fullCount, leadingClearancePadding: 0, isAdjustedForNotch: false)
        }

        // 2. Previously adjusted -> check if full untrimmed strip now fits cleanly with hysteresis.
        if previousDecision != nil {
            let fullWidth = candidateWindowWidths[fullCount]
            let availableFromMaxX = statusMaxX - targetMinX
            let canRestoreFromAnchoredMax = (currentPad == 0) && (fullWidth <= availableFromMaxX - restoreHysteresis)
            let canRestoreBecauseEarRetreated = (statusMinX >= targetMinX + restoreHysteresis)
                && (fullWidth - candidateWindowWidths[currentKept] <= max(0, statusMinX - (targetMinX + restoreHysteresis)))
            if canRestoreFromAnchoredMax || canRestoreBecauseEarRetreated {
                return MenuBarNotchFitDecision(keptItemCount: fullCount, leadingClearancePadding: 0, isAdjustedForNotch: false)
            }
        }

        // 3. Currently colliding (`visibleMinX < targetMinX`): trim from the right first, or pad if macOS reflowed us left.
        if visibleMinX < targetMinX {
            let macOSPulledLeft: Bool = {
                guard let prevMax = previousStatusMaxX, previousDecision != nil else { return false }
                return (prevMax - statusMaxX) > 10
            }()

            // Step A: Trim trailing metrics when we haven't already hit packed-bar reflow and have >1 metric left.
            if !macOSPulledLeft && currentPad == 0 && currentKept > 1 {
                let availableFromMaxX = statusMaxX - targetMinX
                // Prefer the largest prefix `>= 1` that fits in `availableFromMaxX`; otherwise step down by 1 metric.
                for kept in stride(from: currentKept - 1, through: 1, by: -1) {
                    if candidateWindowWidths[kept] <= availableFromMaxX {
                        return MenuBarNotchFitDecision(keptItemCount: kept, leadingClearancePadding: 0, isAdjustedForNotch: true)
                    }
                }
                return MenuBarNotchFitDecision(keptItemCount: currentKept - 1, leadingClearancePadding: 0, isAdjustedForNotch: true)
            }

            // Step B: Packed menu bar keeps pulling statusMinX under the notch ear -> preserve remaining metrics
            // and shift visible content right via transparent leading clearance padding.
            let neededPad = min(maxLeadingPadding, max(0, ceil((targetMinX + 2) - statusMinX)))
            return MenuBarNotchFitDecision(
                keptItemCount: currentKept,
                leadingClearancePadding: neededPad,
                isAdjustedForNotch: (currentKept < fullCount) || (neededPad > 0)
            )
        }

        // 4. Currently clear while adjusted: tighten excess leading padding if ear shrank, else hold steady (zero jitter).
        if currentPad > 0 {
            if statusMinX >= targetMinX + 4 {
                return MenuBarNotchFitDecision(
                    keptItemCount: currentKept,
                    leadingClearancePadding: 0,
                    isAdjustedForNotch: currentKept < fullCount
                )
            }
            if visibleMinX > targetMinX + 22 {
                let tightenedPad = min(maxLeadingPadding, max(0, ceil((targetMinX + 2) - statusMinX)))
                return MenuBarNotchFitDecision(
                    keptItemCount: currentKept,
                    leadingClearancePadding: tightenedPad,
                    isAdjustedForNotch: (currentKept < fullCount) || (tightenedPad > 0)
                )
            }
        }

        return MenuBarNotchFitDecision(
            keptItemCount: currentKept,
            leadingClearancePadding: currentPad,
            isAdjustedForNotch: (currentKept < fullCount) || (currentPad > 0)
        )
    }
}

/// Decision for self-collision avoidance between SysPulse's menu bar strip and its collapsed Notch Island right ear.
public struct MenuBarNotchFitDecision: Sendable, Equatable {
    /// Number of leading metric items to keep (trimming overflow items from the right).
    public let keptItemCount: Int
    /// Transparent leading clearance padding (in points) inside SysPulse's status image when macOS's packed menu bar
    /// keeps the status item window anchored close to the hardware notch.
    public let leadingClearancePadding: CGFloat
    /// Whether trimming or leading clearance padding is currently active to avoid colliding with the Notch Island.
    public let isAdjustedForNotch: Bool

    public init(keptItemCount: Int, leadingClearancePadding: CGFloat = 0, isAdjustedForNotch: Bool) {
        self.keptItemCount = keptItemCount
        self.leadingClearancePadding = leadingClearancePadding
        self.isAdjustedForNotch = isAdjustedForNotch
    }
}
