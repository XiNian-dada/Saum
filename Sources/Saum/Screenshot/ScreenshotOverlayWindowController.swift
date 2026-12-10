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
    let needsTIFF: Bool
}

private struct ScreenshotExportResult: Sendable {
    let image: CGImage
    let pngData: Data?
    let tiffData: Data?
    let selectionSize: CGSize
    let screenRect: CGRect
}

// MARK: - Overlay Window Controller

/// Manages the full-screen screenshot selection, annotation canvas, floating toolbar, and Retina PNG export.
@MainActor
final class ScreenshotOverlayWindowController: NSObject {
    var onConfirmStow: ((_ pngData: Data, _ image: NSImage, _ sourceScreenRect: NSRect) -> Void)?
    var onCopyOnly: ((_ pngData: Data, _ image: NSImage, _ sourceScreenRect: NSRect) -> Void)?
    var onSaveComplete: (() -> Void)?
    var onCancel: (() -> Void)?
    var onColorPicked: ((_ formatted: String, _ color: PickedPixelColor) -> Void)?
    var onOCRRecognized: ((_ text: String) -> Void)?
    var onOCRResult: ((ScreenshotRecognitionResult, NSRect) -> Void)?
    var onPin: ((NSImage, NSRect) -> Void)?
    var onStartRecording: ((_ region: ScreenRecordingRegion) -> Void)?
    var onStartScrollingCapture: ((_ region: ScreenRecordingRegion) -> Void)?

    private(set) var isSaving = false
    private var isColorPickDismissing = false
    private var sessionGeneration: UInt64 = 0
    private var exportTask: Task<Void, Never>?
    private var ocrTask: Task<Void, Never>?
    private var ocrGeneration: UInt64 = 0
    private var feedbackTask: Task<Void, Never>?
    private var feedbackBanner: NSVisualEffectView?
    private var previousApp: NSRunningApplication?

    var capturedDisplayID: CGDirectDisplayID? {
        guard let screen = capture?.screen,
              let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(screenNumber.uint32Value)
    }

    var capture: ScreenshotCaptureSession.CapturedDisplay?
    var language: AppLanguage = .system
    var overlayWindow: ScreenshotOverlayWindow?
    var canvasView: ScreenshotCanvasView?

