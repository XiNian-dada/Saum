import AppKit
import CoreGraphics
import SaumCore
import UniformTypeIdentifiers

// MARK: - Shared Annotation Renderer

/// Renders screenshot annotations using top-left selection-local point coordinates.
/// Shared verbatim between the live `NSView` preview and the offscreen Retina PNG export
/// so preview and exported output are pixel-identical.
@MainActor
enum ScreenshotAnnotationRenderer {
    static func draw(
        _ annotations: [ScreenshotAnnotation],
        in ctx: CGContext,
        baseImage: CGImage?,
        cropPixelRect: CGRect,
        selectionSize: CGSize,
        scale: CGFloat
    ) {
        guard selectionSize.width > 0, selectionSize.height > 0 else { return }

        for annotation in annotations {
            switch annotation.kind {
            case .select:
                break
            case .arrow:
                drawArrow(annotation, in: ctx)
            case .ellipse:
                drawEllipse(annotation, in: ctx)
            case .rectangle:
                drawRectangle(annotation, in: ctx)
            case .pen:
                drawPen(annotation, in: ctx)
            case .mosaic:
                drawMosaic(
                    annotation,
                    in: ctx,
                    baseImage: baseImage,
                    cropPixelRect: cropPixelRect,
                    selectionSize: selectionSize,
                    scale: scale
                )
            case .text:
                drawText(annotation, selectionSize: selectionSize)
            }
        }
    }

    private static func cgColor(for preset: ScreenshotColorPreset) -> CGColor {
        let c = preset.rgba
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    private static func nsColor(for preset: ScreenshotColorPreset) -> NSColor {
        let c = preset.rgba
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    private static func drawArrow(_ annotation: ScreenshotAnnotation, in ctx: CGContext) {
        let start = annotation.startPoint
        let end = annotation.endPoint
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 1 else { return }

        let color = cgColor(for: annotation.color)
        let angle = atan2(dy, dx)
        let headLength = min(max(12, annotation.lineWidth * 4.2), max(8, length * 0.65))
        let spread: CGFloat = 0.44

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.72),
            y: end.y - sin(angle) * (headLength * 0.72)
        )

        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(annotation.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let leftWing = CGPoint(
            x: end.x - cos(angle - spread) * headLength,
            y: end.y - sin(angle - spread) * headLength
        )
        let rightWing = CGPoint(
            x: end.x - cos(angle + spread) * headLength,
            y: end.y - sin(angle + spread) * headLength
        )
        let notch = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.78),
            y: end.y - sin(angle) * (headLength * 0.78)
        )

