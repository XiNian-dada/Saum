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
        var notifications: Set<String>
        var registrations: [UUID: Registration] = [:]
        var generation: UInt64 = 0

        init(observer: AXObserver, element: AXUIElement, notifications: Set<String>) {
            self.observer = observer
            self.element = element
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

    private init() {}

    func acquire(
        pid: pid_t,
        notifications: [String],
        owner: AnyObject,
        handler: @escaping Handler
    ) -> Lease? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let requested = Set(notifications)
        guard !requested.isEmpty else { return nil }
        let now = Date()
        if let retry = retries[pid], retry.retryAt > now { return nil }

        if let entry = entries[pid] {
            var registered = entry.notifications
            for name in requested.subtracting(entry.notifications) {
                let result = AXObserverAddNotification(
                    entry.observer, entry.element, name as CFString, Unmanaged.passUnretained(self).toOpaque()
                )
                if result == .success || result == .notificationAlreadyRegistered {
                    registered.insert(name)
                }
            }
            guard requested.isSubset(of: registered) else {
                noteFailure(for: pid)
                return nil
            }
            entry.notifications = registered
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
        let context = Unmanaged.passUnretained(self).toOpaque()
        var registered = Set<String>()
        for name in requested {
            let result = AXObserverAddNotification(observer, element, name as CFString, context)
            if result == .success || result == .notificationAlreadyRegistered {
                registered.insert(name)
            }
        }
        guard registered == requested else {
            noteFailure(for: pid)
            return nil
        }

        let generation = (generations[pid] ?? 0) &+ 1
        generations[pid] = generation
        let entry = Entry(observer: observer, element: element, notifications: registered)
        entry.generation = generation
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        entries[pid] = entry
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
        for name in entry.notifications {
            _ = AXObserverRemoveNotification(entry.observer, entry.element, name as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
        entries.removeValue(forKey: lease.pid)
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
        if entry.registrations.isEmpty {
            guard let pid = entries.first(where: { $0.value === entry })?.key else { return }
            let lease = Lease(
                id: UUID(), pid: pid, generation: entry.generation,
                observer: entry.observer, element: entry.element
            )
            release(lease)
        }
    }

    private func noteFailure(for pid: pid_t) {
        let failures = min(6, (retries[pid]?.failures ?? 0) + 1)
        let delay = min(30.0, 0.25 * pow(2.0, Double(failures - 1)))
        retries[pid] = RetryState(failures: failures, retryAt: Date().addingTimeInterval(delay))
    }
}
