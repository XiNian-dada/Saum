import AppKit
import CoreGraphics
import SaumCore
import UniformTypeIdentifiers

// MARK: - Interactive Selection & Annotation Canvas

/// Architecture: owns selection, annotation drafts, input routing, and one flipped view-local coordinate space.
/// Troubleshooting: dispose pending editors, tracking areas, and mosaic state in tearDown before releasing capture.
@MainActor
final class ScreenshotCanvasView: NSView, NSTextFieldDelegate {
    static let resizeHandleHitRadius: CGFloat = 11

    var onConfirmStow: (() -> Void)?
    var onCopyOnly: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPickColor: ((PickedPixelColor, PickedColorFormat) -> Void)?
    var onOCR: (() -> Void)?
    var onScrollCapture: (() -> Void)?
    var onRecord: (() -> Void)?
    var onActivateDisplay: (() -> Void)?

    let capture: ScreenshotCaptureSession.CapturedDisplay
    let language: AppLanguage
    let isStowEnabled: Bool
    var showsHintPill: Bool {
        didSet {
            if oldValue != showsHintPill {
                needsDisplay = true
            }
        }
    }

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
    private(set) var eyedropperOverlay: EyedropperOverlay?
    private var previousEyedropperDirtyRect: CGRect?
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

    var currentTool: ScreenshotToolKind = .select {
        didSet {
            if currentTool == .eyedropper, oldValue != .eyedropper {
                invalidateEyedropper(at: currentMouseViewPoint())
            } else if currentTool != .eyedropper, oldValue == .eyedropper {
                steppedColorPoint = nil
                invalidateEyedropper(at: nil)
            }
        }
    }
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
            self.refreshToolAppearance()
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
        isStowEnabled: Bool,
        showsHintPill: Bool = true
    ) {
        self.capture = capture
        self.language = language
        self.isStowEnabled = isStowEnabled
        self.showsHintPill = showsHintPill
        super.init(frame: frame)
        wantsLayer = true
        addSubview(toolbarView)
        updateToolbarState()
        if showsHintPill {
            updateHoveredWindow(at: currentMouseViewPoint())
        }
    }

    func setActiveDisplay(_ active: Bool) {
        showsHintPill = active
        if !active {
            if hoveredWindowRect != nil {
                hoveredWindowRect = nil
                needsDisplay = true
            }
            if currentTool == .eyedropper {
                currentTool = .select
                needsDisplay = true
            }
        } else if selectionRect == nil {
            updateHoveredWindow(at: currentMouseViewPoint())
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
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
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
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
                if !isCreatingSelection && showsHintPill {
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

    // MARK: - Mouse & Keyboard Interaction

    func invalidateEyedropper(at point: CGPoint?) {
        eyedropperOverlay = point.flatMap { makeEyedropperOverlay(at: $0) }
        let rect = eyedropperOverlay.map {
            $0.loupeRect.union($0.capsuleRect).insetBy(dx: -2, dy: -2).intersection(bounds)
        }
        let dirty = (previousEyedropperDirtyRect ?? .null).union(rect ?? .null).intersection(bounds)
        previousEyedropperDirtyRect = rect
        if !dirty.isEmpty { setNeedsDisplay(dirty) }
    }

    override func mouseEntered(with event: NSEvent) {
        if !showsHintPill && selectionRect == nil {
            onActivateDisplay?()
        }
        if currentTool == .eyedropper {
            invalidateEyedropper(at: convert(event.locationInWindow, from: nil))
        }
    }

    override func mouseExited(with event: NSEvent) {
        if currentTool == .eyedropper {
            steppedColorPoint = nil
            invalidateEyedropper(at: nil)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        if !showsHintPill && selectionRect == nil {
            onActivateDisplay?()
        }
        guard showsHintPill else { return }
        steppedColorPoint = nil
        let point = convert(event.locationInWindow, from: nil)
        if currentTool == .eyedropper { invalidateEyedropper(at: point) }
        if !toolbarView.isHidden && toolbarView.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }
        if currentTool == .eyedropper {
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
        if !showsHintPill && selectionRect == nil {
            onActivateDisplay?()
        }
        guard showsHintPill else { return }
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

        if let handle = ScreenshotSelectionGeometry.hitTestHandle(at: point, rect: selection, handleRadius: Self.resizeHandleHitRadius) {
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
        if !showsHintPill && selectionRect == nil {
            onActivateDisplay?()
        }
        guard showsHintPill else { return }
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
            refreshToolbarAndDisplay()
        } else if currentTool != .select {
            currentTool = .select
            refreshToolAppearance()
        } else {
            handleEscape()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if currentTool == .eyedropper {
            invalidateEyedropper(at: steppedColorPoint ?? point)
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
            let previousDraft = draft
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
            guard previousDraft.startPoint != draft.startPoint || previousDraft.endPoint != draft.endPoint
                || previousDraft.points != draft.points || previousDraft.text != draft.text else { return }
            if (draft.kind == .pen || (draft.kind == .mosaic && !draft.points.isEmpty)),
               previousDraft.points == draft.points { return }
            activeDraft = draft
            invalidateAnnotationChange(from: previousDraft, to: draft)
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
        ScreenshotAnnotationRenderer.appendPenSegments(points, to: path, startingAt: firstIndex)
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
