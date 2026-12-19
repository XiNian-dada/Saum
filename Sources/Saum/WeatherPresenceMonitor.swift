import AppKit
import Foundation
import SaumCore

/// Architecture: Converts sleep, lock, wake, and return activity notifications into weather delivery callbacks.
/// Geometry invariant: Presence sampling has no UI geometry and must never mutate island layout.
/// Lifecycle invariant: start removes old observers, stop cancels tasks, and return monitors are one-shot.
/// Troubleshooting: Inspect isRunning, observer arrays, and wake evaluation cancellation before timing changes.

@MainActor
final class WeatherPresenceMonitor {
    var onSleepOrLock: (() -> Void)?
    var onWakeOrUnlock: (() -> Void)?
    var onEvaluationReady: (() -> Void)?
    var onUserReturn: (() -> Void)?
    private var isRunning = false
    private var isDisplayAsleep = false
    private var isScreenLocked = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var returnGlobalActivityMonitor: Any?
    private var returnLocalActivityMonitor: Any?
    private var startupTask: Task<Void, Never>?
    private var wakeEvalTask: Task<Void, Never>?

    func start() {
        removeObservers()
        isRunning = true
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers = observe([
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ], in: workspace) { monitor, name in
            switch name {
            case NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification:
                monitor.handleDisplaySleepOrLock(displayAsleep: true, screenLocked: nil)
            case NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification:
                monitor.isDisplayAsleep = false
                monitor.handleSystemWakeOrUnlock(delayMs: 2600)
            case NSWorkspace.sessionDidBecomeActiveNotification:
                monitor.isDisplayAsleep = false
                monitor.isScreenLocked = false
                monitor.handleSystemWakeOrUnlock(delayMs: 1400)
            default:
                break
            }
        }
        let distributed = DistributedNotificationCenter.default()
        distributedObservers = observe([
            Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked")
        ], in: distributed) { monitor, name in
            if name.rawValue == "com.apple.screenIsLocked" {
                monitor.handleDisplaySleepOrLock(displayAsleep: nil, screenLocked: true)
            } else {
                monitor.isScreenLocked = false
                monitor.isDisplayAsleep = false
                monitor.handleSystemWakeOrUnlock(delayMs: 1600)
            }
        }
        startupTask?.cancel()
        startupTask = evaluationTask(delayMs: 2600)
    }
    func stop() {
        isRunning = false
        startupTask?.cancel()
        startupTask = nil
        wakeEvalTask?.cancel()
        wakeEvalTask = nil
        removeReturnActivityMonitor()
        removeObservers()
    }
    private func observe(
        _ names: [Notification.Name],
        in center: NotificationCenter,
        action: @escaping @MainActor (WeatherPresenceMonitor, Notification.Name) -> Void
    ) -> [NSObjectProtocol] {
        names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self, name)
                }
            }
        }
    }
    private func removeObservers() {
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll(keepingCapacity: false)
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        distributedObservers.removeAll(keepingCapacity: false)
    }
    private func handleDisplaySleepOrLock(displayAsleep: Bool?, screenLocked: Bool?) {
        if let displayAsleep { isDisplayAsleep = displayAsleep }
        if let screenLocked { isScreenLocked = screenLocked }
        wakeEvalTask?.cancel()
        wakeEvalTask = nil
        onSleepOrLock?()
        removeReturnActivityMonitor()
    }

    private func handleSystemWakeOrUnlock(delayMs: Int) {
        guard isRunning else { return }
        removeReturnActivityMonitor()
        onWakeOrUnlock?()
        wakeEvalTask?.cancel()
        wakeEvalTask = evaluationTask(delayMs: delayMs)
    }

    private func evaluationTask(delayMs: Int) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs), clock: .continuous)
            guard !Task.isCancelled, let self, isRunning else { return }
            onEvaluationReady?()
        }
    }

    func currentPresenceContext() -> WeatherPresenceContext {
        let displayAsleep = isDisplayAsleep || (CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let lockedFromSession = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        let consoleActive = (session?["kCGSSessionOnConsoleKey"] as? Bool) ?? true
        let anyInput = CGEventType(rawValue: UInt32.max)!
        let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return WeatherPresenceContext(
            isDisplayAsleep: displayAsleep,
            isScreenLocked: isScreenLocked || lockedFromSession,
            isConsoleActive: consoleActive,
            userIdleSeconds: idleSeconds
        )
    }

    func deferDeliveryIfAbsent(forceDeliver: Bool, logDeferral: Bool = false) -> Bool {
        guard !forceDeliver else { return false }
        let presence = currentPresenceContext()
        guard !presence.isUserVisiblyPresent else { return false }
        if logDeferral {
            NotchWeatherMonitor.log.notice(
                """
                Weather check deferred (asleep=\(presence.isDisplayAsleep), locked=\(presence.isScreenLocked), \
                console=\(presence.isConsoleActive), idle=\(Int(presence.userIdleSeconds))s)
                """
            )
        }
        if !presence.isDisplayAsleep && !presence.isScreenLocked && presence.isConsoleActive {
            armReturnActivityMonitor()
        }
        return true
    }

    /// Installs a zero-polling, zero-permission one-shot pointer/scroll monitor when an undelivered
    /// weather slot arrives while the user is away from an unlocked desk. Fires once on return and cleans itself up.
    private func armReturnActivityMonitor() {
        guard isRunning, returnGlobalActivityMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
        returnGlobalActivityMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleUserReturnedToDesk() }
        }
        returnLocalActivityMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleUserReturnedToDesk()
            return event
        }
    }

    func removeReturnActivityMonitor() {
        for monitor in [returnGlobalActivityMonitor, returnLocalActivityMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        returnGlobalActivityMonitor = nil
        returnLocalActivityMonitor = nil
    }

    private func handleUserReturnedToDesk() {
        removeReturnActivityMonitor()
        guard isRunning else { return }
        onUserReturn?()
    }
}
