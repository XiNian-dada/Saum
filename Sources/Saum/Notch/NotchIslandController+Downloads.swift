import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    func syncDownloadMonitorState() {
        guard isSurfaceActive, !isPreviewSurface, !appState.suppressPreferencesPersistence,
              !presentationPolicy.hideDownloads, appState.prefs.notchShowDownloads else {
            downloadMonitor.stop()
            downloadDismissTask?.cancel()
            downloadDismissTask = nil
            pendingCompletedDownload = nil
            model.downloadSelection = DownloadSelectionState()
            if model.phase == .downloadProgress {
                collapse()
            } else {
                model.downloadCardItem = nil
            }
            return
        }
        downloadMonitor.onChange = { [weak self] active, completed in
            guard let self else { return }
            let current = model.phase == .downloadProgress ? model.downloadCardItem : nil
            let updated = model.downloadSelection.update(active: active, completed: completed, displayed: current)
            if let pendingCompletedDownload, active.contains(where: { $0.destinationURL == pendingCompletedDownload.destinationURL }) {
                self.pendingCompletedDownload = nil
            }
            if let latest = completed.last(where: { $0.id != updated?.id || $0.startedAt != updated?.startedAt }) {
                pendingCompletedDownload = latest
            }
            if let current {
                if let updated {
                    if updated.id != current.id || updated.startedAt != current.startedAt || updated.phase != current.phase {
                        showDownload(updated)
                    } else {
                        model.downloadCardItem = updated
                    }
                } else {
                    collapse()
                }
            } else {
                presentPendingDownload()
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
        guard isSurfaceActive, !presentationPolicy.hideDownloads, settingsPreview == nil,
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

    func recallDownloadOnHover() -> Bool {
        guard !presentationPolicy.hideDownloads, model.downloadSelection.recentCompletion != nil, pendingCompletedDownload == nil,
              appState.prefs.notchShowDownloads, !appState.prefs.notchHoverToExpand,
              !isPreviewSurface, !appState.suppressPreferencesPersistence, settingsPreview == nil,
              !isSuppressedForCleaningMode, NSEvent.pressedMouseButtons == 0,
              !model.hasLeftEarContent, !model.hasRightEarContent, !model.hasCollapsedChinContent,
              !model.isPersistentSchedulePeek, model.activeTimer == nil else { return false }
        guard let item = model.downloadSelection.takeRecentCompletion(at: .now, fileExists: {
            FileManager.default.fileExists(atPath: $0.path)
        }) else { return false }
        showDownload(item)
        return true
    }

    func showDownload(_ item: DownloadProgressItem) {
        guard !presentationPolicy.hideDownloads else { return }
        downloadDismissTask?.cancel()
        let previous = model.downloadCardItem
        let finishing = model.phase == .downloadProgress && previous?.phase == .downloading && item.phase == .completed
            && previous?.id == item.id && previous?.startedAt == item.startedAt
        let motion = finishing ? Animation.easeInOut(duration: 0.18).delay(0.07) : Self.morphSpring
        withAnimation(notchAnimation(motion)) {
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
        guard model.phase == .downloadProgress, !isPointerInsideIsland, !model.isDownloadInteractionActive else { return }
        downloadDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(5500))
            await self?.allowPointerApproach()
            guard !Task.isCancelled, let self, model.phase == .downloadProgress,
                  !isPointerInsideIsland, !model.isDownloadInteractionActive else { return }
            collapse()
        }
    }

    func revealDownloadInFinder(_ item: DownloadProgressItem) {
        let allowed = !isPreviewSurface && !appState.suppressPreferencesPersistence
        guard let folder = DownloadFileAccess.folderURL(for: item, allowsFileAccess: allowed) else { return }
        if let url = DownloadFileAccess.completedFileURL(for: item, allowsFileAccess: allowed,
            fileExists: { FileManager.default.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(folder)
        }
        collapse(userInitiated: true)
    }

    func openDownloadFolder(_ item: DownloadProgressItem) {
        guard let folder = DownloadFileAccess.folderURL(for: item,
            allowsFileAccess: !isPreviewSurface && !appState.suppressPreferencesPersistence) else { return }
        NSWorkspace.shared.open(folder)
        collapse(userInitiated: true)
    }

    func previewDownload(completed: Bool) {
        let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let item = DownloadProgressItem(id: "Saum.dmg", displayName: "Saum.dmg",
            destinationURL: folder.appendingPathComponent("Saum.dmg"), folderURL: folder,
            bytesReceived: completed ? 100_000_000 : 42_000_000, totalBytes: 100_000_000,
            bytesPerSecond: completed ? nil : 12_000_000, phase: completed ? .completed : .downloading,
            startedAt: .now, updatedAt: .now, completedAt: completed ? .now : nil, sourceKind: .safari, isPreview: true)
        showDownload(item)
    }
}