        ctx.move(to: end)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: notch)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func drawEllipse(_ annotation: ScreenshotAnnotation, in ctx: CGContext) {
        let rect = annotation.normalizedRect
        guard rect.width >= 1 || rect.height >= 1 else { return }

        ctx.saveGState()
        ctx.setStrokeColor(cgColor(for: annotation.color))
        ctx.setLineWidth(annotation.lineWidth)
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private static func drawRectangle(_ annotation: ScreenshotAnnotation, in ctx: CGContext) {
        let rect = annotation.normalizedRect
        guard rect.width >= 1 || rect.height >= 1 else { return }

        let radius = min(2.0, min(rect.width, rect.height) * 0.25)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.setStrokeColor(cgColor(for: annotation.color))
        ctx.setLineWidth(annotation.lineWidth)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawPen(_ annotation: ScreenshotAnnotation, in ctx: CGContext) {
        let pts = annotation.points.isEmpty ? [annotation.startPoint, annotation.endPoint] : annotation.points
        guard let first = pts.first else { return }

        let color = cgColor(for: annotation.color)
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(annotation.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if pts.count == 1 {
            let r = annotation.lineWidth * 0.5
            ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: annotation.lineWidth, height: annotation.lineWidth))
            ctx.restoreGState()
            return
        }

        ctx.move(to: first)
        if pts.count == 2 {
            ctx.addLine(to: pts[1])
        } else {
            for index in 1 ..< pts.count {
                let prev = pts[index - 1]
                let curr = pts[index]
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                ctx.addQuadCurve(to: mid, control: prev)
            }
            if let last = pts.last {
                ctx.addLine(to: last)
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawMosaic(
        _ annotation: ScreenshotAnnotation,
        in ctx: CGContext,
        baseImage: CGImage?,
        cropPixelRect: CGRect,
        selectionSize: CGSize,
        scale: CGFloat
    ) {
        let selectionBounds = CGRect(origin: .zero, size: selectionSize)
        let rawRect: CGRect
        if annotation.points.isEmpty {
            rawRect = annotation.normalizedRect
        } else {
            let pad = max(10, annotation.lineWidth * 3)
            var minX = CGFloat.greatestFiniteMagnitude
            var minY = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            var maxY = -CGFloat.greatestFiniteMagnitude
            for p in annotation.points {
                minX = min(minX, p.x)
                minY = min(minY, p.y)
                maxX = max(maxX, p.x)
                maxY = max(maxY, p.y)
            }
            rawRect = CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
        }

        let localRect = rawRect.intersection(selectionBounds)
        guard !localRect.isNull, localRect.width >= 2, localRect.height >= 2 else { return }

        let blockPoints = max(8.0, min(18.0, annotation.lineWidth * 2.5))

        ctx.saveGState()
        if !annotation.points.isEmpty {
            let brushPath = CGMutablePath()
            if let first = annotation.points.first {
                brushPath.move(to: first)
                for p in annotation.points.dropFirst() {
                    brushPath.addLine(to: p)
                }
            }
            let stroked = brushPath.copy(
                strokingWithWidth: max(14, annotation.lineWidth * 4.5),
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 4
            )
            ctx.addPath(stroked)
            ctx.clip()
        } else {
            ctx.clip(to: localRect)
        }

        if let baseImage, cropPixelRect.width >= 1, cropPixelRect.height >= 1 {
            let pxPerPtX = cropPixelRect.width / selectionSize.width
            let pxPerPtY = cropPixelRect.height / selectionSize.height
            let srcPixelRect = CGRect(
                x: cropPixelRect.minX + localRect.minX * pxPerPtX,
                y: cropPixelRect.minY + localRect.minY * pxPerPtY,
                width: localRect.width * pxPerPtX,
                height: localRect.height * pxPerPtY
            ).integral.intersection(CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))

            if !srcPixelRect.isNull, srcPixelRect.width >= 1, srcPixelRect.height >= 1,
               let patch = baseImage.cropping(to: srcPixelRect) {
                let cols = max(1, Int((localRect.width / blockPoints).rounded(.up)))
                let rows = max(1, Int((localRect.height / blockPoints).rounded(.up)))
                let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                if let tinyCtx = CGContext(
                    data: nil,
                    width: cols,
                    height: rows,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) {
                    tinyCtx.interpolationQuality = .medium
                    tinyCtx.draw(patch, in: CGRect(x: 0, y: 0, width: cols, height: rows))
                    if let pixelated = tinyCtx.makeImage() {
                        // Flip locally because `ctx` uses top-left origin while `CGContext.draw(_:in:)` expects bottom-left.
                        ctx.saveGState()
                        ctx.translateBy(x: localRect.minX, y: localRect.maxY)
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.interpolationQuality = .none
                        ctx.draw(pixelated, in: CGRect(origin: .zero, size: localRect.size))
                        ctx.restoreGState()
                        ctx.restoreGState()
                        return
                    }
                }
            }
        }

        // Clean checkerboard fallback when baseImage is unavailable.
        _ = scale
        let cols = max(1, Int((localRect.width / blockPoints).rounded(.up)))
        let rows = max(1, Int((localRect.height / blockPoints).rounded(.up)))
        let stepX = localRect.width / CGFloat(cols)
        let stepY = localRect.height / CGFloat(rows)
        for row in 0 ..< rows {
            for col in 0 ..< cols {
                let gray: CGFloat = (row + col).isMultiple(of: 2) ? 0.36 : 0.56
                ctx.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 0.92))
                ctx.fill(
                    CGRect(
                        x: localRect.minX + CGFloat(col) * stepX,
                        y: localRect.minY + CGFloat(row) * stepY,
                        width: stepX + 0.5,
                        height: stepY + 0.5
                    )
                )
            }
        }
        ctx.restoreGState()
    }

    private static func drawText(_ annotation: ScreenshotAnnotation, selectionSize: CGSize) {
        let trimmed = annotation.text
        guard !trimmed.isEmpty else { return }

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: annotation.fontSize, weight: .semibold),
            .foregroundColor: nsColor(for: annotation.color),
            .shadow: shadow
        ]
        let attributed = NSAttributedString(string: trimmed, attributes: attributes)
        let maxWidth = max(40, selectionSize.width - annotation.startPoint.x - 4)
        let maxHeight = max(24, selectionSize.height - annotation.startPoint.y - 4)
        let drawRect = CGRect(x: annotation.startPoint.x, y: annotation.startPoint.y, width: maxWidth, height: maxHeight)
        attributed.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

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

    private var capture: ScreenshotCaptureSession.CapturedDisplay?
    private var language: AppLanguage = .system
    private var overlayWindow: ScreenshotOverlayWindow?
    private var canvasView: ScreenshotCanvasView?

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

    private func confirmStow() {
        canvasView?.commitActiveTextField()
        guard let exported = exportSelection() else { return }
        writeToPasteboard(pngData: exported.pngData, image: exported.image)
        let callback = onConfirmStow
        dismiss()
        callback?(exported.pngData, exported.image, exported.screenRect)
    }

    private func copySelection() {
        canvasView?.commitActiveTextField()
        guard let exported = exportSelection() else { return }
        writeToPasteboard(pngData: exported.pngData, image: exported.image)
        let callback = onCopyOnly
        dismiss()
        callback?(exported.pngData, exported.image)
    }

    private func saveSelection() {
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

    private func cancelOverlay() {
        let callback = onCancel
        dismiss()
        callback?()
    }

    // MARK: - Retina Export

    private func exportSelection() -> (pngData: Data, image: NSImage, screenRect: NSRect)? {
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

    private func writeToPasteboard(pngData: Data, image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
        if let tiff = image.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    private static func defaultScreenshotFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "Saum_Screenshot_\(formatter.string(from: Date())).png"
    }
}

// MARK: - Key-Capable Borderless Overlay Window

@MainActor
private final class ScreenshotOverlayWindow: NSWindow {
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

// MARK: - Interactive Selection & Annotation Canvas

@MainActor
private final class ScreenshotCanvasView: NSView, NSTextFieldDelegate {
    var onConfirmStow: (() -> Void)?
    var onCopyOnly: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    private let capture: ScreenshotCaptureSession.CapturedDisplay
    private let language: AppLanguage

    private(set) var selectionRect: CGRect?
    private var hoveredWindowRect: CGRect?
    private var history = ScreenshotAnnotationHistory()
    private var activeDraft: ScreenshotAnnotation?

    var annotations: [ScreenshotAnnotation] { history.items }

    private var currentTool: ScreenshotToolKind = .select
    private var currentColor: ScreenshotColorPreset = .red
    private var currentStrokeWidth: ScreenshotStrokeWidth = .medium

    private var dragOrigin: CGPoint = .zero
    private var isCreatingSelection = false
    private var activeResizeHandle: ScreenshotSelectionGeometry.Handle?
    private var resizeInitialRect: CGRect = .zero

    private var activeTextField: NSTextField?
    private var activeTextSelectionPoint: CGPoint = .zero
    private var trackingArea: NSTrackingArea?

    private lazy var toolbarView: ScreenshotToolbarView = {
        let view = ScreenshotToolbarView(language: language)
        view.isHidden = true
        view.onSelectTool = { [weak self] tool in
            self?.commitActiveTextField()
            self?.currentTool = tool
            self?.updateToolbarState()
            self?.refreshCursor()
        }
        view.onSelectColor = { [weak self] color in
            self?.currentColor = color
            self?.updateToolbarState()
            self?.syncActiveTextFieldAppearance()
        }
        view.onSelectStrokeWidth = { [weak self] width in
            self?.currentStrokeWidth = width
            self?.updateToolbarState()
            self?.syncActiveTextFieldAppearance()
        }
        view.onUndo = { [weak self] in self?.performUndo() }
        view.onRedo = { [weak self] in self?.performRedo() }
        view.onSave = { [weak self] in self?.onSave?() }
        view.onCopy = { [weak self] in self?.onCopyOnly?() }
        view.onCancel = { [weak self] in self?.onCancel?() }
        view.onDone = { [weak self] in self?.onConfirmStow?() }
        return view
    }()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, capture: ScreenshotCaptureSession.CapturedDisplay, language: AppLanguage) {
        self.capture = capture
        self.language = language
        super.init(frame: frame)
        wantsLayer = true
        addSubview(toolbarView)
        updateToolbarState()
        updateHoveredWindow(at: currentMouseViewPoint())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func tearDown() {
        activeTextField?.delegate = nil
        activeTextField?.removeFromSuperview()
        activeTextField = nil
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Frozen Retina display snapshot (flip locally for CGContext.draw).
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(capture.image, in: bounds)
        ctx.restoreGState()

        let activeCutout = selectionRect ?? hoveredWindowRect

        // 2. Dimming overlay outside active cutout.
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.38).cgColor)
        if let cutout = activeCutout, cutout.width >= 1, cutout.height >= 1 {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(cutout)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // 3. Window hover highlight & guidance pill when waiting for selection.
        if selectionRect == nil {
            if let hovered = hoveredWindowRect {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.setLineWidth(2.0)
                ctx.stroke(hovered.insetBy(dx: 1, dy: 1))
                ctx.restoreGState()
            }
            if !isCreatingSelection {
                drawHintPill(in: ctx)
            }
            return
        }

        guard let selection = selectionRect else { return }

        // 4. Annotations clipped to the active selection rect.
        let scaleX = bounds.width > 0 ? CGFloat(capture.image.width) / bounds.width : 1
        let scaleY = bounds.height > 0 ? CGFloat(capture.image.height) / bounds.height : 1
        let cropPixelRect = CGRect(
            x: selection.minX * scaleX,
            y: selection.minY * scaleY,
            width: selection.width * scaleX,
            height: selection.height * scaleY
        )

        var renderList = history.items
        if let activeDraft {
            renderList.append(activeDraft)
        }

        ctx.saveGState()
        ctx.clip(to: selection)
        ctx.translateBy(x: selection.minX, y: selection.minY)
        ScreenshotAnnotationRenderer.draw(
            renderList,
            in: ctx,
            baseImage: capture.image,
            cropPixelRect: cropPixelRect,
            selectionSize: selection.size,
            scale: scaleX
        )
        ctx.restoreGState()

        // 5. Selection frame, 8 resize handles, and live Retina pixel dimensions pill.
        drawSelectionChrome(selection, scaleX: scaleX, scaleY: scaleY, in: ctx)
    }

    private func drawHintPill(in ctx: CGContext) {
        let text = L10n.string("screenshot.hint.select", language: language)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.94)
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let textSize = attributed.size()

        let iconSize: CGFloat = 13
        let gap: CGFloat = 6
        let hPad: CGFloat = 14
        let vPad: CGFloat = 7
        let pillWidth = ceil(textSize.width + iconSize + gap + hPad * 2)
        let pillHeight = ceil(max(textSize.height, iconSize) + vPad * 2)
        let topInset = max(22, capture.screen.safeAreaInsets.top + 14)
        let pillRect = CGRect(
            x: floor((bounds.width - pillWidth) * 0.5),
            y: topInset,
            width: pillWidth,
            height: pillHeight
        )

        let path = CGPath(roundedRect: pillRect, cornerWidth: pillHeight * 0.5, cornerHeight: pillHeight * 0.5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.84).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        if let symbol = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil) {
            let configured = symbol.withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) ?? symbol
            configured.isTemplate = true
            let iconRect = NSRect(
                x: pillRect.minX + hPad,
                y: pillRect.minY + (pillHeight - iconSize) * 0.5,
                width: iconSize,
                height: iconSize
            )
            NSColor.white.withAlphaComponent(0.9).set()
            configured.draw(in: iconRect)
        }

        let textPoint = NSPoint(
            x: pillRect.minX + hPad + iconSize + gap,
            y: pillRect.minY + (pillHeight - textSize.height) * 0.5
        )
        attributed.draw(at: textPoint)
    }

    private func drawSelectionChrome(
        _ selection: CGRect,
        scaleX: CGFloat,
        scaleY: CGFloat,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        // Subtle outer contrast border + crisp 1.5pt white selection border.
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        ctx.setLineWidth(2.5)
        ctx.stroke(selection)

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.96).cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(selection)

        // 8 resize handles (7x7 circular handles).
        let handlePoints: [CGPoint] = [
            CGPoint(x: selection.minX, y: selection.minY),
            CGPoint(x: selection.midX, y: selection.minY),
            CGPoint(x: selection.maxX, y: selection.minY),
            CGPoint(x: selection.maxX, y: selection.midY),
            CGPoint(x: selection.maxX, y: selection.maxY),
            CGPoint(x: selection.midX, y: selection.maxY),
            CGPoint(x: selection.minX, y: selection.maxY),
            CGPoint(x: selection.minX, y: selection.midY)
        ]

        let handleDiameter: CGFloat = 7
        let handleRadius = handleDiameter * 0.5
        for center in handlePoints {
            let handleRect = CGRect(
                x: center.x - handleRadius,
                y: center.y - handleRadius,
                width: handleDiameter,
                height: handleDiameter
            )
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: handleRect)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.60).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: handleRect)
        }
        ctx.restoreGState()

        // Pixel dimension pill (`W × H`).
        let pixelW = max(1, Int((selection.width * scaleX).rounded()))
        let pixelH = max(1, Int((selection.height * scaleY).rounded()))
        let label = "\(pixelW) × \(pixelH)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ]
        let attributed = NSAttributedString(string: label, attributes: attrs)
        let textSize = attributed.size()
        let pillWidth = ceil(textSize.width + 14)
        let pillHeight = ceil(textSize.height + 6)
        let pillY: CGFloat = selection.minY >= pillHeight + 10
            ? selection.minY - pillHeight - 6
            : min(bounds.maxY - pillHeight - 6, selection.minY + 8)
        let pillX = min(max(8, selection.minX), max(8, bounds.maxX - pillWidth - 8))
        let pillRect = CGRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)

        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.84).cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(pillPath)
        ctx.strokePath()
        ctx.restoreGState()

        attributed.draw(
            at: NSPoint(
                x: pillRect.minX + 7,
                y: pillRect.minY + (pillHeight - textSize.height) * 0.5
            )
        )
    }

    // MARK: - Mouse & Keyboard Interaction

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !toolbarView.isHidden && toolbarView.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }

        if selectionRect == nil {
            updateHoveredWindow(at: point)
            NSCursor.crosshair.set()
        } else {
            refreshCursor(at: point)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if let textField = activeTextField {
            if textField.frame.contains(point) {
                return
            }
            commitActiveTextField()
        }

        guard let selection = selectionRect else {
            dragOrigin = point
            isCreatingSelection = true
            toolbarView.isHidden = true
            return
        }

        if let handle = ScreenshotSelectionGeometry.hitTestHandle(at: point, rect: selection, handleRadius: 8) {
            if handle != .body || currentTool == .select {
                activeResizeHandle = handle
                resizeInitialRect = selection
                dragOrigin = point
                refreshCursor(at: point)
                return
            }

            let localPoint = clampedSelectionLocalPoint(fromViewPoint: point, selection: selection)
            if currentTool == .text {
                beginInlineText(atViewPoint: point, selection: selection)
                return
            }

            let initialPoints = currentTool == .pen ? [localPoint] : []
            activeDraft = ScreenshotAnnotation(
                kind: currentTool,
                color: currentColor,
                lineWidth: currentStrokeWidth.rawValue,
                startPoint: localPoint,
                endPoint: localPoint,
                points: initialPoints
            )
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if isCreatingSelection {
            let distance = hypot(point.x - dragOrigin.x, point.y - dragOrigin.y)
            if distance >= 4 || selectionRect != nil {
                hoveredWindowRect = nil
                selectionRect = ScreenshotSelectionGeometry.normalizedRect(from: dragOrigin, to: point, clampedTo: bounds)
                needsDisplay = true
            }
            return
        }

        if let handle = activeResizeHandle {
            let delta = CGSize(width: point.x - dragOrigin.x, height: point.y - dragOrigin.y)
            selectionRect = ScreenshotSelectionGeometry.resizedRect(
                resizeInitialRect,
                handle: handle,
                delta: delta,
                minSize: 24,
                clampedTo: bounds
            )
            repositionToolbar()
            needsDisplay = true
            return
        }

        if var draft = activeDraft, let selection = selectionRect {
            let localPoint = clampedSelectionLocalPoint(fromViewPoint: point, selection: selection)
            draft.endPoint = localPoint
            if draft.kind == .pen {
                if let last = draft.points.last {
                    if hypot(localPoint.x - last.x, localPoint.y - last.y) >= 1.5 {
                        draft.points.append(localPoint)
                    }
                } else {
                    draft.points.append(localPoint)
                }
            }
            activeDraft = draft
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if isCreatingSelection {
            isCreatingSelection = false
            let distance = hypot(point.x - dragOrigin.x, point.y - dragOrigin.y)
            if distance < 4, let hovered = hoveredWindowRect, hovered.width >= 12, hovered.height >= 12 {
                selectionRect = hovered
                hoveredWindowRect = nil
            } else if let current = selectionRect, current.width < 12 || current.height < 12 {
                selectionRect = nil
            }

            if selectionRect != nil {
                toolbarView.isHidden = false
                repositionToolbar()
                updateToolbarState()
            }
            needsDisplay = true
            refreshCursor(at: point)
            return
        }

        if activeResizeHandle != nil {
            activeResizeHandle = nil
            repositionToolbar()
            refreshCursor(at: point)
            return
        }

        if let draft = activeDraft {
            activeDraft = nil
            let isMeaningful: Bool
            if draft.kind == .pen {
                isMeaningful = !draft.points.isEmpty
            } else {
                isMeaningful = hypot(draft.endPoint.x - draft.startPoint.x, draft.endPoint.y - draft.startPoint.y) >= 3
            }
            if isMeaningful {
                history.push(draft)
                updateToolbarState()
            }
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        if handleWindowKeyEquivalent(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if activeTextField != nil {
            cancelActiveTextField()
        } else {
            onCancel?()
        }
    }

    func handleWindowKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode

        // Esc
        if keyCode == 53 {
            if activeTextField != nil {
                cancelActiveTextField()
            } else {
                onCancel?()
            }
            return true
        }

        // While editing inline text, let standard field editor shortcuts (Cmd+C/V/Z/A) work normally.
        if activeTextField != nil {
            return false
        }

        // Return / Keypad Enter
        if (keyCode == 36 || keyCode == 76), flags.isEmpty, selectionRect != nil {
            onConfirmStow?()
            return true
        }

        let char = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command {
            if char == "z" {
                performUndo()
                return true
            }
            if char == "c", selectionRect != nil {
                onCopyOnly?()
                return true
            }
            if char == "s", selectionRect != nil {
                onSave?()
                return true
            }
        } else if flags == [.command, .shift], char == "z" {
            performRedo()
            return true
        }

        return false
    }

    // MARK: - Inline Text Editing

    private func beginInlineText(atViewPoint point: CGPoint, selection: CGRect) {
        commitActiveTextField()

        let fontSize = textFontSize(for: currentStrokeWidth)
        let maxX = max(selection.minX + 4, selection.maxX - 80)
        let maxY = max(selection.minY + 4, selection.maxY - fontSize - 10)
        let clampedX = min(max(selection.minX + 4, point.x), maxX)
        let clampedY = min(max(selection.minY + 4, point.y - fontSize * 0.5), maxY)
        let availableWidth = max(72, min(320, selection.maxX - clampedX - 4))
        let fieldHeight = ceil(fontSize + 10)

        activeTextSelectionPoint = CGPoint(x: clampedX - selection.minX, y: clampedY - selection.minY)

        let field = NSTextField(frame: NSRect(x: clampedX, y: clampedY, width: availableWidth, height: fieldHeight))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.delegate = self
        field.wantsLayer = true
        field.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
        field.layer?.cornerRadius = 4
        field.layer?.borderWidth = 1
        field.layer?.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
        field.placeholderString = L10n.string("screenshot.tool.text", language: language)

        addSubview(field)
        activeTextField = field
        syncActiveTextFieldAppearance()
        window?.makeFirstResponder(field)
    }

    private func syncActiveTextFieldAppearance() {
        guard let field = activeTextField else { return }
        let c = currentColor.rgba
        field.textColor = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        field.font = NSFont.systemFont(ofSize: textFontSize(for: currentStrokeWidth), weight: .semibold)
    }

    func commitActiveTextField() {
        guard let field = activeTextField else { return }
        let value = field.stringValue.trimmingCharacters(in: .newlines)
        field.delegate = nil
        field.removeFromSuperview()
        activeTextField = nil
        window?.makeFirstResponder(self)

        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let annotation = ScreenshotAnnotation(
                kind: .text,
                color: currentColor,
                lineWidth: currentStrokeWidth.rawValue,
                startPoint: activeTextSelectionPoint,
                endPoint: activeTextSelectionPoint,
                text: value,
                fontSize: textFontSize(for: currentStrokeWidth)
            )
            history.push(annotation)
            updateToolbarState()
            needsDisplay = true
        }
    }

    private func cancelActiveTextField() {
        guard let field = activeTextField else { return }
        field.delegate = nil
        field.removeFromSuperview()
        activeTextField = nil
        window?.makeFirstResponder(self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        _ = control
        _ = textView
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitActiveTextField()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveTextField()
            return true
        }
        return false
    }

    // MARK: - Helpers

    private func performUndo() {
        if history.undo() {
            updateToolbarState()
            needsDisplay = true
        }
    }

    private func performRedo() {
        if history.redo() {
            updateToolbarState()
            needsDisplay = true
        }
    }

    private func updateToolbarState() {
        toolbarView.updateState(
            selectedTool: currentTool,
            selectedColor: currentColor,
            selectedWidth: currentStrokeWidth,
            canUndo: history.canUndo,
            canRedo: history.canRedo
        )
    }

    private func repositionToolbar() {
        guard let selection = selectionRect else {
            toolbarView.isHidden = true
            return
        }
        toolbarView.layoutSubtreeIfNeeded()
        let size = toolbarView.fittingSize
        let margin: CGFloat = 12

        let x = min(
            max(bounds.minX + margin, floor(selection.midX - size.width * 0.5)),
            max(bounds.minX + margin, bounds.maxX - size.width - margin)
        )

        let preferredBelowY = selection.maxY + margin
        let preferredAboveY = selection.minY - size.height - margin
        let y: CGFloat
        if preferredBelowY + size.height <= bounds.maxY - margin {
            y = preferredBelowY
        } else if preferredAboveY >= bounds.minY + margin {
            y = preferredAboveY
        } else {
            y = min(bounds.maxY - size.height - 16, max(bounds.minY + margin, selection.maxY - size.height - 16))
        }

        toolbarView.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        toolbarView.isHidden = false
    }

    private func updateHoveredWindow(at viewPoint: CGPoint) {
        let screenPoint = CGPoint(
            x: capture.screen.frame.minX + viewPoint.x,
            y: capture.screen.frame.maxY - viewPoint.y
        )
        let candidate = ScreenshotWindowCandidate.topMostWindow(at: screenPoint, from: capture.windowCandidates)
        let nextRect: CGRect?
        if let frame = candidate?.frame {
            let viewRect = ScreenshotSelectionGeometry.flippedViewRect(
                fromGlobalAppKitRect: frame,
                in: capture.screen.frame
            ).intersection(bounds)
            nextRect = viewRect.isNull ? nil : viewRect
        } else {
            nextRect = nil
        }

        if nextRect != hoveredWindowRect {
            hoveredWindowRect = nextRect
            needsDisplay = true
        }
    }

    private func currentMouseViewPoint() -> CGPoint {
        let screenPoint = NSEvent.mouseLocation
        return CGPoint(
            x: screenPoint.x - capture.screen.frame.minX,
            y: capture.screen.frame.maxY - screenPoint.y
        )
    }

    private func clampedSelectionLocalPoint(fromViewPoint point: CGPoint, selection: CGRect) -> CGPoint {
        let cx = min(max(point.x, selection.minX), selection.maxX) - selection.minX
        let cy = min(max(point.y, selection.minY), selection.maxY) - selection.minY
        return CGPoint(x: cx, y: cy)
    }

    private func textFontSize(for width: ScreenshotStrokeWidth) -> CGFloat {
        switch width {
        case .thin: return 14
        case .medium: return 18
        case .thick: return 24
        }
    }

    private func refreshCursor(at point: CGPoint? = nil) {
        let pt = point ?? currentMouseViewPoint()
        if !toolbarView.isHidden && toolbarView.frame.contains(pt) {
            NSCursor.arrow.set()
            return
        }
        guard let selection = selectionRect else {
            NSCursor.crosshair.set()
            return
        }
        if activeResizeHandle == .body {
            NSCursor.closedHand.set()
            return
        }
        guard let handle = ScreenshotSelectionGeometry.hitTestHandle(at: pt, rect: selection, handleRadius: 8) else {
            NSCursor.arrow.set()
            return
        }
        switch handle {
        case .left, .right:
            NSCursor.resizeLeftRight.set()
        case .top, .bottom:
            NSCursor.resizeUpDown.set()
        case .topLeft, .topRight, .bottomRight, .bottomLeft:
            NSCursor.crosshair.set()
        case .body:
            switch currentTool {
            case .select:
                NSCursor.openHand.set()
            case .text:
                NSCursor.iBeam.set()
            case .arrow, .ellipse, .rectangle, .pen, .mosaic:
                NSCursor.crosshair.set()
            }
        }
    }
}

// MARK: - Floating Liquid-Glass Toolbar

@MainActor
private final class ScreenshotToolbarView: NSVisualEffectView {
    var onSelectTool: ((ScreenshotToolKind) -> Void)?
    var onSelectColor: ((ScreenshotColorPreset) -> Void)?
    var onSelectStrokeWidth: ((ScreenshotStrokeWidth) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onSave: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?

    private var toolButtons: [(ScreenshotToolKind, NSButton)] = []
    private var colorButtons: [(ScreenshotColorPreset, ScreenshotSwatchButton)] = []
    private var widthButtons: [(ScreenshotStrokeWidth, ScreenshotStrokeButton)] = []
    private var undoButton: NSButton!
    private var redoButton: NSButton!

    init(language: AppLanguage) {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let toolSpecs: [(ScreenshotToolKind, String, String)] = [
            (.select, "crop", L10n.string("screenshot.tool.select", language: language)),
            (.arrow, "arrow.up.right", L10n.string("screenshot.tool.arrow", language: language)),
            (.ellipse, "circle", L10n.string("screenshot.tool.ellipse", language: language)),
            (.rectangle, "rectangle", L10n.string("screenshot.tool.rectangle", language: language)),
            (.pen, "scribble.variable", L10n.string("screenshot.tool.pen", language: language)),
            (.mosaic, "checkerboard.rectangle", L10n.string("screenshot.tool.mosaic", language: language)),
            (.text, "textformat", L10n.string("screenshot.tool.text", language: language))
        ]

        for (kind, symbol, tooltip) in toolSpecs {
            let btn = makeIconButton(symbolName: symbol, tooltip: tooltip)
            btn.target = self
            btn.action = #selector(handleToolTap(_:))
            btn.tag = toolButtons.count
            toolButtons.append((kind, btn))
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(makeSeparator())

        for preset in ScreenshotColorPreset.allCases {
            let swatch = ScreenshotSwatchButton(preset: preset)
            swatch.target = self
            swatch.action = #selector(handleColorTap(_:))
            swatch.tag = colorButtons.count
            colorButtons.append((preset, swatch))
            stack.addArrangedSubview(swatch)
        }

        stack.addArrangedSubview(makeSeparator())

        for widthPreset in ScreenshotStrokeWidth.allCases {
            let dotButton = ScreenshotStrokeButton(preset: widthPreset)
            dotButton.target = self
            dotButton.action = #selector(handleWidthTap(_:))
            dotButton.tag = widthButtons.count
            widthButtons.append((widthPreset, dotButton))
            stack.addArrangedSubview(dotButton)
        }

        stack.addArrangedSubview(makeSeparator())

        undoButton = makeIconButton(
            symbolName: "arrow.uturn.backward",
            tooltip: L10n.string("screenshot.action.undo", language: language)
        )
        undoButton.target = self
        undoButton.action = #selector(handleUndo)
        stack.addArrangedSubview(undoButton)

        redoButton = makeIconButton(
            symbolName: "arrow.uturn.forward",
            tooltip: L10n.string("screenshot.action.redo", language: language)
        )
        redoButton.target = self
        redoButton.action = #selector(handleRedo)
        stack.addArrangedSubview(redoButton)

        stack.addArrangedSubview(makeSeparator())

        let saveButton = makeIconButton(
            symbolName: "square.and.arrow.down",
            tooltip: L10n.string("screenshot.action.save", language: language)
        )
        saveButton.target = self
        saveButton.action = #selector(handleSave)
        stack.addArrangedSubview(saveButton)

        let copyButton = makeIconButton(
            symbolName: "doc.on.doc",
            tooltip: L10n.string("screenshot.action.copy", language: language)
        )
        copyButton.target = self
        copyButton.action = #selector(handleCopy)
        stack.addArrangedSubview(copyButton)

        let cancelButton = makeIconButton(
            symbolName: "xmark",
            tooltip: L10n.string("screenshot.action.cancel", language: language)
        )
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        stack.addArrangedSubview(cancelButton)

        let doneButton = makeDoneButton(title: L10n.string("screenshot.action.stow", language: language))
        doneButton.target = self
        doneButton.action = #selector(handleDone)
        stack.addArrangedSubview(doneButton)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateState(
        selectedTool: ScreenshotToolKind,
        selectedColor: ScreenshotColorPreset,
        selectedWidth: ScreenshotStrokeWidth,
        canUndo: Bool,
        canRedo: Bool
    ) {
        for (kind, button) in toolButtons {
            let active = kind == selectedTool
            button.layer?.backgroundColor = active
                ? NSColor.white.withAlphaComponent(0.20).cgColor
                : NSColor.clear.cgColor
            button.contentTintColor = active ? .white : NSColor.white.withAlphaComponent(0.76)
        }
        for (preset, button) in colorButtons {
            button.isSelectedSwatch = (preset == selectedColor)
        }
        for (preset, button) in widthButtons {
            button.isSelectedWidth = (preset == selectedWidth)
        }
        undoButton.isEnabled = canUndo
        undoButton.alphaValue = canUndo ? 1.0 : 0.36
        redoButton.isEnabled = canRedo
        redoButton.alphaValue = canRedo ? 1.0 : 0.36
    }

    private func makeIconButton(symbolName: String, tooltip: String) -> NSButton {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryChange)
        button.toolTip = tooltip
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.cornerCurve = .continuous
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.contentTintColor = NSColor.white.withAlphaComponent(0.84)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 26)
        ])
        return button
    }

    private func makeDoneButton(title: String) -> NSButton {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryChange)
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        button.layer?.cornerRadius = 8
        button.layer?.cornerCurve = .continuous
        button.title = " \(title)"
        button.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.contentTintColor = .white
        button.attributedTitle = NSAttributedString(
            string: " \(title) ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 26),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 78)
        ])
        return button
    }

    private func makeSeparator() -> NSView {
        let sep = NSView(frame: .zero)
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sep.widthAnchor.constraint(equalToConstant: 1),
            sep.heightAnchor.constraint(equalToConstant: 18)
        ])
        return sep
    }

    @objc private func handleToolTap(_ sender: NSButton) {
        guard toolButtons.indices.contains(sender.tag) else { return }
        onSelectTool?(toolButtons[sender.tag].0)
    }

    @objc private func handleColorTap(_ sender: NSButton) {
        guard colorButtons.indices.contains(sender.tag) else { return }
        onSelectColor?(colorButtons[sender.tag].0)
    }

    @objc private func handleWidthTap(_ sender: NSButton) {
        guard widthButtons.indices.contains(sender.tag) else { return }
        onSelectStrokeWidth?(widthButtons[sender.tag].0)
    }

    @objc private func handleUndo() { onUndo?() }
    @objc private func handleRedo() { onRedo?() }
    @objc private func handleSave() { onSave?() }
    @objc private func handleCopy() { onCopy?() }
    @objc private func handleCancel() { onCancel?() }
    @objc private func handleDone() { onDone?() }
}

