import SaumCore

extension AppState {
    func setProcessListHovered(_ hovering: Bool) {
        if hovering {
            guard processHoverOrder == nil else { return }
            processHoverOrder = ProcessHoverOrder(rows: derivedProcessDisplay.rows)
            commitGuard.noteDisplayInputChanged()
        } else {
            guard processHoverOrder != nil else { return }
            clearProcessHoverOrder()
        }
        scheduleProcessDisplayDerivation(debounceMs: 0)
    }

    func clearProcessHoverOrder() {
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
}
