import AppKit
import EventKit
import Foundation
import SaumCore

/// Calendar permission state exposed to the Notch Island and Settings UI.
public enum CalendarAccessStatus: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
}

/// Maintains the agenda snapshot and schedules reminder clock updates while the calendar surface is active.
@MainActor
final class CalendarEventMonitor {
    var onEventsUpdated: (([CalendarEventSummary], CalendarAccessStatus) -> Void)?

    private var eventStore: CalendarEventStore?
    private var storeGeneration = 0
    private var wakeObserver: NSObjectProtocol?
    private var scheduledRefreshTask: Task<Void, Never>?
    private var exactWakeTask: Task<Void, Never>?
    private var accessRequestTask: Task<Void, Never>?
    private var hasAttemptedAccessPrompt = false
    private var fetchTask: Task<Void, Never>?
    private var storeChangeTask: Task<Void, Never>?
    private var reloadPending = false
    private var lastAccessStatus: CalendarAccessStatus?
    private var snapshot: NotchCalendarSnapshot?
    private var isRunning = false

    static func currentAccessStatus() -> CalendarAccessStatus {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted, .writeOnly:
            return .denied
        @unknown default:
            return .denied
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        refreshIfAuthorized()

        // Refresh immediately when the Mac wakes from sleep so synced iCalendar alarms aren't missed.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.refreshIfAuthorized(reload: true)
            }
        }
    }

    /// Schedules a single exact one-shot wakeup right when the next Apple Calendar / iCalendar alarm
    /// or event boundary hits (zero polling overhead between alarms).
    func scheduleExactWake(at targetDate: Date?) {
        exactWakeTask?.cancel()
        exactWakeTask = nil
        guard isRunning, let targetDate else { return }
        let delay = targetDate.timeIntervalSinceNow
        guard delay > 0 && delay <= 12 * 3600 else { return }
        let sleepMs = max(250, Int((delay + 0.25) * 1000))
        exactWakeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(sleepMs))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.refreshIfAuthorized()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        scheduledRefreshTask?.cancel()
        scheduledRefreshTask = nil
        exactWakeTask?.cancel()
        exactWakeTask = nil
        accessRequestTask?.cancel()
        accessRequestTask = nil
        if let wake = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wake)
            wakeObserver = nil
        }
        discardSnapshot()
        lastAccessStatus = nil
    }

    func requestAccess() {
        let status = Self.currentAccessStatus()
        if status == .denied {
            onEventsUpdated?([], .denied)
            SystemActions.openCalendarPrivacySettings()
            return
        }
        if status == .authorized {
            if isRunning {
                refreshIfAuthorized(reload: true)
            } else {
                onEventsUpdated?([], .authorized)
            }
            return
        }
        if hasAttemptedAccessPrompt {
            SystemActions.openCalendarPrivacySettings()
            return
        }
        guard accessRequestTask == nil else { return }
        hasAttemptedAccessPrompt = true
        NSApp.activate(ignoringOtherApps: true)
        let requester = CalendarEventStore()
        accessRequestTask = Task { [weak self] in
            await requester.requestAccess()
            guard let self else { return }
            self.accessRequestTask = nil
            let nextStatus = Self.currentAccessStatus()
            if nextStatus == .notDetermined {
                // macOS can suppress EventKit's modal prompt for accessory/relocated apps;
                // open Privacy & Security -> Calendars so the button never appears unresponsive.
                SystemActions.openCalendarPrivacySettings()
            }
            if self.isRunning {
                self.refreshIfAuthorized(reload: true)
            } else {
                self.onEventsUpdated?([], nextStatus)
            }
        }
    }

    func refreshIfAuthorized(reload: Bool = false) {
        guard isRunning else { return }
        let status = Self.currentAccessStatus()
        let accessChanged = lastAccessStatus != status
        lastAccessStatus = status
        guard status == .authorized else {
            scheduleNextRefresh(events: nil, status: status)
            if accessChanged {
                discardSnapshot()
                onEventsUpdated?([], status)
            }
            return
        }

        let window = NotchCalendarWindow(now: Date())
        if let events = snapshot?.cachedEvents(in: window, reload: reload) {
            scheduleNextRefresh(events: events, status: .authorized)
            onEventsUpdated?(events, .authorized)
            return
        }
        if fetchTask != nil {
            reloadPending = reloadPending || reload
            return
        }
        fetchEvents(in: window)
    }

    private func fetchEvents(in window: NotchCalendarWindow) {
        let source = eventStore ?? CalendarEventStore()
        eventStore = source
        let generation = storeGeneration
        fetchTask = Task { [weak self] in
            let result = await source.fetchEvents(in: window) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.storeGeneration == generation else { return }
                    self.scheduleStoreRefresh()
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.fetchTask = nil
            let needsReload = self.reloadPending
            self.reloadPending = false
            guard Self.currentAccessStatus() == .authorized else {
                self.refreshIfAuthorized()
                return
            }
            guard let result else { return }
            guard result.window == NotchCalendarWindow(now: Date()) else {
                self.refreshIfAuthorized(reload: true)
                return
            }
            self.snapshot = result
            self.scheduleNextRefresh(events: result.events, status: .authorized)
            self.onEventsUpdated?(result.events, .authorized)
            if needsReload { self.refreshIfAuthorized(reload: true) }
        }
    }

    /// Schedules the next refresh dynamically based on the next meaningful state transition:
    /// - When an event is in progress or starts within 1 hour: tick at most every 60s (or earlier at start/end) for countdown labels.
    /// - When the next upcoming event is > 1 hour away: sleep until it enters the 1-hour window, capped at a 15-minute fallback.
    /// - When no timed events are upcoming: use a coarse 15-minute fallback (or midnight rollover if sooner).
    private func scheduleNextRefresh(events: [CalendarEventSummary]?, status: CalendarAccessStatus) {
        scheduledRefreshTask?.cancel()
        scheduledRefreshTask = nil
        guard isRunning, status == .authorized else { return }

        let now = Date()
        let countdownWindow: TimeInterval = 3600
        let coarseFallback: TimeInterval = 900

        var hasActiveOrImminent = false
        var earliestBoundary: Date?
        var earliestFarStart: Date?

        if let events {
            for event in events where !event.isAllDay {
                if event.startDate <= now && event.endDate > now {
                    hasActiveOrImminent = true
                    if earliestBoundary.map({ event.endDate < $0 }) ?? true {
                        earliestBoundary = event.endDate
                    }
                } else if event.startDate > now {
                    let untilStart = event.startDate.timeIntervalSince(now)
                    if untilStart <= countdownWindow {
                        hasActiveOrImminent = true
                        if earliestBoundary.map({ event.startDate < $0 }) ?? true {
                            earliestBoundary = event.startDate
                        }
                    } else if earliestFarStart.map({ event.startDate < $0 }) ?? true {
                        earliestFarStart = event.startDate
                    }
                }
            }
        }

        if let midnight = Calendar.current.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0, second: 1),
            matchingPolicy: .nextTime
        ), earliestBoundary.map({ midnight < $0 }) ?? true {
            earliestBoundary = midnight
        }

        let delay: TimeInterval
        if hasActiveOrImminent {
            let boundaryDelay = earliestBoundary.map { max(1.0, $0.timeIntervalSince(now) + 0.25) } ?? 60.0
            delay = min(60.0, boundaryDelay)
        } else if let farStart = earliestFarStart {
            let enterWindowDelay = max(1.0, farStart.addingTimeInterval(-countdownWindow).timeIntervalSince(now) + 0.25)
            let boundaryDelay = earliestBoundary.map { max(1.0, $0.timeIntervalSince(now) + 0.25) } ?? coarseFallback
            delay = min(coarseFallback, min(enterWindowDelay, boundaryDelay))
        } else {
            let boundaryDelay = earliestBoundary.map { max(1.0, $0.timeIntervalSince(now) + 0.25) } ?? coarseFallback
            delay = min(coarseFallback, boundaryDelay)
        }

        scheduledRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.refreshIfAuthorized()
        }
    }

    private func scheduleStoreRefresh() {
        guard storeChangeTask == nil else { return }
        storeChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            self.storeChangeTask = nil
            self.refreshIfAuthorized(reload: true)
        }
    }

    private func discardSnapshot() {
        storeGeneration &+= 1
        fetchTask?.cancel()
        fetchTask = nil
        storeChangeTask?.cancel()
        storeChangeTask = nil
        reloadPending = false
        eventStore = nil
        snapshot = nil
    }
}

