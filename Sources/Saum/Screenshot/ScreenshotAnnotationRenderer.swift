import AppKit
import CoreGraphics
import CoreText
import SaumCore
import UniformTypeIdentifiers

// MARK: - Shared Annotation Renderer

/// Architecture: shares annotation rendering, geometry, and bounded mosaic cache between preview and export.
/// Lifecycle: mosaic images remain bounded and are discarded with their owning capture session.
/// Troubleshooting: establish the expected top-left CGContext transform before drawing selection-local paths.
/// Renders screenshot annotations using top-left selection-local point coordinates.
/// Shared verbatim between the live `NSView` preview and the offscreen Retina PNG export
/// so preview and exported output are pixel-identical.
struct MosaicCacheKey: Hashable, Sendable {
    let id: UUID
    let originX: CGFloat
    let originY: CGFloat
    let blockSize: CGFloat
    let rect: CGRect
}

struct ScreenshotMosaicCache {
    static let maximumEntries = 64
    static let maximumBytes = 16 * 1024 * 1024

    private(set) var images: [MosaicCacheKey: CGImage] = [:]
    private var recency: [MosaicCacheKey] = []
    private var totalBytes = 0

    init() {}

    init(images: [MosaicCacheKey: CGImage]) {
        for (key, image) in images { insert(image, for: key) }
    }

    mutating func removeAll() {
        images.removeAll(keepingCapacity: false)
        recency.removeAll(keepingCapacity: false)
        totalBytes = 0
    }

    mutating func image(for key: MosaicCacheKey) -> CGImage? {
        guard let image = images[key] else { return nil }
        recency.removeAll { $0 == key }
        recency.append(key)
        return image
    }

    mutating func insert(_ image: CGImage, for key: MosaicCacheKey) {
        let (pixels, overflow) = image.width.multipliedReportingOverflow(by: image.height)
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        guard !overflow, !byteOverflow, bytes <= Self.maximumBytes else { return }
        if let previous = images.removeValue(forKey: key) {
            totalBytes -= Self.byteCost(previous)
            recency.removeAll { $0 == key }
        }
        while images.count >= Self.maximumEntries || totalBytes + bytes > Self.maximumBytes {
            guard let oldest = recency.first, let evicted = images.removeValue(forKey: oldest) else { break }
            totalBytes -= Self.byteCost(evicted)
            recency.removeFirst()
        }
        images[key] = image
        recency.append(key)
        totalBytes += bytes
    }

    private static func byteCost(_ image: CGImage) -> Int {
        let (pixels, overflow) = image.width.multipliedReportingOverflow(by: image.height)
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        return overflow || byteOverflow ? Self.maximumBytes : bytes
    }
}

