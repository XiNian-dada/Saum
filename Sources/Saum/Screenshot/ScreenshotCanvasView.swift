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

    let capture: ScreenshotCaptureSession.CapturedDisplay
    let language: AppLanguage

    private(set) var selectionRect: CGRect?
    var hoveredWindowRect: CGRect?
    var history = ScreenshotAnnotationHistory()
    var activeDraft: ScreenshotAnnotation?

    var annotations: [ScreenshotAnnotation] { history.items }

    var currentTool: ScreenshotToolKind = .select
    var currentColor: ScreenshotColorPreset = .red
    var currentStrokeWidth: ScreenshotStrokeWidth = .medium

    var dragOrigin: CGPoint = .zero
    var isCreatingSelection = false
    var activeResizeHandle: ScreenshotSelectionGeometry.Handle?
    var resizeInitialRect: CGRect = .zero

    var activeTextField: NSTextField?
    var activeTextSelectionPoint: CGPoint = .zero
    var trackingArea: NSTrackingArea?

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

    func beginInlineText(atViewPoint point: CGPoint, selection: CGRect) {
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

    func syncActiveTextFieldAppearance() {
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

    func cancelActiveTextField() {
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

    func performUndo() {
        if history.undo() {
            updateToolbarState()
            needsDisplay = true
        }
    }

    func performRedo() {
        if history.redo() {
            updateToolbarState()
            needsDisplay = true
        }
    }

    func updateToolbarState() {
        toolbarView.updateState(
            selectedTool: currentTool,
            selectedColor: currentColor,
            selectedWidth: currentStrokeWidth,
            canUndo: history.canUndo,
            canRedo: history.canRedo
        )
    }

    func repositionToolbar() {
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

    func updateHoveredWindow(at viewPoint: CGPoint) {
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

    func currentMouseViewPoint() -> CGPoint {
        let screenPoint = NSEvent.mouseLocation
        return CGPoint(
            x: screenPoint.x - capture.screen.frame.minX,
            y: capture.screen.frame.maxY - screenPoint.y
        )
    }

    func clampedSelectionLocalPoint(fromViewPoint point: CGPoint, selection: CGRect) -> CGPoint {
        let cx = min(max(point.x, selection.minX), selection.maxX) - selection.minX
        let cy = min(max(point.y, selection.minY), selection.maxY) - selection.minY
        return CGPoint(x: cx, y: cy)
    }

    func textFontSize(for width: ScreenshotStrokeWidth) -> CGFloat {
        switch width {
        case .thin: return 14
        case .medium: return 18
        case .thick: return 24
        }
    }

    func refreshCursor(at point: CGPoint? = nil) {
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

