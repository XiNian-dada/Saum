import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ImageIO
import os
import SaumCore
import SwiftUI
import UniformTypeIdentifiers

struct ClipboardPreparedPayload: Sendable {
    enum Content: Sendable {
        case text(String, rtf: Data?, html: Data?)
        case files([URL])
        case image(Data, type: String)
    }

    let itemID: UUID
    let content: Content
    let includeInternalMarker: Bool

    static func nonImage(for item: ClipboardItem, plainTextOnly: Bool) -> Self? {
        if let text = item.textContent {
            let rich = item.richRepresentations(plainTextOnly: plainTextOnly)
            return Self(itemID: item.id, content: .text(text, rtf: rich.rtf, html: rich.html), includeInternalMarker: !plainTextOnly)
        }
        guard !plainTextOnly, !item.filePaths.isEmpty else { return nil }
        let paths = item.filePaths.map { URL(fileURLWithPath: $0) }
        return Self(itemID: item.id, content: .files(paths), includeInternalMarker: true)
    }

    @MainActor
    func write(to pasteboard: NSPasteboard) -> Bool {
        let didWrite: Bool
        switch content {
        case let .text(text, rtf, html):
            let representation = NSPasteboardItem()
            guard representation.setString(text, forType: .string) else { return false }
            if let rtf, !representation.setData(rtf, forType: .rtf) { return false }
            if let html, !representation.setData(html, forType: .html) { return false }
            didWrite = ScreenshotHUDChrome.writeToPasteboard([representation], on: pasteboard)
        case let .files(paths):
            didWrite = ScreenshotHUDChrome.writeToPasteboard(paths.map { $0 as NSURL }, on: pasteboard)
        case let .image(data, type):
            didWrite = ScreenshotHUDChrome.writeDataToPasteboard(
                data, type: NSPasteboard.PasteboardType(type), on: pasteboard
            )
        }
        guard didWrite else { return false }
        if includeInternalMarker {
            pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(ClipboardPrivacyPolicy.internalMarkerType))
        }
        return true
    }
}

/// Owns the nonactivating panel and restores the captured front app before optional paste-key synthesis.
/// Troubleshooting: paste is suppressed if copy fails, focus does not return, permissions are absent, or a new presentation starts.
@MainActor
final class ClipboardPanelController: NSObject, NSWindowDelegate {
    var onSendToDropShelf: (([URL]) -> Void)?
    var onEnableClipboard: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onClose: (() -> Void)?

    private let monitor: ClipboardMonitor
    private let appState: AppState
    private var panel: ClipboardFloatingPanel?
    private var previousApp: NSRunningApplication?
    private var activeSelectionToken: UUID?
    private var presentationGeneration: UInt64 = 0
    private struct PendingPresentation {
        let generation: UInt64
        let fallbackAnchor: ClipboardPanelAnchor
        let fallbackPoint: CGPoint
    }
    private var pendingPresentation: PendingPresentation?
    private var anchorTask: Task<Void, Never>?
    private var anchorFallbackTask: Task<Void, Never>?

    init(monitor: ClipboardMonitor, appState: AppState) {
        self.monitor = monitor
        self.appState = appState
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible || pendingPresentation != nil {
            close()
        } else {
            show()
        }
    }

