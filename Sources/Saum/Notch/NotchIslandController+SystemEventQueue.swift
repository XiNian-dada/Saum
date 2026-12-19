import AppKit
import SaumCore

/// Architecture: Converts transient system payloads into interruptible, priority-ordered pending events.
/// Geometry invariant: Queueing never mutates card dimensions until showSystemEvent selects a payload.
/// Lifecycle invariant: Pending events are removed when shown, expired, explicitly cleared, or replaced by kind.
/// Troubleshooting: Inspect phase eligibility, queue priority, receivedAt freshness, and payload kind.

extension NotchIslandController {
    func receiveSystemEvent(_ payload: NotchSystemEventPayload, forceImmediate: Bool = false) {
        guard isSurfaceActive else { return }
        let canInterruptImmediately: Bool = {
            if forceImmediate { return true }
            if case .timerComplete = payload { return model.phase != .expanded }
            if case .listeningMode = payload,
               model.phase == .systemEvent,
               case .listeningMode = model.systemEvent { return settingsPreview == nil }
            return settingsPreview == nil
                && [.collapsed, .hoverPeek, .focusHUD, .weatherGreeting, .volumeHUD].contains(model.phase)
        }()
        if canInterruptImmediately {
            showSystemEvent(payload)
        } else {
            enqueuePendingSystemEvent(payload)
        }
    }
    @discardableResult
    func showNextPendingSystemEvent() -> Bool {
        while let kind = systemEventQueue.popNext(), let pending = pendingSystemEvents.removeValue(forKey: kind) {
            let maxAge: Duration = {
                if case .timerComplete = pending.payload { return NotchTransientQueuePolicy.timerCompleteMaxAge }
                return NotchTransientQueuePolicy.systemEventMaxAge
            }()
            guard NotchTransientQueuePolicy.isFresh(receivedAt: pending.receivedAt, now: .now, maxAge: maxAge) else {
                continue
            }
            showSystemEvent(pending.payload)
            return true
        }
        return false
    }
    func clearPendingSystemEvents() {
        pendingSystemEvents.removeAll(keepingCapacity: false)
        systemEventQueue.removeAll()
    }
    func removePendingSystemEvent(_ kind: NotchSystemEventQueue.Kind) {
        pendingSystemEvents.removeValue(forKey: kind)
        systemEventQueue.remove(kind)
    }
    private func enqueuePendingSystemEvent(_ payload: NotchSystemEventPayload) {
        let kind: NotchSystemEventQueue.Kind
        let priority: Int
        switch payload {
        case .battery(let notice):
            if notice.kind == .critical10 {
                kind = .criticalBattery
                priority = 110
            } else if notice.kind == .low20 {
                kind = .lowBattery
                priority = 100
            } else {
                kind = .battery
                priority = 70
            }
        case .timerComplete:
            kind = .timer
            priority = 120
        case .processExited:
            kind = .processExit
            priority = 90
        case .keepAwakeReleased:
            kind = .keepAwake
            priority = 80
        case .privacy:
            kind = .privacy
            priority = 60
        case .network:
            kind = .network
            priority = 50
        case .bluetooth:
            kind = .bluetooth
            priority = 40
        case .listeningMode:
            kind = .listeningMode
            priority = 30
        }
        pendingSystemEvents[kind] = (payload, .now)
        systemEventQueue.enqueue(kind, priority: priority)
    }
}
