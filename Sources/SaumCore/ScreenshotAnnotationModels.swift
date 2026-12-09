import Foundation
import CoreGraphics

public extension ScreenshotAnnotation {
    func translated(by delta: CGSize) -> Self {
        var result = self
        result.startPoint = CGPoint(x: startPoint.x + delta.width, y: startPoint.y + delta.height)
        result.endPoint = CGPoint(x: endPoint.x + delta.width, y: endPoint.y + delta.height)
        result.points = points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
        return result
    }

    static func nextStepNumber(in annotations: [Self]) -> Int {
        (annotations.filter { $0.kind == .step }.map(\.stepNumber).max() ?? 0) + 1
    }

    func hitTest(_ point: CGPoint, tolerance: CGFloat = 6) -> Bool {
        let radius = kind == .mosaic && !points.isEmpty ? max(7, lineWidth * 2.25) + tolerance : max(tolerance, lineWidth / 2)
        func nearSegment(_ start: CGPoint, _ end: CGPoint) -> Bool {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let lengthSquared = dx * dx + dy * dy
            let projection = lengthSquared > 0
                ? min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared)) : 0
            return hypot(point.x - start.x - projection * dx, point.y - start.y - projection * dy) <= radius
        }
        switch kind {
        case .select, .eyedropper: return false
        case .step: return hypot(point.x - startPoint.x, point.y - startPoint.y) <= 14 + tolerance
        case .text:
            let size = CGSize(width: max(fontSize, CGFloat(text.count) * fontSize * 0.65), height: fontSize * 1.4)
            return CGRect(origin: startPoint, size: size).insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .arrow: return nearSegment(startPoint, endPoint)
        case .pen where !points.isEmpty, .mosaic where !points.isEmpty:
            if points.count == 1 { return nearSegment(points[0], points[0]) }
            return zip(points, points.dropFirst()).contains { nearSegment($0.0, $0.1) }
        case .pen: return false
        case .rectangle, .mosaic:
            let rect = normalizedRect
            if kind == .mosaic { return rect.contains(point) }
            return rect.insetBy(dx: -radius, dy: -radius).contains(point)
                && !rect.insetBy(dx: radius, dy: radius).contains(point)
        case .ellipse:
            let rect = normalizedRect
            guard rect.width > 0, rect.height > 0 else { return nearSegment(startPoint, endPoint) }
            let distance = hypot((point.x - rect.midX) / (rect.width / 2), (point.y - rect.midY) / (rect.height / 2))
            return abs(distance - 1) <= radius / max(1, min(rect.width, rect.height) / 2)
        }
    }
}

public struct ScreenshotRecognitionResult: Equatable, Sendable {
    public let text: String
    public let barcodes: [String]

    public init(text: String, barcodes: [String]) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        self.barcodes = barcodes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public var combinedText: String {
        ([text].filter { !$0.isEmpty } + barcodes.filter { !text.contains($0) }).joined(separator: "\n")
    }

    public var firstURL: URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let content = combinedText
        return detector.matches(in: content, range: NSRange(content.startIndex..., in: content))
            .compactMap(\.url).first { ["https", "http"].contains($0.scheme?.lowercased() ?? "") }
    }
}

// MARK: - Screenshot Annotation Tooling

/// Available tools in the interactive screenshot annotation toolbar.
public enum ScreenshotToolKind: String, CaseIterable, Identifiable, Sendable {
    case select
    case arrow
    case ellipse
    case rectangle
    case pen
    case mosaic
    case text
    case eyedropper
    case step

    public var id: String { rawValue }
}

/// Apple HIG system color presets for screenshot annotations.
public enum ScreenshotColorPreset: String, CaseIterable, Identifiable, Sendable {
    case red
    case orange
    case yellow
    case green
    case blue
    case white
    case black

    public var id: String { rawValue }

