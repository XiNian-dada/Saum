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

@MainActor
@Observable
final class ClipboardMonitor {
    private(set) var items: [ClipboardItem] = []
    private(set) var storeError: ClipboardStoreFailure?
    private(set) var hasVerifiedStoreContents = false
    private(set) var isMonitoring = false
    private(set) var diskUsageBytes: Int64 = 0

    private var currentPrefs = UserPreferences()
    private let store: ClipboardHistoryStore
    private let operationCoordinator: ClipboardOperationCoordinator
    private let thumbnailCache = LRUCache<String, NSImage>(capacity: 24)
    private let previewCache = LRUCache<String, NSImage>(capacity: 6)
    private let panelPayloadCache = LRUCache<UUID, ClipboardItem>(capacity: 16)
    private var timer: DispatchSourceTimer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var startTask: Task<Void, Never>?
    private var ingestTask: Task<Void, Never>?
    private var monitorGeneration: UInt64 = 0
    private var storeOpened = false
    private var lastChangeCount = 0
    private let pasteboard: NSPasteboard
    private(set) var recording = ClipboardRecordingState()
    private var resumeTask: Task<Void, Never>?
    private var previousActiveBundleID: String?
    private var previousActiveAppName: String?
    private var isPanelVisible = false

    init(store: ClipboardHistoryStore = ClipboardHistoryStore(), pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        self.store = store
        operationCoordinator = ClipboardOperationCoordinator(store: store)
    }

