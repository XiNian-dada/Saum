import AppKit
import CoreGraphics
import SaumCore
import UniformTypeIdentifiers

// MARK: - Overlay Window Controller

/// Manages the full-screen screenshot selection, annotation canvas, floating toolbar, and Retina PNG export.
@MainActor
final class ScreenshotOverlayWindowController: NSObject {
    var onConfirmStow: ((_ pngData: Data, _ image: NSImage, _ sourceScreenRect: NSRect) -> Void)?
    var onCopyOnly: ((_ pngData: Data, _ image: NSImage) -> Void)?
    var onSaveComplete: (() -> Void)?
    var onCancel: (() -> Void)?

    private(set) var isSaving = false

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

    func present(capture: ScreenshotCaptureSession.CapturedDisplay, language: AppLanguage) {
        dismiss()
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
            language: language
        )
        canvas.onConfirmStow = { [weak self] in self?.confirmStow() }
        canvas.onCopyOnly = { [weak self] in self?.copySelection() }
        canvas.onSave = { [weak self] in self?.saveSelection() }
        canvas.onCancel = { [weak self] in self?.cancelOverlay() }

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
        canvasView?.tearDown()
        canvasView = nil
        if let window = overlayWindow {
            window.keyHandler = nil
            window.orderOut(nil)
            window.close()
        }
        overlayWindow = nil
        capture = nil
        NSCursor.arrow.set()
    }

    // MARK: - Actions

    func confirmStow() {
        canvasView?.commitActiveTextField()
        guard let exported = exportSelection() else { return }
        writeToPasteboard(pngData: exported.pngData, image: exported.image)
        let callback = onConfirmStow
        dismiss()
        callback?(exported.pngData, exported.image, exported.screenRect)
    }

    func copySelection() {
        canvasView?.commitActiveTextField()
        guard let exported = exportSelection() else { return }
        writeToPasteboard(pngData: exported.pngData, image: exported.image)
        let callback = onCopyOnly
        dismiss()
        callback?(exported.pngData, exported.image)
    }

    func saveSelection() {
        canvasView?.commitActiveTextField()
        guard let exported = exportSelection(), let window = overlayWindow else { return }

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
                try exported.pngData.write(to: url, options: .atomic)
                let callback = onSaveComplete
                dismiss()
                callback?()
                return
            } catch {
                NSSound.beep()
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

    // MARK: - Retina Export

    func exportSelection() -> (pngData: Data, image: NSImage, screenRect: NSRect)? {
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

        let rawPixelRect = CGRect(
            x: selection.minX * scaleX,
            y: selection.minY * scaleY,
            width: selection.width * scaleX,
            height: selection.height * scaleY
        ).integral

        let imageBounds = CGRect(x: 0, y: 0, width: capture.image.width, height: capture.image.height)
        let pixelRect = rawPixelRect.intersection(imageBounds)
        guard !pixelRect.isNull,
              pixelRect.width >= 1,
              pixelRect.height >= 1,
              let cropped = capture.image.cropping(to: pixelRect) else {
            return nil
        }

        let pixelW = cropped.width
        let pixelH = cropped.height
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let preferredSpace = cropped.colorSpace ?? srgb

        let context = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: preferredSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) ?? CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )

        guard let ctx = context else { return nil }

        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        // Flip into selection-local top-left point coordinates so live preview and export match identically.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: CGFloat(pixelW) / selection.width, y: -CGFloat(pixelH) / selection.height)

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        ScreenshotAnnotationRenderer.draw(
            canvasView.annotations,
            in: ctx,
            baseImage: cropped,
            cropPixelRect: CGRect(x: 0, y: 0, width: pixelW, height: pixelH),
            selectionSize: selection.size,
            scale: scaleX
        )

        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()

        guard let finalCGImage = ctx.makeImage() else { return nil }

        let rep = NSBitmapImageRep(cgImage: finalCGImage)
        rep.size = selection.size
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return nil }

        let nsImage = NSImage(size: selection.size)
        nsImage.addRepresentation(rep)

        let screenRect = ScreenshotSelectionGeometry.globalAppKitRect(
            fromFlippedViewRect: selection,
            in: capture.screen.frame
        )
        return (pngData, nsImage, screenRect)
    }

    func writeToPasteboard(pngData: Data, image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
        if let tiff = image.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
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

