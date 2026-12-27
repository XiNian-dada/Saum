import AppKit
import CoreGraphics
import ImageIO
import SaumCore
import UniformTypeIdentifiers

private struct ScreenshotExportRequest: Sendable {
    let image: CGImage
    let selection: CGRect
    let screenFrame: CGRect
    let annotations: [ScreenshotAnnotation]
    let scale: CGFloat
    let scaleY: CGFloat
    let needsPNG: Bool
}

private struct ScreenshotExportResult: Sendable {
    let image: CGImage
    let pngData: Data?
    let selectionSize: CGSize
    let screenRect: CGRect
}

// MARK: - Overlay Window Controller

/// Manages the full-screen screenshot selection, annotation canvas, floating toolbar, and Retina PNG export.
/// Architecture: owns capture-to-export tasks and invalidates them with session generations on dismissal
/// Coordinates: captured pixels are top-left image pixels and overlay frames are AppKit screen points.
/// Troubleshooting: export tasks are generation-guarded and dismissal invalidates them before releasing the canvas.
@MainActor
final class ScreenshotOverlayWindowController: NSObject {
    var onConfirmStow: ((_ pngData: Data, _ image: NSImage, _ sourceScreenRect: NSRect) -> Void)?
    var onCopyOnly: ((_ pngData: Data, _ image: NSImage, _ sourceScreenRect: NSRect) -> Void)?
    var onSaveComplete: (() -> Void)?
    var onCancel: (() -> Void)?
    var onColorPicked: ((_ formatted: String, _ color: PickedPixelColor) -> Void)?
    var onOCRResult: ((ScreenshotRecognitionResult, NSRect) -> Void)?
    var onPin: ((NSImage, NSRect) -> Void)?
    var onStartRecording: ((_ region: ScreenRecordingRegion) -> Void)?
    var onStartScrollingCapture: ((_ region: ScreenRecordingRegion) -> Void)?

    private struct DisplaySurface {
        let capture: ScreenshotCaptureSession.CapturedDisplay
        let window: ScreenshotOverlayWindow
        let canvas: ScreenshotCanvasView
    }

    private(set) var isSaving = false
    private var isColorPickDismissing = false
    private var sessionGeneration: UInt64 = 0
    private var exportTask: Task<Void, Never>?
    private var ocrTask: Task<Void, Never>?
    private var liveText: ScreenshotLiveTextSession?
    private var feedbackTask: Task<Void, Never>?
    private var feedbackBanner: ScreenshotHUDSurfaceView?
    private var previousApp: NSRunningApplication?

    private var surfacesByDisplayID: [CGDirectDisplayID: DisplaySurface] = [:]
    private var displayOrder: [CGDirectDisplayID] = []
    private var curtainWindows: [NSWindow] = []
    private(set) var activeDisplayID: CGDirectDisplayID?

    var capturedDisplayID: CGDirectDisplayID? { activeDisplayID }

    var capture: ScreenshotCaptureSession.CapturedDisplay? {
        activeDisplayID.flatMap { surfacesByDisplayID[$0]?.capture }
    }

    var language: AppLanguage = .system

    var overlayWindow: ScreenshotOverlayWindow? {
        activeDisplayID.flatMap { surfacesByDisplayID[$0]?.window }
    }

    var canvasView: ScreenshotCanvasView? {
        activeDisplayID.flatMap { surfacesByDisplayID[$0]?.canvas }
    }

    func present(
        capture: ScreenshotCaptureSession.CapturedDisplay,
        language: AppLanguage,
        isStowEnabled: Bool
    ) {
        present(
            session: ScreenshotCaptureSession.CapturedSession(
                primaryDisplayID: capture.displayID,
                displays: [capture],
                uncapturedScreens: []
            ),
            language: language,
            isStowEnabled: isStowEnabled
        )
    }

