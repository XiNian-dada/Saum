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
            // Retain the search revision and replace any derivation started before the freeze.
            refreshPendingDerivationForHover()
            return
        }

        guard processHoverOrder != nil else { return }
        if ProcessHoverFreezeGuard.isTrackingMenuOrContextEvent {
            scheduleDeferredProcessHoverClear()
            return
        }
        clearProcessHoverOrder()
        deriveProcessDisplaySynchronouslyIfFast()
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
    }

    func pruneProcessHoverOrder(livePIDs: Set<Int32>) {
        guard let order = processHoverOrder else { return }
        let rows = derivedProcessDisplay.rows
        if ProcessHoverOrder(rows: rows) == order {
            if rows.contains(where: { !livePIDs.contains($0.id) }) {
                processHoverOrder = ProcessHoverOrder(rows: rows.filter { livePIDs.contains($0.id) })
            }
            return
        }

        // A collapsed child can still have a rank. Compare against an impossible PID
        // to distinguish already ranked survivors from live processes never displayed.
        let unrankedPID: Int32 = -1
        let survivors = livePIDs.lazy.filter { order.precedes($0, unrankedPID) == true }
            .sorted { order.precedes($0, $1) == true }
        // SaumCore accepts rows as rank inputs and consumes only their IDs.
        let compact = ProcessHoverOrder(rows: survivors.map { pid in
            DerivedProcessRow(
                id: pid, depth: 0, executablePath: "", title: "", subtitle: "", cpuText: "",
                isHighCPU: false, rssText: "", hasChildren: false, childBadge: nil, hotBadge: nil,
                isExpanded: false, isInspected: false, showDividerAfter: false
            )
        })
        if compact != order { processHoverOrder = compact }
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
            self.deriveProcessDisplaySynchronouslyIfFast()
        }
    }
}