    func sync(prefs: UserPreferences, isBenchMode: Bool) {
        let previousMaxItems = currentPrefs.clipboardMaxItems
        currentPrefs = prefs
        guard prefs.clipboardHistoryEnabled, !isBenchMode else {
            stop()
            releaseThumbnailCache()
            releasePanelPayloadCache()
            return
        }
        guard !isMonitoring else {
            if prefs.clipboardMaxItems < previousMaxItems, storeOpened {
                Task { [weak self] in
                    guard let self else { return }
                    try? await store.pruneToLimits(maxUnpinnedCount: prefs.clipboardMaxItems)
                    await refreshFromStore()
                }
            } else {
                reload()
            }
            return
        }
        isMonitoring = true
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
                operationCoordinator.recordLoadFailure()
                applyOperationState()
                if self.monitorGeneration == generation {
                    stop()
                }
            }
        }
    }

    func stop() {
        monitorGeneration &+= 1
        startTask?.cancel()
        startTask = nil
        timer?.cancel()
        timer = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        ingestTask?.cancel()
        ingestTask = nil
        resumeTask?.cancel()
        resumeTask = nil
        recording = ClipboardRecordingState()
        isMonitoring = false
        releasePanelPayloadCache()
    }

    func recordExternalCopy(
        text: String,
        sourceAppName: String? = "Saum",
        sourceBundleID: String? = Bundle.main.bundleIdentifier
    ) {
        guard isMonitoring, recording.canRecord,
              let item = ClipboardItem.makeText(
                  text,
                  sourceAppName: sourceAppName,
                  sourceAppBundleID: sourceBundleID
              ) else {
            return
        }
        persist(item, imageData: nil)
    }

    func copyItem(_ item: ClipboardItem, plainTextOnly: Bool = false) async -> Bool {
        let item = await fullItem(for: item)
        if let text = item.textContent {
            let representation = NSPasteboardItem()
            guard representation.setString(text, forType: .string) else { return false }
            let rich = item.richRepresentations(plainTextOnly: plainTextOnly)
            if let rtf = rich.rtf, !representation.setData(rtf, forType: .rtf) { return false }
            if let html = rich.html, !representation.setData(html, forType: .html) { return false }
            pasteboard.clearContents()
            guard pasteboard.writeObjects([representation]) else { return false }
        } else if !plainTextOnly, !item.filePaths.isEmpty {
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            pasteboard.clearContents()
            guard pasteboard.writeObjects(urls) else { return false }
        } else if !plainTextOnly,
                  let filename = item.imageBlobFilename,
                  let data = await store.loadImageData(blobFilename: filename) {
            let lower = filename.lowercased()
            let pasteboardType: NSPasteboard.PasteboardType = (lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg"))
                ? NSPasteboard.PasteboardType("public.jpeg")
                : .png
            pasteboard.clearContents()
            guard pasteboard.setData(data, forType: pasteboardType) else { return false }
        } else {
            return false
        }
        if !plainTextOnly {
            pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(ClipboardPrivacyPolicy.internalMarkerType))
        }
        lastChangeCount = pasteboard.changeCount
        let itemID = item.id
        Task { [weak self] in
            guard let self else { return }
            try? await self.store.touchUsed(id: itemID, at: Date())
            await self.refreshFromStore()
        }
        return true
    }

    func togglePin(id: UUID) {
        Task { [weak self] in
            guard let self else { return }
            _ = try? await store.togglePin(id: id)
            await refreshFromStore()
        }
    }

    func delete(id: UUID, undoManager: UndoManager?) {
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
            let result = await operationCoordinator.delete(id: id, limit: fetchLimit)
            applyOperationState()
            if result.loadSucceeded { diskUsageBytes = await store.diskUsageBytes() }
            if result.mutationSucceeded, let item,
               item.imageBlobFilename == nil || imageData != nil {
                undoManager?.registerUndo(withTarget: self) { monitor in monitor.restoreDeletedItem(item, imageData: imageData) }
            }
        }
    }

    private func restoreDeletedItem(_ item: ClipboardItem, imageData: Data?) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let stored = try await store.upsert(item, imageData: imageData, maxUnpinnedCount: currentPrefs.clipboardMaxItems)
                if stored.lightweightSummary().isPayloadDeferred || stored.hasRichFormatting {
                    panelPayloadCache.set(stored.id, value: stored)
                }
                await refreshFromStore()
            } catch {
                return
            }
        }
    }

    func clearUnpinned() {
        Task { [weak self] in
            guard let self else { return }
            let result = await operationCoordinator.clearUnpinned(limit: fetchLimit)
            if result.mutationSucceeded { releaseThumbnailCache() }
            applyOperationState()
            if result.loadSucceeded { diskUsageBytes = await store.diskUsageBytes() }
        }
    }

    func clearAll() {
        Task { [weak self] in
            guard let self else { return }
            let result = await operationCoordinator.clearAll(limit: fetchLimit)
            if result.mutationSucceeded { releaseThumbnailCache() }
            applyOperationState()
            if result.loadSucceeded { diskUsageBytes = await store.diskUsageBytes() }
        }
    }

    func reload() {
        Task { [weak self] in
            await self?.refreshFromStore()
        }
    }

    func refreshFromStore() async {
        guard storeOpened else { return }
        let succeeded = await operationCoordinator.load(limit: fetchLimit)
        applyOperationState()
        if succeeded { diskUsageBytes = await store.diskUsageBytes() }
    }

    func retryStoreOperation() {
        if storeOpened {
            Task { [weak self] in
                guard let self else { return }
                let result = await operationCoordinator.retryFailedOperation(limit: fetchLimit)
                if result.mutationSucceeded { releaseThumbnailCache() }
                applyOperationState()
                if result.loadSucceeded { diskUsageBytes = await store.diskUsageBytes() }
            }
        } else {
            sync(prefs: currentPrefs, isBenchMode: false)
        }
    }

    func dismissStoreError() {
        operationCoordinator.dismissStoreError()
        applyOperationState()
    }

    private var fetchLimit: Int {
        max(500, currentPrefs.clipboardMaxItems + 200)
    }

    private func applyOperationState() {
        let state = operationCoordinator.state
        items = state.items
        storeError = state.storeError
        hasVerifiedStoreContents = state.hasVerifiedStoreContents
    }

    func imageData(filename: String) async -> Data? {
        await store.loadImageData(blobFilename: filename)
    }

    func loadFullText(for item: ClipboardItem) async -> String? {
        await fullItem(for: item).textContent
    }

    func releasePanelPayloadCache() {
        panelPayloadCache.removeAll()
    }

    private func fullItem(for item: ClipboardItem) async -> ClipboardItem {
        let needsFullItem = item.isPayloadDeferred ||
            (item.hasRichFormatting && item.rtfData == nil && item.htmlData == nil)
        guard needsFullItem else { return item }
        if let cached = panelPayloadCache.get(item.id) { return cached }
        guard let fullItem = try? await store.loadFullItem(id: item.id) else { return item }
        panelPayloadCache.set(item.id, value: fullItem)
        return fullItem
    }

    func thumbnail(for item: ClipboardItem, maxPixelSize: Int = 120) async -> NSImage? {
        guard let filename = item.imageBlobFilename else { return nil }
        let isLarge = maxPixelSize > 160
        let cache = isLarge ? previewCache : thumbnailCache
        if let cached = cache.get(filename) {
            return cached
        }
        guard let data = await store.loadImageData(blobFilename: filename) else { return nil }
        let cgImage = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        guard let cgImage else { return nil }
        let result = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.set(filename, value: result)
        return result
    }

    func releaseThumbnailCache() {
        thumbnailCache.removeAll()
        previewCache.removeAll()
    }

    private func persist(_ item: ClipboardItem, imageData: Data?) {
        ingestTask?.cancel()
        ingestTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stored = try await store.upsert(
                    item,
                    imageData: imageData,
                    maxUnpinnedCount: currentPrefs.clipboardMaxItems,
                    maxImageDiskBytes: ClipboardCaptureLimits.maxTotalImageDiskBytes
                )
                if stored.lightweightSummary().isPayloadDeferred || stored.hasRichFormatting {
                    panelPayloadCache.set(stored.id, value: stored)
                }
                await refreshFromStore()
            } catch {
                // Ignore transient store errors without disrupting foreground work.
            }
        }
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        guard timer != nil else { return }
        if visible {
            checkPasteboard()
        }
        timer?.cancel()
        timer = nil
        startTimer(preserveBaseline: true)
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

    private func checkPasteboard(fromAppActivation: Bool = false) {
        guard isMonitoring, recording.canRecord else { return }
        let changed = pasteboard.changeCount != lastChangeCount
        guard fromAppActivation || changed else { return }
        let app = NSWorkspace.shared.frontmostApplication
        defer {
            if fromAppActivation {
                previousActiveBundleID = app?.bundleIdentifier
                previousActiveAppName = app?.localizedName
            }
        }
        guard changed else { return }
        lastChangeCount = pasteboard.changeCount
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        let excludedBundleIDs = Set(currentPrefs.clipboardExcludedBundleIDs)
        let sourceBundleID = fromAppActivation && previousActiveBundleID != app?.bundleIdentifier
            ? previousActiveBundleID ?? app?.bundleIdentifier
            : app?.bundleIdentifier
        let sourceAppName = fromAppActivation && previousActiveBundleID != app?.bundleIdentifier
            ? previousActiveAppName ?? app?.localizedName
            : app?.localizedName
        let ignorePreviousApp = fromAppActivation && ClipboardPrivacyPolicy.shouldIgnore(
            pasteboardTypes: types,
            sourceBundleID: previousActiveBundleID,
            excludedBundleIDs: excludedBundleIDs,
            ignoreConcealed: currentPrefs.clipboardIgnoreConcealed
        )
        let ignoreCurrentApp = ClipboardPrivacyPolicy.shouldIgnore(
            pasteboardTypes: types,
            sourceBundleID: app?.bundleIdentifier,
            excludedBundleIDs: excludedBundleIDs,
            ignoreConcealed: currentPrefs.clipboardIgnoreConcealed
        )
        guard !ignorePreviousApp, !ignoreCurrentApp else {
            return
        }

        if pasteboard.types?.contains(.fileURL) == true,
           let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] {
            let paths = urls.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty,
               let item = ClipboardItem.makeFiles(
                   paths,
                   sourceAppName: sourceAppName,
                   sourceAppBundleID: sourceBundleID
               ) {
                persist(item, imageData: nil)
                return
            }
        }

        if currentPrefs.clipboardStoreImages {
            if let png = pasteboard.data(forType: .png) {
                guard png.count <= ClipboardImageCaptureLimits.maximumRawInputBytes else { return }
                captureImage(png, isPNG: true, appName: sourceAppName, bundleID: sourceBundleID)
                return
            }
            if let tiff = pasteboard.data(forType: .tiff) {
                guard tiff.count <= ClipboardImageCaptureLimits.maximumRawInputBytes else { return }
                captureImage(tiff, isPNG: false, appName: sourceAppName, bundleID: sourceBundleID)
                return
            }
        }

        if let text = pasteboard.string(forType: .string),
           text.utf8.count <= ClipboardCaptureLimits.maxTextBytes,
           let item = ClipboardItem.makeText(
               text,
               sourceAppName: sourceAppName,
               sourceAppBundleID: sourceBundleID,
               rtfData: pasteboard.data(forType: .rtf),
               htmlData: pasteboard.data(forType: .html)
           ) {
            persist(item, imageData: nil)
        }
    }

    private func captureImage(_ data: Data, isPNG: Bool, appName: String?, bundleID: String?) {
        Task.detached(priority: .utility) { [weak self] in
            guard let prepared = Self.prepareImagePayload(data, isPNG: isPNG),
                  let item = ClipboardItem.makeImage(
                      pngOrCompressedData: prepared.data,
                      width: prepared.width,
                      height: prepared.height,
                      blobExtension: prepared.ext,
                      sourceAppName: appName,
                      sourceAppBundleID: bundleID
                  ) else {
                return
            }
            await MainActor.run {
                guard let self, self.isMonitoring else { return }
                self.persist(item, imageData: prepared.data)
            }
        }
    }

    private nonisolated static func prepareImagePayload(
        _ data: Data,
        isPNG: Bool
    ) -> (data: Data, width: Int, height: Int, ext: String)? {
        guard data.count <= ClipboardImageCaptureLimits.maximumRawInputBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              width <= ClipboardImageCaptureLimits.maximumPixels / height else {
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
        if let png = encodeImage(image, utType: UTType.png.identifier, quality: nil),
           png.count <= ClipboardCaptureLimits.maxImageBytes {
            return (png, image.width, image.height, "png")
        }
        for maximumSide in [2048, 1600, 1200, 800] {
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
            guard let scaled = context.makeImage() else { continue }
            for quality in [0.82, 0.68, 0.54, 0.4] {
                if let jpeg = encodeImage(scaled, utType: UTType.jpeg.identifier, quality: quality),
                   jpeg.count <= ClipboardCaptureLimits.maxImageBytes {
                    return (jpeg, width, height, "jpg")
                }
            }
        }
        return nil
    }

    private nonisolated static func encodeImage(
        _ image: CGImage,
        utType: String,
        quality: Double?
    ) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, utType as CFString, 1, nil) else {
            return nil
        }
        let options: CFDictionary? = quality.map {
            [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary
        }
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? (output as Data) : nil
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
        timer?.cancel()
        timer = nil
        if case .until(let deadline) = recording.manualPause {
            resumeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                self?.updateRecording(.resume)
            }
        }
    }
}
