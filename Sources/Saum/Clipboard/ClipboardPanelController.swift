import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ImageIO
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

    init(monitor: ClipboardMonitor, appState: AppState) {
        self.monitor = monitor
        self.appState = appState
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible {
            close()
        } else {
            show()
        }
    }

    func show() {
        presentationGeneration &+= 1
        activeSelectionToken = nil
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost
        if previousApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousApp = nil
        }
        monitor.setPanelVisible(true)
        let anchor = ClipboardCaretLocator.resolveAnchor(frontmostPID: frontmost?.processIdentifier)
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

        let screen = Self.targetScreen(for: anchor)
        let placement = screen.map {
            ClipboardPanelPlacement.placement(
                panelSize: panelSize,
                anchor: anchor,
                visibleFrame: $0.visibleFrame
            )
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
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                target.animator().alphaValue = 1
                if let placement {
                    target.animator().setFrameOrigin(placement.origin)
                }
            }
        }
    }

    func close() {
        presentationGeneration &+= 1
        activeSelectionToken = nil
        monitor.setPanelVisible(false)
        guard let panel, panel.isVisible || panel.contentViewController != nil else { return }
        panel.orderOut(nil)
        panel.contentViewController = nil
        previousApp = nil
        onClose?()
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

    private static func targetScreen(for anchor: ClipboardPanelAnchor) -> NSScreen? {
        let screens = NSScreen.screens
        if anchor.kind != .screenFallback {
            let center = CGPoint(x: anchor.rect.midX, y: anchor.rect.midY)
            if let matched = screens.first(where: { $0.frame.contains(center) })
                ?? screens.first(where: { $0.frame.intersects(anchor.rect) }) {
                return matched
            }
        }
        return screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? screens.first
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

@MainActor
private enum ClipboardCaretLocator {
    private static let textInputRoles: Set<String> = [
        "AXTextField",
        "AXSearchField",
        "AXComboBox",
        "AXTextArea"
    ]

    static func resolveAnchor(frontmostPID: pid_t?) -> ClipboardPanelAnchor {
        let screens = NSScreen.screens
        let screenFrames = screens.map(\.frame)
        let primaryScreenMaxY = (screens.first(where: { $0.frame.origin == .zero }) ?? screens.first)?.frame.maxY ?? 0

        if AXIsProcessTrusted(), let focused = focusedElement(frontmostPID: frontmostPID) {
            AXUIElementSetMessagingTimeout(focused, 0.08)
            if let caretRect = textCaretRect(
                in: focused,
                primaryScreenMaxY: primaryScreenMaxY,
                screenFrames: screenFrames
            ) {
                return ClipboardPanelAnchor(rect: caretRect, kind: .textCaret)
            }
            if let role = AXElementHelpers.string(focused, kAXRoleAttribute),
               textInputRoles.contains(role),
               let axFrame = AXElementHelpers.frame(of: focused) {
                let appKitFrame = ClipboardPanelPlacement.appKitRect(
                    fromAccessibilityRect: axFrame,
                    primaryScreenMaxY: primaryScreenMaxY
                )
                if ClipboardPanelPlacement.isUsableFocusedInputRect(appKitFrame, screenFrames: screenFrames) {
                    return ClipboardPanelAnchor(rect: appKitFrame, kind: .focusedInput)
                }
            }
        }

        let pointer = NSEvent.mouseLocation
        if screenFrames.contains(where: { $0.contains(pointer) }) {
            let pointerRect = CGRect(x: pointer.x, y: pointer.y - 16, width: 1, height: 20)
            return ClipboardPanelAnchor(rect: pointerRect, kind: .mousePointer)
        }
        return ClipboardPanelAnchor(rect: .zero, kind: .screenFallback)
    }

    private static func focusedElement(frontmostPID: pid_t?) -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.08)
        if let element = AXElementHelpers.element(systemWide, kAXFocusedUIElementAttribute) {
            return element
        }
        guard let frontmostPID, frontmostPID > 0 else { return nil }
        let appElement = AXUIElementCreateApplication(frontmostPID)
        AXUIElementSetMessagingTimeout(appElement, 0.08)
        return AXElementHelpers.element(appElement, kAXFocusedUIElementAttribute)
    }

    private static func textCaretRect(
        in element: AXUIElement,
        primaryScreenMaxY: CGFloat,
        screenFrames: [CGRect]
    ) -> CGRect? {
        if let axRect = boundsFromSelectedTextRange(in: element),
           let caret = usableCaretRect(axRect, primaryScreenMaxY: primaryScreenMaxY, screenFrames: screenFrames) {
            return caret
        }
        if let axRect = boundsFromSelectedTextMarkerRange(in: element),
           let caret = usableCaretRect(axRect, primaryScreenMaxY: primaryScreenMaxY, screenFrames: screenFrames) {
            return caret
        }
        return nil
    }

    private static func usableCaretRect(
        _ accessibilityRect: CGRect,
        primaryScreenMaxY: CGFloat,
        screenFrames: [CGRect]
    ) -> CGRect? {
        let rect = ClipboardPanelPlacement.appKitRect(
            fromAccessibilityRect: accessibilityRect,
            primaryScreenMaxY: primaryScreenMaxY
        )
        return ClipboardPanelPlacement.isUsableCaretRect(rect, screenFrames: screenFrames) ? rect : nil
    }

    private static func boundsFromSelectedTextRange(in element: AXUIElement) -> CGRect? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success,
              let rangeRef,
              CFGetTypeID(rangeRef) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &range) else {
            return nil
        }
        if let direct = bounds(for: range, in: element), direct.height >= 1 {
            return direct
        }
        // Some Cocoa/WebKit editors return an empty rect at end-of-line for length == 0. Probe the preceding glyph.
        if range.length == 0, range.location > 0 {
            let previous = CFRange(location: range.location - 1, length: 1)
            if let prevRect = bounds(for: previous, in: element), prevRect.height >= 1 {
                return CGRect(x: prevRect.maxX, y: prevRect.minY, width: 1, height: prevRect.height)
            }
        }
        return nil
    }

    private static func bounds(for range: CFRange, in element: AXUIElement) -> CGRect? {
        var mutableRange = range
        guard let parameter = AXValueCreate(.cfRange, &mutableRange) else { return nil }
        return bounds(for: parameter, attribute: kAXBoundsForRangeParameterizedAttribute as CFString, in: element)
    }

    private static func bounds(for parameter: CFTypeRef, attribute: CFString, in element: AXUIElement) -> CGRect? {
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            attribute,
            parameter,
            &boundsRef
        ) == .success,
              let boundsRef,
              CFGetTypeID(boundsRef) == AXValueGetTypeID() else {
            return nil
        }
        var rect = CGRect.zero
        return AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect) ? rect : nil
    }

    private static func boundsFromSelectedTextMarkerRange(in element: AXUIElement) -> CGRect? {
        var markerRangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            "AXSelectedTextMarkerRange" as CFString,
            &markerRangeRef
        ) == .success,
              let markerRange = markerRangeRef else {
            return nil
        }
        return bounds(
            for: markerRange,
            attribute: "AXBoundsForTextMarkerRange" as CFString,
            in: element
        )
    }
}
