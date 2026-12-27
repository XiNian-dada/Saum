import AppKit
import SaumCore

/// Architecture: moves selections and annotation drafts through the canvas-local top-left coordinate space.
/// Lifecycle: commit or cancel inline text before discarding its field or ending a drag.
/// Troubleshooting: preserve marked-text routing before consuming Escape, Return, or editing shortcuts.
@MainActor
extension ScreenshotCanvasView {
    func invalidateAnnotationChange(from old: ScreenshotAnnotation?, to new: ScreenshotAnnotation?) {
        guard let selection = selectionRect else {
            needsDisplay = true
            return
        }
        let selectionSize = selection.size
        var dirty = CGRect.null
        for annotation in [old, new].compactMap({ $0 }) {
            let bounds = ScreenshotAnnotationRenderer.visibleBounds(
                for: annotation, selectionSize: selectionSize
            )
            if !bounds.isNull { dirty = dirty.union(bounds) }
        }
        guard !dirty.isNull else { return }
        let canvasRect = dirty.insetBy(dx: -8, dy: -8)
            .offsetBy(dx: selection.minX, dy: selection.minY)
            .intersection(bounds)
        if !canvasRect.isNull { setNeedsDisplay(canvasRect) }
    }

    private func annotationGeometryChanged(from old: ScreenshotAnnotation, to new: ScreenshotAnnotation) -> Bool {
        guard old.kind == new.kind else { return true }
        if old.points != new.points { return true }
        if old.kind == .pen || (old.kind == .mosaic && !old.points.isEmpty) { return false }
        return old.startPoint != new.startPoint || old.endPoint != new.endPoint || old.text != new.text
    }