    func present(
        session: ScreenshotCaptureSession.CapturedSession,
        language: AppLanguage,
        isStowEnabled: Bool
    ) {
        dismiss()
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        self.language = language

        let initialDisplayID = session.displays.contains(where: { $0.displayID == session.primaryDisplayID })
            ? session.primaryDisplayID
            : session.displays.first?.displayID
        activeDisplayID = initialDisplayID

        for captured in session.displays {
            let screenFrame = captured.screen.frame
            let localContentRect = ScreenshotSelectionGeometry.screenLocalContentRect(for: screenFrame)
            let window = ScreenshotOverlayWindow(
                contentRect: localContentRect,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: captured.screen
            )
            ScreenshotHUDChrome.configureWindow(
                window,
                level: .screenSaver,
                collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary],
                hasShadow: false,
                acceptsMouseMovedEvents: true
            )
            window.setFrame(screenFrame, display: true)

            let isActive = captured.displayID == initialDisplayID
            let canvas = ScreenshotCanvasView(
                frame: localContentRect,
                capture: captured,
                language: language,
                isStowEnabled: isStowEnabled,
                showsHintPill: isActive
            )
            canvas.onConfirmStow = { [weak self] in self?.confirmStow() }
            canvas.onCopyOnly = { [weak self] in self?.copySelection() }
            canvas.onSave = { [weak self] in self?.saveSelection() }
            canvas.onCancel = { [weak self] in self?.cancelOverlay() }
            canvas.onPickColor = { [weak self] color, format in self?.handlePickedColor(color, format: format) }
            canvas.onOCR = { [weak self] in self?.recognizeSelectionText() }
            canvas.onPin = { [weak self] in self?.pinSelection() }
            canvas.onScrollCapture = { [weak self] in self?.startScrollingCapture() }
            canvas.onRecord = { [weak self] in self?.startRegionRecording() }
            let displayID = captured.displayID
            canvas.onActivateDisplay = { [weak self] in self?.activateDisplayIfAllowed(displayID) }

            window.keyHandler = { [weak self, weak canvas] event in
                if let self, let activeCanvas = self.canvasView {
                    return activeCanvas.handleWindowKeyEquivalent(event)
                }
                return canvas?.handleWindowKeyEquivalent(event) ?? false
            }
            window.contentView = canvas

            surfacesByDisplayID[displayID] = DisplaySurface(capture: captured, window: window, canvas: canvas)
            displayOrder.append(displayID)
        }

        for screen in session.uncapturedScreens {
            curtainWindows.append(makeCurtainWindow(for: screen))
        }

