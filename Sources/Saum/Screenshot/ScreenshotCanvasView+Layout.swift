import AppKit
import SaumCore

@MainActor
extension ScreenshotCanvasView {
    func repositionToolbar() {
        guard let selection = selectionRect else {
            toolbarView.isHidden = true
            return
        }
        toolbarView.layoutSubtreeIfNeeded()
        let size = toolbarView.fittingSize
        let margin: CGFloat = 12
        let x = min(max(bounds.minX + margin, floor(selection.midX - size.width * 0.5)),
                    max(bounds.minX + margin, bounds.maxX - size.width - margin))
        let below = selection.maxY + margin
        let above = selection.minY - size.height - margin
        let y: CGFloat
        if below + size.height <= bounds.maxY - margin {
            y = below
        } else if above >= bounds.minY + margin {
            y = above
        } else {
            y = min(bounds.maxY - size.height - 16, max(bounds.minY + margin, selection.maxY - size.height - 16))
        }
        toolbarView.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        toolbarView.isHidden = false
    }

    func updateHoveredWindow(at viewPoint: CGPoint) {
        let screenPoint = CGPoint(x: capture.screen.frame.minX + viewPoint.x,
                                  y: capture.screen.frame.maxY - viewPoint.y)
        let candidate = ScreenshotWindowCandidate.topMostWindow(at: screenPoint, from: capture.windowCandidates)
        let nextRect = candidate.map {
            ScreenshotSelectionGeometry.flippedViewRect(fromGlobalAppKitRect: $0.frame,
                                                         in: capture.screen.frame).intersection(bounds)
        }
        let validRect = nextRect.flatMap { $0.isNull ? nil : $0 }
        if validRect != hoveredWindowRect {
            hoveredWindowRect = validRect
            needsDisplay = true
        }
    }

    func currentMouseViewPoint() -> CGPoint {
        let point = NSEvent.mouseLocation
        return CGPoint(x: point.x - capture.screen.frame.minX, y: capture.screen.frame.maxY - point.y)
    }

    func clampedSelectionLocalPoint(fromViewPoint point: CGPoint, selection: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, selection.minX), selection.maxX) - selection.minX,
                y: min(max(point.y, selection.minY), selection.maxY) - selection.minY)
    }

    func textFontSize(for width: ScreenshotStrokeWidth) -> CGFloat {
        switch width {
        case .thin: return 14
        case .medium: return 18
        case .thick: return 24
        }
    }

    func refreshCursor(at point: CGPoint? = nil) {
        let location = point ?? currentMouseViewPoint()
        if !toolbarView.isHidden && toolbarView.frame.contains(location) {
            NSCursor.arrow.set()
            return
        }
        if currentTool == .eyedropper {
            NSCursor.crosshair.set()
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
        guard let handle = ScreenshotSelectionGeometry.hitTestHandle(at: location, rect: selection, handleRadius: 8) else {
            NSCursor.arrow.set()
            return
        }
        switch handle {
        case .left, .right: NSCursor.resizeLeftRight.set()
        case .top, .bottom: NSCursor.resizeUpDown.set()
        case .topLeft, .topRight, .bottomRight, .bottomLeft: NSCursor.crosshair.set()
        case .body:
            switch currentTool {
            case .select: NSCursor.openHand.set()
            case .text: NSCursor.iBeam.set()
            case .arrow, .ellipse, .rectangle, .pen, .mosaic, .eyedropper: NSCursor.crosshair.set()
            }
        }
    }
}
