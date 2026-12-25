import AppKit
import CoreGraphics
import CoreText
import Foundation
import SaumCore

/// Architecture: Builds and caches reusable symbols, meter specimens, and bitmap drawing helpers.
/// Performance: Symbol rasterization is lazy and shared by the status item and settings previews.
/// Troubleshooting: Verify icon role, ink, and scale before debugging a missing glyph.
extension MenuBarRenderer {
    static func makeTextLine(
        _ text: String,
        font: NSFont,
        white: Bool
    ) -> (line: CTLine, width: CGFloat) {
        let key = TextLineKey(text: text, font: font, white: white)
        if let hit = textLineCache[key] { return hit }
        let color: NSColor = white ? .white : .black
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let measured = (line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        textLineCache.insert(measured, for: key)
        return measured
    }

    static func drawText(_ line: CTLine, at position: CGPoint, in context: CGContext) {
        context.textPosition = position
        CTLineDraw(line, context)
    }

    static func drawCentered(
        _ symbol: CachedSymbol,
        x: CGFloat,
        centerY: CGFloat,
        scale: CGFloat,
        in context: CGContext
    ) {
        let origin = CGPoint(x: snap(x, scale: scale), y: snap(centerY - symbol.size.height / 2, scale: scale))
        context.draw(symbol.cgImage, in: CGRect(origin: origin, size: symbol.size))
    }

    static func drawHairline(
        x: CGFloat,
        centerY: CGFloat,
        height: CGFloat,
        color: NSColor,
        alpha: CGFloat,
        scale: CGFloat,
        in ctx: CGContext
    ) {
        let s = max(1, scale)
        let thickness = 1 / s
        let snappedX = snap(x - thickness * 0.5, scale: s)
        let snappedY = snap(centerY - height * 0.5, scale: s)
        let snappedH = snap(height, scale: s)
        withSavedGraphicsState(of: ctx) {
            ctx.setFillColor(color.cgColor)
            ctx.setAlpha(alpha)
            ctx.fill(CGRect(x: snappedX, y: snappedY, width: thickness, height: snappedH))
        }
    }

    static func specimen(_ item: MetricItem, scale: CGFloat) -> NSImage {
        let role: SymbolRole = item.metric == .battery ? .battery : .metric
        let appearance = RasterAppearance(NSApp.effectiveAppearance)
        // Picker specimens share the base mask only. Live overlays are composited separately.
        let key = SymbolCacheKey(mark: item.mark, role: role, ink: .black, appearance: appearance.key, scale: scale)
        if let hit = specimenCache[key] {
            return hit
        }
        guard let symbol = cachedSymbol(item.mark, role: role, ink: .black, appearance: appearance, scale: scale) else {
            return NSImage(size: CGSize(width: 18, height: 18))
        }
        let image = NSImage(cgImage: symbol.cgImage, size: symbol.size)
        image.isTemplate = true
        specimenCache.insert(image, for: key)
        return image
    }

    /// Renders a single metric glyph for dark surfaces (such as the expanded Notch Island) so it stays
    /// 100% consistent with the user's configured menu bar icon style, fill level, tone, and micro-overlay badge.
    static func darkNotchGlyph(_ item: MetricItem, scale: CGFloat) -> NSImage {
        let appearance = RasterAppearance(NSApp.effectiveAppearance, darkSurface: true)
        let ink: Ink = item.symbolTone == .monochrome ? .white : .accent(item.symbolTone)
        let role: SymbolRole = item.metric == .battery ? .battery : .metric
        guard let sym = cachedSymbol(item.mark, role: role, ink: ink, appearance: appearance, scale: scale) else {
            return NSImage(size: CGSize(width: 16, height: 16))
        }
        guard let overlayName = item.overlaySymbol,
              let ov = cachedSymbol(.symbol(overlayName), role: .overlay, ink: ink, appearance: appearance, scale: scale) else {
            return monochromeImage(for: sym)
        }

        let overhang: CGFloat = 3.0
        let padBottom: CGFloat = 2.0
        let totalW = ceil(sym.size.width + overhang)
        let totalH = ceil(sym.size.height + padBottom)
        guard let ctx = makeBitmapContext(width: totalW, height: totalH, scale: scale) else {
            return monochromeImage(for: sym)
        }
        ctx.interpolationQuality = .high
        ctx.draw(sym.cgImage, in: CGRect(x: 0, y: padBottom, width: sym.size.width, height: sym.size.height))

        let ovX = snap(sym.size.width - ov.size.width + overhang, scale: scale)
        let ovY = snap(max(0.5, padBottom - 2.0), scale: scale)
        drawOverlayBadge(ov, at: CGPoint(x: ovX, y: ovY), in: ctx)

        guard let cg = ctx.makeImage() else { return monochromeImage(for: sym) }
        return monochromeImage(cg, size: NSSize(width: totalW, height: totalH))
    }

    static func cachedSymbol(
        _ mark: MetricMark,
        role: SymbolRole,
        ink: Ink,
        appearance: RasterAppearance,
        scale: CGFloat
    ) -> CachedSymbol? {
        let key = SymbolCacheKey(mark: mark, role: role, ink: ink, appearance: appearance.key, scale: scale)
        if let hit = symbolCache[key] {
            return hit
        }

        let symbol: NSImage?
        let ptSize: CGSize
        var fillRect: CGRect?
        if case let .artwork(icon, _) = mark {
            symbol = nil
            ptSize = MenuBarMeterArtwork.size(for: icon)
        } else if case let .meter(glyph, level) = mark, let outline = glyph.outline {
            symbol = outline
            ptSize = outline.size
            if level > 0 {
                var rect = glyph.fillRect(level: level)
                rect.size.width = snap(rect.width, scale: scale)
                rect.size.height = snap(rect.height, scale: scale)
                fillRect = rect
            }
        } else {
            let name: String
            switch mark {
            case let .symbol(value): name = value
            case let .meter(glyph, _): name = glyph.fallbackSymbol
            case .artwork: return nil
            }
            // Fit the vector before rasterizing. Keep each symbol inside its fixed advance.
            let spec: (pointSize: CGFloat, weight: NSFont.Weight, width: CGFloat, height: CGFloat) = switch role {
            case .metric: (14.5, .medium, name == "cpu" ? 18 : 19, 18)
            case .status: (15, .semibold, 22, 20)
            case .overlay: (9.5, .bold, 12, 12)
            case .battery: (15, .medium, 28, 18)
            case .alert: (11.5, .semibold, 15, 14)
            }
            let config = NSImage.SymbolConfiguration(pointSize: spec.pointSize, weight: spec.weight).applying(.preferringMonochrome())
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            else { return nil }
            symbol = image
            let size = image.size
            guard size.width > 0, size.height > 0 else { return nil }
            let fit = min(1, spec.width / size.width, spec.height / size.height)
            ptSize = CGSize(width: min(spec.width, size.width * fit), height: min(spec.height, size.height * fit))
        }
        guard ptSize.width > 0, ptSize.height > 0 else { return nil }

        guard let ctx = makeBitmapContext(width: ptSize.width, height: ptSize.height, scale: scale) else {
            return nil
        }
        let canvasSize = CGSize(width: CGFloat(ctx.width) / scale, height: CGFloat(ctx.height) / scale)
        let drawOrigin = CGPoint(
            x: (canvasSize.width - ptSize.width) * 0.5,
            y: (canvasSize.height - ptSize.height) * 0.5
        )
        if let symbol {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            appearance.value.performAsCurrentDrawingAppearance {
                symbol.draw(in: NSRect(origin: drawOrigin, size: ptSize))
            }
            NSGraphicsContext.restoreGraphicsState()
        } else if case let .artwork(icon, level) = mark {
            withSavedGraphicsState(of: ctx) {
                ctx.translateBy(x: drawOrigin.x, y: drawOrigin.y)
                MenuBarMeterArtwork.draw(icon, level: level, in: ctx)
            }
        }

        if let rect = fillRect {
            let radius = min(0.9, min(rect.width, rect.height) / 2)
            let centeredRect = rect.offsetBy(dx: drawOrigin.x, dy: drawOrigin.y)
            ctx.addPath(CGPath(roundedRect: centeredRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fillPath()
        }
        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(ink.color(in: appearance.value, forAlertSymbol: role == .alert).cgColor)
        ctx.fill(CGRect(origin: .zero, size: canvasSize))

        guard let cg = ctx.makeImage() else { return nil }
        let entry = CachedSymbol(cgImage: cg, size: canvasSize)
        symbolCache.insert(entry, for: key)
        return entry
    }

    static func makeBitmapContext(width: CGFloat, height: CGFloat, scale: CGFloat) -> CGContext? {
        guard scale.isFinite, scale > 0,
              let pxW = Int(exactly: ceil(width * scale)), pxW > 0,
              let pxH = Int(exactly: ceil(height * scale)), pxH > 0 else { return nil }
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.scaleBy(x: scale, y: scale)
        return ctx
    }

    static func drawOverlayBadge(_ ov: CachedSymbol, at origin: CGPoint, in ctx: CGContext) {
        let ovRect = CGRect(origin: origin, size: ov.size)
        withSavedGraphicsState(of: ctx) {
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: ovRect.insetBy(dx: -1, dy: -1))
        }
        ctx.draw(ov.cgImage, in: ovRect)
    }

    static func withSavedGraphicsState<T>(of context: CGContext, drawing: () throws -> T) rethrows -> T {
        context.saveGState()
        defer { context.restoreGState() }
        return try drawing()
    }

    private static func monochromeImage(for symbol: CachedSymbol) -> NSImage {
        monochromeImage(symbol.cgImage, size: symbol.size)
    }

    private static func monochromeImage(_ cgImage: CGImage, size: CGSize) -> NSImage {
        let image = NSImage(cgImage: cgImage, size: size)
        image.isTemplate = false
        return image
    }
}
