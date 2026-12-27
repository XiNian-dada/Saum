import AppKit
import ImageIO
import Observation
import SaumCore
import UniformTypeIdentifiers

private enum ClipboardImageCaptureLimits {
    static let maximumRawInputBytes = 64 * 1024 * 1024
    static let maximumPixels = 36_000_000
    static let thumbnailMaximumSide = 2048
}

private struct ClipboardCapture: Sendable {
    enum Payload: Sendable {
        case text(String, rtf: Data?, html: Data?)
        case files([URL])
        case image(Data, isPNG: Bool)

        var isImage: Bool {
            if case .image = self { return true }
            return false
        }
    }

    let payload: Payload
    let appName: String?
    let bundleID: String?
    let generation: UInt64
    let capturedAt = Date()
}

private extension ClipboardHistoryStore {
    func upsertCapture(_ item: ClipboardItem, imageData: Data?, limit: Int) throws {
        // A capture can be cancelled while waiting for the store actor.
        try Task.checkCancellation()
        try upsert(item, imageData: imageData, maxUnpinnedCount: limit, maxImageDiskBytes: ClipboardCaptureLimits.maxTotalImageDiskBytes)
    }
}

/// Architecture: owns pasteboard polling, privacy policy, persisted history, and bounded preview caches.
/// Lifecycle: stop invalidates generation-bound tasks before removing observers and timers.
/// Troubleshooting: recheck pasteboard change counts after each monitor pause or resume.
@MainActor
@Observable
final class ClipboardMonitor {
    private(set) var items: [ClipboardItem] = []
    private(set) var storeError: ClipboardStoreFailure?
    private(set) var hasVerifiedStoreContents = false
    private(set) var isMonitoring = false
    private(set) var isLoadingHistory = false
    private(set) var historyRevision: UInt64 = 0
    private(set) var canUndoDelete = false

    private struct PendingClipboardUndo {
        let token: UUID
        let item: ClipboardItem
        let imageData: Data?
        let deadline: ContinuousClock.Instant
    }

    private var currentPrefs = UserPreferences()
    private let store: ClipboardHistoryStore
    private let operationCoordinator: ClipboardOperationCoordinator
    private let thumbnailCache = LRUCache<String, NSImage>(capacity: 24)
    private let previewCache = LRUCache<String, NSImage>(capacity: 6)
    private let panelPayloadCache = LRUCache<UUID, ClipboardItem>(capacity: 2)
    private var previewGeneration: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var startTask: Task<Void, Never>?
    @ObservationIgnored private var ingestTask: Task<Void, Never>?
    @ObservationIgnored private var pendingCaptures: [ClipboardCapture] = []
    private var historyClearTask: Task<Void, Never>?
    private var pendingUndo: PendingClipboardUndo?
    private var undoExpiryTask: Task<Void, Never>?
    private var undoInFlight = false
    private var undoGeneration: UInt64 = 0
    private var ingestionBoundary = ClipboardIngestionBoundary()
    private var monitorGeneration: UInt64 = 0
    private var storeOpened = false
    private var lastChangeCount = 0
    private let pasteboard: NSPasteboard
    private(set) var recording = ClipboardRecordingState()
    private var resumeTask: Task<Void, Never>?
    private var previousActiveBundleID: String?
    private var previousActiveAppName: String?
    private(set) var isPanelVisible = false

    init(store: ClipboardHistoryStore = ClipboardHistoryStore(), pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        self.store = store
        operationCoordinator = ClipboardOperationCoordinator(store: store)
        operationCoordinator.setHistoryScope(.stopped)
    }