    /// sRGB components matching Apple HIG system palette.
    public var rgba: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        switch self {
        case .red:    return (1.000, 0.231, 0.188, 1.0)
        case .orange: return (1.000, 0.584, 0.000, 1.0)
        case .yellow: return (1.000, 0.800, 0.000, 1.0)
        case .green:  return (0.204, 0.780, 0.349, 1.0)
        case .blue:   return (0.000, 0.478, 1.000, 1.0)
        case .white:  return (1.000, 1.000, 1.000, 1.0)
        case .black:  return (0.110, 0.110, 0.118, 1.0)
        }
    }
}

/// Stroke width presets for vector and brush annotations.
public enum ScreenshotStrokeWidth: CGFloat, CaseIterable, Identifiable, Sendable {
    case thin = 2.0
    case medium = 4.0
    case thick = 7.0

    public var id: CGFloat { rawValue }
}

/// A single vector, brush, mosaic, or text annotation on a screenshot selection.
///
/// All coordinates (`startPoint`, `endPoint`, `points`) use **top-left origin**
/// in selection-local points so AppKit flipped views and `CGContext` rendering align cleanly.
public struct ScreenshotAnnotation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: ScreenshotToolKind
    public let color: ScreenshotColorPreset
    public let lineWidth: CGFloat
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var text: String
    public var fontSize: CGFloat
    public var stepNumber: Int

    public init(
        id: UUID = UUID(),
        kind: ScreenshotToolKind,
        color: ScreenshotColorPreset = .red,
        lineWidth: CGFloat = ScreenshotStrokeWidth.medium.rawValue,
        startPoint: CGPoint = .zero,
        endPoint: CGPoint = .zero,
        points: [CGPoint] = [],
        text: String = "",
        fontSize: CGFloat = 16,
        stepNumber: Int = 1
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.lineWidth = lineWidth
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.text = text
        self.fontSize = fontSize
        self.stepNumber = max(1, stepNumber)
    }

    /// Bounding rectangle with non-negative width and height derived from `startPoint` and `endPoint`.
    public var normalizedRect: CGRect {
        CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
    }
}

// MARK: - Undo / Redo History

/// Value-type undo/redo stack for screenshot annotations.
public struct ScreenshotAnnotationHistory: Equatable, Sendable {
    public static let maxUndoDepth = 64

    public private(set) var items: [ScreenshotAnnotation] = []
    private var undoStack: [[ScreenshotAnnotation]] = []
    private var redoStack: [[ScreenshotAnnotation]] = []

    public init(items: [ScreenshotAnnotation] = []) {
        self.items = items
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public mutating func rebase(from oldOrigin: CGPoint, to newOrigin: CGPoint) {
        let delta = CGSize(width: oldOrigin.x - newOrigin.x, height: oldOrigin.y - newOrigin.y)
        items = items.map { $0.translated(by: delta) }
        undoStack = undoStack.map { $0.map { $0.translated(by: delta) } }
        redoStack = redoStack.map { $0.map { $0.translated(by: delta) } }
    }

    public mutating func push(_ annotation: ScreenshotAnnotation) {
        appendUndoSnapshot()
        redoStack.removeAll()
        items.append(annotation)
    }

    public mutating func replace(_ newItems: [ScreenshotAnnotation]) {
        guard newItems != items else { return }
        appendUndoSnapshot()
        redoStack.removeAll()
        items = newItems
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(items)
        Self.trimOldestSnapshots(in: &redoStack)
        items = previous
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        Self.trimOldestSnapshots(in: &undoStack)
        items = next
        return true
    }

    public mutating func clear() {
        guard !items.isEmpty else { return }
        appendUndoSnapshot()
        redoStack.removeAll()
        items.removeAll()
    }

    private mutating func appendUndoSnapshot() {
        undoStack.append(items)
        Self.trimOldestSnapshots(in: &undoStack)
    }

    private static func trimOldestSnapshots(in stack: inout [[ScreenshotAnnotation]]) {
        let excess = stack.count - maxUndoDepth
        if excess > 0 { stack.removeFirst(excess) }
    }
}

// MARK: - Window Detection

/// Metadata for an on-screen window candidate during click-to-capture selection.
public struct ScreenshotWindowCandidate: Equatable, Sendable {
    public let windowID: UInt32
    public let ownerName: String
    public let title: String
    /// Window frame in global screen coordinates.
    public let frame: CGRect

