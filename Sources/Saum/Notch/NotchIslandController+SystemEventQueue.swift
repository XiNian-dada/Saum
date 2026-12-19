import AppKit
import SaumCore

/// Architecture: Converts transient system payloads into interruptible, priority-ordered pending events.
/// Geometry invariant: Queueing never mutates card dimensions until showSystemEvent selects a payload.
/// Lifecycle invariant: Pending events are removed when shown, expired, explicitly cleared, or replaced by kind.
/// Troubleshooting: Inspect phase eligibility, queue priority, receivedAt freshness, and payload kind.

extension NotchIslandController {
    func receiveSystemEvent(_ payload: NotchSystemEventPayload, forceImmediate: Bool = false) {
        guard isSurfaceActive, presentationPolicy.permits(eventKind(payload)) else { return }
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
            guard presentationPolicy.permits(kind) else { continue }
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
    private func eventKind(_ payload: NotchSystemEventPayload) -> NotchSystemEventQueue.Kind {
        let kind: NotchSystemEventQueue.Kind
        switch payload {
        case .battery(let notice):
            if notice.kind == .critical10 {
                kind = .criticalBattery
            } else if notice.kind == .low20 {
                kind = .lowBattery
            } else {
                kind = .battery
            }
        case .timerComplete:
            kind = .timer
        case .processExited:
            kind = .processExit
        case .keepAwakeReleased:
            kind = .keepAwake
        case .privacy:
            kind = .privacy
        case .network:
            kind = .network
        case .bluetooth:
            kind = .bluetooth
        case .listeningMode:
            kind = .listeningMode
        }
        return kind
    }

    private func enqueuePendingSystemEvent(_ payload: NotchSystemEventPayload) {
        let kind = eventKind(payload)
        pendingSystemEvents[kind] = (payload, .now)
        systemEventQueue.enqueue(kind, priority: kind.priority)
    }
}
