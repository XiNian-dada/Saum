import AppKit
import SaumCore

/// Architecture: lays out the toolbar and maps points between global AppKit and flipped view coordinates.
/// Lifecycle: hide and detach the toolbar with its canvas rather than retaining it across captures.
/// Troubleshooting: screen origins grow upward while this canvas and captured image points grow downward.
@MainActor
extension ScreenshotCanvasView {
    func refreshToolbarAndDisplay() {
        updateToolbarState()
        needsDisplay = true
    }

    func refreshToolAppearance() {
        updateToolbarState()
        refreshCursor()
        needsDisplay = true
    }

    func repositionToolbar(preservingOrigin: Bool = false) {
        guard let selection = selectionRect else {
            toolbarView.isHidden = true
            return
        }
        toolbarView.layoutSubtreeIfNeeded()
        let size = toolbarView.fittingSize
        let margin: CGFloat = 12
        let preferredX = floor(selection.midX - size.width * 0.5)
        let x = min(max(bounds.minX + margin, preferredX),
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
        toolbarView.setLayoutFrame(
            CGRect(origin: CGPoint(x: x, y: y), size: size),
            animated: preservingOrigin && !toolbarView.isHidden
        )
        toolbarView.isHidden = false
    }

    func updateHoveredWindow(at viewPoint: CGPoint) {
        // AppKit screen coordinates are bottom-left based while the flipped canvas point is top-left based.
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
        guard let handle = ScreenshotSelectionGeometry.hitTestHandle(at: location, rect: selection, handleRadius: Self.resizeHandleHitRadius) else {
            NSCursor.arrow.set()
            return
        }
        switch handle {
        case .left, .right: NSCursor.resizeLeftRight.set()
        case .top, .bottom: NSCursor.resizeUpDown.set()
        case .topLeft, .bottomRight: Self.diagonalCursor(descending: true).set()
        case .topRight, .bottomLeft: Self.diagonalCursor(descending: false).set()
        case .body:
            switch currentTool {
            case .select: NSCursor.openHand.set()
            case .text: NSCursor.iBeam.set()
            case .arrow, .ellipse, .rectangle, .pen, .mosaic, .eyedropper, .step: NSCursor.crosshair.set()
            }
        }
    }

    private static let descendingCursor = makeDiagonalCursor(descending: true)
    private static let ascendingCursor = makeDiagonalCursor(descending: false)

    private static func diagonalCursor(descending: Bool) -> NSCursor {
        descending ? descendingCursor : ascendingCursor
    }

    private static func makeDiagonalCursor(descending: Bool) -> NSCursor {
        let symbol = descending ? "arrow.up.left.and.arrow.down.right" : "arrow.up.right.and.arrow.down.left"
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return .crosshair }
        let canvas = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            let baseRect = rect.insetBy(dx: 2, dy: 2)
            let halo = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
                .applying(.init(paletteColors: [.black]))
            let outline = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
                .applying(.init(paletteColors: [.black]))
            let foreground = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
                .applying(.init(paletteColors: [.white]))
            if let haloImage = image.withSymbolConfiguration(halo) {
                for offset in [NSPoint(x: -1, y: 0), NSPoint(x: 1, y: 0), NSPoint(x: 0, y: -1), NSPoint(x: 0, y: 1)] {
                    haloImage.draw(in: baseRect.offsetBy(dx: offset.x, dy: offset.y))
                }
            }
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
            shadow.shadowBlurRadius = 1.5
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            shadow.set()
            image.withSymbolConfiguration(outline)?.draw(in: baseRect)
            NSGraphicsContext.restoreGraphicsState()
            image.withSymbolConfiguration(foreground)?.draw(in: baseRect)
            return true
        }
        return NSCursor(image: canvas, hotSpot: NSPoint(x: 12, y: 12))
    }
}
