import AppKit
import CoreGraphics
import CoreText
import SaumCore
import UniformTypeIdentifiers

// MARK: - Shared Annotation Renderer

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
                if annotation.id == incrementalPenID, let incrementalPenPath {
                    drawPen(annotation, path: incrementalPenPath, in: ctx)
                } else {
                    drawPen(annotation, in: ctx)
                }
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
            kCTFontAttributeName: CTFontCreateWithName(".SFNS-Bold" as CFString, fontSize, nil),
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

    private static func drawPen(_ annotation: ScreenshotAnnotation, path: CGPath, in ctx: CGContext) {
        let points = annotation.points
        guard points.count >= 3, let last = points.last else {
            drawPen(annotation, in: ctx)
            return
        }
        ctx.saveGState()
        ctx.setStrokeColor(cgColor(for: annotation.color))
        ctx.setLineWidth(annotation.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.addLine(to: last)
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
                        if shouldCache { mosaicCache.insert(pixelated, for: cacheKey) }
                        drawPixelated(pixelated, in: localRect, context: ctx)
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
        context.draw(crop, in: CGRect(x: 0, y: 0, width: columns, height: rows))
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

    private static func drawText(_ annotation: ScreenshotAnnotation, selectionSize: CGSize, in context: CGContext) {
        let trimmed = annotation.text
        guard !trimmed.isEmpty else { return }

        let maxWidth = max(40, selectionSize.width - annotation.startPoint.x - 4)
        let maxHeight = max(24, selectionSize.height - annotation.startPoint.y - 4)
        let drawRect = CGRect(x: annotation.startPoint.x, y: annotation.startPoint.y, width: maxWidth, height: maxHeight)
        let color = cgColor(for: annotation.color)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateWithName(".SFNS-Semibold" as CFString, annotation.fontSize, nil),
            kCTForegroundColorAttributeName: color
        ]
        let text = CFAttributedStringCreate(nil, trimmed as CFString, attributes as CFDictionary)!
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
