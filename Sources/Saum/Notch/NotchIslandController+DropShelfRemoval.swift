import AppKit
import SwiftUI
import SaumCore

/// Architecture: Implements Drop Shelf removal, delayed commit, and one-step undo over queue snapshots.
/// Geometry invariant: Removal updates content inside the existing Drop Shelf shell and preserves its anchor.
/// Lifecycle invariant: Undo tasks are cancelled before replacement and commit owns final managed-file cleanup.
/// Troubleshooting: Compare snapshot, remaining queue, and protected paths before changing undo timing.

extension NotchIslandController {
    func beginDropShelfClearUndo() {
        beginDropShelfRemoval(ids: Set(dropShelfQueue.items.map(\.id)))
    }

    func beginDropShelfRemoval(ids: Set<UUID>) {
        let remaining = NotchDropShelfRemovalPlan.removing(ids: ids, from: dropShelfQueue.items)
        guard remaining.count != dropShelfQueue.count else { return }
        hoverLeaveTask?.cancel()
        dropShelfStatusTask?.cancel()
        let undo = model.dropShelfClearUndo
        undo.task?.cancel()
        undo.items = NotchDropShelfRemovalPlan.extending(snapshot: undo.items, current: dropShelfQueue.items)
        undo.icons.merge(model.dropShelfIcons) { _, latest in latest }
        undo.thumbnailIDs.formUnion(model.dropShelfThumbnailIDs)
        dropShelfQueue = NotchDropShelfQueue(items: remaining)
        let count = NotchDropShelfRemovalPlan.removedItems(snapshot: undo.items, remaining: remaining).count
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.canUndoDropShelfClear = true
            model.dropShelfStatusMessage = L10n.format("notch.drop.removed_count", language: appState.language, count)
            syncDropShelfModel()
        }
        if model.phase != .dropShelf { openDropShelf(targeted: false) }
        undo.task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            if self.isPointerInsideIsland {
                while self.isPointerInsideIsland {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                while true {
                    try? await Task.sleep(for: .milliseconds(1800))
                    guard !Task.isCancelled else { return }
                    if !self.isPointerInsideIsland { break }
                    while self.isPointerInsideIsland {
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                    }
                }
            }
            withAnimation(self.notchAnimation(SaumMotion.Notch.exit)) {
                self.commitDropShelfClearUndo()
            }
            if self.model.phase == .dropShelf, self.dropShelfQueue.isEmpty, !self.model.isDropTargeted {
                self.collapse(userInitiated: true)
            }
        }
    }

    func commitDropShelfClearUndo() {
        let undo = model.dropShelfClearUndo
        undo.task?.cancel()
        undo.task = nil
        let snapshot = undo.items
        guard !snapshot.isEmpty else { return }
        undo.items = []
        undo.icons = [:]
        undo.thumbnailIDs = []
        model.canUndoDropShelfClear = false
        model.dropShelfStatusMessage = nil
        deleteManagedTempFiles(snapshot)
    }

    func undoClearDropShelf() {
        let undo = model.dropShelfClearUndo
        guard model.canUndoDropShelfClear, !undo.items.isEmpty else { return }
        let snapshot = undo.items
        undo.task?.cancel()
        undo.task = nil
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            dropShelfQueue = NotchDropShelfQueue(items: NotchDropShelfRemovalPlan.restoring(
                snapshot: undo.items, current: dropShelfQueue.items
            ))
            model.dropShelfIcons.merge(undo.icons) { current, _ in current }
            model.dropShelfThumbnailIDs.formUnion(undo.thumbnailIDs)
            undo.items = []
            undo.icons = [:]
            undo.thumbnailIDs = []
            model.canUndoDropShelfClear = false
            model.dropShelfStatusMessage = nil
            syncDropShelfModel()
        }
        deleteManagedTempFiles(snapshot)
        performDropShelfHaptic()
    }

    func showDropShelfDuplicateHint() {
        showDropShelfTransientStatus(L10n.string("notch.drop.duplicate_hint", language: appState.language))
    }
}
