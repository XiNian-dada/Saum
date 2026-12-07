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
            case .step:
                drawStep(annotation, in: ctx)
            case .eyedropper:
                break
            }
        }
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
        let number = NSAttributedString(string: String(annotation.stepNumber), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: annotation.stepNumber > 99 ? 10 : 14, weight: .bold),
            .foregroundColor: annotation.color == .white || annotation.color == .yellow ? NSColor.black : NSColor.white
        ])
        let size = number.size()
        number.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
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