// MARK: - Toolbar Custom Controls

@MainActor
private final class ScreenshotSwatchButton: NSButton {
    let preset: ScreenshotColorPreset
    var isSelectedSwatch: Bool = false {
        didSet {
            if oldValue != isSelectedSwatch {
                needsDisplay = true
            }
        }
    }

    init(preset: ScreenshotColorPreset) {
        self.preset = preset
        super.init(frame: .zero)
        isBordered = false
        title = ""
        toolTip = preset.rawValue.capitalized
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let dotRect = bounds.insetBy(dx: 4, dy: 4)
        let c = preset.rgba
        let fillColor = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        fillColor.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        if preset == .black || preset == .white {
            NSColor.white.withAlphaComponent(0.28).setStroke()
            let border = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            border.stroke()
        }

        if isSelectedSwatch {
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
            ring.lineWidth = 1.75
            ring.stroke()
        }
    }
}

@MainActor
private final class ScreenshotStrokeButton: NSButton {
    let preset: ScreenshotStrokeWidth
    var isSelectedWidth: Bool = false {
        didSet {
            if oldValue != isSelectedWidth {
                layer?.backgroundColor = isSelectedWidth
                    ? NSColor.white.withAlphaComponent(0.20).cgColor
                    : NSColor.clear.cgColor
                needsDisplay = true
            }
        }
    }

    init(preset: ScreenshotStrokeWidth) {
        self.preset = preset
        super.init(frame: .zero)
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let diameter: CGFloat
        switch preset {
        case .thin: diameter = 4.5
        case .medium: diameter = 7.0
        case .thick: diameter = 10.5
        }
        let dotRect = NSRect(
            x: (bounds.width - diameter) * 0.5,
            y: (bounds.height - diameter) * 0.5,
            width: diameter,
            height: diameter
        )
        let alpha: CGFloat = isSelectedWidth ? 0.96 : 0.68
        NSColor.white.withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }
}