enum ScreenshotAnnotationRenderer {
    /// Architecture: shares geometry and rasterization between the live preview and Retina export.
    /// Coordinates: annotation points are image top-left pixels and the caller owns CGContext transforms.
    /// Troubleshooting: selection-local points stay top-left based until a drawing helper flips explicitly.
    static func draw(
        _ annotations: [ScreenshotAnnotation],
        in ctx: CGContext,
        baseImage: CGImage?,
        cropPixelRect: CGRect,
        selectionSize: CGSize,
        scale: CGFloat,
        selectionOrigin: CGPoint = .zero,
        uncachedMosaicID: UUID? = nil,
        activeMosaicBacking: CGImage? = nil,
        mosaicCache: inout ScreenshotMosaicCache,
        incrementalPenID: UUID? = nil,
        incrementalPenPath: CGPath? = nil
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
                let path = annotation.id == incrementalPenID ? incrementalPenPath : nil
                drawPen(annotation, path: path, in: ctx)
            case .mosaic:
                drawMosaic(
                    annotation,
                    in: ctx,
                    baseImage: baseImage,
                    cropPixelRect: cropPixelRect,
                    selectionSize: selectionSize,
                    scale: scale,
                    selectionOrigin: selectionOrigin,
                    shouldCache: annotation.id != uncachedMosaicID,
                    activeMosaicBacking: annotation.id == uncachedMosaicID ? activeMosaicBacking : nil,
                    mosaicCache: &mosaicCache
                )
            case .text:
                drawText(annotation, selectionSize: selectionSize, in: ctx)
            case .step:
                drawStep(annotation, in: ctx)
            case .eyedropper:
                break
            }
        }
    }

    static func draw(
        _ annotations: [ScreenshotAnnotation],
        in ctx: CGContext,
        baseImage: CGImage?,
        cropPixelRect: CGRect,
        selectionSize: CGSize,
        scale: CGFloat,
        selectionOrigin: CGPoint = .zero,
        uncachedMosaicID: UUID? = nil,
        activeMosaicBacking: CGImage? = nil,
        mosaicCache: inout [MosaicCacheKey: CGImage]
    ) {
        var boundedCache = ScreenshotMosaicCache(images: mosaicCache)
        draw(
            annotations,
            in: ctx,
            baseImage: baseImage,
            cropPixelRect: cropPixelRect,
            selectionSize: selectionSize,
            scale: scale,
            selectionOrigin: selectionOrigin,
            uncachedMosaicID: uncachedMosaicID,
            activeMosaicBacking: activeMosaicBacking,
            mosaicCache: &boundedCache
        )
        mosaicCache = boundedCache.images
    }

    private static func cgColor(for preset: ScreenshotColorPreset) -> CGColor {
        let c = preset.rgba
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    static func visibleBounds(for annotation: ScreenshotAnnotation, selectionSize: CGSize) -> CGRect {
        let geometricBounds: CGRect
        switch annotation.kind {
        case .arrow:
            let start = annotation.startPoint
            let end = annotation.endPoint
            let length = hypot(end.x - start.x, end.y - start.y)
            let angle = atan2(end.y - start.y, end.x - start.x)
            let headLength = min(max(12, annotation.lineWidth * 4.2), max(8, length * 0.65))
            let spread: CGFloat = 0.44
            let leftWing = CGPoint(
                x: end.x - cos(angle - spread) * headLength,
                y: end.y - sin(angle - spread) * headLength
            )
            let rightWing = CGPoint(
                x: end.x - cos(angle + spread) * headLength,
                y: end.y - sin(angle + spread) * headLength
            )
            geometricBounds = [start, end, leftWing, rightWing].reduce(CGRect.null) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
        case .ellipse, .rectangle:
            geometricBounds = annotation.normalizedRect
        case .pen, .mosaic:
            let points = annotation.points.isEmpty ? [annotation.startPoint, annotation.endPoint] : annotation.points
            let pointBounds = points.reduce(CGRect.null) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
            geometricBounds = annotation.kind == .mosaic && !annotation.points.isEmpty
                ? pointBounds.insetBy(dx: -max(7, annotation.lineWidth * 2.25), dy: -max(7, annotation.lineWidth * 2.25))
                : pointBounds
        case .text:
            geometricBounds = textBounds(for: annotation, selectionSize: selectionSize)
        case .step:
            geometricBounds = CGRect(
                x: annotation.startPoint.x - 14, y: annotation.startPoint.y - 14, width: 28, height: 28
            )
        case .select, .eyedropper:
            return .null
        }
        guard !geometricBounds.isNull else { return .null }
        let margin = max(2, annotation.lineWidth * 0.5 + 2)
        return geometricBounds.insetBy(dx: -margin, dy: -margin)
            .intersection(CGRect(origin: .zero, size: selectionSize))
    }

    static func appendPenSegments(_ points: [CGPoint], to path: CGMutablePath, startingAt startIndex: Int) {
        for index in startIndex ..< points.count {
            let control = points[index - 1]
            let next = points[index]
            let midpoint = CGPoint(x: (control.x + next.x) * 0.5, y: (control.y + next.y) * 0.5)
            path.addQuadCurve(to: midpoint, control: control)
        }
    }

    private static func drawStep(_ annotation: ScreenshotAnnotation, in context: CGContext) {
        let center = annotation.startPoint
        context.saveGState()
        context.setFillColor(cgColor(for: annotation.color))
        context.fillEllipse(in: CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28))
        context.restoreGState()
        let fontSize: CGFloat = annotation.stepNumber > 99 ? 10 : 14
        let foreground = annotation.color == .white || annotation.color == .yellow
            ? CGColor(gray: 0, alpha: 1)
            : CGColor(gray: 1, alpha: 1)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: NSFont.systemFont(ofSize: fontSize, weight: .bold) as CTFont,
            kCTForegroundColorAttributeName: foreground
        ]
        let line = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, String(annotation.stepNumber) as CFString, attributes as CFDictionary)!
        )
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        context.saveGState()
        context.translateBy(x: center.x - width / 2, y: center.y + (ascent - descent) / 2)
        context.scaleBy(x: 1, y: -1)
        CTLineDraw(line, context)
        context.restoreGState()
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
        let path = CGPath(ellipseIn: rect, transform: nil)
        stroke(path, color: cgColor(for: annotation.color), width: annotation.lineWidth, in: ctx)
    }

    private static func drawRectangle(_ annotation: ScreenshotAnnotation, in ctx: CGContext) {
        let rect = annotation.normalizedRect
        guard rect.width >= 1 || rect.height >= 1 else { return }

        let radius = min(2.0, min(rect.width, rect.height) * 0.25)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        stroke(path, color: cgColor(for: annotation.color), width: annotation.lineWidth, join: .round, in: ctx)
    }

    private static func stroke(
        _ path: CGPath,
        color: CGColor,
        width: CGFloat,
        join: CGLineJoin? = nil,
        in context: CGContext
    ) {
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(width)
        if let join { context.setLineJoin(join) }
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawPen(_ annotation: ScreenshotAnnotation, path: CGPath?, in ctx: CGContext) {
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
        } else if let path, pts.count >= 3, let last = pts.last {
            ctx.addPath(path)
            ctx.addLine(to: last)
            ctx.strokePath()
        } else {
            let strokePath = CGMutablePath()
            strokePath.move(to: first)
            if pts.count == 2 {
                strokePath.addLine(to: pts[1])
            } else {
                appendPenSegments(pts, to: strokePath, startingAt: 1)
                if let last = pts.last { strokePath.addLine(to: last) }
            }
            ctx.addPath(strokePath)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func drawMosaic(
        _ annotation: ScreenshotAnnotation,
        in ctx: CGContext,
        baseImage: CGImage?,
        cropPixelRect: CGRect,
        selectionSize: CGSize,
        scale: CGFloat,
        selectionOrigin: CGPoint,
        shouldCache: Bool,
        activeMosaicBacking: CGImage?,
        mosaicCache: inout ScreenshotMosaicCache
    ) {
        let selectionBounds = CGRect(origin: .zero, size: selectionSize)
        let rawRect: CGRect
        if annotation.points.isEmpty {
            rawRect = annotation.normalizedRect
        } else {
            let pad = max(10, annotation.lineWidth * 3)
            let pointsBounds = annotation.points.reduce(CGRect.null) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
            rawRect = pointsBounds.insetBy(dx: -pad, dy: -pad)
        }

        let localRect = rawRect.intersection(selectionBounds)
        guard !localRect.isNull, localRect.width >= 2, localRect.height >= 2 else { return }

        let blockPoints = max(8.0, min(18.0, annotation.lineWidth * 2.5))
        let columns = max(1, Int((localRect.width / blockPoints).rounded(.up)))
        let rows = max(1, Int((localRect.height / blockPoints).rounded(.up)))
        let cacheKey = MosaicCacheKey(
            id: annotation.id,
            originX: selectionOrigin.x,
            originY: selectionOrigin.y,
            blockSize: blockPoints,
            rect: localRect
        )

        ctx.saveGState()
        if !annotation.points.isEmpty {
            if annotation.points.count == 1, let point = annotation.points.first {
                let radius = max(7, annotation.lineWidth * 2.25)
                ctx.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
                ctx.clip()
            } else {
                let brushPath = CGMutablePath()
                if let first = annotation.points.first {
                    brushPath.move(to: first)
                    for point in annotation.points.dropFirst() {
                        brushPath.addLine(to: point)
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
            }
        } else {
            ctx.clip(to: localRect)
        }

        if let activeMosaicBacking {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: selectionSize.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .none
            ctx.draw(activeMosaicBacking, in: CGRect(origin: .zero, size: selectionSize))
            ctx.restoreGState()
            ctx.restoreGState()
            return
        }

        if shouldCache, let pixelated = mosaicCache.image(for: cacheKey) {
            drawPixelated(pixelated, in: localRect, context: ctx)
            ctx.restoreGState()
            return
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
                if let pixelated = makePixelatedImage(patch, columns: columns, rows: rows) {
                    if shouldCache { mosaicCache.insert(pixelated, for: cacheKey) }
                    drawPixelated(pixelated, in: localRect, context: ctx)
                    ctx.restoreGState()
                    return
                }
            }
        }

        // Clean checkerboard fallback when baseImage is unavailable.
        _ = scale
        let stepX = localRect.width / CGFloat(columns)
        let stepY = localRect.height / CGFloat(rows)
        for row in 0 ..< rows {
            for col in 0 ..< columns {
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

    static func makeMosaicBacking(
        image: CGImage,
        cropPixelRect: CGRect,
        selectionSize: CGSize,
        blockSize: CGFloat
    ) -> CGImage? {
        guard cropPixelRect.width >= 1, cropPixelRect.height >= 1,
              selectionSize.width >= 1, selectionSize.height >= 1,
              let crop = image.cropping(to: cropPixelRect.integral) else { return nil }
        let columns = max(1, Int((selectionSize.width / blockSize).rounded(.up)))
        let rows = max(1, Int((selectionSize.height / blockSize).rounded(.up)))
        return makePixelatedImage(crop, columns: columns, rows: rows)
    }

    private static func makePixelatedImage(_ image: CGImage, columns: Int, rows: Int) -> CGImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: columns,
            height: rows,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        return context.makeImage()
    }

    private static func drawPixelated(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private static func textLayoutRect(for annotation: ScreenshotAnnotation, selectionSize: CGSize) -> CGRect {
        let maxWidth = max(40, selectionSize.width - annotation.startPoint.x - 4)
        let maxHeight = max(24, selectionSize.height - annotation.startPoint.y - 4)
        return CGRect(origin: annotation.startPoint, size: CGSize(width: maxWidth, height: maxHeight))
    }

    private static func attributedText(for annotation: ScreenshotAnnotation) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: annotation.text, attributes: [
            .font: NSFont.systemFont(ofSize: annotation.fontSize, weight: .semibold),
            .foregroundColor: NSColor(cgColor: cgColor(for: annotation.color)) ?? .white,
            .paragraphStyle: paragraph
        ])
    }

    static func textBounds(for annotation: ScreenshotAnnotation, selectionSize: CGSize) -> CGRect {
        guard !annotation.text.isEmpty else { return .null }
        let layoutRect = textLayoutRect(for: annotation, selectionSize: selectionSize)
        let measured = attributedText(for: annotation).boundingRect(
            with: CGSize(width: layoutRect.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return CGRect(origin: layoutRect.origin, size: CGSize(
            width: min(layoutRect.width, ceil(measured.width)),
            height: min(layoutRect.height, ceil(measured.height))
        ))
    }

    private static func drawText(_ annotation: ScreenshotAnnotation, selectionSize: CGSize, in context: CGContext) {
        guard !annotation.text.isEmpty else { return }
        let drawRect = textLayoutRect(for: annotation, selectionSize: selectionSize)
        let text = attributedText(for: annotation)
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let path = CGPath(rect: CGRect(origin: .zero, size: drawRect.size), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        context.saveGState()
        context.translateBy(x: drawRect.minX, y: drawRect.maxY)
        context.scaleBy(x: 1, y: -1)
        CTFrameDraw(frame, context)
        context.restoreGState()
    }
}
