import AppKit
import CoreText

/// Renders and caches crisp Retina-ready menu bar status icons + per-metric SF Symbol pairs
/// with per-item semantic accents and optional corner micro-badges (e.g. battery pause / AC plug / discharge / memory pressure),
/// using pre-rasterized symbol `CGImage`s and an 8-bit `CGContext` + `CoreText` pipeline.
@MainActor
enum MenuBarRenderer {
    enum StatusTone: Int, Equatable, Hashable, Sendable {
        case monochrome = 0
        case green = 1
        case cyan = 2
        case orange = 3
        case red = 4
    }

    struct MetricItem: Equatable, Hashable, Sendable {
        let symbolName: String
        let overlaySymbol: String?
        let symbolTone: StatusTone
        let text: String

        init(
            symbolName: String,
            overlaySymbol: String? = nil,
            symbolTone: StatusTone = .monochrome,
            text: String
        ) {
            self.symbolName = symbolName
            self.overlaySymbol = overlaySymbol
            self.symbolTone = symbolTone
            self.text = text
        }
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
        let role: Int // 0 = metric, 1 = leading status, 2 = micro overlay
        let colorKey: Int // 0 = black, 1 = white, 2 = green, 3 = cyan, 4 = orange, 5 = red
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
        let hasSemanticTint = (tone != .monochrome) || items.contains { $0.symbolTone != .monochrome }
        let isDark: Bool = {
            guard hasSemanticTint else { return false }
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

        let primaryColorKey: Int = hasSemanticTint ? (isDark ? 1 : 0) : 0
        let primaryColor: NSColor = (primaryColorKey == 1) ? .white : .black

        func resolveColor(for itemTone: StatusTone) -> (key: Int, color: NSColor) {
            switch itemTone {
            case .monochrome:
                return (primaryColorKey, primaryColor)
            case .green:
                return (2, isDark ? NSColor(red: 0.24, green: 0.86, blue: 0.46, alpha: 1.0) : .systemGreen)
            case .cyan:
                return (3, isDark ? NSColor(red: 0.34, green: 0.78, blue: 0.98, alpha: 1.0) : .systemBlue)
            case .orange:
                return (4, .systemOrange)
            case .red:
                return (5, .systemRed)
            }
        }

        let statusTint = resolveColor(for: tone)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: textFont,
            .foregroundColor: primaryColor
        ]
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: statusTint.color
        ]

        var totalWidth: CGFloat = horizontalMargin

        let resolvedStatus = statusSymbol.flatMap {
            cachedSymbol(name: $0, role: 1, colorKey: statusTint.key, color: statusTint.color, scale: scale)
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
            let overlay: CachedSymbol?
            let slotWidth: CGFloat
            let line: CTLine
            let textWidth: CGFloat
            let ascent: CGFloat
            let descent: CGFloat
        }

        var preparedItems: [PreparedMetric] = []
        preparedItems.reserveCapacity(items.count)
        for item in items {
            let itemTint = resolveColor(for: item.symbolTone)
            let sym = cachedSymbol(name: item.symbolName, role: 0, colorKey: itemTint.key, color: itemTint.color, scale: scale)
            let ov = item.overlaySymbol.flatMap {
                cachedSymbol(name: $0, role: 2, colorKey: itemTint.key, color: itemTint.color, scale: scale)
            }
            let baseW = sym?.size.width ?? 12
            let slotW = baseW + (ov != nil ? 2.5 : 0)

            let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.text, attributes: textAttrs))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            preparedItems.append(
                PreparedMetric(
                    symbol: sym,
                    overlay: ov,
                    slotWidth: slotW,
                    line: line,
                    textWidth: w,
                    ascent: ascent,
                    descent: descent
                )
            )
        }

        if !preparedItems.isEmpty {
            if resolvedStatus != nil || badgeLine != nil {
                totalWidth += statusToItemsGap
            }
            for (idx, metric) in preparedItems.enumerated() {
                totalWidth += metric.slotWidth + symbolToTextGap + metric.textWidth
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

                if let ov = metric.overlay {
                    // Punch a crisp 1pt knockout halo in the bottom-right corner before drawing the micro-badge.
                    let ovX = x + sym.size.width - ov.size.width + 2.5
                    let ovY = max(1.0, symY - 1.2)
                    let ovRect = CGRect(x: ovX, y: ovY, width: ov.size.width, height: ov.size.height)
                    ctx.saveGState()
                    ctx.setBlendMode(.clear)
                    ctx.fillEllipse(in: ovRect.insetBy(dx: -0.9, dy: -0.9))
                    ctx.restoreGState()
                    ctx.draw(ov.cgImage, in: ovRect)
                }
            }
            x += metric.slotWidth + symbolToTextGap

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
        image.isTemplate = !hasSemanticTint

        lastKey = key
        lastImage = image
        return image
    }

    private static func cachedSymbol(
        name: String,
        role: Int,
        colorKey: Int,
        color: NSColor,
        scale: CGFloat
    ) -> CachedSymbol? {
        let key = SymbolCacheKey(name: name, role: role, colorKey: colorKey, scale: Int(scale.rounded()))
        if let hit = symbolCache[key] {
            return hit
        }

        let ptFontSize: CGFloat = switch role {
        case 1: 12.5
        case 2: 7.5
        default: 11.5
        }
        let weight: NSFont.Weight = (role == 0) ? .medium : .bold

        let baseConfig = NSImage.SymbolConfiguration(
            pointSize: ptFontSize,
            weight: weight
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
