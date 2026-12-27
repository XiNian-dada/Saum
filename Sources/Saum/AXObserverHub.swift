import AppKit
import ApplicationServices
import Foundation

/// Main-actor AX observer registry shared by desktop players and Notification Center.
/// A PID owns one observer and one RunLoop source, while leases keep individual consumers isolated.
@MainActor
final class AXObserverHub {
    static let shared = AXObserverHub()

    typealias Handler = @MainActor (AXUIElement, String) -> Void

    struct Lease {
        fileprivate let id: UUID
        fileprivate let pid: pid_t
        fileprivate let generation: UInt64
        let observer: AXObserver
        let element: AXUIElement
    }

    private struct Registration {
        weak var owner: AnyObject?
        let notifications: Set<String>
        let handler: Handler
    }

    private final class Entry {
        let observer: AXObserver
        let element: AXUIElement
        let launchDate: Date?
        var notifications: Set<String>
        var registrations: [UUID: Registration] = [:]
        var generation: UInt64 = 0

        init(observer: AXObserver, element: AXUIElement, launchDate: Date?, notifications: Set<String>) {
            self.observer = observer
            self.element = element
            self.launchDate = launchDate
            self.notifications = notifications
        }
    }

    private struct RetryState {
        var failures: Int
        var retryAt: Date
    }

    private var entries: [pid_t: Entry] = [:]
    private var retries: [pid_t: RetryState] = [:]
    private var generations: [pid_t: UInt64] = [:]
    private let eventTrackingMode = CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString)

    private init() {
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let application = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = application.processIdentifier
            let launchDate = application.launchDate
            Task { @MainActor [weak self] in
                self?.applicationDidTerminate(pid: pid, launchDate: launchDate)
            }
        }
    }

    func acquire(
        pid: pid_t,
        notifications: [String],
        owner: AnyObject,
        handler: @escaping Handler
    ) -> Lease? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let requested = Set(notifications)
        guard !requested.isEmpty else { return nil }
        guard let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated else { return nil }
        let launchDate = application.launchDate
        if let entry = entries[pid], entry.launchDate != launchDate {
            removeEntry(for: pid)
            retries.removeValue(forKey: pid)
        }
        let now = Date()
        if let retry = retries[pid], retry.retryAt > now { return nil }

        if let entry = entries[pid] {
            let additional = requested.subtracting(entry.notifications)
            guard register(additional, observer: entry.observer, element: entry.element) else {
                noteFailure(for: pid)
                return nil
            }
            entry.notifications.formUnion(additional)
            retries.removeValue(forKey: pid)
            let id = UUID()
            entry.registrations[id] = Registration(owner: owner, notifications: requested, handler: handler)
            return Lease(
                id: id, pid: pid, generation: entry.generation,
                observer: entry.observer, element: entry.element
            )
        }

        let callback: AXObserverCallback = { observer, element, notification, refcon in
            guard let refcon else { return }
            let hub = Unmanaged<AXObserverHub>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                hub.receive(observer: observer, element: element, notification: notification as String)
            }
        }
        var observer: AXObserver?
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else {
            noteFailure(for: pid)
            return nil
        }

        let element = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(element, 1.0)
        guard register(requested, observer: observer, element: element) else {
            noteFailure(for: pid)
            return nil
        }

        let generation = (generations[pid] ?? 0) &+ 1
        generations[pid] = generation
        let entry = Entry(observer: observer, element: element, launchDate: launchDate, notifications: requested)
        entry.generation = generation
        entries[pid] = entry
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, eventTrackingMode)
        retries.removeValue(forKey: pid)

        let id = UUID()
        entry.registrations[id] = Registration(owner: owner, notifications: requested, handler: handler)
        return Lease(id: id, pid: pid, generation: generation, observer: observer, element: element)
    }

    func release(_ lease: Lease) {
        guard let entry = entries[lease.pid], entry.generation == lease.generation,
              entry.observer === lease.observer else { return }
        entry.registrations.removeValue(forKey: lease.id)
        guard entry.registrations.isEmpty else { return }
        removeEntry(for: lease.pid)
    }

    private func register(_ notifications: Set<String>, observer: AXObserver, element: AXUIElement) -> Bool {
        let context = Unmanaged.passUnretained(self).toOpaque()
        var added: [String] = []
        for name in notifications {
            switch AXObserverAddNotification(observer, element, name as CFString, context) {
            case .success: added.append(name)
            case .notificationAlreadyRegistered: continue
            default:
                for addedName in added {
                    _ = AXObserverRemoveNotification(observer, element, addedName as CFString)
                }
                return false
            }
        }
        return true
    }

    private func applicationDidTerminate(pid: pid_t, launchDate: Date?) {
        if let entry = entries[pid] {
            if let launchDate, let entryDate = entry.launchDate {
                guard entryDate == launchDate else { return }
            } else if let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated {
                return
            }
            removeEntry(for: pid)
        }
        retries.removeValue(forKey: pid)
    }

    private func removeEntry(for pid: pid_t) {
        guard let entry = entries.removeValue(forKey: pid) else { return }
        let source = AXObserverGetRunLoopSource(entry.observer)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, eventTrackingMode)
        for name in entry.notifications {
            _ = AXObserverRemoveNotification(entry.observer, entry.element, name as CFString)
        }
    }

    private func receive(observer: AXObserver, element: AXUIElement, notification: String) {
        guard let entry = entries.first(where: { $0.value.observer === observer })?.value else { return }
        _ = AXUIElementSetMessagingTimeout(element, 1.0)
        var stale: [UUID] = []
        for (id, registration) in entry.registrations {
            guard registration.owner != nil else {
                stale.append(id)
                continue
            }
            guard registration.notifications.contains(notification) else { continue }
            registration.handler(element, notification)
        }
        for id in stale { entry.registrations.removeValue(forKey: id) }
        if entry.registrations.isEmpty, let pid = entries.first(where: { $0.value === entry })?.key {
            removeEntry(for: pid)
        }
    }

    private func noteFailure(for pid: pid_t) {
        let failures = min(6, (retries[pid]?.failures ?? 0) + 1)
        let delay = min(30.0, 0.25 * pow(2.0, Double(failures - 1)))
        retries[pid] = RetryState(failures: failures, retryAt: Date().addingTimeInterval(delay))
    }
}
