import AppKit
import ImageIO
import QuickLookThumbnailing
import SwiftUI
import SaumCore
import UniformTypeIdentifiers

private enum DropShelfWorkKind: Equatable {
    case fileMetadata
    case clipboardImage
}

@MainActor
private enum DropShelfWorkRegistry {
    private static var entries: [UUID: (owner: ObjectIdentifier, kind: DropShelfWorkKind, task: Task<Void, Never>)] = [:]
    static func register(_ task: Task<Void, Never>, id: UUID, owner: ObjectIdentifier, kind: DropShelfWorkKind) {
        if kind == .clipboardImage {
            cancel(owner: owner, kind: .clipboardImage)
        }
        entries[id] = (owner, kind, task)
    }
    static func cancel(owner: ObjectIdentifier, kind: DropShelfWorkKind? = nil) {
        let matchingIDs = entries.compactMap { id, entry in
            entry.owner == owner && (kind == nil || entry.kind == kind) ? id : nil
        }
        for id in matchingIDs { entries.removeValue(forKey: id)?.task.cancel() }
    }
    static func remove(_ id: UUID) { entries.removeValue(forKey: id) }
}

private enum RawClipboardImageFormat: Sendable {
    case encoded(NotchDropClipboardPlanner.ImageFormat)
    case tiff
}

private struct RawClipboardImage: Sendable {
    let data: Data
    let format: RawClipboardImageFormat
}

private struct PreparedClipboardImage: Sendable {
    let fileSizeBytes: Int64
    let thumbnailData: Data
    let fileName: String
    let url: URL
    let contentHash: String
    let createdAt: Date
}

private func prepareClipboardImage(_ raw: RawClipboardImage, stagingDirectory: URL, language: AppLanguage, now: Date) -> PreparedClipboardImage? {
    guard !Task.isCancelled,
          raw.data.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
          raw.data.count <= NotchDropClipboardPlanner.maxClipboardImageBytes,
          let source = CGImageSourceCreateWithData(raw.data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          !Task.isCancelled else { return nil }
    let data: Data
    let outputFormat: NotchDropClipboardPlanner.ImageFormat
    switch raw.format {
    case .encoded(let format):
        data = raw.data
        outputFormat = format
    case .tiff:
        let converted = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(converted, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        data = converted as Data
        outputFormat = .png
    }
    guard !Task.isCancelled,
          data.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
          data.count <= NotchDropClipboardPlanner.maxClipboardImageBytes,
          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceThumbnailMaxPixelSize: 136,
              kCGImageSourceShouldCacheImmediately: true
          ] as CFDictionary) else { return nil }
    let thumbnailOutput = NSMutableData()
    guard let thumbnailDestination = CGImageDestinationCreateWithData(thumbnailOutput, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(thumbnailDestination, thumbnail, nil)
    guard CGImageDestinationFinalize(thumbnailDestination), !Task.isCancelled else { return nil }
    let hash = NotchDropClipboardPlanner.contentFingerprint(for: data)
    var fileName = NotchDropClipboardPlanner.suggestedFileName(format: outputFormat, at: now, language: language)
    var destinationURL = stagingDirectory.appendingPathComponent(fileName, isDirectory: false)
    do {
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            fileName = NotchDropClipboardPlanner.suggestedFileName(
                format: outputFormat,
                at: now,
                language: language,
                collisionSuffix: String(hash.prefix(6))
            )
            destinationURL = stagingDirectory.appendingPathComponent(fileName, isDirectory: false)
        }
        guard !Task.isCancelled else { return nil }
        try data.write(to: destinationURL, options: .atomic)
    } catch {
        return nil
    }
    return PreparedClipboardImage(
        fileSizeBytes: Int64(data.count),
        thumbnailData: thumbnailOutput as Data,
        fileName: fileName,
        url: destinationURL,
        contentHash: hash,
        createdAt: now
    )
}


extension NotchIslandController {
    // MARK: - Notch Drop Shelf (Zero-Overhead File Drop Tray)