/// Owns all EventKit objects and blocking queries on a serial queue separate from UI work.
/// Stores, events, calendars, and alarms remain confined to this actor's serial executor.
/// Only Sendable value snapshots and change callbacks cross the actor boundary.
private actor CalendarEventStore {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

    private final class ChangeObserver {
        let token: NSObjectProtocol

        init(store: EKEventStore, onChange: @escaping @Sendable () -> Void) {
            token = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: nil) { _ in
                onChange()
            }
        }

        deinit { NotificationCenter.default.removeObserver(token) }
    }

    private let queue = DispatchSerialQueue(label: "com.leeinx.saum.notch.calendar", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var store: EKEventStore?
    private var changeObserver: ChangeObserver?
    private var meetings = NotchMeetingLinkCache()

    func requestAccess() async {
        let requester = EKEventStore()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            requester.requestFullAccessToEvents { _, _ in continuation.resume() }
        }
        // Keep the permission store alive until EventKit delivers its answer.
        withExtendedLifetime(requester) {}
    }

    func fetchEvents(in window: NotchCalendarWindow, onChange: @escaping @Sendable () -> Void) -> NotchCalendarSnapshot? {
        guard !Task.isCancelled, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let store: EKEventStore
        if let existing = self.store {
            store = existing
        } else {
            store = EKEventStore()
            self.store = store
            changeObserver = ChangeObserver(store: store, onChange: onChange)
        }

        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: nil)
        let rawEvents = store.events(matching: predicate)

        var summaries: [CalendarEventSummary] = []
        summaries.reserveCapacity(min(rawEvents.count, 48))
        var seenIDs: Set<String> = []

        for ev in rawEvents {
            guard !Task.isCancelled else { return nil }
            guard ev.status != .canceled else { continue }

            let title = ev.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { continue }

            let stableID = "\(ev.eventIdentifier ?? title)-\(Int(ev.startDate.timeIntervalSince1970))"
            guard seenIDs.insert(stableID).inserted else { continue }

            let (r, g, b) = extractRGB(from: ev.calendar.cgColor)
            let meeting = meetings.link(
                for: stableID,
                eventURL: ev.url?.absoluteString,
                location: ev.location,
                notes: ev.notes
            )
            let alarmDates = Self.resolveAlarmDates(for: ev)

            summaries.append(
                CalendarEventSummary(
                    id: stableID,
                    title: title,
                    startDate: ev.startDate,
                    endDate: ev.endDate,
                    isAllDay: ev.isAllDay,
                    calendarTitle: ev.calendar.title,
                    colorRed: r,
                    colorGreen: g,
                    colorBlue: b,
                    location: ev.location,
                    meetingURL: meeting,
                    alarmDates: alarmDates
                )
            )
        }

        meetings.retainEvents(withIDs: seenIDs)
        return NotchCalendarSnapshot(window: window, events: summaries)
    }

    /// Resolves exact trigger dates from EventKit `EKAlarm` entries (both per-event iCalendar `VALARM`s
    /// and Apple Calendar default alerts), ignoring location-only geofence alarms.
    private static func resolveAlarmDates(for ev: EKEvent) -> [Date] {
        guard let rawAlarms = ev.alarms, !rawAlarms.isEmpty else { return [] }
        var resolved: [Date] = []
        resolved.reserveCapacity(rawAlarms.count)
        for alarm in rawAlarms {
            if let abs = alarm.absoluteDate {
                resolved.append(abs)
            } else if alarm.structuredLocation == nil || alarm.relativeOffset != 0 {
                resolved.append(ev.startDate.addingTimeInterval(alarm.relativeOffset))
            }
        }
        resolved.sort()
        var deduped: [Date] = []
        deduped.reserveCapacity(resolved.count)
        for date in resolved {
            if let last = deduped.last, abs(date.timeIntervalSince(last)) < 5 {
                continue
            }
            deduped.append(date)
        }
        return deduped
    }

    private func extractRGB(from cgColor: CGColor?) -> (Double, Double, Double) {
        guard let cgColor, let sRGB = Self.sRGB,
              let converted = cgColor.converted(to: sRGB, intent: .defaultIntent, options: nil),
              let components = converted.components, components.count >= 3 else {
            return (0.25, 0.56, 0.96)
        }
        return (Double(components[0]), Double(components[1]), Double(components[2]))
    }
}
