import AppKit
import CoreGraphics
import SaumCore
import UniformTypeIdentifiers

// MARK: - Interactive Selection & Annotation Canvas

@MainActor
final class ScreenshotCanvasView: NSView, NSTextFieldDelegate {
    var onConfirmStow: (() -> Void)?
    var onCopyOnly: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPickColor: ((PickedPixelColor, PickedColorFormat) -> Void)?
    var onOCR: (() -> Void)?
    var onScrollCapture: (() -> Void)?
    var onRecord: (() -> Void)?

    let capture: ScreenshotCaptureSession.CapturedDisplay
    let language: AppLanguage
    let isStowEnabled: Bool

    var selectionRect: CGRect? {
        didSet {
            let containsMosaic = history.items.contains { $0.kind == .mosaic }
            if oldValue != selectionRect {
                if containsMosaic { mosaicCache.removeAll() }
                activeMosaicBacking = nil
            }
            if let old = oldValue, let current = selectionRect, old.origin != current.origin {
                let dx = old.minX - current.minX
                let dy = old.minY - current.minY
                if dx != 0 || dy != 0 { history.rebase(from: old.origin, to: current.origin) }
                activeDraft = activeDraft?.translated(by: CGSize(
                    width: dx, height: dy
                ))
            }
        }
    }
    var onPin: (() -> Void)?
    var selectedAnnotationID: UUID?
    var annotationDragInitial: ScreenshotAnnotation?
    var annotationDragItems: [ScreenshotAnnotation] = []
    var spaceHeld = false
    var lastSelectionDragPoint: CGPoint?
    var discardDeadline: TimeInterval = 0
    var inlineToast: NSTextField?
    var inlineToastTask: Task<Void, Never>?
    var steppedColorPoint: CGPoint?
    var previousEyedropperDirtyRect: CGRect?
    var colorScrollDelta: CGFloat = 0
    var hoveredWindowRect: CGRect?
    var history = ScreenshotAnnotationHistory()
    var activeDraft: ScreenshotAnnotation? {
        didSet {
            if activeDraft == nil {
                activePenPath = nil
            }
        }
    }
    var activePenPath: CGMutablePath?
    var activeMosaicBacking: CGImage?
    var mosaicCache = ScreenshotMosaicCache()

    var annotations: [ScreenshotAnnotation] { history.items }

    var currentTool: ScreenshotToolKind = .select
    var currentColor: ScreenshotColorPreset = .red
    var currentStrokeWidth: ScreenshotStrokeWidth = .medium
    var colorFormat: PickedColorFormat = .hex

    var dragOrigin: CGPoint = .zero
    var isCreatingSelection = false
    var activeResizeHandle: ScreenshotSelectionGeometry.Handle?
    var resizeInitialRect: CGRect = .zero

    var activeTextField: NSTextField?
    var activeTextSelectionPoint: CGPoint = .zero
    var trackingArea: NSTrackingArea?