    public init(windowID: UInt32, ownerName: String, title: String, frame: CGRect) {
        self.windowID = windowID
        self.ownerName = ownerName
        self.title = title
        self.frame = frame
    }

    /// Returns the front-most window containing `point` from a front-to-back ordered list.
    public static func topMostWindow(
        at point: CGPoint,
        from candidates: [ScreenshotWindowCandidate]
    ) -> ScreenshotWindowCandidate? {
        candidates.first { $0.frame.contains(point) }
    }
}

// MARK: - Selection Geometry

/// Pure geometry helpers for normalizing, hit-testing, and resizing screenshot selection rectangles.
///
/// Uses top-left origin coordinates (`minY` = top edge, `maxY` = bottom edge).
public enum ScreenshotSelectionGeometry {
    public enum Handle: CaseIterable, Sendable {
        case topLeft
        case top
        case topRight
        case right
        case bottomRight
        case bottom
        case bottomLeft
        case left
        case body
    }

    /// Builds a normalized rectangle from two drag points, clamped inside `bounds`.
    public static func normalizedRect(from a: CGPoint, to b: CGPoint, clampedTo bounds: CGRect) -> CGRect {
        let ax = min(max(a.x, bounds.minX), bounds.maxX)
        let ay = min(max(a.y, bounds.minY), bounds.maxY)
        let bx = min(max(b.x, bounds.minX), bounds.maxX)
        let by = min(max(b.y, bounds.minY), bounds.maxY)

        let minX = min(ax, bx)
        let minY = min(ay, by)
        let maxX = max(ax, bx)
        let maxY = max(ay, by)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Hit-tests corner handles, edge handles, or the interior body of `rect`.
    public static func hitTestHandle(
        at point: CGPoint,
        rect: CGRect,
        handleRadius: CGFloat = 8
    ) -> Handle? {
        let r = max(0, handleRadius)

        let corners: [(Handle, CGPoint)] = [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY))
        ]
        for (handle, anchor) in corners {
            if abs(point.x - anchor.x) <= r && abs(point.y - anchor.y) <= r {
                return handle
            }
        }

        // Edge handles (within handleRadius of the edge line and spanned between corners)
        if abs(point.y - rect.minY) <= r && point.x >= rect.minX - r && point.x <= rect.maxX + r {
            return .top
        }
        if abs(point.y - rect.maxY) <= r && point.x >= rect.minX - r && point.x <= rect.maxX + r {
            return .bottom
        }
        if abs(point.x - rect.minX) <= r && point.y >= rect.minY - r && point.y <= rect.maxY + r {
            return .left
        }
        if abs(point.x - rect.maxX) <= r && point.y >= rect.minY - r && point.y <= rect.maxY + r {
            return .right
        }

        if rect.contains(point) {
            return .body
        }
        return nil
    }

