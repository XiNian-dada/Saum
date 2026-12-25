import AppKit
import CoreGraphics
import CoreText
import Foundation
import SaumCore

/// Architecture: Builds and caches reusable symbols, meter specimens, and bitmap drawing helpers.
/// Performance: Symbol rasterization is lazy and shared by the status item and settings previews.
/// Troubleshooting: Verify icon role, color key, and scale before debugging a missing glyph.
extension MenuBarRenderer {
    static func makeTextLine(
        _ text: String,
        font: NSFont,
        colorKey: Int,
        color: NSColor
    ) -> (line: CTLine, width: CGFloat) {
        let key = TextLineKey(text: text, font: font, colorKey: colorKey)
        if let hit = textLineCache[key] { return hit }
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
        scale: CGFloat,
        in ctx: CGContext
    ) {
        let s = max(1, scale)
        let thickness = max(0.5, 1.0 / s)
        let snappedX = snap(x - thickness * 0.5, scale: s)
        let snappedY = snap(centerY - height * 0.5, scale: s)
        let snappedH = snap(height, scale: s)
        withSavedGraphicsState(of: ctx) {
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: snappedX, y: snappedY, width: thickness, height: snappedH))
        }
    }

    static func specimen(_ item: MetricItem, scale: CGFloat) -> NSImage {
        let role = item.metric == .battery ? 3 : 0
        let key = SymbolCacheKey(mark: item.mark, role: role, colorKey: 0, scale: Int((scale * 100).rounded()))
        if let hit = specimenCache[key] {
            return hit
        }
        guard let symbol = cachedSymbol(item.mark, role: role, colorKey: 0, color: .black, scale: scale) else {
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
        let resolved = resolveColor(for: item.symbolTone, isDark: true, primaryColorKey: 1, primaryColor: .white)
        let colorKey = resolved.key
        let color = resolved.color

        let role = item.metric == .battery ? 3 : 0
        guard let sym = cachedSymbol(item.mark, role: role, colorKey: colorKey, color: color, scale: scale) else {
            return NSImage(size: CGSize(width: 16, height: 16))
        }
        guard let overlayName = item.overlaySymbol,
              let ov = cachedSymbol(.symbol(overlayName), role: 2, colorKey: colorKey, color: color, scale: scale) else {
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
        role: Int,
        colorKey: Int,
        color: NSColor,
        scale: CGFloat
    ) -> CachedSymbol? {
        let key = SymbolCacheKey(mark: mark, role: role, colorKey: colorKey, scale: Int((scale * 100).rounded()))
        if let hit = symbolCache[key] {
            return hit
        }

        let ptFontSize: CGFloat = switch role {
        case 1: 15.0 // leading status icon (matches native macOS menu bar icon scale)
        case 2: 9.5  // bottom-right micro-badge (crisp legible cutout)
        case 3: 15.0 // landscape battery symbol
        case 4: 11.5 // alert pill leading icon (balanced with 11.5pt tabular count)
        default: 14.5 // temperature, power or fan
        }
        let weight: NSFont.Weight = switch role {
        case 1, 4: .semibold
        case 2: .bold
        default: .medium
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
            if level > 0 { fillRect = glyph.fillRect(level: level) }
        } else {
            let name: String
            switch mark {
            case let .symbol(value): name = value
            case let .meter(glyph, _): name = glyph.fallbackSymbol
            case .artwork: return nil
            }
            let config = NSImage.SymbolConfiguration(pointSize: ptFontSize, weight: weight).applying(.preferringMonochrome())
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            else { return nil }
            symbol = image
            let fit = role == 0 ? min(1, 20 / image.size.width, 20 / image.size.height) : 1
            ptSize = CGSize(width: image.size.width * fit, height: image.size.height * fit)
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
            symbol.draw(in: NSRect(origin: drawOrigin, size: ptSize))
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
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(origin: .zero, size: canvasSize))

        guard let cg = ctx.makeImage() else { return nil }
        let entry = CachedSymbol(cgImage: cg, size: canvasSize)
        symbolCache.insert(entry, for: key)
        return entry
    }

    static func makeBitmapContext(width: CGFloat, height: CGFloat, scale: CGFloat) -> CGContext? {
        let pxW = max(1, Int(ceil(width * scale)))
        let pxH = max(1, Int(ceil(height * scale)))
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
            ctx.fillEllipse(in: ovRect.insetBy(dx: -1.1, dy: -1.1))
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