    lazy var toolbarView: ScreenshotToolbarView = {
        let view = ScreenshotToolbarView(language: language, isStowEnabled: isStowEnabled)
        view.isHidden = true
        view.onSelectTool = { [weak self] tool in
            guard let self else { return }
            self.commitActiveTextField()
            self.currentTool = (tool == .eyedropper && self.currentTool == .eyedropper) ? .select : tool
            self.selectedAnnotationID = nil
            self.discardDeadline = 0
            self.updateToolbarState()
            self.refreshCursor()
            self.needsDisplay = true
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
        view.onPin = { [weak self] in self?.onPin?() }
        view.onCopy = { [weak self] in self?.onCopyOnly?() }
        view.onOCR = { [weak self] in self?.onOCR?() }
        view.onScrollCapture = { [weak self] in self?.onScrollCapture?() }
        view.onRecord = { [weak self] in self?.onRecord?() }
        view.onCancel = { [weak self] in self?.onCancel?() }
        view.onDone = { [weak self] in self?.onConfirmStow?() }
        return view
    }()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        frame: NSRect,
        capture: ScreenshotCaptureSession.CapturedDisplay,
        language: AppLanguage,
        isStowEnabled: Bool
    ) {
        self.capture = capture
        self.language = language
        self.isStowEnabled = isStowEnabled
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

    func setOCRBusy(_ busy: Bool) {
        toolbarView.setOCRBusy(busy)
    }

    func tearDown() {
        inlineToastTask?.cancel()
        inlineToastTask = nil
        inlineToast?.removeFromSuperview()
        activeDraft = nil
        mosaicCache.removeAll()
        activeMosaicBacking = nil
        tearDownColorPicker()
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
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: dirtyRect)

        // 1. Frozen Retina display snapshot (flip locally for CGContext.draw).
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(capture.image, in: bounds)
        ctx.restoreGState()

        let activeCutout = selectionRect ?? hoveredWindowRect

        // 2. Dimming overlay outside active cutout (disabled while picking true screen colors).
        if currentTool != .eyedropper {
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
        }

        // 3. Window hover highlight & guidance pill when waiting for selection.
        if selectionRect == nil {
            if currentTool != .eyedropper {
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
            }
            drawColorPicker(in: ctx)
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

        var renderList = history.items.filter { $0.id != annotationDragInitial?.id }
        if let activeDraft {
            renderList.append(activeDraft)
        }
        if activeDraft?.kind == .mosaic, activeMosaicBacking == nil {
            activeMosaicBacking = ScreenshotAnnotationRenderer.makeMosaicBacking(
                image: capture.image,
                cropPixelRect: cropPixelRect,
                selectionSize: selection.size,
                blockSize: max(8, min(18, currentStrokeWidth.rawValue * 2.5))
            )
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
            scale: scaleX,
            selectionOrigin: selection.origin,
            uncachedMosaicID: activeDraft?.kind == .mosaic ? activeDraft?.id : nil,
            activeMosaicBacking: activeMosaicBacking,
            mosaicCache: &mosaicCache,
            incrementalPenID: activeDraft?.kind == .pen ? activeDraft?.id : nil,
            incrementalPenPath: activePenPath
        )
        ctx.restoreGState()

        // 5. Selection frame, 8 resize handles, and live Retina pixel dimensions pill.
        drawAnnotationSelection(in: ctx, selection: selection)
        drawSelectionChrome(selection, scaleX: scaleX, scaleY: scaleY, in: ctx)
        drawColorPicker(in: ctx)
    }

    func drawHintPill(in ctx: CGContext) {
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

    func drawSelectionChrome(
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

    private func invalidateEyedropper(at point: CGPoint) {
        let rect = CGRect(x: point.x - 44, y: point.y - 44, width: 88, height: 88)
        setNeedsDisplay(previousEyedropperDirtyRect.map { $0.union(rect) } ?? rect)
        previousEyedropperDirtyRect = rect
    }

    override func mouseMoved(with event: NSEvent) {
        steppedColorPoint = nil
        let point = convert(event.locationInWindow, from: nil)
        if !toolbarView.isHidden && toolbarView.frame.contains(point) {
            if currentTool == .eyedropper {
                invalidateEyedropper(at: point)
            }
            NSCursor.arrow.set()
            return
        }
        if currentTool == .eyedropper {
            invalidateEyedropper(at: point)
            NSCursor.crosshair.set()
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
        discardDeadline = 0
        let point = convert(event.locationInWindow, from: nil)
        if !toolbarView.isHidden && toolbarView.frame.contains(point) {
            return
        }
        if currentTool == .eyedropper {
            pickColor(at: steppedColorPoint ?? point, stay: event.modifierFlags.contains(.shift))
            return
        }

        if let textField = activeTextField {
            if textField.frame.contains(point) {
                return
            }
            commitActiveTextField()
        }

        if beginSelectionEditing(at: point, event: event) { return }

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

            let initialPoints = currentTool == .pen || (currentTool == .mosaic && event.modifierFlags.contains(.option))
                ? [localPoint] : []
            activeDraft = ScreenshotAnnotation(
                kind: currentTool,
                color: currentColor,
                lineWidth: currentStrokeWidth.rawValue,
                startPoint: localPoint,
                endPoint: localPoint,
                points: initialPoints,
                stepNumber: ScreenshotAnnotation.nextStepNumber(in: history.items)
            )
            if currentTool == .pen {
                let path = CGMutablePath()
                path.move(to: localPoint)
                activePenPath = path
            }
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if activeTextField != nil {
            commitActiveTextField()
        } else if activeDraft != nil {
            activeDraft = nil
            activeMosaicBacking = nil
            annotationDragInitial = nil
            annotationDragItems = []
            needsDisplay = true
        } else if selectedAnnotationID != nil {
            selectedAnnotationID = nil
            annotationDragInitial = nil
            annotationDragItems = []
            updateToolbarState()
            needsDisplay = true
        } else if currentTool != .select {
            currentTool = .select
            updateToolbarState()
            refreshCursor()
            needsDisplay = true
        } else {
            handleEscape()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if currentTool == .eyedropper {
            needsDisplay = true
            return
        }

        if dragSelectedAnnotation(to: point) { return }
        if isCreatingSelection {
            if translateNewSelection(to: point) { return }
            lastSelectionDragPoint = point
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
            draft.endPoint = constrainedEndpoint(localPoint, draft: draft, flags: event.modifierFlags)
            if draft.kind == .pen || (draft.kind == .mosaic && !draft.points.isEmpty) {
                if let last = draft.points.last {
                    if hypot(localPoint.x - last.x, localPoint.y - last.y) >= 1.5 {
                        draft.points.append(localPoint)
                        appendActivePenPath(to: draft.points)
                    }
                } else {
                    draft.points.append(localPoint)
                    appendActivePenPath(to: draft.points)
                }
            }
            activeDraft = draft
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        activeMosaicBacking = nil

        if finishAnnotationDrag() { return }
        if isCreatingSelection {
            lastSelectionDragPoint = nil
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
            activeMosaicBacking = nil
            let isMeaningful: Bool
            if draft.kind == .pen || draft.kind == .step || (draft.kind == .mosaic && !draft.points.isEmpty) {
                isMeaningful = draft.kind == .step || !draft.points.isEmpty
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

    private func appendActivePenPath(to points: [CGPoint]) {
        guard points.count >= 3, let path = activePenPath else { return }
        let firstIndex = points.count == 3 ? 1 : points.count - 1
        for index in firstIndex ..< points.count {
            let control = points[index - 1]
            let next = points[index]
            let midpoint = CGPoint(x: (control.x + next.x) * 0.5, y: (control.y + next.y) * 0.5)
            path.addQuadCurve(to: midpoint, control: control)
        }
    }

    override func keyDown(with event: NSEvent) {
        if handleWindowKeyEquivalent(event) {
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        handleEscape()
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false } else { super.keyUp(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        if currentTool == .eyedropper {
            cycleColorFormat(for: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    func handleWindowKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if handleColorPickerKey(event) { return true }
        if handleEditingKey(event) { return true }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if activeTextField == nil, flags.isEmpty, selectionRect != nil {
            if key == "o" {
                onOCR?()
                return true
            }
            if key == "l" {
                onScrollCapture?()
                return true
            }
            if key == "r" {
                onRecord?()
                return true
            }
        }
        let keyCode = event.keyCode

        // Esc
        if keyCode == 53 {
            if let editor = activeTextField?.currentEditor() as? NSTextView, editor.hasMarkedText() {
                return false
            }
            handleEscape()
            return true
        }

        // While editing inline text, let standard field editor shortcuts (Cmd+C/V/Z/A) work normally.
        if activeTextField != nil {
            return false
        }

        // Return / Keypad Enter copies to clipboard by default.
        if (keyCode == 36 || keyCode == 76), flags.isEmpty, selectionRect != nil {
            onCopyOnly?()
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

}
