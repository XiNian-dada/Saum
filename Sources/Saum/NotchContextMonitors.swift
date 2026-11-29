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
        let resolved = FocusDatabaseParser.resolveState(
            activeIdentifier: activeID,
            configurations: cachedConfigs,
            language: language
        )
        guard resolved.isActive else { return resolved }
        // Guard against Focus database SF Symbols unavailable on the host macOS version (e.g. iOS-only symbols
        // like `person.lanyardcard.fill`) which otherwise render as invisible 0x0 views on the right notch ear.
        if NSImage(systemSymbolName: resolved.symbolName, accessibilityDescription: nil) != nil {
            return resolved
        }
        let fallbackSymbol: String = {
            let lower = (resolved.modeIdentifier ?? "").lowercased()
            if lower.contains("work") { return "briefcase.fill" }
            if lower.contains("sleep") || lower.contains("bed") { return "bed.double.fill" }
            if lower.contains("personal") { return "person.fill" }
            return "moon.fill"
        }()
        return FocusModeState(
            isActive: resolved.isActive,
            modeIdentifier: resolved.modeIdentifier,
            displayName: resolved.displayName,
            symbolName: fallbackSymbol,
            tint: resolved.tint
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

/// Maintains the agenda snapshot and schedules reminder clock updates while the calendar surface is active.
@MainActor
final class CalendarEventMonitor {
    var onEventsUpdated: (([CalendarEventSummary], CalendarAccessStatus) -> Void)?

    private var eventStore: CalendarEventStore?
    private var storeGeneration = 0
    private var wakeObserver: NSObjectProtocol?
    private var minuteTickTask: Task<Void, Never>?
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
        minuteTickTask?.cancel()
        minuteTickTask = nil
        exactWakeTask?.cancel()
        exactWakeTask = nil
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
            if accessChanged {
                discardSnapshot()
                onEventsUpdated?([], status)
            }
            return
        }

        let window = NotchCalendarWindow(now: Date())
        if let events = snapshot?.cachedEvents(in: window, reload: reload) {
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
            self.onEventsUpdated?(result.events, .authorized)
            if needsReload { self.refreshIfAuthorized(reload: true) }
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