    func show() {
        presentationGeneration &+= 1
        let generation = presentationGeneration
        cancelPendingPresentation()
        activeSelectionToken = nil
        let frontmost = NSWorkspace.shared.frontmostApplication
        let isSelfFrontmost = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let frontmostPID = isSelfFrontmost ? nil : frontmost?.processIdentifier
        previousApp = frontmost
        if isSelfFrontmost {
            previousApp = nil
        }
        monitor.setPanelVisible(true)
        let geometry = ClipboardCaretLocator.captureGeometry()
        let deadline = DispatchTime.now().uptimeNanoseconds + 8_000_000
        pendingPresentation = PendingPresentation(
            generation: generation,
            fallbackAnchor: geometry.fallbackAnchor,
            fallbackPoint: geometry.pointer
        )
        let target = panel ?? makePanel()
        panel = target
        let panelSize = ClipboardPanelMetrics.panelSize
        let hostingController = NSHostingController(
            rootView: ClipboardPanelView(
                monitor: monitor,
                appState: appState,
                onSelect: { [weak self] item, plain in self?.selectItem(item, plainTextOnly: plain) },
                onCopyOnly: { [weak self] item in self?.selectItem(item, plainTextOnly: false, copyOnly: true) },
                onSendToDropShelf: { [weak self] item in self?.sendToDropShelf(item) },
                onEnable: { [weak self] in self?.onEnableClipboard?() },
                onSettings: { [weak self] in self?.onOpenSettings?() },
                onClose: { [weak self] in self?.close() }
            )
        )
        hostingController.sizingOptions = []
        target.contentViewController = hostingController
        target.setContentSize(panelSize)
        target.alphaValue = 0

        anchorFallbackTask = Task { [weak self] in
            let now = DispatchTime.now().uptimeNanoseconds
            if deadline > now { try? await Task.sleep(nanoseconds: deadline - now) }
            guard !Task.isCancelled, let self else { return }
            self.presentIfCurrent(anchor: geometry.fallbackAnchor, generation: generation)
        }
        let request = ClipboardCaretLocator.beginRequest()
        anchorTask = Task { [weak self] in
            let anchor = await ClipboardCaretLocator.resolveTextAnchor(
                frontmostPID: frontmostPID, geometry: geometry, deadline: deadline, request: request
            )
            guard !Task.isCancelled, let self else { return }
            self.presentIfCurrent(anchor: anchor ?? geometry.fallbackAnchor, generation: generation)
        }
    }

    func close() {
        presentationGeneration &+= 1
        cancelPendingPresentation()
        activeSelectionToken = nil
        monitor.setPanelVisible(false)
        guard let panel, panel.isVisible || panel.contentViewController != nil else { return }
        panel.orderOut(nil)
        panel.contentViewController = nil
        previousApp = nil
        onClose?()
    }

    private func cancelPendingPresentation() {
        anchorTask?.cancel()
        anchorTask = nil
        anchorFallbackTask?.cancel()
        anchorFallbackTask = nil
        pendingPresentation = nil
    }

    private func presentIfCurrent(anchor: ClipboardPanelAnchor, generation: UInt64) {
        guard generation == presentationGeneration,
              let pending = pendingPresentation, pending.generation == generation,
              let target = panel else { return }
        cancelPendingPresentation()

        let panelSize = ClipboardPanelMetrics.panelSize
        let screen = Self.targetScreen(for: anchor, fallbackPoint: pending.fallbackPoint)
        let placement = screen.map {
            ClipboardPanelPlacement.placement(panelSize: panelSize, anchor: anchor, visibleFrame: $0.visibleFrame)
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let placement {
            if reduceMotion {
                target.setFrameOrigin(placement.origin)
            } else {
                let offsetY: CGFloat = placement.placedBelowAnchor ? 6 : -6
                target.setFrameOrigin(CGPoint(x: placement.origin.x, y: placement.origin.y + offsetY))
            }
        }
        target.alphaValue = reduceMotion ? 1 : 0
        target.orderFrontRegardless()
        target.makeKeyAndOrderFront(nil)
        guard !reduceMotion else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            target.animator().alphaValue = 1
            if let placement { target.animator().setFrameOrigin(placement.origin) }
        }
    }

    func releaseIdlePanel() {
        guard let panel, !panel.isVisible, panel.contentViewController == nil else { return }
        panel.delegate = nil
        self.panel = nil
    }

    func tearDown() {
        close()
        panel?.delegate = nil
        panel = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel, panel.isVisible, panel.attachedSheet == nil else { return }
        close()
    }

