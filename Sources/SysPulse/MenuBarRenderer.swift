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

    struct AlertSummary: Equatable, Hashable, Sendable {
        let criticalCount: Int
        let warningCount: Int

        var isEmpty: Bool { criticalCount == 0 && warningCount == 0 }
        var totalCount: Int { criticalCount + warningCount }
    }

    private struct RenderKey: Equatable {
        let statusSymbol: String?
        let tone: StatusTone
        let alertSummary: AlertSummary?
        let items: [MetricItem]
        let leadingPadding: CGFloat
        let isDarkAppearance: Bool
        let scale: CGFloat
    }

    private struct SymbolCacheKey: Hashable {
        let name: String
        let role: Int // 0 = metric, 1 = leading status, 2 = micro overlay, 3 = battery metric, 4 = alert pill symbol
        let colorKey: Int // 0 = black, 1 = white, 2 = green, 3 = cyan, 4 = orange, 5 = red
        let scale: Int
    }

    private struct CachedSymbol {
        let cgImage: CGImage
        let size: CGSize
    }

    /// Matches macOS `NSFont.menuBarFont(ofSize: 0)` (`13pt`, `capHeight = 9.16`) with tabular digits.
    private static let textFont = NSFont.monospacedDigitSystemFont(ofSize: 13.0, weight: .medium)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private static var symbolCache: [SymbolCacheKey: CachedSymbol] = [:]
    private static var lastKey: RenderKey?
    private static var lastImage: NSImage?

    /// Computes exact rendered image widths for every prefix `0...items.count` (`result[k]` is the width keeping `items.prefix(k)`)
    /// using cached symbol metrics and CoreText typographic bounds without allocating any `CGContext` or `CGImage`.
    static func measurePrefixWidths(
        statusSymbol: String?,
        fallbackEmptyStatusSymbol: String?,
        tone: StatusTone,
        alertSummary: AlertSummary? = nil,
        items: [MetricItem],
        appearance: NSAppearance? = nil
    ) -> [CGFloat] {
        let scale = max(1.0, NSScreen.main?.backingScaleFactor ?? 2.0)
        let activeAlerts = (alertSummary?.isEmpty == false) ? alertSummary : nil
        let hasSemanticTint = (activeAlerts != nil) || (tone != .monochrome) || items.contains { $0.symbolTone != .monochrome }
        let isDark: Bool = {
            guard hasSemanticTint else { return false }
            let effective = appearance ?? NSApp.effectiveAppearance
            let match = effective.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }()

        let horizontalMargin: CGFloat = 2.5
        let symbolToTextGap: CGFloat = 3.5
        let itemGap: CGFloat = 9.5
        let statusToItemsGap: CGFloat = 7.5
        let overlayOverhang: CGFloat = 3.0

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
                return (4, isDark ? NSColor(red: 1.0, green: 0.67, blue: 0.20, alpha: 1.0) : NSColor(red: 0.82, green: 0.44, blue: 0.0, alpha: 1.0))
            case .red:
                return (5, isDark ? NSColor(red: 1.0, green: 0.38, blue: 0.36, alpha: 1.0) : NSColor(red: 0.84, green: 0.14, blue: 0.14, alpha: 1.0))
            }
        }

        let statusTint = resolveColor(for: tone)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: textFont,
            .foregroundColor: primaryColor
        ]

        var alertPillWidth: CGFloat = 0
        if let alerts = activeAlerts {
            let alertPillPadX: CGFloat = 5.5
            let alertIconToCountGap: CGFloat = 2.5
            let alertSegmentGap: CGFloat = 6.0
            var segWidths: [CGFloat] = []
            if alerts.criticalCount > 0 {
                let tint = resolveColor(for: .red)
                let sym = cachedSymbol(name: "exclamationmark.octagon.fill", role: 4, colorKey: tint.key, color: tint.color, scale: scale)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(alerts.criticalCount)", attributes: [.font: badgeFont, .foregroundColor: tint.color]))
                var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
                segWidths.append((sym.map { $0.size.width + alertIconToCountGap } ?? 0) + w)
            }
            if alerts.warningCount > 0 {
                let tint = resolveColor(for: .orange)
                let sym = cachedSymbol(name: "exclamationmark.triangle.fill", role: 4, colorKey: tint.key, color: tint.color, scale: scale)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(alerts.warningCount)", attributes: [.font: badgeFont, .foregroundColor: tint.color]))
                var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
                segWidths.append((sym.map { $0.size.width + alertIconToCountGap } ?? 0) + w)
            }
            if !segWidths.isEmpty {
                let inner = segWidths.reduce(0, +) + CGFloat(max(0, segWidths.count - 1)) * alertSegmentGap
                alertPillWidth = alertPillPadX * 2 + inner
            }
        }

        let statusWidthWithItems: CGFloat = {
            if alertPillWidth > 0 { return alertPillWidth }
            guard let sym = statusSymbol,
                  let resolved = cachedSymbol(name: sym, role: 1, colorKey: statusTint.key, color: statusTint.color, scale: scale) else {
                return 0
            }
            return resolved.size.width
        }()

        let statusWidthWhenEmpty: CGFloat = {
            if alertPillWidth > 0 { return alertPillWidth }
            guard let sym = statusSymbol ?? fallbackEmptyStatusSymbol,
                  let resolved = cachedSymbol(name: sym, role: 1, colorKey: statusTint.key, color: statusTint.color, scale: scale) else {
                return 0
            }
            return resolved.size.width
        }()

        var itemWidths: [CGFloat] = []
        itemWidths.reserveCapacity(items.count)
        for item in items {
            let itemTint = resolveColor(for: item.symbolTone)
            let symRole = item.symbolName.hasPrefix("battery.") ? 3 : 0
            let sym = cachedSymbol(name: item.symbolName, role: symRole, colorKey: itemTint.key, color: itemTint.color, scale: scale)
            let baseW = sym?.size.width ?? 16
            let slotW = baseW + (item.overlaySymbol != nil ? overlayOverhang : 0)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.text, attributes: textAttrs))
            var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
            let textW = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
            itemWidths.append(slotW + symbolToTextGap + textW)
        }

        var result: [CGFloat] = []
        result.reserveCapacity(items.count + 1)
        result.append(max(22, ceil(horizontalMargin + statusWidthWhenEmpty + horizontalMargin)))

        var runningItemsWidth: CGFloat = 0
        for idx in 0..<itemWidths.count {
            if idx > 0 {
                runningItemsWidth += itemGap
            }
            runningItemsWidth += itemWidths[idx]
            var total = horizontalMargin + statusWidthWithItems
            if statusWidthWithItems > 0 {
                total += statusToItemsGap
            }
            total += runningItemsWidth
            result.append(max(22, ceil(total + horizontalMargin)))
        }
        return result
    }

    static func render(
        statusSymbol: String?,
        tone: StatusTone,
        alertSummary: AlertSummary? = nil,
        items: [MetricItem],
        leadingPadding: CGFloat = 0,
        appearance: NSAppearance? = nil
    ) -> NSImage {
        let scale = max(1.0, NSScreen.main?.backingScaleFactor ?? 2.0)
        let resolvedLeadingPad = max(0, ceil(leadingPadding))
        let activeAlerts = (alertSummary?.isEmpty == false) ? alertSummary : nil
        let hasSemanticTint = (activeAlerts != nil) || (tone != .monochrome) || items.contains { $0.symbolTone != .monochrome }
        let isDark: Bool = {
            guard hasSemanticTint else { return false }
            let effective = appearance ?? NSApp.effectiveAppearance
            let match = effective.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }()

        let key = RenderKey(
            statusSymbol: activeAlerts == nil ? statusSymbol : nil,
            tone: activeAlerts == nil ? tone : .monochrome,
            alertSummary: activeAlerts,
            items: items,
            leadingPadding: resolvedLeadingPad,
            isDarkAppearance: isDark,
            scale: scale
        )
        if key == lastKey, let cached = lastImage {
            return cached
        }

        let canvasHeight: CGFloat = 22
        let horizontalMargin: CGFloat = 2.5
        let symbolToTextGap: CGFloat = 3.5
        let itemGap: CGFloat = 9.5
        let statusToItemsGap: CGFloat = 7.5
        let overlayOverhang: CGFloat = 3.0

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
                return (4, isDark ? NSColor(red: 1.0, green: 0.67, blue: 0.20, alpha: 1.0) : NSColor(red: 0.82, green: 0.44, blue: 0.0, alpha: 1.0))
            case .red:
                return (5, isDark ? NSColor(red: 1.0, green: 0.38, blue: 0.36, alpha: 1.0) : NSColor(red: 0.84, green: 0.14, blue: 0.14, alpha: 1.0))
            }
        }

        let statusTint = resolveColor(for: tone)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: textFont,
            .foregroundColor: primaryColor
        ]

        struct PreparedAlertSegment {
            let symbol: CachedSymbol?
            let line: CTLine
            let textWidth: CGFloat
        }

        let alertPillPadX: CGFloat = 5.5
        let alertIconToCountGap: CGFloat = 2.5
        let alertSegmentGap: CGFloat = 6.0
        var preparedAlertSegments: [PreparedAlertSegment] = []
        var alertPillWidth: CGFloat = 0

        if let alerts = activeAlerts {
            if alerts.criticalCount > 0 {
                let tint = resolveColor(for: .red)
                let sym = cachedSymbol(name: "exclamationmark.octagon.fill", role: 4, colorKey: tint.key, color: tint.color, scale: scale)
                let attrs: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: tint.color]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(alerts.criticalCount)", attributes: attrs))
                var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
                preparedAlertSegments.append(PreparedAlertSegment(symbol: sym, line: line, textWidth: w))
            }
            if alerts.warningCount > 0 {
                let tint = resolveColor(for: .orange)
                let sym = cachedSymbol(name: "exclamationmark.triangle.fill", role: 4, colorKey: tint.key, color: tint.color, scale: scale)
                let attrs: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: tint.color]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(alerts.warningCount)", attributes: attrs))
                var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
                preparedAlertSegments.append(PreparedAlertSegment(symbol: sym, line: line, textWidth: w))
            }
            if !preparedAlertSegments.isEmpty {
                var innerW: CGFloat = 0
                for (idx, seg) in preparedAlertSegments.enumerated() {
                    if let sym = seg.symbol {
                        innerW += sym.size.width + alertIconToCountGap
                    }
                    innerW += seg.textWidth
                    if idx < preparedAlertSegments.count - 1 {
                        innerW += alertSegmentGap
                    }
                }
                alertPillWidth = alertPillPadX * 2 + innerW
            }
        }

        var totalWidth: CGFloat = horizontalMargin

        let resolvedStatus: CachedSymbol? = (activeAlerts == nil)
            ? statusSymbol.flatMap { cachedSymbol(name: $0, role: 1, colorKey: statusTint.key, color: statusTint.color, scale: scale) }
            : nil

        if alertPillWidth > 0 {
            totalWidth += alertPillWidth
        } else if let resolvedStatus {
            totalWidth += resolvedStatus.size.width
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
            let symRole = item.symbolName.hasPrefix("battery.") ? 3 : 0
            let sym = cachedSymbol(name: item.symbolName, role: symRole, colorKey: itemTint.key, color: itemTint.color, scale: scale)
            let ov = item.overlaySymbol.flatMap {
                cachedSymbol(name: $0, role: 2, colorKey: itemTint.key, color: itemTint.color, scale: scale)
            }
            let baseW = sym?.size.width ?? 16
            let slotW = baseW + (ov != nil ? overlayOverhang : 0)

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

        let hasLeadingChrome = alertPillWidth > 0 || resolvedStatus != nil
        if !preparedItems.isEmpty {
            if hasLeadingChrome {
                totalWidth += statusToItemsGap
            }
            for (idx, metric) in preparedItems.enumerated() {
                totalWidth += metric.slotWidth + symbolToTextGap + metric.textWidth
                if idx < preparedItems.count - 1 {
                    totalWidth += itemGap
                }
            }
        }

        totalWidth = max(22, ceil(resolvedLeadingPad + totalWidth + horizontalMargin))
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

        var x = horizontalMargin + resolvedLeadingPad

        if alertPillWidth > 0, let alerts = activeAlerts {
            let pillHeight: CGFloat = 17.0
            let pillY = (canvasHeight - pillHeight) / 2.0
            let pillRect = CGRect(x: x, y: pillY, width: alertPillWidth, height: pillHeight)
            let pillPath = CGPath(
                roundedRect: pillRect,
                cornerWidth: pillHeight / 2.0,
                cornerHeight: pillHeight / 2.0,
                transform: nil
            )
            let pillTone = resolveColor(for: alerts.criticalCount > 0 ? .red : .orange).color
            ctx.saveGState()
            ctx.addPath(pillPath)
            ctx.setFillColor(pillTone.withAlphaComponent(isDark ? 0.20 : 0.13).cgColor)
            ctx.fillPath()
            ctx.addPath(pillPath)
            ctx.setStrokeColor(pillTone.withAlphaComponent(isDark ? 0.42 : 0.34).cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()
            ctx.restoreGState()

            var segX = x + alertPillPadX
            let badgeBaselineY = (canvasHeight - badgeFont.capHeight) / 2.0
            for (idx, seg) in preparedAlertSegments.enumerated() {
                if let sym = seg.symbol {
                    let symY = (canvasHeight - sym.size.height) / 2.0
                    ctx.draw(sym.cgImage, in: CGRect(x: segX, y: symY, width: sym.size.width, height: sym.size.height))
                    segX += sym.size.width + alertIconToCountGap
                }
                ctx.textPosition = CGPoint(x: segX, y: badgeBaselineY)
                CTLineDraw(seg.line, ctx)
                segX += seg.textWidth
                if idx < preparedAlertSegments.count - 1 {
                    segX += alertSegmentGap
                }
            }
            x += alertPillWidth
        } else if let sym = resolvedStatus {
            let y = (canvasHeight - sym.size.height) / 2
            ctx.draw(sym.cgImage, in: CGRect(x: x, y: y, width: sym.size.width, height: sym.size.height))
            x += sym.size.width
        }

        if !preparedItems.isEmpty && hasLeadingChrome {
            x += statusToItemsGap
        }

        let digitBaselineY = (canvasHeight - textFont.capHeight) / 2
        for (idx, metric) in preparedItems.enumerated() {
            if let sym = metric.symbol {
                let symY = (canvasHeight - sym.size.height) / 2
                ctx.draw(sym.cgImage, in: CGRect(x: x, y: symY, width: sym.size.width, height: sym.size.height))

                if let ov = metric.overlay {
                    // Punch a crisp knockout halo in the bottom-right corner before drawing the micro-badge.
                    let ovX = x + sym.size.width - ov.size.width + overlayOverhang
                    let ovY = max(0.5, symY - 2.0)
                    let ovRect = CGRect(x: ovX, y: ovY, width: ov.size.width, height: ov.size.height)
                    ctx.saveGState()
                    ctx.setBlendMode(.clear)
                    ctx.fillEllipse(in: ovRect.insetBy(dx: -1.1, dy: -1.1))
                    ctx.restoreGState()
                    ctx.draw(ov.cgImage, in: ovRect)
                }
            }
            x += metric.slotWidth + symbolToTextGap

            ctx.textPosition = CGPoint(x: x, y: digitBaselineY)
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
        case 1: 15.0 // leading status icon (matches native macOS menu bar icon scale)
        case 2: 9.5  // bottom-right micro-badge (crisp legible cutout)
        case 3: 15.0 // landscape battery symbol
        case 4: 11.5 // alert pill leading icon (balanced with 11.5pt tabular count)
        default: 14.5 // standard metric symbol (cpu, memorychip, temp, bolt, fan)
        }
        let weight: NSFont.Weight = switch role {
        case 1, 4: .semibold
        case 2: .bold
        default: .medium
        }

        // Use monochrome rendering + `.sourceIn` alpha tinting so filled SF Symbols
        // (`exclamationmark.octagon.fill`, `pause.circle.fill`, `exclamationmark.circle.fill`, etc.)
        // keep true transparent inner cutouts instead of collapsing into solid single-color blobs.
        let baseConfig = NSImage.SymbolConfiguration(
            pointSize: ptFontSize,
            weight: weight
        ).applying(.preferringMonochrome())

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

        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(origin: .zero, size: ptSize))

        guard let cg = ctx.makeImage() else { return nil }
        let entry = CachedSymbol(cgImage: cg, size: ptSize)
        symbolCache[key] = entry
        return entry
    }
}
