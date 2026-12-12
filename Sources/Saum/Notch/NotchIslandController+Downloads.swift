import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    func syncDownloadMonitorState() {
        guard isSurfaceActive, !isPreviewSurface, !appState.suppressPreferencesPersistence,
              appState.prefs.notchShowDownloads else {
            downloadMonitor.stop()
            downloadDismissTask?.cancel()
            downloadDismissTask = nil
            pendingCompletedDownload = nil
            model.activeDownload = nil
            model.activeDownloadCount = 0
            if model.phase == .downloadProgress {
                collapse()
            } else {
                model.downloadCardItem = nil
            }
            return
        }
        downloadMonitor.onChange = { [weak self] active, completed in
            guard let self else { return }
            model.activeDownload = active.first
            model.activeDownloadCount = active.count
            if model.phase == .downloadProgress, let current = model.downloadCardItem,
               let updated = active.first(where: { $0.id == current.id }) {
                model.downloadCardItem = updated
            }
            if let latest = completed.last {
                pendingCompletedDownload = latest
                presentPendingDownload()
            } else if model.phase == .downloadProgress, model.downloadCardItem?.phase == .downloading,
                      !active.contains(where: { $0.id == model.downloadCardItem?.id }) {
                collapse()
            }
        }
        downloadMonitor.start()
    }

    func presentPendingDownload() {
        guard [.collapsed, .hoverPeek, .downloadProgress].contains(model.phase),
              !model.isPersistentSchedulePeek, let item = takePendingDownload() else { return }
        showDownload(item)
    }

    func takePendingDownload() -> DownloadProgressItem? {
        guard isSurfaceActive, !isSuppressedForCleaningMode, settingsPreview == nil,
              !model.hasActiveCountdownHint, model.activeTimer == nil,
              let item = pendingCompletedDownload else { return nil }
        pendingCompletedDownload = nil
        guard Date.now.timeIntervalSince(item.completedAt ?? item.updatedAt) <= 30 else {
            return nil
        }
        return item
    }

    func openActiveDownload() {
        guard let item = model.activeDownload else { return }
        showDownload(item)
    }

    func showDownload(_ item: DownloadProgressItem) {
        downloadDismissTask?.cancel()
        withAnimation(notchAnimation(Self.morphSpring)) {
            model.clearTransientPayloads(.allTransients, preserving: .download)
            model.downloadCardItem = item
            model.phase = .downloadProgress
        }
        syncPanelVisibility()
        syncPanelMousePassThrough()
        scheduleDownloadDismiss()
    }

    func scheduleDownloadDismiss() {
        downloadDismissTask?.cancel()
        guard model.phase == .downloadProgress, !isPointerInsideIsland else { return }
        downloadDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(5500))
            guard !Task.isCancelled, let self, model.phase == .downloadProgress, !isPointerInsideIsland else { return }
            collapse()
        }
    }

    func revealDownloadInFinder(_ item: DownloadProgressItem) {
        if isPreviewSurface { return }
        if FileManager.default.fileExists(atPath: item.destinationURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([item.destinationURL])
        } else {
            NSWorkspace.shared.open(item.folderURL)
        }
        collapse(userInitiated: true)
    }

    func openDownloadFolder(_ item: DownloadProgressItem) {
        if isPreviewSurface { return }
        NSWorkspace.shared.open(item.folderURL)
        collapse(userInitiated: true)
    }

    func previewDownload(completed: Bool) {
        let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let item = DownloadProgressItem(id: "Saum.dmg", displayName: "Saum.dmg",
            destinationURL: folder.appendingPathComponent("Saum.dmg"), folderURL: folder,
            bytesReceived: completed ? 100_000_000 : 42_000_000, totalBytes: 100_000_000,
            bytesPerSecond: completed ? nil : 12_000_000, phase: completed ? .completed : .downloading,
            startedAt: .now, updatedAt: .now, completedAt: completed ? .now : nil, sourceKind: .safari)
        showDownload(item)
    }
}
