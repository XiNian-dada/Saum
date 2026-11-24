import AppKit
import CoreText

/// Renders and caches crisp Retina-ready menu bar status icons + per-metric SF Symbol pairs
/// using pre-rasterized symbol `CGImage`s and an 8-bit `CGContext` + `CoreText` pipeline
/// (avoids `NSCustomImageRep` redraw callbacks, repeated `CUICatalog` lookups, and float16 rasterization).
@MainActor
enum MenuBarRenderer {
    enum StatusTone: Equatable, Hashable, Sendable {
        case monochrome
        case orange
        case red
    }

    struct MetricItem: Equatable, Sendable {
        let symbolName: String
        let text: String
    }

    private struct RenderKey: Equatable {
        let statusSymbol: String?
        let tone: StatusTone
        let items: [MetricItem]
        let badgeCount: Int?
        let isDarkAppearance: Bool
        let scale: CGFloat
    }

    private struct SymbolCacheKey: Hashable {
        let name: String
        let isStatus: Bool
        let tintKind: Int // 0 = black/template, 1 = dark-mode white label, 2 = orange, 3 = red
        let scale: Int
    }

    private struct CachedSymbol {
        let cgImage: CGImage
        let size: CGSize
    }

    private static let textFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private static var symbolCache: [SymbolCacheKey: CachedSymbol] = [:]
    private static var lastKey: RenderKey?
    private static var lastImage: NSImage?