    static var clipboardStagingDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SaumDropShelfClipboard", isDirectory: true)
    }

    func openDropShelf(targeted: Bool) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchDropShelfEnabled else { return }
        stopMirrorIfNeeded()
        resetRubberBandStretch(animated: false)
        if !didPruneStaleClipboardStaging && !isPreviewSurface && !appState.suppressPreferencesPersistence {
            didPruneStaleClipboardStaging = true
            pruneStaleClipboardStagingFiles()
        }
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
            fromPreviousPhase: previousPhase,
            previousWidth: previousWidth,
            previousHeight: previousHeight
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
            dropUntargetTask?.cancel()
            dropUntargetTask = nil
            dropReleaseCleanupTask?.cancel()
            hoverLeaveTask?.cancel()
            panel?.ignoresMouseEvents = false
            isPointerInsideIsland = true
            if enteredDropTarget && !isPreviewSurface && !appState.suppressPreferencesPersistence {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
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
        dropUntargetTask?.cancel()
        dropUntargetTask = nil
        dropReleaseCleanupTask?.cancel()
        dropReleaseCleanupTask = nil
        sensorDropTargeted = false
        panelDropTargeted = false
        let taskID = UUID()
        let owner = ObjectIdentifier(self)
        let task = Task.detached(priority: .utility) { [weak self] in
            var incoming: [NotchDropItem] = []
            incoming.reserveCapacity(candidates.count)
            for url in candidates {
                guard !Task.isCancelled else { break }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedNameKey])
                if requireExisting && values == nil { continue }
                incoming.append(NotchDropItem(
                    url: url,
                    fileName: values?.localizedName ?? url.lastPathComponent,
                    isDirectory: values?.isDirectory ?? false,
                    fileSizeBytes: values?.fileSize.map(Int64.init)
                ))
            }
            await MainActor.run {
                DropShelfWorkRegistry.remove(taskID)
                guard !Task.isCancelled, let self, self.isSurfaceActive,
                      self.appState.prefs.notchDropShelfEnabled, !incoming.isEmpty else { return }
                let result = self.dropShelfQueue.addReturningEvicted(incoming)
                self.deleteManagedTempFiles(result.evicted)
                guard result.addedCount > 0 else { return }
                self.performDropShelfHaptic()
                self.syncDropShelfModel()
                if self.model.phase != .dropShelf {
                    self.openDropShelf(targeted: false)
                } else {
                    withAnimation(self.notchAnimation(SaumMotion.Notch.micro)) {
                        self.model.isDropTargeted = false
                        self.model.dropShelfStatusMessage = nil
                    }
                }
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
        guard let raw = Self.extractImagePayload(from: pasteboard),
              raw.data.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
              raw.data.count <= NotchDropClipboardPlanner.maxClipboardImageBytes else {
            showDropShelfTransientStatus(appState.t("notch.drop.paste_empty"))
            return false
        }
        let stagingDirectory = Self.clipboardStagingDirectory
        let language = appState.language
        let now = Date()
        let owner = ObjectIdentifier(self)
        if case .encoded = raw.format, raw.data.count <= 256 * 1024 {
            DropShelfWorkRegistry.cancel(owner: owner, kind: .clipboardImage)
            let prepared = prepareClipboardImage(raw, stagingDirectory: stagingDirectory, language: language, now: now)
            return applyPreparedClipboardImage(prepared)
        }
        let taskID = UUID()
        let task = Task.detached(priority: .utility) { [weak self] in
            let prepared = prepareClipboardImage(raw, stagingDirectory: stagingDirectory, language: language, now: now)
            await MainActor.run {
                DropShelfWorkRegistry.remove(taskID)
                guard let self, !Task.isCancelled, self.isSurfaceActive,
                      self.isPreviewSurface || self.appState.prefs.notchDropShelfEnabled else {
                    if let prepared { try? FileManager.default.removeItem(at: prepared.url) }
                    return
                }
                _ = self.applyPreparedClipboardImage(prepared)
            }
        }
        DropShelfWorkRegistry.register(task, id: taskID, owner: owner, kind: .clipboardImage)
        return true
    }

    private func applyPreparedClipboardImage(_ prepared: PreparedClipboardImage?) -> Bool {
        guard let prepared else {
            showDropShelfTransientStatus(appState.t("notch.drop.paste_empty"))
            return false
        }
        guard let thumbnail = NSImage(data: prepared.thumbnailData) else {
            try? FileManager.default.removeItem(at: prepared.url)
            showDropShelfTransientStatus(appState.t("notch.drop.paste_empty"))
            return false
        }
        if let existing = dropShelfQueue.existingItem(matchingContentHash: prepared.contentHash),
           FileManager.default.fileExists(atPath: existing.url.path) {
            try? FileManager.default.removeItem(at: prepared.url)
            let promoted = dropShelfQueue.addReturningEvicted([existing])
            deleteManagedTempFiles(promoted.evicted)
            model.dropShelfStatusMessage = nil
            syncDropShelfModel()
            performDropShelfHaptic()
            return true
        }
        let item = NotchDropItem(
            url: prepared.url, fileName: prepared.fileName, isDirectory: false,
            fileSizeBytes: prepared.fileSizeBytes, addedAt: prepared.createdAt,
            isManagedTempFile: true, contentHash: prepared.contentHash
        )
        model.dropShelfIcons[item.id] = thumbnail
        model.dropShelfThumbnailIDs.insert(item.id)
        let result = dropShelfQueue.addReturningEvicted([item])
        deleteManagedTempFiles(result.evicted)
        performDropShelfHaptic()
        model.dropShelfStatusMessage = nil
        syncDropShelfModel()
        if model.phase != .dropShelf { openDropShelf(targeted: false) }
        return true
    }
    /// Stages a captured screenshot PNG into `$TMPDIR/SaumDropShelfClipboard`, pre-renders its Drop Shelf
    /// thumbnail immediately, and reveals the Drop Shelf when Notch Island Drop Shelf is enabled.
    @discardableResult
    func ingestScreenshotData(_ pngData: Data, image: NSImage, at now: Date = Date()) -> Bool {
        guard pngData.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
              pngData.count <= NotchDropClipboardPlanner.maxClipboardImageBytes,
              image.size.width >= 1,
              image.size.height >= 1 else {
            return false
        }

        let hash = NotchDropClipboardPlanner.contentFingerprint(for: pngData)
        if let existing = dropShelfQueue.existingItem(matchingContentHash: hash),
           FileManager.default.fileExists(atPath: existing.url.path) {
            let promoted = dropShelfQueue.addReturningEvicted([existing])
            deleteManagedTempFiles(promoted.evicted)
            model.dropShelfStatusMessage = nil
            syncDropShelfModel()
            revealDropShelfAfterScreenshotIngestIfEnabled()
            return true
        }

        let stagingDir = Self.clipboardStagingDirectory
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            return false
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH-mm-ss"
        let stamp = formatter.string(from: now)
        let prefix = AppLanguage.resolveCode(for: appState.language) == "zh-Hans" ? "截图" : "Screenshot"
        var fileName = "\(prefix)_\(stamp).png"
        var destURL = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        if fm.fileExists(atPath: destURL.path) {
            fileName = "\(prefix)_\(stamp)_\(String(hash.prefix(6))).png"
            destURL = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        }

        do {
            try pngData.write(to: destURL, options: .atomic)
        } catch {
            return false
        }

        let item = NotchDropItem(
            url: destURL,
            fileName: fileName,
            isDirectory: false,
            fileSizeBytes: Int64(pngData.count),
            addedAt: now,
            isManagedTempFile: true,
            contentHash: hash
        )

        // Pre-render a crisp square preview thumbnail immediately so Frame 0 never flashes a generic icon.
        let previewThumb = Self.makeSquareThumbnail(from: image, pixelSide: 136)
        model.dropShelfIcons[item.id] = previewThumb
        model.dropShelfThumbnailIDs.insert(item.id)

        let result = dropShelfQueue.addReturningEvicted([item])
        deleteManagedTempFiles(result.evicted)
        model.dropShelfStatusMessage = nil
        syncDropShelfModel()
        revealDropShelfAfterScreenshotIngestIfEnabled()
        return true
    }

    func revealDropShelfAfterScreenshotIngestIfEnabled() {
        guard appState.prefs.notchDropShelfEnabled && appState.prefs.notchIslandEnabled else { return }
        if !isSurfaceActive {
            syncEnabledState()
        }
        guard isSurfaceActive else { return }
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
        let directCandidates: [(NSPasteboard.PasteboardType, NotchDropClipboardPlanner.ImageFormat)] = [
            (.png, .png),
            (NSPasteboard.PasteboardType("com.compuserve.gif"), .gif),
            (NSPasteboard.PasteboardType("public.jpeg"), .jpeg),
            (NSPasteboard.PasteboardType("public.heic"), .heic),
            (NSPasteboard.PasteboardType("org.webmproject.webp"), .webp)
        ]
        for (type, format) in directCandidates {
            if let data = pasteboard.data(forType: type),
               data.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
               data.count <= NotchDropClipboardPlanner.maxClipboardImageBytes {
                return RawClipboardImage(data: data, format: .encoded(format))
            }
        }
        if let tiffData = pasteboard.data(forType: .tiff),
           tiffData.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
           tiffData.count <= NotchDropClipboardPlanner.maxClipboardImageBytes {
            return RawClipboardImage(data: tiffData, format: .tiff)
        }
        return nil
    }

    static func makeSquareThumbnail(from image: NSImage, pixelSide: CGFloat) -> NSImage {
        let side = max(34, pixelSide)
        let targetSize = NSSize(width: side, height: side)
        let src = image.size
        return NSImage(size: targetSize, flipped: false) { _ in
            NSGraphicsContext.current?.imageInterpolation = .high
            if src.width > 0 && src.height > 0 {
                let scale = max(side / src.width, side / src.height)
                let drawW = src.width * scale
                let drawH = src.height * scale
                let rect = NSRect(x: (side - drawW) * 0.5, y: (side - drawH) * 0.5, width: drawW, height: drawH)
                image.draw(in: rect, from: .zero, operation: .copy, fraction: 1.0)
            }
            return true
        }
    }

    func deleteManagedTempFiles(_ items: [NotchDropItem]) {
        guard !items.isEmpty else { return }
        let stagingDir = Self.clipboardStagingDirectory
        let activePaths = Set(dropShelfQueue.items.map(\.canonicalPath))
        for item in items {
            guard !activePaths.contains(item.canonicalPath),
                  NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
                      url: item.url,
                      stagingDirectory: stagingDir,
                      isManagedTempFile: item.isManagedTempFile
                  ) else {
                continue
            }
            try? FileManager.default.removeItem(at: item.url)
        }
    }

    func pruneStaleClipboardStagingFiles() {
        let stagingDir = Self.clipboardStagingDirectory
        let activePaths = Set(dropShelfQueue.items.map(\.canonicalPath))
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: stagingDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for url in files {
                let path = url.standardizedFileURL.path
                guard !activePaths.contains(path),
                      NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
                          url: url,
                          stagingDirectory: stagingDir,
                          isManagedTempFile: true
                      ) else {
                    continue
                }
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                if let modified = values?.contentModificationDate, modified < cutoff {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    func syncDropShelfModel() {
        let items = dropShelfQueue.items
        if !items.isEmpty { commitDropShelfClearUndo() }
        var icons = model.dropShelfIcons
        let validIDs = Set(items.map(\.id))
        icons = icons.filter { validIDs.contains($0.key) }
        let thumbIDs = model.dropShelfThumbnailIDs.intersection(validIDs)

        for (id, task) in dropShelfThumbnailTasks where !validIDs.contains(id) {
            task.cancel()
            dropShelfThumbnailTasks.removeValue(forKey: id)
        }

        for item in items where icons[item.id] == nil {
            let icon = NSWorkspace.shared.icon(forFile: item.url.path)
            let sized = (icon.copy() as? NSImage) ?? icon
            sized.size = NSSize(width: 34, height: 34)
            icons[item.id] = sized
        }

        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.dropShelfItems = items
            model.dropShelfIcons = icons
            model.dropShelfThumbnailIDs = thumbIDs
        }

        // On-demand native QuickLook thumbnail upgrade for stowed images/PDFs/videos (zero polling, auto-cancelled on removal).
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        let scale = max(1.0, panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        for item in items where !item.isDirectory && !thumbIDs.contains(item.id) && dropShelfThumbnailTasks[item.id] == nil {
            guard FileManager.default.fileExists(atPath: item.url.path) else { continue }
            let itemID = item.id
            let fileURL = item.url
            dropShelfThumbnailTasks[itemID] = Task { [weak self] in
                let request = QLThumbnailGenerator.Request(
                    fileAt: fileURL,
                    size: CGSize(width: 68, height: 68),
                    scale: scale,
                    representationTypes: .thumbnail
                )
                let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                guard !Task.isCancelled, let self else { return }
                self.dropShelfThumbnailTasks.removeValue(forKey: itemID)
                guard let rep, rep.type == .thumbnail,
                      self.dropShelfQueue.items.contains(where: { $0.id == itemID }) else { return }
                let img = rep.nsImage
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : SaumMotion.Notch.exit) {
                    self.model.dropShelfIcons[itemID] = img
                    self.model.dropShelfThumbnailIDs.insert(itemID)
                }
            }
        }
    }

    func cancelDropShelfThumbnailTasks() {
        DropShelfWorkRegistry.cancel(owner: ObjectIdentifier(self))
        for task in dropShelfThumbnailTasks.values {
            task.cancel()
        }
        dropShelfThumbnailTasks.removeAll(keepingCapacity: false)
    }

    func revealDropShelfItem(_ item: NotchDropItem) {
        guard !isPreviewSurface else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func removeDropShelfItem(id: UUID) {
        dropShelfThumbnailTasks.removeValue(forKey: id)?.cancel()
        if let removed = dropShelfQueue.remove(id: id) {
            deleteManagedTempFiles([removed])
        }
        syncDropShelfModel()
        if dropShelfQueue.isEmpty && model.phase == .dropShelf {
            collapse(userInitiated: true)
        }
    }

    func clearDropShelf() {
        beginDropShelfClearUndo()
    }

    /// Clears queue-owned presentation and only removes managed files inside the app staging directory.
    func clearDropShelfContents() {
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

    func beginDropShelfClearUndo() {
        hoverLeaveTask?.cancel()
        dropShelfStatusTask?.cancel()
        commitDropShelfClearUndo()
        let items = dropShelfQueue.clear()
        guard !items.isEmpty else { return }
        model.dropShelfClearUndo.items = items
        model.dropShelfClearUndo.icons = model.dropShelfIcons
        model.dropShelfClearUndo.thumbnailIDs = model.dropShelfThumbnailIDs
        cancelDropShelfThumbnailTasks()
        model.dropShelfItems = []
        model.dropShelfIcons = [:]
        model.dropShelfThumbnailIDs = []
        model.canUndoDropShelfClear = true
        model.dropShelfStatusMessage = L10n.format("notch.drop.cleared_count", language: appState.language, items.count)
        if model.phase != .dropShelf { openDropShelf(targeted: false) }
        model.dropShelfClearUndo.task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.commitDropShelfClearUndo()
            if self.model.phase == .dropShelf, self.dropShelfQueue.isEmpty, !self.model.isDropTargeted {
                self.collapse(userInitiated: true)
            }
        }
    }

    func commitDropShelfClearUndo() {
        model.dropShelfClearUndo.task?.cancel()
        model.dropShelfClearUndo.task = nil
        let items = model.dropShelfClearUndo.items
        guard !items.isEmpty else { return }
        model.dropShelfClearUndo.items = []
        model.dropShelfClearUndo.icons = [:]
        model.dropShelfClearUndo.thumbnailIDs = []
        model.canUndoDropShelfClear = false
        model.dropShelfStatusMessage = nil
        deleteManagedTempFiles(items)
    }

    func undoClearDropShelf() {
        let undo = model.dropShelfClearUndo
        guard model.canUndoDropShelfClear, !undo.items.isEmpty else { return }
        undo.task?.cancel()
        let result = dropShelfQueue.addReturningEvicted(undo.items)
        model.dropShelfIcons.merge(undo.icons) { _, restored in restored }
        model.dropShelfThumbnailIDs.formUnion(undo.thumbnailIDs)
        undo.items = []
        undo.icons = [:]
        undo.thumbnailIDs = []
        model.canUndoDropShelfClear = false
        model.dropShelfStatusMessage = nil
        deleteManagedTempFiles(result.evicted)
        syncDropShelfModel()
        performDropShelfHaptic()
    }

    func airDropShelfItems() {
        guard !isPreviewSurface else { return }
        let urls = dropShelfQueue.urls
        guard !urls.isEmpty, !appState.suppressPreferencesPersistence else { return }
        if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
        } else if let anchor = panel?.contentView {
            model.dropShelfClearUndo.sharingPicker = NSSharingServicePicker(items: urls)
            model.dropShelfClearUndo.sharingPicker?.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else {
            showDropShelfTransientStatus(L10n.string("notch.drop.share_unavailable", language: appState.language))
        }
    }

}