        NSApp.activate()
        for curtain in curtainWindows {
            curtain.orderFrontRegardless()
        }
        for displayID in displayOrder where displayID != initialDisplayID {
            surfacesByDisplayID[displayID]?.window.orderFrontRegardless()
        }
        if let initialDisplayID, let activeSurface = surfacesByDisplayID[initialDisplayID] {
            activeSurface.window.makeKeyAndOrderFront(nil)
            activeSurface.window.makeFirstResponder(activeSurface.canvas)
        }
        NSCursor.crosshair.set()
    }

    private func activateDisplayIfAllowed(_ displayID: CGDirectDisplayID) {
        guard displayID != activeDisplayID,
              !isSaving,
              !isColorPickDismissing,
              exportTask == nil,
              liveText == nil,
              let nextSurface = surfacesByDisplayID[displayID] else {
            return
        }
        if let currentCanvas = canvasView,
           currentCanvas.selectionRect != nil || currentCanvas.isCreatingSelection || currentCanvas.activeTextField != nil {
            return
        }

        let previousCanvas = canvasView
        let carryEyedropper = previousCanvas?.currentTool == .eyedropper
        let carryColorFormat = previousCanvas?.colorFormat ?? .hex
        previousCanvas?.setActiveDisplay(false)

        activeDisplayID = displayID
        nextSurface.canvas.setActiveDisplay(true)
        if carryEyedropper {
            nextSurface.canvas.currentTool = .eyedropper
            nextSurface.canvas.colorFormat = carryColorFormat
            nextSurface.canvas.needsDisplay = true
        }
        nextSurface.window.makeKeyAndOrderFront(nil)
        nextSurface.window.makeFirstResponder(nextSurface.canvas)
        NSCursor.crosshair.set()
    }

    private func makeCurtainWindow(for screen: NSScreen) -> ScreenshotOverlayWindow {
        let screenFrame = screen.frame
        let localContentRect = ScreenshotSelectionGeometry.screenLocalContentRect(for: screenFrame)
        let window = ScreenshotOverlayWindow(
            contentRect: localContentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        ScreenshotHUDChrome.configureWindow(
            window,
            level: .screenSaver,
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary],
            hasShadow: false,
            ignoresMouseEvents: false
        )
        window.setFrame(screenFrame, display: true)
        window.keyHandler = { [weak self] event in
            if event.keyCode == 53 {
                self?.cancelOverlay()
                return true
            }
            return self?.canvasView?.handleWindowKeyEquivalent(event) ?? false
        }
        let curtainView = ScreenshotCurtainView(frame: localContentRect)
        curtainView.onCancel = { [weak self] in self?.cancelOverlay() }
        window.contentView = curtainView
        return window
    }

    func dismiss() {
        isColorPickDismissing = false
        stopLiveText()
        feedbackTask?.cancel()
        feedbackTask = nil
        feedbackBanner?.removeFromSuperview()
        feedbackBanner = nil
        sessionGeneration &+= 1
        exportTask?.cancel()
        exportTask = nil
        for surface in surfacesByDisplayID.values {
            surface.canvas.onActivateDisplay = nil
            surface.canvas.tearDown()
            surface.window.keyHandler = nil
            surface.window.onNextEscape = nil
            ScreenshotHUDChrome.closePanel(surface.window)
        }
        surfacesByDisplayID.removeAll()
        displayOrder.removeAll()
        for curtain in curtainWindows {
            (curtain as? ScreenshotOverlayWindow)?.keyHandler = nil
            (curtain.contentView as? ScreenshotCurtainView)?.onCancel = nil
            ScreenshotHUDChrome.closePanel(curtain)
        }
        curtainWindows.removeAll()
        activeDisplayID = nil
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousApp?.activate()
        }
        previousApp = nil
        NSCursor.arrow.set()
    }

    // MARK: - Actions

    func confirmStow() {
        beginExport(needsPNG: true) { [weak self] pngData, image, screenRect in
            guard let self, let pngData else { return }
            guard writeToPasteboard(pngData: pngData) else {
                showTransientFeedback(L10n.string("clipboard.preview.copy_failed", language: language))
                return
            }
            let callback = onConfirmStow
            dismiss()
            callback?(pngData, image, screenRect)
        }
    }

    func copySelection() {
        beginExport(needsPNG: true) { [weak self] pngData, image, screenRect in
            guard let self, let pngData else { return }
            guard writeToPasteboard(pngData: pngData) else {
                showTransientFeedback(L10n.string("clipboard.preview.copy_failed", language: language))
                return
            }
            let callback = onCopyOnly
            dismiss()
            callback?(pngData, image, screenRect)
        }
    }

    func pinSelection() {
        beginExport(needsPNG: false) { [weak self] _, image, screenRect in
            guard let self else { return }
            let callback = onPin
            dismiss()
            callback?(image, screenRect)
        }
    }

    func saveSelection() {
        beginExport(needsPNG: true) { [weak self] pngData, _, _ in
            guard let self, let pngData, let window = overlayWindow else { return }
            presentSavePanel(pngData, window: window)
        }
    }

    private func beginExport(
        needsPNG: Bool,
        completion: @escaping (Data?, NSImage, NSRect) -> Void
    ) {
        guard exportTask == nil else { return }
        canvasView?.commitActiveTextField()
        let generation = sessionGeneration
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer { if sessionGeneration == generation { exportTask = nil } }
            guard let exported = await exportSelection(needsPNG: needsPNG),
                  !Task.isCancelled, sessionGeneration == generation else { return }
            completion(exported.pngData, exported.image, exported.screenRect)
        }
    }

    private func presentSavePanel(_ pngData: Data, window: NSWindow) {

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = Self.defaultScreenshotFilename(language: language)

        // Lower and hide all screenSaver-level overlays and curtains so the system Save panel appears unobstructed.
        isSaving = true
        defer { isSaving = false }
        for displayID in displayOrder {
            surfacesByDisplayID[displayID]?.window.orderOut(nil)
        }
        for curtain in curtainWindows {
            curtain.orderOut(nil)
        }
        NSCursor.arrow.set()

        let response = panel.runModal()
        if response == .OK, let url = panel.url {
            do {
                try pngData.write(to: url, options: .atomic)
                let callback = onSaveComplete
                dismiss()
                callback?()
                return
            } catch {
                let alert = NSAlert()
                alert.messageText = L10n.string("screenshot.action.save", language: language)
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: L10n.string("common.ok", language: language))
                alert.runModal()
            }
        }

        // User cancelled Save or write failed: restore all overlays and curtains cleanly.
        for curtain in curtainWindows {
            curtain.level = .screenSaver
            curtain.orderFrontRegardless()
        }
        for displayID in displayOrder where displayID != activeDisplayID {
            if let overlay = surfacesByDisplayID[displayID]?.window {
                overlay.level = .screenSaver
                overlay.orderFrontRegardless()
            }
        }
        if let canvas = canvasView {
            window.level = .screenSaver
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(canvas)
        }
    }

    func cancelOverlay() {
        let callback = onCancel
        dismiss()
        callback?()
    }

    func startRegionRecording() {
        canvasView?.commitActiveTextField()
        guard let region = selectedRecordingRegion() else { return }
        let callback = onStartRecording
        dismiss()
        callback?(region)
    }

    func startScrollingCapture() {
        canvasView?.commitActiveTextField()
        guard let region = selectedRecordingRegion() else { return }
        let callback = onStartScrollingCapture
        dismiss()
        callback?(region)
    }

    private func selectedRecordingRegion() -> ScreenRecordingRegion? {
        guard let capture, let canvasView,
              let displayID = capturedDisplayID,
              let selection = canvasView.selectionRect,
              selection.width >= 16,
              selection.height >= 16 else {
            return nil
        }
        let scaleX = CGFloat(capture.image.width) / canvasView.bounds.width
        let scaleY = CGFloat(capture.image.height) / canvasView.bounds.height
        let alignedSelection = ScreenRecordingConfiguration.pixelAlignedPointRect(
            selection, scaleX: scaleX, scaleY: scaleY
        )
        guard !alignedSelection.isEmpty else { return nil }
        return ScreenRecordingRegion(
            displayID: displayID,
            displayLocalPointRect: alignedSelection,
            globalAppKitRect: ScreenshotSelectionGeometry.globalAppKitRect(
                fromFlippedViewRect: alignedSelection, in: capture.screen.frame
            ),
            backingScale: scaleX,
            backingScaleY: scaleY
        )
    }

    func handlePickedColor(_ color: PickedPixelColor, format: PickedColorFormat) {
        guard !isColorPickDismissing else { return }
        let formatted = color.formatted(as: format)
        guard ScreenshotHUDChrome.writeTextToPasteboard(formatted) else {
            showFeedbackBanner(L10n.string("clipboard.preview.copy_failed", language: language))
            return
        }
        isColorPickDismissing = true
        let message = String(
            format: L10n.string("screenshot.color.copied", language: language),
            formatted
        )
        showFeedbackBanner(message)
        let callback = onColorPicked
        feedbackTask?.cancel()
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let self else { return }
            self.dismiss()
            callback?(formatted, color)
        }
    }

    func recognizeSelectionText() {
        guard liveText == nil, let canvas = canvasView, overlayWindow != nil,
              canvas.activeDraft == nil, canvas.annotationDragInitial == nil,
              canvas.activeResizeHandle == nil, !canvas.isCreatingSelection else { return }
        canvas.commitActiveTextField()
        guard let request = exportRequest(needsPNG: false) else { return }
        feedbackTask?.cancel()
        feedbackBanner?.removeFromSuperview()
        feedbackBanner = nil
        let session = ScreenshotLiveTextSession(canvas: canvas, selection: request.selection, language: language)
        liveText = session
        session.onCopy = { ScreenshotHUDChrome.writeTextToPasteboard($0) }
        session.onExit = { [weak self] in self?.stopLiveText() }
        session.onFailure = { [weak self] key in
            guard let self else { return }
            self.stopLiveText()
            self.showTransientFeedback(L10n.string(key, language: self.language))
        }
        // Inactive displays also forward keyboard shortcuts to the active canvas.
        for window in captureWindows {
            window.liveTextHandler = { [weak self, weak session, weak window] event in
                guard let session, event.type == .keyDown || session.window === window else { return false }
                let handled = session.handleEvent(event)
                if handled, event.type == .keyDown, event.keyCode == 53, !event.isARepeat {
                    window?.onNextEscape = { [weak self] in self?.cancelOverlay() }
                }
                return handled
            }
        }
        ocrTask = Task { @MainActor [weak session] in
            let render = Task.detached(priority: .userInitiated) { Self.renderExport(request) }
            let rendered = await withTaskCancellationHandler {
                await render.value
            } onCancel: {
                render.cancel()
            }
            guard !Task.isCancelled, let session else { return }
            guard let rendered else {
                session.onFailure?("screenshot.ocr.failed")
                return
            }
            session.present(image: rendered.image, screenRect: rendered.screenRect)
        }
    }

    private var captureWindows: [ScreenshotOverlayWindow] {
        surfacesByDisplayID.values.map(\.window) + curtainWindows.compactMap { $0 as? ScreenshotOverlayWindow }
    }

    private func stopLiveText() {
        guard let liveText else { return }
        ocrTask?.cancel()
        ocrTask = nil
        for window in captureWindows { window.liveTextHandler = nil }
        self.liveText = nil
        liveText.stop()
        overlayWindow?.makeFirstResponder(canvasView)
    }

    private func exportRequest(needsPNG: Bool) -> ScreenshotExportRequest? {
        guard let capture, let canvasView,
              let selection = canvasView.selectionRect,
              selection.width >= 2,
              selection.height >= 2,
              canvasView.bounds.width > 0,
              canvasView.bounds.height > 0 else {
            return nil
        }
        let scaleX = CGFloat(capture.image.width) / canvasView.bounds.width
        let scaleY = CGFloat(capture.image.height) / canvasView.bounds.height
        return ScreenshotExportRequest(
            image: capture.image,
            selection: selection,
            screenFrame: capture.screen.frame,
            annotations: canvasView.annotations,
            scale: scaleX,
            scaleY: scaleY,
            needsPNG: needsPNG
        )
    }

    private func showTransientFeedback(_ message: String) {
        showFeedbackBanner(message)
        feedbackTask?.cancel()
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled, let self else { return }
            self.feedbackBanner?.removeFromSuperview()
            self.feedbackBanner = nil
        }
    }

    private func showFeedbackBanner(_ message: String) {
        guard let canvasView else { return }
        feedbackBanner?.removeFromSuperview()

        let banner = ScreenshotHUDChrome.makeDarkHUDContainer(
            cornerRadius: SaumRadius.subcard,
            blendingMode: .withinWindow,
            borderOpacity: 0.18
        )

        let label = ScreenshotHUDChrome.makeLabel(
            message, font: .systemFont(ofSize: 12, weight: .medium), alignment: .center
        )
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.contentContainer.addSubview(label)
        ScreenshotHUDChrome.pinToEdges(
            label, of: banner.contentContainer, insets: NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        )

        banner.layoutSubtreeIfNeeded()
        let size = banner.fittingSize
        let anchorMidX = canvasView.selectionRect?.midX ?? canvasView.bounds.midX
        let anchorY: CGFloat
        let safeTop = max(56, (capture?.screen.safeAreaInsets.top ?? 0) + 18)
        if let selection = canvasView.selectionRect {
            anchorY = max(safeTop, selection.minY - size.height - 14)
        } else {
            anchorY = safeTop
        }
        let x = min(
            max(16, floor(anchorMidX - size.width * 0.5)),
            max(16, canvasView.bounds.width - size.width - 16)
        )
        banner.frame = CGRect(x: x, y: anchorY, width: size.width, height: size.height)
        canvasView.addSubview(banner)
        feedbackBanner = banner
    }

    // MARK: - Retina Export

    func exportSelection(
        needsPNG: Bool = true
    ) async -> (pngData: Data?, image: NSImage, screenRect: NSRect)? {
        guard let request = exportRequest(needsPNG: needsPNG) else { return nil }
        guard let result = await Task.detached(priority: .userInitiated, operation: {
            Self.renderExport(request)
        }).value else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: result.image)
        bitmap.size = result.selectionSize
        let outputImage = NSImage(size: result.selectionSize)
        outputImage.addRepresentation(bitmap)
        return (result.pngData, outputImage, result.screenRect)
    }

    @discardableResult
    func writeToPasteboard(pngData: Data) -> Bool {
        ScreenshotHUDChrome.writeDataToPasteboard(pngData, type: .png)
    }

    nonisolated private static func renderExport(_ request: ScreenshotExportRequest) -> ScreenshotExportResult? {
        guard !Task.isCancelled else { return nil }
        let imageBounds = CGRect(x: 0, y: 0, width: request.image.width, height: request.image.height)
        let rawPixelRect = ScreenRecordingConfiguration.pixelAlignedRect(
            request.selection,
            scaleX: request.scale,
            scaleY: request.scaleY
        )
        let pixelRect = rawPixelRect.intersection(imageBounds)
        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = request.image.cropping(to: pixelRect) else { return nil }
        let width = cropped.width
        let height = cropped.height
        let colorSpace = cropped.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.saveGState()
        // Keep the fractional crop margins outside the annotation transform. Stretching to
        // the outward-rounded pixel bounds can shift a mask by nearly a pixel at each edge.
        let localCrop = CGRect(
            x: request.selection.minX * request.scale - pixelRect.minX,
            y: request.selection.minY * request.scaleY - pixelRect.minY,
            width: request.selection.width * request.scale, height: request.selection.height * request.scaleY
        )
        context.translateBy(x: localCrop.minX, y: CGFloat(height) - localCrop.minY)
        context.scaleBy(x: request.scale, y: -request.scaleY)
        var cache: [MosaicCacheKey: CGImage] = [:]
        ScreenshotAnnotationRenderer.draw(
            request.annotations,
            in: context,
            baseImage: cropped,
            cropPixelRect: localCrop,
            selectionSize: request.selection.size,
            scale: request.scale,
            mosaicCache: &cache
        )
        context.restoreGState()
        guard !Task.isCancelled, let rendered = context.makeImage() else { return nil }
        let pngData = request.needsPNG
            ? ScreenshotImageEncoder.encode(rendered, type: UTType.png.identifier as CFString)
            : nil
        if request.needsPNG && pngData == nil { return nil }
        let pointRect = CGRect(
            x: pixelRect.minX / request.scale, y: pixelRect.minY / request.scaleY,
            width: pixelRect.width / request.scale, height: pixelRect.height / request.scaleY
        )
        return ScreenshotExportResult(
            image: rendered,
            pngData: pngData,
            selectionSize: pointRect.size,
            screenRect: ScreenshotSelectionGeometry.globalAppKitRect(
                fromFlippedViewRect: pointRect,
                in: request.screenFrame
            )
        )
    }

    static func defaultScreenshotFilename(language: AppLanguage = .system) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return L10n.format("screenshot.save.filename_fmt", language: language, formatter.string(from: Date()))
    }
}

// MARK: - Key-Capable Borderless Overlay Window

@MainActor
final class ScreenshotOverlayWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?
    var liveTextHandler: ((NSEvent) -> Bool)?
    var onNextEscape: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .rightMouseDown:
            if let onNextEscape {
                if event.type == .keyDown, event.keyCode == 53 {
                    if !event.isARepeat {
                        self.onNextEscape = nil
                        onNextEscape()
                    }
                    return
                }
                self.onNextEscape = nil
            }
            if liveTextHandler?(event) == true { return }
        default: break
        }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let handler = liveTextHandler ?? keyHandler, handler(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class ScreenshotCurtainView: NSView {
    var onCancel: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) { onCancel?() }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
