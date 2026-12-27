import AppKit
import QuickLookThumbnailing
import SwiftUI
import SaumCore

private actor DropShelfTimeoutGate<Value: Sendable> {
    private var resolved = false
    private let continuation: CheckedContinuation<Value?, Never>

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        self.continuation = continuation
    }

    func resolve(_ value: Value?) {
        guard !resolved else { return }
        resolved = true
        continuation.resume(returning: value)
    }
}

/// Architecture: Coordinates Drop Shelf ingestion, thumbnail work, presentation, and staging cleanup.
/// Geometry invariant: Ingest only changes model content. Island geometry remains owned by the surface controller.
/// Lifecycle invariant: Detached work is registered by owner and cancelled when the controller or item disappears.
/// Troubleshooting: Check the work registry, staging directory, and protected paths before changing cleanup timing.

extension NotchIslandController {
    private static let dropShelfVisualByteLimit = 3 * 1024 * 1024

    static var clipboardStagingDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SaumDropShelfClipboard", isDirectory: true)
    }

    func openDropShelf(targeted: Bool) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchDropShelfEnabled else { return }
        stopMirrorIfNeeded()
        resetRubberBandStretch(animated: false)
        if claimDropShelfStartupCleanup() {
            Task { [weak self] in await self?.pruneStaleClipboardStagingFiles() }
        }
        scheduleDropShelfVisuals()
        let previousPhase = model.phase
        let previousWidth = model.currentWidth
        let previousHeight = model.currentHeight
        cancelHoverAndDismissTasks()
        cancelDetailsRevealTask()

        let isLateralSheetSwap = (previousPhase == .expanded || previousPhase == .nowPlaying || previousPhase == .mirror)
        withAnimation(notchAnimation(isLateralSheetSwap ? SaumMotion.Notch.morph : SaumMotion.Notch.expand)) {
            model.clearTransientPayloads([.allTransients, .expandedControls])
            if !model.canUndoDropShelfClear { model.dropShelfStatusMessage = nil }
            model.isDropTargeted = targeted
            model.phase = .dropShelf
        }
        armCardShrinkAnchorIfNeeded(
            fromPreviousPhase: previousPhase, previousWidth: previousWidth, previousHeight: previousHeight
        )
        syncPanelMousePassThrough()
        if !isPreviewSurface { installDismissMonitors() }
    }

    func handleDropShelfHoverChanged(_ targeted: Bool, fromSensor: Bool) {
        guard isSurfaceActive, appState.prefs.notchDropShelfEnabled else { return }
        if fromSensor {
            sensorDropTargeted = targeted
        } else {
            panelDropTargeted = targeted
        }
        let combined = sensorDropTargeted || panelDropTargeted
        if combined {
            let enteredDropTarget = !(model.phase == .dropShelf && model.isDropTargeted)
            cancelDropTargetingTasks()
            hoverLeaveTask?.cancel()
            panel?.ignoresMouseEvents = false
            isPointerInsideIsland = true
            if enteredDropTarget && !isPreviewSurface && !appState.suppressPreferencesPersistence {
                performNotchHaptic(.alignment)
            }
            if model.phase != .dropShelf {
                openDropShelf(targeted: true)
            } else if !model.isDropTargeted {
                withAnimation(notchAnimation(SaumMotion.Notch.micro)) {
                    model.isDropTargeted = true
                }
            }
        } else {
            // Brief 80ms handoff grace so moving a drag from `dropSensorPanel` onto the newly bloomed
            // main `panel` never flickers `isDropTargeted` off between `draggingExited` and `draggingEntered`.
            dropUntargetTask?.cancel()
            dropUntargetTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, self.isSurfaceActive, !self.sensorDropTargeted, !self.panelDropTargeted else { return }
                self.isPointerInsideIsland = self.isPointInsideIsland(NSEvent.mouseLocation, currentlyInside: false)
                withAnimation(self.notchAnimation(SaumMotion.Notch.micro)) {
                    self.model.isDropTargeted = false
                }
                self.syncPanelMousePassThrough()
                if self.model.phase == .dropShelf && self.model.dropShelfItems.isEmpty {
                    self.hoverLeaveTask?.cancel()
                    self.hoverLeaveTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(260))
                        guard !Task.isCancelled, let self,
                              self.model.phase == .dropShelf,
                              !self.model.isDropTargeted,
                              !self.sensorDropTargeted,
                              !self.panelDropTargeted,
                              self.model.dropShelfItems.isEmpty,
                              !self.model.canUndoDropShelfClear else { return }
                        self.collapse()
                    }
                }
            }
        }
    }

    func handleDroppedFiles(_ urls: [URL], fromDragDrop: Bool = true, requireExisting: Bool = false) {
        guard isSurfaceActive, appState.prefs.notchDropShelfEnabled else { return }
        let candidates = NotchDropShelfQueue.effectiveIncomingURLs(urls)
        guard !candidates.isEmpty else { return }
        cancelDropTargetingTasks()
        sensorDropTargeted = false
        panelDropTargeted = false
        let taskID = UUID()
        let owner = ObjectIdentifier(self)
        let task = Task.detached(priority: .utility) { [weak self] in
            var incoming: [NotchDropItem] = []
            incoming.reserveCapacity(candidates.count)
            for url in candidates {
                guard !Task.isCancelled else { break }
                if let item = makeDropShelfItem(url, requireExisting: requireExisting) { incoming.append(item) }
            }
            await MainActor.run {
                DropShelfWorkRegistry.remove(taskID)
                guard !Task.isCancelled, let self, self.isSurfaceActive,
                      self.appState.prefs.notchDropShelfEnabled, !incoming.isEmpty else { return }
                let duplicate = incoming.contains { item in
                    self.dropShelfQueue.items.contains { $0.canonicalPath == item.canonicalPath }
                }
                let retained = incoming.map { item in
                    self.dropShelfQueue.items.first { $0.canonicalPath == item.canonicalPath } ?? item
                }
                _ = self.commitDropShelfItems(retained, duplicateHint: duplicate)
            }
        }
        DropShelfWorkRegistry.register(task, id: taskID, owner: owner, kind: .fileMetadata)
    }
    /// Pastes local files or image data (PNG, JPEG, GIF, HEIC, WebP, or TIFF converted losslessly to PNG)
    /// from the system pasteboard into the Drop Shelf. Deduplicates repeated pastes of the same image bytes
    /// and stages temporary image files cleanly under `$TMPDIR/SaumDropShelfClipboard`.
    @discardableResult
    func pasteFromClipboardToDropShelf(from pasteboard: NSPasteboard = .general) -> Bool {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchDropShelfEnabled else { return false }
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], urls.contains(where: \.isFileURL) {
            handleDroppedFiles(urls.filter(\.isFileURL), fromDragDrop: false, requireExisting: true)
            return true
        }
        if let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String], !paths.isEmpty {
            handleDroppedFiles(paths.map { URL(fileURLWithPath: $0) }, fromDragDrop: false, requireExisting: true)
            return true
        }
        guard let raw = Self.extractImagePayload(from: pasteboard) else {
            showDropShelfTransientStatus(appState.t("notch.drop.paste_empty"))
            return false
        }
        let stagingDirectory = Self.clipboardStagingDirectory
        let language = appState.language
        let now = Date()
        let kind: DropShelfWorkKind
        if case .encoded = raw.format, raw.data.count <= 256 * 1024 { kind = .smallClipboardImage } else { kind = .clipboardImage }
        enqueueDropShelfImage(kind: kind) {
            prepareClipboardImage(raw, stagingDirectory: stagingDirectory, language: language, now: now)
        }
        return true
    }

    /// Waits for already-enqueued image pastes to publish their tiles and settle staged-file ownership.
    func waitForPendingDropShelfImagePastes(timeout: Duration = .seconds(1.5)) async {
        let tasks = DropShelfWorkRegistry.pendingImagePasteTasks(owner: ObjectIdentifier(self))
        guard !tasks.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void?, Never>) in
            let gate = DropShelfTimeoutGate(continuation)
            Task { @MainActor in
                for task in tasks { await task.value }
                await gate.resolve(())
            }
            Task {
                try? await Task.sleep(for: timeout)
                tasks.forEach { $0.cancel() }
                await gate.resolve(nil)
            }
        }
    }

    private func enqueueDropShelfImage(kind: DropShelfWorkKind, prepare: @escaping @Sendable () -> PreparedClipboardImage?) {
        let owner = ObjectIdentifier(self)
        let taskID = UUID()
        let cleanStaging = claimDropShelfStartupCleanup()
        let task = Task.detached(priority: .utility) { [weak self] in
            if cleanStaging { await self?.pruneStaleClipboardStagingFiles() }
            let prepared = autoreleasepool(invoking: prepare)
            let keep = await MainActor.run {
                guard let self, !Task.isCancelled else { return false }
                if kind.isImagePaste, (!self.isSurfaceActive || (!self.isPreviewSurface && !self.appState.prefs.notchDropShelfEnabled)) {
                    return false
                }
                return self.applyPreparedDropShelfImage(prepared, isScreenshot: kind == .screenshotImage)
            }
            if let prepared { DropShelfClipboardStaging.finish(prepared.url, keep: keep) }
            await DropShelfWorkRegistry.remove(taskID)
        }
        DropShelfWorkRegistry.register(task, id: taskID, owner: owner, kind: kind)
    }

    private func applyPreparedDropShelfImage(_ prepared: PreparedClipboardImage?, isScreenshot: Bool) -> Bool {
        guard let prepared else {
            if !isScreenshot { showDropShelfTransientStatus(appState.t("notch.drop.paste_empty")) }
            return false
        }
        if let existing = dropShelfQueue.existingItem(matchingContentHash: prepared.contentHash),
           FileManager.default.fileExists(atPath: existing.url.path) {
            _ = commitDropShelfItems([existing], duplicateHint: !isScreenshot, reveal: false, haptic: false, refreshExisting: true)
            if isScreenshot {
                model.dropShelfStatusMessage = nil
                revealDropShelfAfterScreenshotIngestIfEnabled()
                showDropShelfDuplicateHint()
            }
            return false
        }
        let item = NotchDropItem(
            url: prepared.url, fileName: prepared.fileName, isDirectory: false,
            fileSizeBytes: prepared.fileSizeBytes, addedAt: prepared.createdAt,
            isManagedTempFile: true, contentHash: prepared.contentHash
        )
        let added = commitDropShelfItems([item], reveal: !isScreenshot, haptic: !isScreenshot, thumbnail: prepared.thumbnail)
        if isScreenshot && added { revealDropShelfAfterScreenshotIngestIfEnabled() }
        return added
    }

    /// Queues a captured screenshot for staging and reveals the shelf once its preview is ready.
    @discardableResult
    func ingestScreenshotData(_ pngData: Data, image: NSImage, at now: Date = Date()) -> Bool {
        guard isValidClipboardImageSize(pngData), image.size.width >= 1, image.size.height >= 1 else { return false }
        let stagingDirectory = Self.clipboardStagingDirectory
        let stamp = DropShelfDateFormatting.screenshotTimestamp(now)
        let prefix = AppLanguage.resolveCode(for: appState.language) == "zh-Hans" ? "截图" : "Screenshot"
        let fileName = "\(prefix)_\(stamp).png"
        enqueueDropShelfImage(kind: .screenshotImage) {
            prepareDropShelfScreenshot(pngData, stagingDirectory: stagingDirectory, fileName: fileName, now: now)
        }
        return true
    }

    func revealDropShelfAfterScreenshotIngestIfEnabled() {
        guard appState.prefs.notchDropShelfEnabled && appState.prefs.notchIslandEnabled else { return }
        if !isSurfaceActive {
            syncEnabledState()
        }
        guard isSurfaceActive else { return }
        revealDropShelfAfterIngest()
    }
    private func revealDropShelfAfterIngest() {
        if model.phase != .dropShelf {
            openDropShelf(targeted: false)
        } else {
            withAnimation(notchAnimation(SaumMotion.Notch.micro)) {
                model.isDropTargeted = false
                model.dropShelfStatusMessage = nil
            }
            syncPanelMousePassThrough()
        }
    }

    @discardableResult
    private func commitDropShelfItems(
        _ items: [NotchDropItem], duplicateHint: Bool = false, reveal: Bool = true,
        haptic: Bool = true, refreshExisting: Bool = false, thumbnail: CGImage? = nil
    ) -> Bool {
        let result = dropShelfQueue.addReturningEvicted(items)
        deleteManagedTempFiles(result.evicted)
        guard result.addedCount > 0 || refreshExisting else { return false }
        model.dropShelfStatusMessage = nil
        if haptic { performDropShelfHaptic() }
        let protectedID: UUID?
        if let thumbnail, let item = items.first {
            installDropShelfVisual(thumbnail, for: item.id, isThumbnail: true)
            protectedID = item.id
        } else {
            protectedID = nil
        }
        syncDropShelfModel(protecting: protectedID)
        if reveal {
            if model.phase == .dropShelf {
                revealDropShelfAfterIngest()
            } else {
                openDropShelf(targeted: false)
            }
        }
        if duplicateHint { showDropShelfDuplicateHint() }
        return true
    }

    /// Computes a compact target rect anchored in the Notch Island's left wing for screenshot fly-in animations.
    func screenshotFlyInTargetRect(forScreen screen: NSScreen? = nil) -> NSRect {
        let targetScreen = resolvedNotchedScreen() ?? targetNotchScreen() ?? screen ?? NSScreen.main
        let size = NSSize(width: 28, height: 22)
        guard let targetScreen else {
            return NSRect(origin: .zero, size: size)
        }

        let centerX: CGFloat
        let notchWidth: CGFloat
        let notchHeight: CGFloat
        if isSurfaceActive && panel?.screen == targetScreen && cachedPanelMidX > 0 {
            centerX = cachedPanelMidX + model.currentHorizontalOffset
            notchWidth = model.notchWidth
            notchHeight = model.notchHeight
        } else {
            centerX = NotchSchedulePlanner.notchCenterX(
                screenFrame: targetScreen.frame,
                auxiliaryTopLeft: targetScreen.auxiliaryTopLeftArea,
                auxiliaryTopRight: targetScreen.auxiliaryTopRightArea
            )
            let geo = NotchSchedulePlanner.notchGeometry(
                screenFrame: targetScreen.frame,
                auxiliaryTopLeft: targetScreen.auxiliaryTopLeftArea,
                auxiliaryTopRight: targetScreen.auxiliaryTopRightArea
            )
            notchWidth = geo.notchWidth
            let safeTop = targetScreen.safeAreaInsets.top
            notchHeight = (geo.hasHardwareNotch && safeTop >= 22 && safeTop <= 50) ? safeTop : geo.notchHeight
        }

        let topY = round(targetScreen.frame.maxY)
        let targetCenterX = centerX - notchWidth * 0.5 - 18
        let targetCenterY = topY - notchHeight * 0.5
        return NSRect(
            x: round(targetCenterX - size.width * 0.5),
            y: round(targetCenterY - size.height * 0.5),
            width: size.width,
            height: size.height
        )
    }

    func showDropShelfTransientStatus(_ message: String) {
        dropShelfStatusTask?.cancel()
        withAnimation(notchAnimation(SaumMotion.Notch.micro)) {
            model.dropShelfStatusMessage = message
        }
        dropShelfStatusTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, let self, self.model.dropShelfStatusMessage == message else { return }
            withAnimation(self.notchAnimation(SaumMotion.Notch.exit)) {
                self.model.dropShelfStatusMessage = nil
            }
        }
    }

    private static func extractImagePayload(
        from pasteboard: NSPasteboard
    ) -> RawClipboardImage? {
        let candidates: [(NSPasteboard.PasteboardType, RawClipboardImageFormat)] = [
            (.png, .encoded(.png)),
            (NSPasteboard.PasteboardType("com.compuserve.gif"), .encoded(.gif)),
            (NSPasteboard.PasteboardType("public.jpeg"), .encoded(.jpeg)),
            (NSPasteboard.PasteboardType("public.heic"), .encoded(.heic)),
            (NSPasteboard.PasteboardType("org.webmproject.webp"), .encoded(.webp)),
            (.tiff, .tiff)
        ]
        for (type, format) in candidates {
            if let data = pasteboard.data(forType: type), isValidClipboardImageSize(data) {
                return RawClipboardImage(data: data, format: format)
            }
        }
        return nil
    }

    func deleteManagedTempFiles(_ items: [NotchDropItem]) {
        guard !items.isEmpty else { return }
        let stagingDir = Self.clipboardStagingDirectory
        let activePaths = dropShelfProtectedPaths()
        for item in items {
            guard shouldDeleteManagedDropShelfItem(item, stagingDirectory: stagingDir, protectedPaths: activePaths) else { continue }
            DropShelfFileAccess.deleteWhenUnused(item.url)
        }
    }

    private func claimDropShelfStartupCleanup() -> Bool {
        guard !didPruneStaleClipboardStaging, !isPreviewSurface, !appState.suppressPreferencesPersistence else { return false }
        didPruneStaleClipboardStaging = true
        return true
    }

    /// Safe to call repeatedly at startup or before termination. Pass zero to sweep unreferenced files of any age.
    func pruneStaleClipboardStagingFiles(
        olderThan age: TimeInterval = 6 * 3600, timeout: Duration = .seconds(1.5)
    ) async {
        let directory = Self.clipboardStagingDirectory
        let cutoff = Date().addingTimeInterval(-age)
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let discoveryTimeout = ContinuousClock.now.duration(to: deadline)
        let files = await withCheckedContinuation { (continuation: CheckedContinuation<[URL]?, Never>) in
            let gate = DropShelfTimeoutGate(continuation)
            Task.detached(priority: .utility) {
                await gate.resolve(DropShelfClipboardStaging.staleFiles(in: directory, before: cutoff))
            }
            Task {
                try? await Task.sleep(for: discoveryTimeout)
                await gate.resolve(nil)
            }
        }
        guard let files, ContinuousClock.now < deadline else { return }
        // Read queue, Undo and lease ownership after discovery. No actor suspension before the unlink checks.
        var activePaths = dropShelfProtectedPaths().union(DropShelfFileAccess.protectedPaths)
        if let settingsPreview { activePaths.formUnion(settingsPreview.dropShelfProtectedPaths()) }
        let deletionTimeout = ContinuousClock.now.duration(to: deadline)
        let protectedPaths = activePaths
        await withCheckedContinuation { (continuation: CheckedContinuation<Void?, Never>) in
            let gate = DropShelfTimeoutGate(continuation)
            Task.detached(priority: .utility) {
                for url in files where !protectedPaths.contains(url.standardizedFileURL.path) {
                    guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
                    DropShelfClipboardStaging.removeIfStale(url, before: cutoff)
                }
                await gate.resolve(())
            }
            Task {
                try? await Task.sleep(for: deletionTimeout)
                await gate.resolve(nil)
            }
        }
    }

    private func dropShelfProtectedPaths() -> Set<String> {
        NotchDropShelfRemovalPlan.protectedPaths(active: dropShelfQueue.items, undoSnapshot: model.dropShelfClearUndo.items)
    }

    private func installDropShelfVisual(_ bitmap: CGImage, for id: UUID, isThumbnail: Bool) {
        let size = isThumbnail ? CGFloat(68) : CGFloat(34)
        let scale = size / CGFloat(max(bitmap.width, bitmap.height))
        model.dropShelfIcons[id] = NSImage(cgImage: bitmap, size: NSSize(width: CGFloat(bitmap.width) * scale, height: CGFloat(bitmap.height) * scale))
        if isThumbnail { model.dropShelfThumbnailIDs.insert(id) }
    }

    private func enforceDropShelfVisualBudget(protecting protectedID: UUID? = nil) {
        let undo = model.dropShelfClearUndo
        let items = dropShelfQueue.items
        let currentIDs = Set(items.map(\.id))
        let leasedPaths = DropShelfFileAccess.protectedPaths
        let keepsVisibleItems = NotchDropShelfOutgoingDragState.isDraggingOut || DropShelfTileActions.isPreviewing(in: panel)
        var protectedIDs = Set((items + undo.items).compactMap { item in
            leasedPaths.contains(item.canonicalPath) || (keepsVisibleItems && currentIDs.contains(item.id)) ? item.id : nil
        })
        if let protectedID { protectedIDs.insert(protectedID) }
        let undoOrder = undo.items.reversed().map(\.id)
        let queueOrder = items.reversed().map(\.id)
        func estimatedBytes(_ image: NSImage) -> Int {
            max(4096, image.representations.reduce(0) { bytes, rep in
                if let bitmap = rep as? NSBitmapImageRep { return bytes + bitmap.bytesPerRow * bitmap.pixelsHigh }
                return bytes + max(0, rep.pixelsWide) * max(0, rep.pixelsHigh) * 4
            })
        }
        var bytes = (Array(model.dropShelfIcons.values) + Array(undo.icons.values)).reduce(0) { $0 + estimatedBytes($1) }
        for evictProtected in [false, true] {
            for id in undoOrder where bytes > Self.dropShelfVisualByteLimit && protectedIDs.contains(id) == evictProtected {
                if let image = undo.icons.removeValue(forKey: id) {
                    undo.thumbnailIDs.remove(id)
                    bytes -= estimatedBytes(image)
                }
            }
            for id in queueOrder where bytes > Self.dropShelfVisualByteLimit && protectedIDs.contains(id) == evictProtected {
                if let image = model.dropShelfIcons.removeValue(forKey: id) {
                    model.dropShelfThumbnailIDs.remove(id)
                    bytes -= estimatedBytes(image)
                }
            }
        }
    }

    func syncDropShelfModel(protecting protectedID: UUID? = nil) {
        let items = dropShelfQueue.items
        DropShelfFileAccess.keep(items.map(\.url))
        let urlsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.url) })
        let owner = ObjectIdentifier(self)
        for (id, task) in Array(dropShelfThumbnailTasks) {
            let request = DropShelfWorkRegistry.thumbnailRequest(for: id, owner: owner)
            if urlsByID[id] == nil || request?.url != urlsByID[id] {
                task.cancel()
                dropShelfThumbnailTasks.removeValue(forKey: id)
                DropShelfWorkRegistry.setThumbnailRequest(nil, for: id, owner: owner)
            }
        }
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.dropShelfItems = items
            model.dropShelfIcons = model.dropShelfIcons.filter { urlsByID[$0.key] != nil }
            model.dropShelfThumbnailIDs.formIntersection(urlsByID.keys)
            enforceDropShelfVisualBudget(protecting: protectedID)
        }
        scheduleDropShelfVisuals()
    }

    private func scheduleDropShelfVisuals() {
        let canUseQuickLook = !isPreviewSurface && !appState.suppressPreferencesPersistence
        let scale = min(2.0, max(1.0, panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0))
        for item in dropShelfQueue.items where dropShelfThumbnailTasks[item.id] == nil {
            let needsIcon = model.dropShelfIcons[item.id] == nil
            let needsThumbnail = canUseQuickLook && !item.isDirectory && !model.dropShelfThumbnailIDs.contains(item.id)
            if needsIcon || needsThumbnail { scheduleDropShelfVisual(for: item, needsIcon: needsIcon, needsThumbnail: needsThumbnail, scale: scale) }
        }
    }

    private func scheduleDropShelfVisual(for item: NotchDropItem, needsIcon: Bool, needsThumbnail: Bool, scale: CGFloat) {
        let id = item.id
        let fileURL = item.url
        let owner = ObjectIdentifier(self)
        let request = DropShelfThumbnailRequest(url: fileURL)
        DropShelfWorkRegistry.setThumbnailRequest(request, for: id, owner: owner)
        dropShelfThumbnailTasks[id] = Task { [weak self] in
            defer {
                if DropShelfWorkRegistry.thumbnailRequest(for: id, owner: owner)?.token == request.token {
                    DropShelfWorkRegistry.setThumbnailRequest(nil, for: id, owner: owner)
                    self?.dropShelfThumbnailTasks.removeValue(forKey: id)
                }
            }
            guard !Task.isCancelled else { return }
            let lease = DropShelfFileAccess.retain([fileURL])
            defer { DropShelfFileAccess.release(lease) }
            let work = Task.detached(priority: .utility) {
                autoreleasepool {
                    let icon = needsIcon ? dropShelfFileIcon(at: fileURL) : nil
                    let exists = needsThumbnail && !Task.isCancelled && FileManager.default.fileExists(atPath: fileURL.path)
                    return (icon, exists)
                }
            }
            let (icon, exists) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if let icon { self?.applyDropShelfVisual(icon, for: item, request: request, isThumbnail: false) }
            guard exists, !Task.isCancelled else { return }
            let thumbnailRequest = QLThumbnailGenerator.Request(
                fileAt: fileURL, size: CGSize(width: 68, height: 68), scale: scale, representationTypes: .thumbnail
            )
            let cancelRequest: @MainActor @Sendable () -> Void = { QLThumbnailGenerator.shared.cancel(thumbnailRequest) }
            let rep = try? await withTaskCancellationHandler {
                try await QLThumbnailGenerator.shared.generateBestRepresentation(for: thumbnailRequest)
            } onCancel: {
                Task { @MainActor in cancelRequest() }
            }
            guard let rep, rep.type == .thumbnail else { return }
            self?.applyDropShelfVisual(rep.cgImage, for: item, request: request, isThumbnail: true)
        }
    }

    private func applyDropShelfVisual(_ bitmap: CGImage, for item: NotchDropItem, request: DropShelfThumbnailRequest, isThumbnail: Bool) {
        guard !Task.isCancelled, DropShelfWorkRegistry.thumbnailRequest(for: item.id, owner: ObjectIdentifier(self)) == request,
              dropShelfQueue.items.contains(where: { $0.id == item.id && $0.url == request.url }) else { return }
        let animation = isThumbnail && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? SaumMotion.Notch.exit : nil
        withAnimation(animation) {
            installDropShelfVisual(bitmap, for: item.id, isThumbnail: isThumbnail)
            enforceDropShelfVisualBudget(protecting: item.id)
        }
    }

    func cancelDropShelfThumbnailTasks() {
        let owner = ObjectIdentifier(self)
        DropShelfWorkRegistry.cancel(owner: owner)
        DropShelfWorkRegistry.clearThumbnailRequests(owner: owner)
        for task in dropShelfThumbnailTasks.values { task.cancel() }
        dropShelfThumbnailTasks.removeAll(keepingCapacity: false)
    }

    private func cancelDropTargetingTasks() {
        dropUntargetTask?.cancel()
        dropUntargetTask = nil
        dropReleaseCleanupTask?.cancel()
        dropReleaseCleanupTask = nil
    }
    func revealDropShelfItem(_ item: NotchDropItem) {
        guard !isPreviewSurface else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func removeDropShelfItem(id: UUID) {
        beginDropShelfRemoval(ids: [id])
    }

    func clearDropShelf() {
        beginDropShelfClearUndo()
    }

    /// Clears queue-owned presentation and only removes managed files inside the app staging directory.
    func clearDropShelfContents() {
        commitDropShelfClearUndo()
        cancelDropShelfThumbnailTasks()
        let removed = dropShelfQueue.clear()
        deleteManagedTempFiles(removed)
        model.dropShelfItems = []
        model.dropShelfIcons.removeAll(keepingCapacity: false)
        model.dropShelfThumbnailIDs.removeAll(keepingCapacity: false)
        model.isDropTargeted = false
        model.dropShelfStatusMessage = nil
    }

    func performDropShelfHaptic() {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        NotchDropShelfOutgoingDragState.performPickupHaptic(isBenchMode: appState.suppressPreferencesPersistence)
    }

    func airDropShelfItems() {
        guard !isPreviewSurface else { return }
        let urls = dropShelfQueue.urls
        guard !urls.isEmpty, !appState.suppressPreferencesPersistence else { return }
        if let anchor = panel?.contentView {
            DropShelfSharingSession.show(urls: urls, anchor: anchor, preferAirDrop: true)
        } else {
            showDropShelfTransientStatus(L10n.string("notch.drop.share_unavailable", language: appState.language))
        }
    }

}