    static func render(
        statusSymbol: String?,
        tone: StatusTone,
        items: [MetricItem],
        badgeCount: Int?
    ) -> NSImage {
        let scale = max(1.0, NSScreen.main?.backingScaleFactor ?? 2.0)
        let isDark: Bool = {
            if tone == .monochrome { return false }
            let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }()

        let key = RenderKey(
            statusSymbol: statusSymbol,
            tone: tone,
            items: items,
            badgeCount: badgeCount,
            isDarkAppearance: isDark,
            scale: scale
        )
        if key == lastKey, let cached = lastImage {
            return cached
        }

        let canvasHeight: CGFloat = 18
        let horizontalMargin: CGFloat = 2
        let symbolToTextGap: CGFloat = 2.5
        let itemGap: CGFloat = 7.5
        let statusToItemsGap: CGFloat = 6

        let primaryTintKind: Int = (tone == .monochrome) ? 0 : (isDark ? 1 : 0)
        let accentTintKind: Int = switch tone {
        case .monochrome: 0
        case .orange: 2
        case .red: 3
        }

        let primaryColor: NSColor = (tone == .monochrome) ? .black : (isDark ? .white : .black)
        let accentColor: NSColor = switch tone {
        case .monochrome: .black
        case .orange: .systemOrange
        case .red: .systemRed
        }

        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: textFont,
            .foregroundColor: primaryColor
        ]
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: accentColor
        ]

        var totalWidth: CGFloat = horizontalMargin

        let resolvedStatus = statusSymbol.flatMap {
            cachedSymbol(name: $0, isStatus: true, tintKind: accentTintKind, color: accentColor, scale: scale)
        }
        if let resolvedStatus {
            totalWidth += resolvedStatus.size.width
        }

        var badgeLine: (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat)?
        if let badgeCount, badgeCount > 0 {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(badgeCount)", attributes: badgeAttrs))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            badgeLine = (line, w, ascent, descent)
            if resolvedStatus != nil {
                totalWidth += 3
            }
            totalWidth += w
        }

        struct PreparedMetric {
            let symbol: CachedSymbol?
            let line: CTLine
            let textWidth: CGFloat
            let ascent: CGFloat
            let descent: CGFloat
        }

        var preparedItems: [PreparedMetric] = []
        preparedItems.reserveCapacity(items.count)
        for item in items {
            let sym = cachedSymbol(name: item.symbolName, isStatus: false, tintKind: primaryTintKind, color: primaryColor, scale: scale)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.text, attributes: textAttrs))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            preparedItems.append(PreparedMetric(symbol: sym, line: line, textWidth: w, ascent: ascent, descent: descent))
        }

        if !preparedItems.isEmpty {
            if resolvedStatus != nil || badgeLine != nil {
                totalWidth += statusToItemsGap
            }
            for (idx, metric) in preparedItems.enumerated() {
                totalWidth += (metric.symbol?.size.width ?? 12) + symbolToTextGap + metric.textWidth
                if idx < preparedItems.count - 1 {
                    totalWidth += itemGap
                }
            }
        }

        totalWidth = max(18, ceil(totalWidth + horizontalMargin))
        let pixelWidth = max(1, Int(ceil(totalWidth * scale)))
        let pixelHeight = max(1, Int(ceil(canvasHeight * scale)))

        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return NSImage(size: NSSize(width: totalWidth, height: canvasHeight))
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(false)

        var x = horizontalMargin

        if let sym = resolvedStatus {
            let y = (canvasHeight - sym.size.height) / 2
            ctx.draw(sym.cgImage, in: CGRect(x: x, y: y, width: sym.size.width, height: sym.size.height))
            x += sym.size.width
        }

        if let badge = badgeLine {
            if resolvedStatus != nil {
                x += 3
            }
            let y = (canvasHeight - (badge.ascent + badge.descent)) / 2 + badge.descent
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(badge.line, ctx)
            x += badge.width
        }

        if !preparedItems.isEmpty && (resolvedStatus != nil || badgeLine != nil) {
            x += statusToItemsGap
        }

        for (idx, metric) in preparedItems.enumerated() {
            if let sym = metric.symbol {
                let symY = (canvasHeight - sym.size.height) / 2
                ctx.draw(sym.cgImage, in: CGRect(x: x, y: symY, width: sym.size.width, height: sym.size.height))
                x += sym.size.width + symbolToTextGap
            } else {
                x += 12 + symbolToTextGap
            }

            let txtY = (canvasHeight - (metric.ascent + metric.descent)) / 2 + metric.descent
            ctx.textPosition = CGPoint(x: x, y: txtY)
            CTLineDraw(metric.line, ctx)
            x += metric.textWidth

            if idx < preparedItems.count - 1 {
                x += itemGap
            }
        }

        let image: NSImage
        if let cgImage = ctx.makeImage() {
            image = NSImage(cgImage: cgImage, size: NSSize(width: totalWidth, height: canvasHeight))
        } else {
            image = NSImage(size: NSSize(width: totalWidth, height: canvasHeight))
        }
        image.isTemplate = (tone == .monochrome)

        lastKey = key
        lastImage = image
        return image
    }

    private static func cachedSymbol(
        name: String,
        isStatus: Bool,
        tintKind: Int,
        color: NSColor,
        scale: CGFloat
    ) -> CachedSymbol? {
        let key = SymbolCacheKey(name: name, isStatus: isStatus, tintKind: tintKind, scale: Int(scale.rounded()))
        if let hit = symbolCache[key] {
            return hit
        }

        let baseConfig = NSImage.SymbolConfiguration(
            pointSize: isStatus ? 12.5 : 11.5,
            weight: isStatus ? .semibold : .medium
        ).applying(NSImage.SymbolConfiguration(paletteColors: [color]))

        guard let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(baseConfig) else {
            return nil
        }

        let ptSize = sym.size
        guard ptSize.width > 0, ptSize.height > 0 else { return nil }

        let pxW = max(1, Int(ceil(ptSize.width * scale)))
        let pxH = max(1, Int(ceil(ptSize.height * scale)))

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
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        sym.draw(in: NSRect(origin: .zero, size: ptSize))
        NSGraphicsContext.restoreGraphicsState()

        guard let cg = ctx.makeImage() else { return nil }
        let entry = CachedSymbol(cgImage: cg, size: ptSize)
        symbolCache[key] = entry
        return entry
    }
}