    /// Resizes or translates `original` by `delta` for the given `handle`, enforcing `minSize` and clamping to `bounds`.
    public static func resizedRect(
        _ original: CGRect,
        handle: Handle,
        delta: CGSize,
        minSize: CGFloat = 16,
        clampedTo bounds: CGRect
    ) -> CGRect {
        if handle == .body {
            let clampedWidth = min(original.width, bounds.width)
            let clampedHeight = min(original.height, bounds.height)
            let maxOriginX = max(bounds.minX, bounds.maxX - clampedWidth)
            let maxOriginY = max(bounds.minY, bounds.maxY - clampedHeight)
            let newX = min(max(bounds.minX, original.origin.x + delta.width), maxOriginX)
            let newY = min(max(bounds.minY, original.origin.y + delta.height), maxOriginY)
            return CGRect(x: newX, y: newY, width: clampedWidth, height: clampedHeight)
        }

        let effectiveMinW = min(max(0, minSize), bounds.width)
        let effectiveMinH = min(max(0, minSize), bounds.height)

        var minX = min(max(original.minX, bounds.minX), bounds.maxX)
        var maxX = min(max(original.maxX, bounds.minX), bounds.maxX)
        var minY = min(max(original.minY, bounds.minY), bounds.maxY)
        var maxY = min(max(original.maxY, bounds.minY), bounds.maxY)

        switch handle {
        case .topLeft:
            minX = min(max(bounds.minX, original.minX + delta.width), maxX - effectiveMinW)
            minY = min(max(bounds.minY, original.minY + delta.height), maxY - effectiveMinH)
        case .top:
            minY = min(max(bounds.minY, original.minY + delta.height), maxY - effectiveMinH)
        case .topRight:
            maxX = max(min(bounds.maxX, original.maxX + delta.width), minX + effectiveMinW)
            minY = min(max(bounds.minY, original.minY + delta.height), maxY - effectiveMinH)
        case .right:
            maxX = max(min(bounds.maxX, original.maxX + delta.width), minX + effectiveMinW)
        case .bottomRight:
            maxX = max(min(bounds.maxX, original.maxX + delta.width), minX + effectiveMinW)
            maxY = max(min(bounds.maxY, original.maxY + delta.height), minY + effectiveMinH)
        case .bottom:
            maxY = max(min(bounds.maxY, original.maxY + delta.height), minY + effectiveMinH)
        case .bottomLeft:
            minX = min(max(bounds.minX, original.minX + delta.width), maxX - effectiveMinW)
            maxY = max(min(bounds.maxY, original.maxY + delta.height), minY + effectiveMinH)
        case .left:
            minX = min(max(bounds.minX, original.minX + delta.width), maxX - effectiveMinW)
        case .body:
            break
        }

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    // MARK: - Multi-Monitor Coordinate Conversions

    /// Returns the screen-local `contentRect` required by `NSWindow(contentRect:styleMask:backing:defer:screen:)`.
    ///
    /// AppKit offsets `contentRect.origin` by `screen.frame.origin` whenever a non-nil `screen` is passed;
    /// passing a global `screen.frame` would double-offset secondary displays (e.g. displays stacked above or
    /// left of the primary display).
    public static func screenLocalContentRect(for screenFrame: CGRect) -> CGRect {
        CGRect(origin: .zero, size: screenFrame.size)
    }

    /// Converts a Quartz global window rectangle (top-left of primary display, +Y down) into AppKit global
    /// screen coordinates (bottom-left of primary display, +Y up).
    public static func quartzToAppKitRect(_ quartzRect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: quartzRect.origin.x,
            y: primaryScreenMaxY - quartzRect.maxY,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    /// Converts a global AppKit rectangle into a flipped (top-left origin) overlay view rectangle on `screenFrame`.
    public static func flippedViewRect(fromGlobalAppKitRect globalRect: CGRect, in screenFrame: CGRect) -> CGRect {
        CGRect(
            x: globalRect.minX - screenFrame.minX,
            y: screenFrame.maxY - globalRect.maxY,
            width: globalRect.width,
            height: globalRect.height
        )
    }

    /// Converts a flipped (top-left origin) selection rectangle on `screenFrame` back into global AppKit coordinates.
    public static func globalAppKitRect(fromFlippedViewRect viewRect: CGRect, in screenFrame: CGRect) -> CGRect {
        CGRect(
            x: screenFrame.minX + viewRect.minX,
            y: screenFrame.maxY - viewRect.maxY,
            width: viewRect.width,
            height: viewRect.height
        )
    }
}
