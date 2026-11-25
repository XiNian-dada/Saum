import AppKit
import EventKit
import Foundation
import SysPulseCore

/// Calendar permission state exposed to the Notch Island and Settings UI.
public enum CalendarAccessStatus: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
}

/// Low-overhead macOS Focus / Do Not Disturb monitor combining:
/// 1. High-fidelity Focus DB parsing (`~/Library/DoNotDisturb/DB/*.json`) when Full Disk Access is granted,
/// 2. Zero-permission Distributed & Darwin notifications for instant enter/exit prompts,
/// 3. Lightweight 10-second `com.apple.controlcenter` UserDefaults fallback (0 forks).
@MainActor
final class FocusModeMonitor {
    var onStateChange: ((FocusModeState, Bool) -> Void)? // (newState, isUserTransition)
    var onDetailedAccessChanged: ((Bool) -> Void)?

    private(set) var currentState: FocusModeState = .inactive
    private(set) var hasDetailedFocusAccess = false

    private var language: AppLanguage
    private var isRunning = false
    private var distributedObservers: [NSObjectProtocol] = []
    private var darwinObserverToken: UnsafeMutableRawPointer?
    private var fallbackTimerTask: Task<Void, Never>?
    private var cachedConfigs: [String: FocusDatabaseParser.ModeMetadata] = [:]
    private var lastConfigLoadAt: Date?
    private var explicitNotificationActive: Bool?

    private static let assertionsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
    private static let modeConfigsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/DoNotDisturb/DB/ModeConfigurations.json")

    init(language: AppLanguage) {
        self.language = language
    }

    func setLanguage(_ language: AppLanguage) {
        guard self.language != language else { return }
        self.language = language
        if isRunning {
            refresh(emitTransition: false)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let dnc = DistributedNotificationCenter.default()
        let enabledNames = [
            Notification.Name("_NSDoNotDisturbEnabledNotification")
        ]
        let disabledNames = [
            Notification.Name("_NSDoNotDisturbDisabledNotification")
        ]
        let genericChangedNames = [
            Notification.Name("com.apple.focus.activity-changed"),
            Notification.Name("com.apple.controlcenter.user-focus-changed")
        ]

        for name in enabledNames {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.explicitNotificationActive = true
                    self?.refresh(emitTransition: true)
                }
            }
            distributedObservers.append(obs)
        }

        for name in disabledNames {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.explicitNotificationActive = false
                    self?.refresh(emitTransition: true)
                }
            }
            distributedObservers.append(obs)
        }

        for name in genericChangedNames {
            let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.explicitNotificationActive = nil
                    self?.refresh(emitTransition: true)
                }
            }
            distributedObservers.append(obs)
        }

        registerDarwinObserver()

        // Initial baseline read (do not fire transient banner on launch).
        refresh(emitTransition: false)

        // Lightweight fallback poll every 10s (zero subprocess forks; only reads cached defaults or tiny JSON).
        fallbackTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self, self.isRunning else { break }
                self.refresh(emitTransition: true)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false

        fallbackTimerTask?.cancel()
        fallbackTimerTask = nil

        let dnc = DistributedNotificationCenter.default()
        for obs in distributedObservers {
            dnc.removeObserver(obs)
        }
        distributedObservers.removeAll(keepingCapacity: false)
        unregisterDarwinObserver()
    }

    func refreshNow() {
        guard isRunning else { return }
        refresh(emitTransition: false)
    }

    private func refresh(emitTransition: Bool) {
        let resolved: FocusModeState
        if let dbState = tryReadDetailedFocusDatabase() {
            if !hasDetailedFocusAccess {
                hasDetailedFocusAccess = true
                onDetailedAccessChanged?(true)
            }
            resolved = dbState
        } else {
            if hasDetailedFocusAccess {
                hasDetailedFocusAccess = false
                onDetailedAccessChanged?(false)
            }
            let ccActive = UserDefaults(suiteName: "com.apple.controlcenter")?
                .bool(forKey: "NSStatusItem Visible FocusModes") ?? false
            let isActive = explicitNotificationActive ?? ccActive
            if isActive {
                resolved = FocusModeState(
                    isActive: true,
                    modeIdentifier: "com.apple.donotdisturb.mode.default",
                    displayName: L10n.string("notch.focus.dnd", language: language),
                    symbolName: "moon.fill",
                    tint: .indigo
                )
            } else {
                resolved = .inactive
            }
        }

        if resolved != currentState {
            currentState = resolved
            onStateChange?(resolved, emitTransition)
        }
    }

    private func tryReadDetailedFocusDatabase() -> FocusModeState? {
        guard let assertionsData = try? Data(contentsOf: Self.assertionsURL) else {
            return nil
        }

        let now = Date()
        if cachedConfigs.isEmpty || (lastConfigLoadAt.map { now.timeIntervalSince($0) > 120 } ?? true) {
            if let cfgData = try? Data(contentsOf: Self.modeConfigsURL) {
                cachedConfigs = FocusDatabaseParser.parseModeConfigurations(from: cfgData)
                lastConfigLoadAt = now
            }
        }

        let activeID = FocusDatabaseParser.parseActiveModeIdentifier(fromAssertionsData: assertionsData)
        return FocusDatabaseParser.resolveState(
            activeIdentifier: activeID,
            configurations: cachedConfigs,
            language: language
        )
    }

    private func registerDarwinObserver() {
        unregisterDarwinObserver()
        let token = Unmanaged.passUnretained(self).toOpaque()
        darwinObserverToken = token
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            token,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let monitor = Unmanaged<FocusModeMonitor>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    monitor.explicitNotificationActive = nil
                    monitor.refresh(emitTransition: true)
                }
            },
            "com.apple.donotdisturb.state.changed" as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func unregisterDarwinObserver() {
        guard let token = darwinObserverToken else { return }
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), token)
        darwinObserverToken = nil
    }
}