    /// Restores the originating app and waits for key focus before synthesizing its paste shortcut.
    func selectItem(_ item: ClipboardItem, plainTextOnly: Bool, copyOnly: Bool = false) {
        guard activeSelectionToken == nil else { return }
        let token = UUID()
        activeSelectionToken = token
        let generation = presentationGeneration
        let targetApp = previousApp
        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.activeSelectionToken == token {
                    self.activeSelectionToken = nil
                }
            }
            guard let payload = await monitor.prepareCopy(item, plainTextOnly: plainTextOnly),
                  !Task.isCancelled, generation == presentationGeneration, activeSelectionToken == token,
                  isVisible, let pasteboardChangeCount = monitor.writePreparedCopy(payload) else { return }
            close()
            guard !copyOnly, let targetApp else { return }
            await paste(in: targetApp, changeCount: pasteboardChangeCount, generation: presentationGeneration)
        }
    }

    private func paste(in targetApp: NSRunningApplication, changeCount: Int, generation: UInt64) async {
        func canContinue() -> Bool {
            !Task.isCancelled && generation == presentationGeneration && !isVisible && appState.prefs.clipboardAutoPaste
                && Self.canSynthesizePaste && NSPasteboard.general.changeCount == changeCount && !targetApp.isTerminated
        }
        guard canContinue() else { return }
        do {
            if !targetApp.isActive {
                targetApp.activate()
                for _ in 0..<12 where !targetApp.isActive {
                    try await Task.sleep(for: .milliseconds(15))
                    guard canContinue() else { return }
                }
            }
            guard targetApp.isActive else { return }
            // Let the prior key window and the physical Return key settle after orderOut.
            try await Task.sleep(for: .milliseconds(90))
        } catch {
            return
        }
        guard canContinue(), targetApp.isActive,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApp.processIdentifier else { return }
        await Self.postPasteKeystroke()
    }

    static var canSynthesizePaste: Bool {
        AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    private static func postPasteKeystroke() async {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgSessionEventTap)
        try? await Task.sleep(for: .milliseconds(15))
        up?.post(tap: .cgSessionEventTap)
    }

    func sendToDropShelf(_ item: ClipboardItem) {
        if item.kind == .file {
            let urls = item.filePaths
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty {
                onSendToDropShelf?(urls)
                close()
            }
            return
        }
        guard item.kind == .image, let filename = item.imageBlobFilename else { return }
        let generation = presentationGeneration
        Task { [weak self] in
            guard let self, let data = await monitor.imageData(filename: filename) else { return }
            let exportedURL = await Task.detached(priority: .userInitiated) {
                try? await ClipboardTemporaryExport.shared.stagePNG(data, sourceFilename: filename)
            }.value
            guard let exportedURL, generation == self.presentationGeneration else { return }
            self.onSendToDropShelf?([exportedURL])
            self.close()
        }
    }

    private static func targetScreen(for anchor: ClipboardPanelAnchor, fallbackPoint: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if anchor.kind != .screenFallback {
            let center = CGPoint(x: anchor.rect.midX, y: anchor.rect.midY)
            if let matched = screens.first(where: { $0.frame.contains(center) })
                ?? screens.first(where: { $0.frame.intersects(anchor.rect) }) {
                return matched
            }
        }
        return screens.first(where: { $0.frame.contains(fallbackPoint) }) ?? NSScreen.main ?? screens.first
    }

    private func makePanel() -> ClipboardFloatingPanel {
        // It accepts keyboard focus without activating Saum. Selection later restores the originating app.
        let result = ClipboardFloatingPanel(
            contentRect: CGRect(origin: .zero, size: ClipboardPanelMetrics.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        result.isFloatingPanel = true
        result.becomesKeyOnlyIfNeeded = false
        result.level = .floating
        result.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        result.backgroundColor = .clear
        result.isOpaque = false
        result.hasShadow = true
        result.hidesOnDeactivate = false
        result.delegate = self
        return result
    }
}

actor ClipboardTemporaryExport {
    static let shared = ClipboardTemporaryExport()

    func stage(_ data: Data, extension suffix: String) throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("SaumClipboardExport", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               modified < Date().addingTimeInterval(-86_400) {
                try? manager.removeItem(at: file)
            }
        }
        let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
        guard manager.createFile(atPath: destination.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return destination
    }

    func stagePNG(_ data: Data, sourceFilename: String) throws -> URL {
        let pngData: Data
        if sourceFilename.lowercased().hasSuffix(".png") {
            pngData = data
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard let encoded = ScreenshotImageEncoder.encode(image, type: UTType.png.identifier as CFString) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            pngData = encoded
        }
        return try stage(pngData, extension: "png")
    }
}

private final class ClipboardFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct ClipboardAnchorGeometry: Sendable {
    let screenFrames: [CGRect]
    let primaryScreenMaxY: CGFloat
    let pointer: CGPoint
    let fallbackAnchor: ClipboardPanelAnchor
}

private enum ClipboardCaretLocator {
    private static let textInputRoles: Set<String> = [
        "AXTextField", "AXSearchField", "AXComboBox", "AXTextArea"
    ]
    private static let queue = DispatchQueue(label: "com.saum.clipboard.anchor", qos: .userInteractive)
    private static let latestRequest = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    static func beginRequest() -> UUID {
        let request = UUID()
        latestRequest.withLock { $0 = request }
        return request
    }

    @MainActor
    static func captureGeometry() -> ClipboardAnchorGeometry {
        let screens = NSScreen.screens
        let frames = screens.map(\.frame)
        let pointer = NSEvent.mouseLocation
        let primaryMaxY = (screens.first(where: { $0.frame.origin == .zero }) ?? screens.first)?.frame.maxY ?? 0
        return ClipboardAnchorGeometry(
            screenFrames: frames,
            primaryScreenMaxY: primaryMaxY,
            pointer: pointer,
            fallbackAnchor: fallbackAnchor(screenFrames: frames, pointer: pointer)
        )
    }

    static func fallbackAnchor(screenFrames: [CGRect], pointer: CGPoint) -> ClipboardPanelAnchor {
        guard screenFrames.contains(where: { $0.contains(pointer) }) else {
            return ClipboardPanelAnchor(rect: .zero, kind: .screenFallback)
        }
        return ClipboardPanelAnchor(
            rect: CGRect(x: pointer.x, y: pointer.y - 16, width: 1, height: 20),
            kind: .mousePointer
        )
    }

    static func resolveTextAnchor(
        frontmostPID: pid_t?, geometry: ClipboardAnchorGeometry, deadline: UInt64, request: UUID
    ) async -> ClipboardPanelAnchor? {
        guard !Task.isCancelled, let frontmostPID, frontmostPID > 0 else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard isCurrent(request, deadline: deadline), AXIsProcessTrusted(), isCurrent(request, deadline: deadline) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: resolveTextAnchorOnQueue(
                        frontmostPID: frontmostPID, geometry: geometry, deadline: deadline
                    ))
                }
            }
        } onCancel: {
            latestRequest.withLock {
                if $0 == request { $0 = nil }
            }
        }
    }

    private static func isCurrent(_ request: UUID, deadline: UInt64) -> Bool {
        DispatchTime.now().uptimeNanoseconds < deadline && latestRequest.withLock { $0 == request }
    }

    private static func resolveTextAnchorOnQueue(
        frontmostPID: pid_t, geometry: ClipboardAnchorGeometry, deadline: UInt64
    ) -> ClipboardPanelAnchor? {
        let application = AXUIElementCreateApplication(frontmostPID)
        guard let focused = elementAttribute(application, kAXFocusedUIElementAttribute as CFString, deadline: deadline) else {
            return nil
        }
        if let axRect = boundsFromSelectedTextRange(in: focused, deadline: deadline),
           let caret = usableCaretRect(axRect, geometry: geometry) {
            return ClipboardPanelAnchor(rect: caret, kind: .textCaret)
        }
        if let axRect = boundsFromSelectedTextMarkerRange(in: focused, deadline: deadline),
           let caret = usableCaretRect(axRect, geometry: geometry) {
            return ClipboardPanelAnchor(rect: caret, kind: .textCaret)
        }
        guard let role = stringAttribute(focused, kAXRoleAttribute as CFString, deadline: deadline),
              textInputRoles.contains(role),
              let axFrame = frame(of: focused, deadline: deadline) else { return nil }
        let appKitFrame = ClipboardPanelPlacement.appKitRect(
            fromAccessibilityRect: axFrame, primaryScreenMaxY: geometry.primaryScreenMaxY
        )
        guard ClipboardPanelPlacement.isUsableFocusedInputRect(appKitFrame, screenFrames: geometry.screenFrames) else {
            return nil
        }
        return ClipboardPanelAnchor(rect: appKitFrame, kind: .focusedInput)
    }

    private static func remainingTimeout(until deadline: UInt64) -> Float? {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline > now else { return nil }
        return max(0.000_001, Float(Double(deadline - now) / 1_000_000_000))
    }

    private static func attributeValue(
        _ element: AXUIElement, _ attribute: CFString, deadline: UInt64
    ) -> CFTypeRef? {
        guard let timeout = remainingTimeout(until: deadline) else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value
    }

    private static func elementAttribute(
        _ element: AXUIElement, _ attribute: CFString, deadline: UInt64
    ) -> AXUIElement? {
        guard let value = attributeValue(element, attribute, deadline: deadline),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func stringAttribute(
        _ element: AXUIElement, _ attribute: CFString, deadline: UInt64
    ) -> String? {
        attributeValue(element, attribute, deadline: deadline) as? String
    }

    private static func frame(of element: AXUIElement, deadline: UInt64) -> CGRect? {
        guard let position = attributeValue(element, kAXPositionAttribute as CFString, deadline: deadline),
              CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attributeValue(element, kAXSizeAttribute as CFString, deadline: deadline),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    private static func usableCaretRect(_ accessibilityRect: CGRect, geometry: ClipboardAnchorGeometry) -> CGRect? {
        let rect = ClipboardPanelPlacement.appKitRect(
            fromAccessibilityRect: accessibilityRect, primaryScreenMaxY: geometry.primaryScreenMaxY
        )
        return ClipboardPanelPlacement.isUsableCaretRect(rect, screenFrames: geometry.screenFrames) ? rect : nil
    }

    private static func boundsFromSelectedTextRange(in element: AXUIElement, deadline: UInt64) -> CGRect? {
        guard let value = attributeValue(element, kAXSelectedTextRangeAttribute as CFString, deadline: deadline),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) else { return nil }
        if let direct = bounds(for: range, in: element, deadline: deadline), direct.height >= 1 { return direct }
        if range.length == 0, range.location > 0 {
            let previous = CFRange(location: range.location - 1, length: 1)
            if let previousRect = bounds(for: previous, in: element, deadline: deadline), previousRect.height >= 1 {
                return CGRect(x: previousRect.maxX, y: previousRect.minY, width: 1, height: previousRect.height)
            }
        }
        return nil
    }

    private static func bounds(for range: CFRange, in element: AXUIElement, deadline: UInt64) -> CGRect? {
        var mutableRange = range
        guard let parameter = AXValueCreate(.cfRange, &mutableRange) else { return nil }
        return bounds(
            for: parameter, attribute: kAXBoundsForRangeParameterizedAttribute as CFString,
            in: element, deadline: deadline
        )
    }

    private static func bounds(
        for parameter: CFTypeRef, attribute: CFString, in element: AXUIElement, deadline: UInt64
    ) -> CGRect? {
        guard let timeout = remainingTimeout(until: deadline) else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, attribute, parameter, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &rect) ? rect : nil
    }

    private static func boundsFromSelectedTextMarkerRange(
        in element: AXUIElement, deadline: UInt64
    ) -> CGRect? {
        guard let markerRange = attributeValue(element, "AXSelectedTextMarkerRange" as CFString, deadline: deadline) else {
            return nil
        }
        return bounds(
            for: markerRange, attribute: "AXBoundsForTextMarkerRange" as CFString,
            in: element, deadline: deadline
        )
    }
}
