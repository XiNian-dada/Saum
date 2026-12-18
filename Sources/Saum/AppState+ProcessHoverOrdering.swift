import AppKit
import SaumCore

@MainActor
private enum ProcessHoverFreezeGuard {
    static var deferredClearTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    static var isTrackingMenuOrContextEvent: Bool {
        if RunLoop.current.currentMode == .eventTracking {
            return true
        }
        guard let event = NSApp.currentEvent else { return false }
        switch event.type {
        case .rightMouseDown, .rightMouseUp, .otherMouseDown:
            return true
        case .leftMouseDown where event.modifierFlags.contains(.control):
            return true
        default:
            return false
        }
    }
}

extension AppState {
    func setProcessListHovered(_ hovering: Bool) {
        let id = ObjectIdentifier(self)
        ProcessHoverFreezeGuard.deferredClearTasks.removeValue(forKey: id)?.cancel()

        if hovering {
            guard processHoverOrder == nil else { return }
            processHoverOrder = ProcessHoverOrder(rows: derivedProcessDisplay.rows)
            commitGuard.noteDisplayInputChanged()
            scheduleProcessDisplayDerivation(debounceMs: 0)
            return
        }

        guard processHoverOrder != nil else { return }
        if ProcessHoverFreezeGuard.isTrackingMenuOrContextEvent {
            scheduleDeferredProcessHoverClear()
            return
        }
        clearProcessHoverOrder()
        scheduleProcessDisplayDerivation(debounceMs: 0)
    }

    func clearProcessHoverOrder() {
        ProcessHoverFreezeGuard.deferredClearTasks.removeValue(forKey: ObjectIdentifier(self))?.cancel()
        guard processHoverOrder != nil else { return }
        processHoverOrder = nil
        commitGuard.noteDisplayInputChanged()
    }

    func recordProcessHoverRows() {
        guard var next = processHoverOrder else { return }
        next.include(rows: derivedProcessDisplay.rows)
        guard next != processHoverOrder else { return }
        processHoverOrder = next
        commitGuard.noteDisplayInputChanged()
    }

    private func scheduleDeferredProcessHoverClear() {
        let id = ObjectIdentifier(self)
        ProcessHoverFreezeGuard.deferredClearTasks[id]?.cancel()
        ProcessHoverFreezeGuard.deferredClearTasks[id] = Task { @MainActor [weak self] in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                RunLoop.main.perform(inModes: [.default]) {
                    continuation.resume()
                }
            }
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            ProcessHoverFreezeGuard.deferredClearTasks[id] = nil
            guard !ProcessHoverFreezeGuard.isTrackingMenuOrContextEvent,
                  self.processHoverOrder != nil else { return }
            self.clearProcessHoverOrder()
            self.scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }
}