    func present(
        capture: ScreenshotCaptureSession.CapturedDisplay,
        language: AppLanguage,
        isStowEnabled: Bool
    ) {
        dismiss()
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        self.capture = capture
        self.language = language

        let screenFrame = capture.screen.frame
        let localContentRect = ScreenshotSelectionGeometry.screenLocalContentRect(for: screenFrame)
        let window = ScreenshotOverlayWindow(
            contentRect: localContentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: capture.screen
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        window.setFrame(screenFrame, display: true)

        let canvas = ScreenshotCanvasView(
            frame: localContentRect,
            capture: capture,
            language: language,
            isStowEnabled: isStowEnabled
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

        window.keyHandler = { [weak canvas] event in
            canvas?.handleWindowKeyEquivalent(event) ?? false
        }
        window.contentView = canvas

        self.overlayWindow = window
        self.canvasView = canvas

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        NSCursor.crosshair.set()
    }

    func dismiss() {
        isColorPickDismissing = false
        ocrGeneration &+= 1
        ocrTask?.cancel()
        ocrTask = nil
        canvasView?.setOCRBusy(false)
        feedbackTask?.cancel()
        feedbackTask = nil
        feedbackBanner?.removeFromSuperview()
        feedbackBanner = nil
        sessionGeneration &+= 1
        exportTask?.cancel()
        exportTask = nil
        canvasView?.tearDown()
        canvasView = nil
        if let window = overlayWindow {
            window.keyHandler = nil
            window.orderOut(nil)
            window.close()
        }
        overlayWindow = nil
        capture = nil
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousApp?.activate()
        }
        previousApp = nil
        NSCursor.arrow.set()
    }

    // MARK: - Actions

    func confirmStow() {
        guard exportTask == nil else { return }
        canvasView?.commitActiveTextField()
        let generation = sessionGeneration
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.sessionGeneration == generation { self.exportTask = nil } }
            guard let exported = await exportSelection(needsPNG: true, needsTIFF: true),
                  !Task.isCancelled, self.sessionGeneration == generation,
                  let pngData = exported.pngData else { return }
            writeToPasteboard(pngData: pngData, tiffData: exported.tiffData)
            let callback = onConfirmStow
            dismiss()
            callback?(pngData, exported.image, exported.screenRect)
        }
    }

    func copySelection() {
        guard exportTask == nil else { return }
        canvasView?.commitActiveTextField()
        let generation = sessionGeneration
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.sessionGeneration == generation { self.exportTask = nil } }
            guard let exported = await exportSelection(needsPNG: true, needsTIFF: true),
                  !Task.isCancelled, self.sessionGeneration == generation,
                  let pngData = exported.pngData else { return }
            writeToPasteboard(pngData: pngData, tiffData: exported.tiffData)
            let callback = onCopyOnly
            dismiss()
            callback?(pngData, exported.image, exported.screenRect)
        }
    }

    func pinSelection() {
        guard exportTask == nil else { return }
        canvasView?.commitActiveTextField()
        let generation = sessionGeneration
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.sessionGeneration == generation { self.exportTask = nil } }
            guard let exported = await exportSelection(needsPNG: false, needsTIFF: false),
                  !Task.isCancelled, self.sessionGeneration == generation else { return }
            let callback = onPin
            dismiss()
            callback?(exported.image, exported.screenRect)
        }
    }

    func saveSelection() {
        guard exportTask == nil else { return }
        canvasView?.commitActiveTextField()
        let generation = sessionGeneration
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.sessionGeneration == generation { self.exportTask = nil } }
            guard let exported = await exportSelection(needsPNG: true, needsTIFF: false),
                  !Task.isCancelled, self.sessionGeneration == generation,
                  let pngData = exported.pngData,
                  let window = overlayWindow else { return }
            presentSavePanel(pngData, window: window)
        }
    }

    private func presentSavePanel(_ pngData: Data, window: NSWindow) {

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = Self.defaultScreenshotFilename()

        // Lower and hide the screenSaver-level overlay so the system Save panel appears unobstructed.
        isSaving = true
        defer { isSaving = false }
        window.orderOut(nil)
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

        // User cancelled Save or write failed: restore the annotation session cleanly.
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
        let globalRect = ScreenshotSelectionGeometry.globalAppKitRect(
            fromFlippedViewRect: selection,
            in: capture.screen.frame
        )
        return ScreenRecordingRegion(
            displayID: displayID,
            displayLocalPointRect: selection.integral,
            globalAppKitRect: globalRect,
            backingScale: max(1.0, capture.screen.backingScaleFactor)
        )
    }

    func handlePickedColor(_ color: PickedPixelColor, format: PickedColorFormat) {
        guard !isColorPickDismissing else { return }
        isColorPickDismissing = true
        let formatted = color.formatted(as: format)
        writeStringToPasteboard(formatted)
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
        guard ocrTask == nil, let cropped = cropUnannotatedSelection() else { return }
        ocrGeneration &+= 1
        let generation = ocrGeneration
        let targetCanvas = canvasView
        let anchor = capture.flatMap { capture in
            targetCanvas?.selectionRect.map {
                ScreenshotSelectionGeometry.globalAppKitRect(fromFlippedViewRect: $0, in: capture.screen.frame)
            }
        } ?? NSRect(origin: NSEvent.mouseLocation, size: .zero)
        targetCanvas?.setOCRBusy(true)
        showFeedbackBanner(L10n.string("screenshot.ocr.recognizing", language: language))

        ocrTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.ocrGeneration == generation {
                    self.ocrTask = nil
                    targetCanvas?.setOCRBusy(false)
                }
            }
            do {
                let result = try await ScreenshotOCRService.recognizeTextAndBarcodes(in: cropped)
                guard !Task.isCancelled, self.ocrGeneration == generation else { return }
                let trimmed = result.combinedText
                if trimmed.isEmpty {
                    self.showTransientFeedback(L10n.string("screenshot.ocr.empty", language: self.language))
                    return
                }
                self.writeStringToPasteboard(trimmed)
                let callback = self.onOCRRecognized
                let resultCallback = self.onOCRResult
                self.dismiss()
                callback?(trimmed)
                resultCallback?(result, anchor)
            } catch {
                guard !Task.isCancelled, self.ocrGeneration == generation else { return }
                self.showTransientFeedback(L10n.string("screenshot.ocr.failed", language: self.language))
            }
        }
    }

    private func cropUnannotatedSelection() -> CGImage? {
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
        let rawPixelRect = CGRect(
            x: selection.minX * scaleX,
            y: selection.minY * scaleY,
            width: selection.width * scaleX,
            height: selection.height * scaleY
        ).integral
        let imageBounds = CGRect(x: 0, y: 0, width: capture.image.width, height: capture.image.height)
        let pixelRect = rawPixelRect.intersection(imageBounds)
        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1 else {
            return nil
        }
        return capture.image.cropping(to: pixelRect)
    }

    private func writeStringToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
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

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let banner = NSVisualEffectView(frame: .zero)
        banner.material = .hudWindow
        banner.blendingMode = .withinWindow
        banner.state = reduceTransparency ? .inactive : .active
        banner.appearance = NSAppearance(named: .darkAqua)
        banner.wantsLayer = true
        banner.layer?.cornerRadius = SaumRadius.subcard
        banner.layer?.cornerCurve = .continuous
        if reduceTransparency {
            banner.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        }
        banner.layer?.borderWidth = 1
        banner.layer?.borderColor = NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.18).cgColor

        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: banner.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -8)
        ])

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
        needsPNG: Bool = true,
        needsTIFF: Bool = true
    ) async -> (pngData: Data?, tiffData: Data?, image: NSImage, screenRect: NSRect)? {
        guard let capture, let canvasView,
              let selection = canvasView.selectionRect,
              selection.width >= 2,
              selection.height >= 2 else {
            return nil
        }

        let boundsSize = canvasView.bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return nil }

        let scaleX = CGFloat(capture.image.width) / boundsSize.width
        let scaleY = CGFloat(capture.image.height) / boundsSize.height

        let request = ScreenshotExportRequest(
            image: capture.image,
            selection: selection,
            screenFrame: capture.screen.frame,
            annotations: canvasView.annotations,
            scale: scaleX,
            scaleY: scaleY,
            needsPNG: needsPNG,
            needsTIFF: needsTIFF
        )
        guard let result = await Task.detached(priority: .userInitiated, operation: {
            Self.renderExport(request)
        }).value else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: result.image)
        bitmap.size = result.selectionSize
        let outputImage = NSImage(size: result.selectionSize)
        outputImage.addRepresentation(bitmap)
        return (result.pngData, result.tiffData, outputImage, result.screenRect)
    }

    func writeToPasteboard(pngData: Data, tiffData: Data?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
        if let tiffData {
            pasteboard.setData(tiffData, forType: .tiff)
        }
    }

    nonisolated private static func renderExport(_ request: ScreenshotExportRequest) -> ScreenshotExportResult? {
        let imageBounds = CGRect(x: 0, y: 0, width: request.image.width, height: request.image.height)
        let rawPixelRect = CGRect(
            x: request.selection.minX * request.scale,
            y: request.selection.minY * request.scaleY,
            width: request.selection.width * request.scale,
            height: request.selection.height * request.scaleY
        ).integral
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
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / request.selection.width, y: -CGFloat(height) / request.selection.height)
        var cache: [MosaicCacheKey: CGImage] = [:]
        ScreenshotAnnotationRenderer.draw(
            request.annotations,
            in: context,
            baseImage: cropped,
            cropPixelRect: CGRect(x: 0, y: 0, width: width, height: height),
            selectionSize: request.selection.size,
            scale: request.scale,
            mosaicCache: &cache
        )
        context.restoreGState()
        guard let rendered = context.makeImage() else { return nil }
        let pngData = request.needsPNG ? encode(rendered, type: UTType.png.identifier as CFString) : nil
        let tiffData = request.needsTIFF ? encode(rendered, type: UTType.tiff.identifier as CFString) : nil
        if request.needsPNG && pngData == nil { return nil }
        if request.needsTIFF && tiffData == nil { return nil }
        return ScreenshotExportResult(
            image: rendered,
            pngData: pngData,
            tiffData: tiffData,
            selectionSize: request.selection.size,
            screenRect: ScreenshotSelectionGeometry.globalAppKitRect(
                fromFlippedViewRect: request.selection,
                in: request.screenFrame
            )
        )
    }

    nonisolated private static func encode(_ image: CGImage, type: CFString) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func defaultScreenshotFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "Saum_Screenshot_\(formatter.string(from: Date())).png"
    }
}

// MARK: - Key-Capable Borderless Overlay Window

@MainActor
final class ScreenshotOverlayWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let keyHandler, keyHandler(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