    func drawAnnotationSelection(in context: CGContext, selection: CGRect) {
        guard let selected = activeDraft ?? history.items.first(where: { $0.id == selectedAnnotationID }),
              selected.id == selectedAnnotationID else { return }
        var rect = selected.normalizedRect
        if selected.kind == .step {
            rect = CGRect(x: selected.startPoint.x - 14, y: selected.startPoint.y - 14, width: 28, height: 28)
        } else if selected.kind == .text {
            rect = ScreenshotAnnotationRenderer.textBounds(for: selected, selectionSize: selection.size)
        } else if !selected.points.isEmpty {
            rect = selected.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: CGSize(width: 1, height: 1))) }
        }
        context.saveGState()
        context.clip(to: selection)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [3, 3])
        context.stroke(rect.insetBy(dx: -5, dy: -5).offsetBy(dx: selection.minX, dy: selection.minY))
        context.restoreGState()
    }

    func beginSelectionEditing(at point: CGPoint, event: NSEvent) -> Bool {
        guard currentTool == .select, let selection = selectionRect else { return false }
        if selection.contains(point), event.clickCount == 2 {
            onCopyOnly?()
            return true
        }
        let handle = ScreenshotSelectionGeometry.hitTestHandle(at: point, rect: selection, handleRadius: Self.resizeHandleHitRadius)
        if handle == .body {
            let local = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
            if let annotation = history.items.reversed().first(where: { annotation in
                guard annotation.kind == .text else { return annotation.hitTest(local) }
                let bounds = ScreenshotAnnotationRenderer.textBounds(for: annotation, selectionSize: selection.size)
                return bounds.insetBy(dx: -6, dy: -6).contains(local)
            }) {
                selectedAnnotationID = annotation.id
                annotationDragInitial = annotation
                annotationDragItems = history.items
                dragOrigin = point
                needsDisplay = true
                return true
            }
        }
        selectedAnnotationID = nil
        if handle == nil {
            if !history.items.isEmpty {
                refreshToolbarAndDisplay()
                return true
            }
            history = ScreenshotAnnotationHistory()
            selectionRect = nil
            dragOrigin = point
            lastSelectionDragPoint = point
            isCreatingSelection = true
            toolbarView.isHidden = true
            needsDisplay = true
            return true
        }
        return false
    }

    func dragSelectedAnnotation(to point: CGPoint) -> Bool {
        guard let initial = annotationDragInitial else { return false }
        let previous = activeDraft ?? initial
        let moved = initial.translated(by: CGSize(width: point.x - dragOrigin.x, height: point.y - dragOrigin.y))
        guard annotationGeometryChanged(from: previous, to: moved) else { return true }
        activeDraft = moved
        invalidateAnnotationChange(from: previous, to: moved)
        return true
    }

    func finishAnnotationDrag() -> Bool {
        guard let initial = annotationDragInitial else { return false }
        if let moved = activeDraft {
            history.replace(annotationDragItems.map { $0.id == initial.id ? moved : $0 })
        }
        annotationDragInitial = nil
        annotationDragItems = []
        activeDraft = nil
        refreshToolbarAndDisplay()
        return true
    }

    func translateNewSelection(to point: CGPoint) -> Bool {
        guard spaceHeld, let previous = lastSelectionDragPoint, let selection = selectionRect else { return false }
        let proposed = selection.offsetBy(dx: point.x - previous.x, dy: point.y - previous.y)
        let origin = CGPoint(
            x: min(max(bounds.minX, proposed.minX), bounds.maxX - selection.width),
            y: min(max(bounds.minY, proposed.minY), bounds.maxY - selection.height)
        )
        dragOrigin.x += origin.x - selection.minX
        dragOrigin.y += origin.y - selection.minY
        selectionRect = CGRect(origin: origin, size: selection.size)
        lastSelectionDragPoint = point
        needsDisplay = true
        return true
    }

    func constrainedEndpoint(_ point: CGPoint, draft: ScreenshotAnnotation, flags: NSEvent.ModifierFlags) -> CGPoint {
        guard flags.contains(.shift) else { return point }
        let dx = point.x - draft.startPoint.x
        let dy = point.y - draft.startPoint.y
        if draft.kind == .arrow {
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let distance = hypot(dx, dy)
            return CGPoint(x: draft.startPoint.x + cos(angle) * distance, y: draft.startPoint.y + sin(angle) * distance)
        }
        guard draft.kind == .ellipse || draft.kind == .rectangle else { return point }
        let side = min(abs(dx), abs(dy))
        return CGPoint(x: draft.startPoint.x + (dx < 0 ? -side : side), y: draft.startPoint.y + (dy < 0 ? -side : side))
    }

    func handleEditingKey(_ event: NSEvent) -> Bool {
        guard activeTextField == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 49, flags.isEmpty {
            spaceHeld = true
            lastSelectionDragPoint = currentMouseViewPoint()
            return true
        }
        if flags.isEmpty {
            let tools: [ScreenshotToolKind] = [.arrow, .ellipse, .rectangle, .pen, .mosaic, .text, .step, .eyedropper]
            if let number = Int(event.charactersIgnoringModifiers ?? ""), (1...8).contains(number) {
                currentTool = tools[number - 1]
                discardDeadline = 0
                selectedAnnotationID = nil
                refreshToolAppearance()
                return true
            }
            if event.charactersIgnoringModifiers?.lowercased() == "p", selectionRect != nil {
                onPin?()
                return true
            }
            if [51, 117].contains(event.keyCode), let selectedAnnotationID {
                history.replace(history.items.filter { $0.id != selectedAnnotationID })
                self.selectedAnnotationID = nil
                refreshToolbarAndDisplay()
                return true
            }
        }
        guard activeDraft == nil, let selection = selectionRect,
              [123, 124, 125, 126].contains(event.keyCode),
              flags.subtracting([.shift, .option]).isEmpty else { return false }
        let amount: CGFloat = flags.contains(.option) ? 1 : (flags.contains(.shift) ? 10 : 1)
        let delta = CGSize(
            width: event.keyCode == 123 ? -amount : (event.keyCode == 124 ? amount : 0),
            height: event.keyCode == 126 ? -amount : (event.keyCode == 125 ? amount : 0)
        )
        selectionRect = ScreenshotSelectionGeometry.resizedRect(
            selection, handle: flags.contains(.option) ? .bottomRight : .body,
            delta: delta, minSize: 24, clampedTo: bounds
        )
        repositionToolbar()
        needsDisplay = true
        return true
    }

    func handleEscape() {
        if activeTextField != nil {
            cancelActiveTextField()
            return
        }
        activeDraft = nil
        annotationDragInitial = nil
        annotationDragItems = []
        activeResizeHandle = nil
        isCreatingSelection = false
        needsDisplay = true
        if currentTool != .select {
            activeDraft = nil
            currentTool = .select
            refreshToolAppearance()
            return
        }
        if !history.items.isEmpty, ProcessInfo.processInfo.systemUptime > discardDeadline {
            discardDeadline = ProcessInfo.processInfo.systemUptime + 2
            showInlineToast("screenshot.edit.discard_hint", duration: 2)
            return
        }
        onCancel?()
    }

    func showInlineToast(_ key: String, duration: Double = 1.2) {
        inlineToastTask?.cancel()
        inlineToast?.removeFromSuperview()
        let label = ScreenshotHUDChrome.makeLabel(
            L10n.string(key, language: language),
            font: .systemFont(ofSize: 12, weight: .medium),
            alignment: .center
        )
        ScreenshotHUDChrome.styleLayer(
            label,
            cornerRadius: SaumRadius.subcard,
            backgroundColor: .black.withAlphaComponent(0.88)
        )
        label.sizeToFit()
        label.frame = CGRect(x: bounds.midX - (label.frame.width + 28) / 2, y: 70, width: label.frame.width + 28, height: 28)
        addSubview(label)
        inlineToast = label
        inlineToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.inlineToast?.removeFromSuperview()
            self?.inlineToast = nil
        }
    }

    // MARK: - Inline Text Editing

    func beginInlineText(atViewPoint point: CGPoint, selection: CGRect) {
        commitActiveTextField()

        let fontSize = currentStrokeWidth.textPointSize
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
        ScreenshotHUDChrome.styleLayer(
            field,
            cornerRadius: SaumRadius.chip,
            backgroundColor: .black.withAlphaComponent(0.38),
            borderColor: .white.withAlphaComponent(0.45),
            borderWidth: 1
        )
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
        field.font = NSFont.systemFont(ofSize: currentStrokeWidth.textPointSize, weight: .semibold)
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
                fontSize: currentStrokeWidth.textPointSize
            )
            history.push(annotation)
            refreshToolbarAndDisplay()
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
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            guard !textView.hasMarkedText() else { return false }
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
            refreshToolbarAndDisplay()
        }
    }

    func performRedo() {
        if history.redo() {
            refreshToolbarAndDisplay()
        }
    }

    func updateToolbarState() {
        let didChangeLayout = toolbarView.updateState(
            selectedTool: currentTool,
            selectedColor: currentColor,
            selectedWidth: currentStrokeWidth,
            canUndo: history.canUndo,
            canRedo: history.canRedo,
            availableWidth: bounds.width - 24
        )
        if didChangeLayout && !toolbarView.isHidden {
            repositionToolbar(preservingOrigin: true)
        }
    }

}