    func sync(prefs: UserPreferences, isBenchMode: Bool) {
        let previousMaxItems = currentPrefs.clipboardMaxItems
        currentPrefs = prefs
        guard prefs.clipboardHistoryEnabled, !isBenchMode else {
            stop()
            return
        }
        guard !isMonitoring else {
            if prefs.clipboardMaxItems < previousMaxItems, storeOpened {
                Task { [weak self] in
                    guard let self else { return }
                    try? await store.pruneToLimits(maxUnpinnedCount: prefs.clipboardMaxItems)
                    await refreshFromStore()
                }
            } else if prefs.clipboardMaxItems != previousMaxItems {
                reload()
            }
            return
        }
        isMonitoring = true
        operationCoordinator.setHistoryScope(isPanelVisible ? .panel : .firstPage)
        isLoadingHistory = isPanelVisible
        monitorGeneration &+= 1
        let generation = monitorGeneration
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await store.openIfNeeded()
                guard !Task.isCancelled, self.isMonitoring, self.monitorGeneration == generation else { return }
                storeOpened = true
                await refreshFromStore()
                guard !Task.isCancelled, self.isMonitoring, self.monitorGeneration == generation else { return }
                installObservers()
                startTimer()
                startTask = nil
            } catch {
                guard self.monitorGeneration == generation else { return }
                operationCoordinator.recordLoadFailure()
                stop()
            }
        }
    }

    func stop() {
        monitorGeneration &+= 1
        startTask?.cancel()
        startTask = nil
        stopTimer()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        invalidateCaptures()
        resumeTask?.cancel()
        resumeTask = nil
        clearPendingUndo()
        recording = ClipboardRecordingState()
        isMonitoring = false
        storeOpened = false
        isLoadingHistory = false
        operationCoordinator.setHistoryScope(.stopped)
        applyOperationState()
        historyRevision &+= 1
        releasePreviewCaches()
    }

    func recordExternalCopy(text: String, sourceAppName: String? = "Saum", sourceBundleID: String? = Bundle.main.bundleIdentifier) {
        guard isMonitoring, recording.canRecord, text.utf8.count <= ClipboardCaptureLimits.maxTextBytes,
              !ClipboardPrivacyPolicy.shouldIgnoreSource(
                  sourceBundleID, excludedBundleIDs: Set(currentPrefs.clipboardExcludedBundleIDs),
                  ignoreConcealed: currentPrefs.clipboardIgnoreConcealed
              ) else { return }
        let payload = ClipboardCapture.Payload.text(text, rtf: nil, html: nil)
        enqueue(ClipboardCapture(payload: payload, appName: sourceAppName, bundleID: sourceBundleID, generation: ingestionBoundary.generation))
    }

    func prepareCopy(_ item: ClipboardItem, plainTextOnly: Bool = false) async -> ClipboardPreparedPayload? {
        let item = await fullItem(for: item)
        guard !item.isPayloadDeferred else { return nil }
        if let payload = ClipboardPreparedPayload.nonImage(for: item, plainTextOnly: plainTextOnly) { return payload }
        if !plainTextOnly, let filename = item.imageBlobFilename,
           let data = await store.loadImageData(blobFilename: filename) {
            let lower = filename.lowercased()
            let type = (lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")) ? "public.jpeg" : NSPasteboard.PasteboardType.png.rawValue
            return ClipboardPreparedPayload(
                itemID: item.id, content: .image(data, type: type), includeInternalMarker: true
            )
        }
        return nil
    }

    @discardableResult
    func writePreparedCopy(_ payload: ClipboardPreparedPayload) -> Int? {
        guard isMonitoring, payload.write(to: pasteboard) else { return nil }
        let changeCount = pasteboard.changeCount
        lastChangeCount = changeCount
        let itemID = payload.itemID
        Task { [weak self] in
            guard let self else { return }
            try? await self.store.touchUsed(id: itemID, at: Date())
            await self.refreshFromStore()
        }
        return changeCount
    }

    func togglePin(id: UUID) {
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await store.togglePin(id: id, maxUnpinnedCount: unpinnedRetentionLimit)
            } catch {
                recordWriteFailure(error)
                if error is ClipboardCommittedMutationError { await refreshFromStore(preservingError: true) }
                return
            }
            await refreshFromStore()
        }
    }

    func delete(id: UUID) {
        let deleteUndoGeneration = undoGeneration
        Task { [weak self] in
            guard let self else { return }
            let item: ClipboardItem?
            do {
                item = try await store.loadFullItem(id: id)
            } catch {
                operationCoordinator.recordLoadFailure()
                applyOperationState()
                return
            }
            let imageData: Data?
            if let filename = item?.imageBlobFilename {
                imageData = await store.loadImageData(blobFilename: filename)
            } else {
                imageData = nil
            }
            let result = await operationCoordinator.delete(id: id, limit: unpinnedRetentionLimit)
            applyMutationResult(result)
            if result.mutationSucceeded, let item,
               item.imageBlobFilename == nil || imageData != nil,
               isPanelVisible, isMonitoring, undoGeneration == deleteUndoGeneration {
                storePendingUndo(item: item, imageData: imageData)
            }
        }
    }

    func undoLastDelete() async -> UUID? {
        guard isMonitoring, storeOpened, !undoInFlight, let pending = pendingUndo else { return nil }
        guard ContinuousClock.now < pending.deadline else {
            clearPendingUndo()
            return nil
        }
        undoInFlight = true
        canUndoDelete = false
        defer {
            undoInFlight = false
            canUndoDelete = pendingUndo != nil
        }
        let restoredID: UUID
        var cleanupPending = false
        do {
            restoredID = try await store.restoreDeletedItem(
                pending.item, imageData: pending.imageData, maxUnpinnedCount: unpinnedRetentionLimit, before: pending.deadline
            ).id
        } catch is CancellationError {
            return nil
        } catch {
            recordWriteFailure(error)
            guard let committedID = (error as? ClipboardCommittedMutationError)?.restoredItemID else { return nil }
            restoredID = committedID
            cleanupPending = true
        }
        if pendingUndo?.token == pending.token { clearPendingUndo() }
        await refreshFromStore(preservingError: cleanupPending)
        return restoredID
    }

    private func storePendingUndo(item: ClipboardItem, imageData: Data?) {
        undoExpiryTask?.cancel()
        let token = UUID()
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        pendingUndo = PendingClipboardUndo(token: token, item: item, imageData: imageData, deadline: deadline)
        canUndoDelete = !undoInFlight
        undoExpiryTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self, self.pendingUndo?.token == token else { return }
            self.clearPendingUndo()
        }
    }

    private func clearPendingUndo() {
        undoGeneration &+= 1
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        pendingUndo = nil
        canUndoDelete = false
    }

    private enum HistoryClear { case unpinned, all, retry }

    func clearUnpinned() { scheduleHistoryClear(.unpinned) }

    func clearAll() { scheduleHistoryClear(.all) }

    private func scheduleHistoryClear(_ operation: HistoryClear) {
        clearPendingUndo()
        let previousClearTask = historyClearTask
        let inFlightIngestTask = ingestTask
        let limit = unpinnedRetentionLimit
        advanceHistoryClearBoundary()
        historyClearTask = Task { [weak self] in
            await previousClearTask?.value
            await inFlightIngestTask?.value
            guard let self else { return }
            let result = switch operation {
            case .unpinned: await operationCoordinator.clearUnpinned(limit: limit)
            case .all: await operationCoordinator.clearAll(limit: limit)
            case .retry: await operationCoordinator.retryFailedOperation(limit: limit)
            }
            applyMutationResult(result)
        }
    }

    func reload() {
        Task { [weak self] in
            await self?.refreshFromStore()
        }
    }

    func refreshFromStore(preservingError: Bool = false) async {
        guard storeOpened else { return }
        let loaded = await operationCoordinator.load(
            limit: unpinnedRetentionLimit, preservingErrorOnSuccess: preservingError
        )
        applyOperationState()
        if loaded { historyRevision &+= 1 }
    }

    private enum SearchError: Error { case storeUnavailable }

    func searchSummaries(query: String, category: ClipboardFilterCategory) async throws -> [ClipboardItem] {
        guard storeOpened else { throw SearchError.storeUnavailable }
        return try await store.searchSummaries(query: query, category: category)
    }

    func retryStoreOperation() {
        if storeOpened {
            if operationCoordinator.retryRequiresClearBoundary {
                scheduleHistoryClear(.retry)
                return
            }
            Task { [weak self] in
                guard let self else { return }
                let result = await operationCoordinator.retryFailedOperation(limit: unpinnedRetentionLimit)
                applyMutationResult(result)
            }
        } else {
            sync(prefs: currentPrefs, isBenchMode: false)
        }
    }

    func dismissStoreError() {
        operationCoordinator.dismissStoreError()
        applyOperationState()
    }

    private var unpinnedRetentionLimit: Int {
        max(0, currentPrefs.clipboardMaxItems)
    }

    private func applyOperationState() {
        let state = operationCoordinator.state
        items = state.items
        storeError = state.storeError
        hasVerifiedStoreContents = state.hasVerifiedStoreContents
        if hasVerifiedStoreContents || storeError != nil { isLoadingHistory = false }
    }

    private func recordWriteFailure(_ error: any Error) {
        if error is ClipboardCommittedMutationError {
            operationCoordinator.recordPendingBlobCleanup()
        } else {
            operationCoordinator.recordWriteFailure()
        }
        applyOperationState()
    }

    private func applyMutationResult(_ result: ClipboardHistoryOperationResult) {
        if result.mutationSucceeded { releasePreviewCaches() }
        applyOperationState()
        if result.mutationSucceeded || result.loadSucceeded {
            historyRevision &+= 1
        }
    }

    func imageData(filename: String) async -> Data? {
        await store.loadImageData(blobFilename: filename)
    }

    func loadFullText(for item: ClipboardItem) async -> String? {
        await fullItem(for: item).textContent
    }

    private func releasePreviewCaches() {
        previewGeneration &+= 1
        panelPayloadCache.removeAll()
        thumbnailCache.removeAll()
        previewCache.removeAll()
    }

    private func fullItem(for item: ClipboardItem) async -> ClipboardItem {
        let needsFullItem = item.isPayloadDeferred ||
            (item.hasRichFormatting && item.rtfData == nil && item.htmlData == nil)
        guard needsFullItem else { return item }
        if let cached = panelPayloadCache.get(item.id) { return cached }
        let generation = previewGeneration
        guard let fullItem = try? await store.loadFullItem(id: item.id) else { return item }
        if isPanelVisible, isMonitoring, generation == previewGeneration, !Task.isCancelled {
            panelPayloadCache.set(item.id, value: fullItem)
        }
        return fullItem
    }

    func thumbnail(for item: ClipboardItem, maxPixelSize: Int = 120) async -> NSImage? {
        guard let filename = item.imageBlobFilename else { return nil }
        let isLarge = maxPixelSize > 160
        let cache = isLarge ? previewCache : thumbnailCache
        if let cached = cache.get(filename) {
            return cached
        }
        let generation = previewGeneration
        guard isPanelVisible, isMonitoring, !Task.isCancelled,
              let data = await store.loadImageData(blobFilename: filename),
              generation == previewGeneration, !Task.isCancelled else { return nil }
        let cgImage = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        guard let cgImage, generation == previewGeneration, !Task.isCancelled else { return nil }
        let result = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.set(filename, value: result)
        return result
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        if !visible {
            clearPendingUndo()
            releasePreviewCaches()
        }
        guard isMonitoring else { return }
        operationCoordinator.setHistoryScope(visible ? .panel : .firstPage)
        applyOperationState()
        isLoadingHistory = visible && !hasVerifiedStoreContents && storeError == nil
        if visible, storeOpened { reload() }
        guard timer != nil else { return }
        if visible {
            checkPasteboard()
        }
        stopTimer()
        startTimer(preserveBaseline: true)
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func startTimer(preserveBaseline: Bool = false) {
        guard timer == nil, recording.canRecord, isMonitoring, !observers.isEmpty else { return }
        if !preserveBaseline {
            // Establish a fresh baseline without reading anything copied during the pause.
            lastChangeCount = pasteboard.changeCount
            let activeApp = NSWorkspace.shared.frontmostApplication
            previousActiveBundleID = activeApp?.bundleIdentifier
            previousActiveAppName = activeApp?.localizedName
        }
        let intervalMs = isPanelVisible ? 750 : 1800
        let leewayMs = isPanelVisible ? 200 : 450
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(leewayMs)
        )
        source.setEventHandler { [weak self] in
            self?.checkPasteboard()
        }
        timer = source
        source.resume()
    }

    /// Checks privacy markers before payload reads because concealed and transient providers may expose data lazily.
    private func checkPasteboard(fromAppActivation: Bool = false) {
        guard isMonitoring, recording.canRecord else { return }
        let changeCount = pasteboard.changeCount
        let changed = changeCount != lastChangeCount
        guard fromAppActivation || changed else { return }
        let app = NSWorkspace.shared.frontmostApplication
        defer {
            if fromAppActivation {
                previousActiveBundleID = app?.bundleIdentifier
                previousActiveAppName = app?.localizedName
            }
        }
        guard changed else { return }
        lastChangeCount = changeCount
        let ingestionGeneration = ingestionBoundary.generation
        let pasteboardTypes = pasteboard.types ?? []
        let types = Set(pasteboardTypes.map(\.rawValue))
        let excludedBundleIDs = Set(currentPrefs.clipboardExcludedBundleIDs)
        let sourceChanged = fromAppActivation && previousActiveBundleID != app?.bundleIdentifier
        let sourceBundleID = sourceChanged
            ? previousActiveBundleID ?? app?.bundleIdentifier
            : app?.bundleIdentifier
        let sourceAppName = sourceChanged
            ? previousActiveAppName ?? app?.localizedName
            : app?.localizedName
        let sources = fromAppActivation
            ? [previousActiveBundleID, app?.bundleIdentifier]
            : [app?.bundleIdentifier]
        guard !sources.contains(where: { source in
            ClipboardPrivacyPolicy.shouldIgnore(
                pasteboardTypes: types,
                sourceBundleID: source,
                excludedBundleIDs: excludedBundleIDs,
                ignoreConcealed: currentPrefs.clipboardIgnoreConcealed
            )
        }) else { return }

        guard let payload = readPayload(types: pasteboardTypes), pasteboard.changeCount == changeCount,
              isMonitoring, recording.canRecord, ingestionBoundary.accepts(ingestionGeneration) else { return }
        enqueue(ClipboardCapture(payload: payload, appName: sourceAppName, bundleID: sourceBundleID, generation: ingestionGeneration))
    }

    private func readPayload(types: [NSPasteboard.PasteboardType]) -> ClipboardCapture.Payload? {
        if types.contains(.fileURL), let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
           urls.contains(where: { $0.isFileURL && !$0.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return .files(urls)
        }

        if currentPrefs.clipboardStoreImages {
            let imageTypes: [(NSPasteboard.PasteboardType, Bool)] = [(.png, true), (.tiff, false)]
            for (type, isPNG) in imageTypes {
                guard let imageData = pasteboard.data(forType: type) else { continue }
                guard imageData.count <= ClipboardImageCaptureLimits.maximumRawInputBytes else { return nil }
                return .image(imageData, isPNG: isPNG)
            }
        }

        guard let text = pasteboard.string(forType: .string), text.utf8.count <= ClipboardCaptureLimits.maxTextBytes else { return nil }
        func richData(_ type: NSPasteboard.PasteboardType) -> Data? {
            guard let data = pasteboard.data(forType: type), data.count <= ClipboardCaptureLimits.maxRichRepresentationBytes else { return nil }
            return data
        }
        return .text(text, rtf: richData(.rtf), html: richData(.html))
    }

    private func enqueue(_ capture: ClipboardCapture) {
        // Polling and explicit copies share this gate before any text or rich data is queued.
        if currentPrefs.clipboardSkipSensitivePatterns, case let .text(text, _, _) = capture.payload,
           ClipboardSensitivePatternDetector.looksSensitive(text) { return }
        // Keep the newest eight waiting copies, with at most one raw image among them.
        if capture.payload.isImage { pendingCaptures.removeAll { $0.payload.isImage } }
        if pendingCaptures.count >= 8 { pendingCaptures.removeFirst() }
        pendingCaptures.append(capture)
        startNextCaptureIfNeeded()
    }

    private func startNextCaptureIfNeeded() {
        guard ingestTask == nil, !pendingCaptures.isEmpty else { return }
        let capture = pendingCaptures.removeFirst()
        // A later clear waits for this worker, so only wait for clears already requested.
        let previousClear = historyClearTask
        ingestTask = Task.detached(priority: .utility) { [weak self] in
            let result = autoreleasepool { Self.prepareCapture(capture) }
            await previousClear?.value
            await self?.finishCapture(result, generation: capture.generation)
        }
    }

    private func finishCapture(_ result: (ClipboardItem, Data?)?, generation: UInt64) async {
        defer {
            ingestTask = nil
            startNextCaptureIfNeeded()
        }
        guard !Task.isCancelled, isMonitoring, ingestionBoundary.accepts(generation), let (item, data) = result else { return }
        do {
            try await store.upsertCapture(item, imageData: data, limit: unpinnedRetentionLimit)
            guard !Task.isCancelled, isMonitoring, ingestionBoundary.accepts(generation) else { return }
            await refreshFromStore()
        } catch {
            guard !Task.isCancelled, isMonitoring, ingestionBoundary.accepts(generation) else { return }
            recordWriteFailure(error)
            if error is ClipboardCommittedMutationError { await refreshFromStore(preservingError: true) }
        }
    }

    private nonisolated static func prepareCapture(_ capture: ClipboardCapture) -> (ClipboardItem, Data?)? {
        guard !Task.isCancelled else { return nil }
        let name = capture.appName, bundle = capture.bundleID, date = capture.capturedAt
        switch capture.payload {
        case let .text(text, rtf, html):
            return ClipboardItem.makeText(text, sourceAppName: name, sourceAppBundleID: bundle, now: date, rtfData: rtf, htmlData: html).map { ($0, nil) }
        case let .files(urls):
            var paths: [String] = []
            paths.reserveCapacity(urls.count)
            for url in urls {
                guard !Task.isCancelled else { return nil }
                if url.isFileURL { paths.append(url.path) }
            }
            guard !Task.isCancelled else { return nil }
            return ClipboardItem.makeFiles(paths, sourceAppName: name, sourceAppBundleID: bundle, now: date).map { ($0, nil) }
        case let .image(data, isPNG):
            guard let prepared = prepareImagePayload(data, isPNG: isPNG), !Task.isCancelled else { return nil }
            return ClipboardItem.makeImage(
                pngOrCompressedData: prepared.data, width: prepared.width, height: prepared.height,
                blobExtension: prepared.ext, sourceAppName: name, sourceAppBundleID: bundle, now: date
            ).map { ($0, prepared.data) }
        }
    }

    private func advanceHistoryClearBoundary() {
        invalidateCaptures()
        lastChangeCount = pasteboard.changeCount
    }

    private func invalidateCaptures() {
        ingestionBoundary.advance()
        pendingCaptures.removeAll()
        // Keep the slot until the current synchronous preparation or store call returns.
        ingestTask?.cancel()
    }

    private nonisolated static func prepareImagePayload(
        _ data: Data,
        isPNG: Bool
    ) -> (data: Data, width: Int, height: Int, ext: String)? {
        guard !Task.isCancelled, data.count <= ClipboardImageCaptureLimits.maximumRawInputBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              width <= ClipboardImageCaptureLimits.maximumPixels / height, !Task.isCancelled else {
            return nil
        }
        if isPNG, data.count <= ClipboardCaptureLimits.maxImageBytes {
            return (data, width, height, "png")
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: ClipboardImageCaptureLimits.thumbnailMaximumSide
            ] as CFDictionary
        ) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        if let png = ScreenshotImageEncoder.encode(image, type: UTType.png.identifier as CFString),
           png.count <= ClipboardCaptureLimits.maxImageBytes {
            return (png, image.width, image.height, "png")
        }
        for maximumSide in [2048, 1600, 1200, 800] {
            guard !Task.isCancelled else { return nil }
            let scale = min(1, CGFloat(maximumSide) / CGFloat(max(image.width, image.height)))
            let width = max(1, Int(CGFloat(image.width) * scale))
            let height = max(1, Int(CGFloat(image.height) * scale))
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: nil,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                continue
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard !Task.isCancelled else { return nil }
            guard let scaled = context.makeImage() else { continue }
            for quality in [0.82, 0.68, 0.54, 0.4] {
                guard !Task.isCancelled else { return nil }
                if let jpeg = ScreenshotImageEncoder.encode(
                    scaled, type: UTType.jpeg.identifier as CFString, quality: quality
                ),
                   jpeg.count <= ClipboardCaptureLimits.maxImageBytes {
                    return (jpeg, width, height, "jpg")
                }
            }
        }
        return nil
    }

    private func installObservers() {
        let center = NSWorkspace.shared.notificationCenter
        addObserver(center, NSWorkspace.didActivateApplicationNotification) {
            $0.checkPasteboard(fromAppActivation: true)
        }
        addObserver(center, NSWorkspace.willSleepNotification) { $0.updateRecording(.sleep) }
        addObserver(center, NSWorkspace.didWakeNotification) { $0.updateRecording(.wake) }
        addObserver(center, NSWorkspace.screensDidSleepNotification) { $0.updateRecording(.displaySleep) }
        addObserver(center, NSWorkspace.screensDidWakeNotification) { $0.updateRecording(.displayWake) }
        let distributed = DistributedNotificationCenter.default()
        addObserver(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.updateRecording(.lock) }
        addObserver(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.updateRecording(.unlock) }
    }

    private func addObserver(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        action: @escaping @MainActor (ClipboardMonitor) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self {
                    action(self)
                }
            }
        }
        observers.append((center, token))
    }

    func updateRecording(_ event: ClipboardRecordingState.Event) {
        guard isMonitoring else { return }
        recording.handle(event)
        resumeTask?.cancel()
        resumeTask = nil
        if recording.canRecord {
            startTimer()
            return
        }
        stopTimer()
        if case .until(let deadline) = recording.manualPause {
            resumeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                self?.updateRecording(.resume)
            }
        }
    }
}