/// Event-driven EventKit calendar monitor with zero-cost idle behavior when disabled or unauthorized.
@MainActor
final class CalendarEventMonitor {
    var onEventsUpdated: (([CalendarEventSummary], CalendarAccessStatus) -> Void)?

    private var eventStore: EKEventStore?
    private var storeObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var minuteTickTask: Task<Void, Never>?
    private var exactWakeTask: Task<Void, Never>?
    private var isRunning = false
    private(set) var events: [CalendarEventSummary] = []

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

        let status = Self.currentAccessStatus()
        if status == .authorized {
            attachStoreAndFetch()
        } else {
            events = []
            onEventsUpdated?([], status)
        }

        // Low-frequency 60s tick solely to keep countdown labels & upcoming reminders accurate.
        minuteTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, self.isRunning else { break }
                self.refreshIfAuthorized()
            }
        }

        // Refresh immediately when the Mac wakes from sleep so synced iCalendar alarms aren't missed.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.refreshIfAuthorized()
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
        minuteTickTask?.cancel()
        minuteTickTask = nil
        exactWakeTask?.cancel()
        exactWakeTask = nil
        if let obs = storeObserver {
            NotificationCenter.default.removeObserver(obs)
            storeObserver = nil
        }
        if let wake = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wake)
            wakeObserver = nil
        }
        eventStore = nil
        events = []
    }

    func requestAccess() {
        let status = Self.currentAccessStatus()
        if status == .denied {
            SystemActions.openCalendarPrivacySettings()
            return
        }
        let store = ensureStore()
        Task { @MainActor [weak self] in
            let granted = (try? await store.requestFullAccessToEvents()) ?? false
            guard let self else { return }
            let nextStatus = Self.currentAccessStatus()
            if granted || nextStatus == .authorized {
                self.attachStoreAndFetch()
            } else {
                self.onEventsUpdated?([], nextStatus)
            }
        }
    }

    func refreshIfAuthorized() {
        let status = Self.currentAccessStatus()
        guard status == .authorized else {
            events = []
            onEventsUpdated?([], status)
            return
        }
        if eventStore == nil {
            attachStoreAndFetch()
        } else {
            fetchRecentEvents()
        }
    }

    private func ensureStore() -> EKEventStore {
        if let existing = eventStore {
            return existing
        }
        let store = EKEventStore()
        eventStore = store
        return store
    }

    private func attachStoreAndFetch() {
        let store = ensureStore()
        if storeObserver == nil {
            storeObserver = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged,
                object: store,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.fetchRecentEvents()
                }
            }
        }
        fetchRecentEvents()
    }

    private func fetchRecentEvents() {
        guard let store = eventStore else { return }
        let now = Date()
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        let dayRange = NotchSchedulePlanner.defaultDayOffsetRange
        let startOfWindow = cal.date(byAdding: .day, value: dayRange.lowerBound, to: startOfToday)
            ?? startOfToday.addingTimeInterval(TimeInterval(dayRange.lowerBound) * 86_400)
        let endOfWindow = cal.date(byAdding: .day, value: dayRange.upperBound + 1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(TimeInterval(dayRange.upperBound + 1) * 86_400)

        let predicate = store.predicateForEvents(withStart: startOfWindow, end: endOfWindow, calendars: nil)
        let rawEvents = store.events(matching: predicate)

        var summaries: [CalendarEventSummary] = []
        summaries.reserveCapacity(min(rawEvents.count, 48))
        var seenIDs: Set<String> = []

        for ev in rawEvents {
            guard ev.status != .canceled else { continue }

            let title = ev.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { continue }

            let stableID = "\(ev.eventIdentifier ?? title)-\(Int(ev.startDate.timeIntervalSince1970))"
            guard seenIDs.insert(stableID).inserted else { continue }

            let (r, g, b) = extractRGB(from: ev.calendar.cgColor)
            let meeting = NotchSchedulePlanner.extractMeetingURL(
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

        events = summaries
        onEventsUpdated?(summaries, .authorized)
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
        guard let cgColor,
              let converted = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB) else {
            return (0.25, 0.56, 0.96)
        }
        return (Double(converted.redComponent), Double(converted.greenComponent), Double(converted.blueComponent))
    }
}
