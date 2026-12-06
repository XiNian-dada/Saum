import CoreGraphics
import Foundation

/// Sizes both USB wings from the cutout to the nearest visible top-bar item on this display.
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
