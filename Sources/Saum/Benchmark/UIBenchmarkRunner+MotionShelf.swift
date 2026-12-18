import AppKit
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionShelf(_ c: NotchIslandController, _ island: NSWindow) async {
        guard c.appState.suppressPreferencesPersistence, c.isSurfaceActive,
              c.settingsPreview == nil, c.panelContentViewForBench?.window === island,
              c.model.phase == .collapsed, c.model.downloadCardItem == nil,
              c.model.dropShelfClearUndo.items.isEmpty, !c.model.canUndoDropShelfClear,
              c.dropShelfThumbnailTasks.isEmpty, !c.sensorDropTargeted, !c.panelDropTargeted,
              !c.model.isDownloadInteractionActive else {
            recordAssertionFailure("shelf requires an isolated benchmark island without pending shelf work")
            return
        }

        let savedQueue = c.dropShelfQueue
        let savedIcons = c.model.dropShelfIcons
        let savedThumbnailIDs = c.model.dropShelfThumbnailIDs
        let savedStatus = c.model.dropShelfStatusMessage
        let savedSelection = c.model.downloadSelection
        let savedPendingDownload = c.pendingCompletedDownload
        let savedPointerInside = c.isPointerInsideIsland
        let savedSuppressHoverUntil = c.suppressHoverUntil
        let savedShelfEnabled = c.appState.prefs.notchDropShelfEnabled
        let savedHoverToExpand = c.appState.prefs.notchHoverToExpand
        let savedDownloadsEnabled = c.appState.prefs.notchShowDownloads
        defer {
            c.dropUntargetTask?.cancel()
            c.dropUntargetTask = nil
            c.dropReleaseCleanupTask?.cancel()
            c.dropReleaseCleanupTask = nil
            c.hoverEnterTask?.cancel()
            c.hoverLeaveTask?.cancel()
            c.downloadDismissTask?.cancel()
            c.commitDropShelfClearUndo()
            c.sensorDropTargeted = false
            c.panelDropTargeted = false
            c.model.isDropTargeted = false
            c.pendingCompletedDownload = nil
            c.previewCollapse()
            c.dropShelfQueue = savedQueue
            c.model.dropShelfItems = savedQueue.items
            c.model.dropShelfIcons = savedIcons
            c.model.dropShelfThumbnailIDs = savedThumbnailIDs
            c.model.dropShelfStatusMessage = savedStatus
            DropShelfFileAccess.keep(savedQueue.urls)
            c.model.downloadSelection = savedSelection
            c.pendingCompletedDownload = savedPendingDownload
            c.isPointerInsideIsland = savedPointerInside
            c.suppressHoverUntil = savedSuppressHoverUntil
            c.appState.prefs.notchDropShelfEnabled = savedShelfEnabled
            c.appState.prefs.notchHoverToExpand = savedHoverToExpand
            c.appState.prefs.notchShowDownloads = savedDownloadsEnabled
            c.syncPanelMousePassThrough()
        }

        c.appState.prefs.notchDropShelfEnabled = true
        c.appState.prefs.notchHoverToExpand = false
        c.appState.prefs.notchShowDownloads = true
        c.injectBenchSampleData(focusActive: false, sampleEvents: [])
        c.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil)
        c.pendingCompletedDownload = nil
        c.model.downloadSelection = DownloadSelectionState()
        c.previewCollapse()

        // URLs are identifiers only. Preloaded symbols keep syncDropShelfModel away from file metadata and thumbnails.
        let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("Saum-MotionShelf-\(UUID().uuidString)", isDirectory: true)
        let items = [
            NotchDropItem(url: folder.appendingPathComponent("Motion-Report.pdf"), fileSizeBytes: 420_000),
            NotchDropItem(url: folder.appendingPathComponent("Motion-Design.png"), fileSizeBytes: 1_280_000),
            NotchDropItem(url: folder.appendingPathComponent("Motion-Notes.txt"), fileSizeBytes: 8_000)
        ]
        let symbols = ["doc.richtext", "photo", "doc.text"]
        var icons: [UUID: NSImage] = [:]
        for (item, symbol) in zip(items, symbols) {
            guard let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else {
                recordAssertionFailure("shelf missing sample symbol \(symbol)")
                return
            }
            icons[item.id] = icon
        }
        func expectItems(_ expected: [NotchDropItem], undo: Bool) {
            if c.dropShelfQueue.items != expected || c.model.dropShelfItems != expected
                || c.model.canUndoDropShelfClear != undo || c.model.phase != .dropShelf {
                self.recordAssertionFailure(
                    "shelf expected=\(expected.count) queueMatches=\(c.dropShelfQueue.items == expected) modelMatches=\(c.model.dropShelfItems == expected)"
                    + " undo=\(c.model.canUndoDropShelfClear) expectedUndo=\(undo) phase=\(c.model.phase)"
                )
            }
        }
        func pointer(_ inside: Bool) {
            c.isPointerInsideIsland = inside
            if inside {
                c.handlePointerEnteredIsland()
            } else {
                c.handlePointerExitedIsland()
            }
        }

        let startedAt = Date()
        let activeSample = DownloadProgressItem(
            id: "motion-shelf-download", displayName: "Motion-Sample.zip",
            destinationURL: folder.appendingPathComponent("Motion-Sample.zip"), folderURL: folder,
            bytesReceived: 21_000_000, totalBytes: 24_000_000, bytesPerSecond: 6_000_000,
            phase: .downloading, startedAt: startedAt, updatedAt: startedAt, sourceKind: .generic, isPreview: true
        )
        // The live completion-hover entry checks disk and excludes benchmarks. Exercise its pure selector locally,
        // then mark the selected sample as a preview before handing it to the production card animation.
        var completionSelection = DownloadSelectionState()
        log("MOTION_SCOPE shelf completion-recall=controlled-selection active-hover=controller drag=target-feedback")
        await recordMotion("shelf", island, [
            (450, "shelf-open", {
                c.dropShelfQueue = NotchDropShelfQueue(items: items)
                c.model.dropShelfIcons = icons
                c.model.dropShelfThumbnailIDs = []
                c.syncDropShelfModel()
                c.openDropShelf(targeted: false)
            }),
            (650, "remove-middle", { c.removeDropShelfItem(id: items[1].id) }),
            (520, "remove-first", {
                expectItems([items[0], items[2]], undo: true)
                c.removeDropShelfItem(id: items[0].id)
            }),
            (520, "undo-sequential", {
                expectItems([items[2]], undo: true)
                c.undoClearDropShelf()
            }),
            (650, "remove-last", {
                expectItems(items, undo: false)
                c.removeDropShelfItem(id: items[2].id)
            }),
            (500, "remove-remaining-first", { c.removeDropShelfItem(id: items[0].id) }),
            (500, "remove-final-item", { c.removeDropShelfItem(id: items[1].id) }),
            (620, "undo-empty-shelf", {
                expectItems([], undo: true)
                c.undoClearDropShelf()
            }),
            (650, "drag-target-enter", {
                expectItems(items, undo: false)
                c.handleDropShelfHoverChanged(true, fromSensor: true)
            }),
            (420, "check-drag-panel-enter", {
                c.handleDropShelfHoverChanged(true, fromSensor: false)
                if !c.model.isDropTargeted { self.recordAssertionFailure("shelf panel handoff lost targeting") }
            }),
            (120, "check-drag-sensor-leave", {
                c.handleDropShelfHoverChanged(false, fromSensor: true)
                if !c.model.isDropTargeted { self.recordAssertionFailure("shelf sensor handoff lost targeting") }
            }),
            (180, "drag-target-leave", {
                if !c.model.isDropTargeted { self.recordAssertionFailure("shelf drag handoff lost targeting") }
                c.handleDropShelfHoverChanged(false, fromSensor: false)
            }),
            (450, "drag-leave-settled", {
                if c.model.isDropTargeted { self.recordAssertionFailure("shelf drag target did not clear") }
                expectItems(items, undo: false)
                c.previewCollapse()
            }),
            (620, "download-wings", {
                c.model.downloadSelection.update(active: [activeSample], completed: [], displayed: nil)
                c.suppressHoverUntil = 0
            }),
            (620, "download-active-hover", { pointer(true) }),
            (750, "check-download-active-leave", {
                if c.model.phase != .downloadProgress || c.model.downloadCardItem != activeSample {
                    self.recordAssertionFailure("shelf active download hover did not open its card")
                }
                pointer(false)
            }),
            (6200, "check-download-leave-settled", {
                if c.model.phase != .collapsed { self.recordAssertionFailure("shelf download leave did not auto-collapse") }
                c.model.downloadSelection = DownloadSelectionState()
                var completed = activeSample
                completed.isPreview = false
                completed.phase = .completed
                completed.bytesReceived = completed.totalBytes ?? completed.bytesReceived
                completed.bytesPerSecond = nil
                completed.updatedAt = .now
                completed.completedAt = .now
                completionSelection.update(active: [], completed: [completed], displayed: nil)
            }),
            (620, "download-completion-recall", {
                guard var recalled = completionSelection.takeRecentCompletion(at: .now, fileExists: {
                    $0 == activeSample.destinationURL
                }) else {
                    self.recordAssertionFailure("shelf controlled completion recall failed")
                    return
                }
                recalled.isPreview = true
                c.isPointerInsideIsland = true
                c.showDownload(recalled)
                c.handlePointerEnteredIsland()
            }),
            (850, "check-download-completion-leave", {
                if c.model.phase != .downloadProgress || c.model.downloadCardItem?.phase != .completed
                    || c.model.downloadCardItem?.isPreview != true || completionSelection.recentCompletion != nil {
                    self.recordAssertionFailure("shelf completion recall did not consume the isolated sample")
                }
                pointer(false)
            }),
            (6200, "check-download-completion-settled", {
                if c.model.phase != .collapsed { self.recordAssertionFailure("shelf recalled download did not auto-collapse") }
            })
        ])
    }
}
