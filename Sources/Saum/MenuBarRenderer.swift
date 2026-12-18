import AppKit
import CoreText
import SaumCore

/// An outline shared by Settings and the status item. The live fill stays inside its SVG aperture.
enum MeterGlyph: String, Hashable, Sendable {
    case processor = "metric-processor"
    case memory = "metric-memory"

    @MainActor private static let outlines = [Self.processor, .memory].reduce(into: [Self: NSImage]()) { images, glyph in
        if let url = Bundle.saumResources.url(forResource: glyph.rawValue, withExtension: "svg") {
            images[glyph] = NSImage(contentsOf: url)
        }
    }

    @MainActor var outline: NSImage? { Self.outlines[self] }
    var fallbackSymbol: String { self == .processor ? "cpu" : "memorychip" }

    // Coordinates use the unflipped bitmap context into which the SVG was drawn.
    func fillRect(level: Int) -> CGRect {
        let fraction = CGFloat(level) / 4
        switch self {
        case .processor: return CGRect(x: 5.75, y: 5.75, width: 6.5, height: 6.5 * fraction)
        case .memory: return CGRect(x: 3.5, y: 8.0, width: 15 * fraction, height: 4)
        }
    }
}

/// Draws live values with CoreText, SF Symbols and two small hardware meters.
@MainActor
enum MenuBarRenderer {
    enum StatusTone: Int, Equatable, Hashable, Sendable {
        case monochrome = 0
        case orange = 3
        case red = 4
    }

    enum MetricMark: Hashable, Sendable {
        case meter(MeterGlyph, level: Int)

        static func meter(_ glyph: MeterGlyph, percent: Double) -> Self {
            let level = Int((min(100, max(0, percent)) / 25).rounded())
            return .meter(glyph, level: level)
        }
        case symbol(String)
        case artwork(MenuBarIcon, level: Int)

        static func artwork(_ icon: MenuBarIcon, fraction: Double) -> Self {
            let value = fraction.isFinite ? min(1, max(0, fraction)) : 0
            return .artwork(icon, level: Int((value * Double(MenuBarMeterArtwork.steps)).rounded()))
        }
    }

    enum ValueFormat: Hashable, Sendable {
        case percent, watts, degrees, rpm, networkRate
    }

    struct MetricItem: Equatable, Hashable, Sendable {
        let metric: MenuBarMetric
        let mark: MetricMark
        let format: ValueFormat
        let overlaySymbol: String?
        let symbolTone: StatusTone
        let text: String

        init(
            metric: MenuBarMetric,
            mark: MetricMark,
            format: ValueFormat,
            overlaySymbol: String? = nil,
            symbolTone: StatusTone = .monochrome,
            text: String
        ) {
            self.metric = metric
            self.mark = mark
            self.format = format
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
        let isDarkAppearance: Bool
        let appearanceName: String
        let scale: CGFloat
    }

    private struct SymbolCacheKey: Hashable {
        let mark: MetricMark
        let role: Int // 0 = metric, 1 = leading status, 2 = micro overlay, 3 = battery metric, 4 = alert pill symbol
        let colorKey: Int // Distinguishes the semantic tone and effective menu bar appearance.
        let scale: Int
    }

    private struct CachedSymbol {
        let cgImage: CGImage
        let size: CGSize
    }

    /// Matches macOS `NSFont.menuBarFont(ofSize: 0)` (`13pt`, `capHeight = 9.16`) with tabular digits.
    private static let textFont = NSFont.monospacedDigitSystemFont(ofSize: 13.0, weight: .medium)
    private static let stackedRateFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    private static let valueWidths: [ValueFormat: CGFloat] = {
        var map: [ValueFormat: CGFloat] = [
            .percent: "100%", .watts: "100W", .degrees: "100°", .rpm: "8888"
        ].mapValues { ceil(($0 as NSString).size(withAttributes: [.font: textFont]).width) }
        map[.networkRate] = ceil(("↓888M" as NSString).size(withAttributes: [.font: stackedRateFont]).width)
        return map
    }()
    private static let badgeCountWidth = ceil(("88" as NSString).size(withAttributes: [.font: badgeFont]).width)
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private static var symbolCache: [SymbolCacheKey: CachedSymbol] = [:]
    private static var specimenCache: [SymbolCacheKey: NSImage] = [:]
    private static var lastKey: RenderKey?
    private static var lastImage: NSImage?

    @MainActor
    static func releaseIdleCaches() {
        specimenCache.removeAll(keepingCapacity: false)
        guard let activeKey = lastKey else {
            symbolCache.removeAll(keepingCapacity: false)
            return
        }
        var activeMarks = Set(activeKey.items.map(\.mark))
        for overlay in activeKey.items.compactMap(\.overlaySymbol) { activeMarks.insert(.symbol(overlay)) }
        if let status = activeKey.statusSymbol { activeMarks.insert(.symbol(status)) }
        if activeKey.alertSummary != nil {
            activeMarks.formUnion([.symbol("exclamationmark.octagon.fill"), .symbol("exclamationmark.triangle.fill")])
        }
        symbolCache = symbolCache.filter { activeMarks.contains($0.key.mark) }
    }

    private static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        let s = max(1, scale)
        return (value * s).rounded() / s
    }

    private static func drawHairline(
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
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: snappedX, y: snappedY, width: thickness, height: snappedH))
        ctx.restoreGState()
    }

    private static func resolveColor(
        for itemTone: StatusTone,
        isDark: Bool,
        primaryColorKey: Int,
        primaryColor: NSColor,
        appearance: NSAppearance = NSApp.effectiveAppearance
    ) -> (key: Int, color: NSColor) {
        switch itemTone {
        case .monochrome:
            return (primaryColorKey, primaryColor)
        case .orange, .red:
            let base: NSColor = (itemTone == .orange) ? .systemOrange : .systemRed
            var color = base
            appearance.performAsCurrentDrawingAppearance {
                color = NSColor(cgColor: base.cgColor) ?? base
            }
            let hcBit = appearance.name.rawValue.contains("HighContrast") ? 2 : 0
            let key = (itemTone.rawValue << 2) | (isDark ? 1 : 0) | hcBit
            return (key, color)
        }
    }

    static func render(
        statusSymbol: String?,
        tone: StatusTone,
        alertSummary: AlertSummary? = nil,
        items: [MetricItem],
        appearance: NSAppearance? = nil,
        scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2
    ) -> NSImage {
        let activeAlerts = (alertSummary?.isEmpty == false) ? alertSummary : nil
        let hasSemanticTint = (activeAlerts != nil) || (tone != .monochrome) || items.contains { $0.symbolTone != .monochrome }
        let effectiveAppearance = appearance ?? NSApp.effectiveAppearance
        let isDark: Bool = {
            let match = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }()

        let key = RenderKey(
            statusSymbol: activeAlerts == nil ? statusSymbol : nil,
            tone: activeAlerts == nil ? tone : .monochrome,
            alertSummary: activeAlerts,
            items: items,
            isDarkAppearance: isDark,
            appearanceName: effectiveAppearance.name.rawValue,
            scale: scale
        )
        if key == lastKey, let cached = lastImage {
            return cached
        }

        let canvasHeight: CGFloat = 22
        let horizontalMargin: CGFloat = 3.0
        let symbolToTextGap: CGFloat = 3.5
        let itemGap: CGFloat = 10.0
        let statusToItemsGap: CGFloat = 10.5
        let overlayOverhang: CGFloat = 3.0

        let primaryColorKey: Int = hasSemanticTint ? (isDark ? 1 : 0) : 0
        let primaryColor: NSColor = (primaryColorKey == 1) ? .white : .black

        let statusTint = resolveColor(
            for: tone,
            isDark: isDark,
            primaryColorKey: primaryColorKey,
            primaryColor: primaryColor,
            appearance: effectiveAppearance
        )
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: textFont,
            .foregroundColor: primaryColor
        ]
        let stackedAttrs: [NSAttributedString.Key: Any] = [
            .font: stackedRateFont,
            .foregroundColor: primaryColor
        ]

        struct PreparedAlertSegment {
            let symbol: CachedSymbol?
            let line: CTLine
            let textWidth: CGFloat
        }

        let alertPillPadX: CGFloat = 5.5
        let alertIconToCountGap: CGFloat = 2.5
        let alertSegmentGap: CGFloat = 8.5
        var preparedAlertSegments: [PreparedAlertSegment] = []
        var alertPillWidth: CGFloat = 0

        if let alerts = activeAlerts {
            if alerts.criticalCount > 0 {
                let tint = resolveColor(
                    for: .red,
                    isDark: isDark,
                    primaryColorKey: primaryColorKey,
                    primaryColor: primaryColor,
                    appearance: effectiveAppearance
                )
                let sym = cachedSymbol(.symbol("exclamationmark.octagon.fill"), role: 4, colorKey: tint.key, color: tint.color, scale: scale)
                let attrs: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: tint.color]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(alerts.criticalCount)", attributes: attrs))
                var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
                preparedAlertSegments.append(PreparedAlertSegment(symbol: sym, line: line, textWidth: w))
            }
            if alerts.warningCount > 0 {
                let tint = resolveColor(
                    for: .orange,
                    isDark: isDark,
                    primaryColorKey: primaryColorKey,
                    primaryColor: primaryColor,
                    appearance: effectiveAppearance
                )
                let sym = cachedSymbol(.symbol("exclamationmark.triangle.fill"), role: 4, colorKey: tint.key, color: tint.color, scale: scale)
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
                    innerW += max(badgeCountWidth, seg.textWidth)
                    if idx < preparedAlertSegments.count - 1 {
                        innerW += alertSegmentGap
                    }
                }
                alertPillWidth = alertPillPadX * 2 + innerW
            }
        }

        var totalWidth: CGFloat = horizontalMargin

        let resolvedStatus: CachedSymbol? = (activeAlerts == nil)
            ? statusSymbol.flatMap { cachedSymbol(.symbol($0), role: 1, colorKey: statusTint.key, color: statusTint.color, scale: scale) }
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
            let secondaryLine: CTLine?
            let valueWidth: CGFloat
        }

        var preparedItems: [PreparedMetric] = []
        preparedItems.reserveCapacity(items.count)
        for item in items {
            let itemTint = resolveColor(
                for: item.symbolTone,
                isDark: isDark,
                primaryColorKey: primaryColorKey,
                primaryColor: primaryColor,
                appearance: effectiveAppearance
            )
            // Keep slot width invariant across every icon style of a given metric so switching icons in Settings
            // never shifts the status bar anchor.
            let slotW: CGFloat = switch item.metric {
            case .cpu, .gpu: 18
            case .memory: 22
            case .battery: 28
            default: 19
            }
            let sym = cachedSymbol(item.mark, role: item.metric == .battery ? 3 : 0, colorKey: itemTint.key, color: itemTint.color, scale: scale)
            let ov = item.overlaySymbol.flatMap {
                cachedSymbol(.symbol($0), role: 2, colorKey: itemTint.key, color: itemTint.color, scale: scale)
            }

            if item.format == .networkRate {
                let parts = item.text.split(separator: "\n", maxSplits: 1).map(String.init)
                let topText = parts.first ?? item.text
                let bottomText = parts.count > 1 ? parts[1] : ""
                let topLine = CTLineCreateWithAttributedString(NSAttributedString(string: topText, attributes: stackedAttrs))
                let bottomLine = CTLineCreateWithAttributedString(NSAttributedString(string: bottomText, attributes: stackedAttrs))
                let wTop = CGFloat(CTLineGetTypographicBounds(topLine, nil, nil, nil))
                let wBot = CGFloat(CTLineGetTypographicBounds(bottomLine, nil, nil, nil))
                preparedItems.append(
                    PreparedMetric(
                        symbol: sym,
                        overlay: ov,
                        slotWidth: slotW,
                        line: topLine,
                        secondaryLine: bottomLine,
                        valueWidth: max(valueWidths[.networkRate] ?? 0, max(wTop, wBot))
                    )
                )
            } else {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.text, attributes: textAttrs))
                let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                preparedItems.append(
                    PreparedMetric(
                        symbol: sym,
                        overlay: ov,
                        slotWidth: slotW,
                        line: line,
                        secondaryLine: nil,
                        valueWidth: max(valueWidths[item.format] ?? 0, w)
                    )
                )
            }
        }

        let hasLeadingChrome = alertPillWidth > 0 || resolvedStatus != nil
        if !preparedItems.isEmpty {
            if hasLeadingChrome {
                totalWidth += statusToItemsGap
            }
            for (idx, metric) in preparedItems.enumerated() {
                totalWidth += metric.slotWidth + symbolToTextGap + metric.valueWidth
                if idx < preparedItems.count - 1 {
                    totalWidth += itemGap
                }
            }
        }

        totalWidth = max(22, ceil(totalWidth + horizontalMargin))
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

        if alertPillWidth > 0, let alerts = activeAlerts {
            let pillHeight: CGFloat = 16.5
            let pillY = snap((canvasHeight - pillHeight) / 2.0, scale: scale)
            let pillX = snap(x, scale: scale)
            let strokeWidth = max(0.5, 1.0 / max(1, scale))
            let pillRect = CGRect(x: pillX, y: pillY, width: alertPillWidth, height: pillHeight)
                .insetBy(dx: strokeWidth * 0.5, dy: strokeWidth * 0.5)
            let pillPath = CGPath(
                roundedRect: pillRect,
                cornerWidth: pillRect.height / 2.0,
                cornerHeight: pillRect.height / 2.0,
                transform: nil
            )
            let pillTone = resolveColor(
                for: alerts.criticalCount > 0 ? .red : .orange,
                isDark: isDark,
                primaryColorKey: primaryColorKey,
                primaryColor: primaryColor,
                appearance: effectiveAppearance
            ).color
            ctx.saveGState()
            ctx.addPath(pillPath)
            ctx.setFillColor(pillTone.withAlphaComponent(isDark ? 0.20 : 0.12).cgColor)
            ctx.fillPath()
            ctx.addPath(pillPath)
            ctx.setStrokeColor(pillTone.withAlphaComponent(isDark ? 0.44 : 0.34).cgColor)
            ctx.setLineWidth(strokeWidth)
            ctx.strokePath()
            ctx.restoreGState()

            var segX = pillX + alertPillPadX
            let badgeBaselineY = snap((canvasHeight - badgeFont.capHeight) / 2.0, scale: scale)
            for (idx, seg) in preparedAlertSegments.enumerated() {
                if let sym = seg.symbol {
                    let symY = snap((canvasHeight - sym.size.height) / 2.0, scale: scale)
                    ctx.draw(sym.cgImage, in: CGRect(x: snap(segX, scale: scale), y: symY, width: sym.size.width, height: sym.size.height))
                    segX += sym.size.width + alertIconToCountGap
                }
                let countSlot = max(badgeCountWidth, seg.textWidth)
                ctx.textPosition = CGPoint(x: snap(segX + (countSlot - seg.textWidth) / 2, scale: scale), y: badgeBaselineY)
                CTLineDraw(seg.line, ctx)
                segX += countSlot
                if idx < preparedAlertSegments.count - 1 {
                    drawHairline(
                        x: segX + alertSegmentGap * 0.5,
                        centerY: canvasHeight * 0.5,
                        height: 9.5,
                        color: pillTone.withAlphaComponent(isDark ? 0.32 : 0.24),
                        scale: scale,
                        in: ctx
                    )
                    segX += alertSegmentGap
                }
            }
            x += alertPillWidth
        } else if let sym = resolvedStatus {
            let symY = snap((canvasHeight - sym.size.height) / 2.0, scale: scale)
            ctx.draw(sym.cgImage, in: CGRect(x: snap(x, scale: scale), y: symY, width: sym.size.width, height: sym.size.height))
            x += sym.size.width
        }

        if !preparedItems.isEmpty && hasLeadingChrome {
            let dividerAlpha: CGFloat = hasSemanticTint ? (isDark ? 0.22 : 0.18) : 0.24
            drawHairline(
                x: x + statusToItemsGap * 0.5,
                centerY: canvasHeight * 0.5,
                height: 11.0,
                color: primaryColor.withAlphaComponent(dividerAlpha),
                scale: scale,
                in: ctx
            )
            x += statusToItemsGap
        }

        let digitBaselineY = snap((canvasHeight - textFont.capHeight) / 2.0, scale: scale)
        let stackedLineGap: CGFloat = 2.6
        let stackedBottomBaselineY = snap((canvasHeight - (2 * stackedRateFont.capHeight + stackedLineGap)) * 0.5, scale: scale)
        let stackedTopBaselineY = snap(stackedBottomBaselineY + stackedRateFont.capHeight + stackedLineGap, scale: scale)

        for (idx, metric) in preparedItems.enumerated() {
            if let sym = metric.symbol {
                let rawSymX = x + max(0, (metric.slotWidth - sym.size.width - (metric.overlay != nil ? overlayOverhang : 0)) / 2)
                let symX = snap(rawSymX, scale: scale)
                let symY = snap((canvasHeight - sym.size.height) / 2.0, scale: scale)
                ctx.draw(sym.cgImage, in: CGRect(x: symX, y: symY, width: sym.size.width, height: sym.size.height))

                if let ov = metric.overlay {
                    // Punch a crisp knockout halo in the bottom-right corner before drawing the micro-badge.
                    let ovX = snap(symX + sym.size.width - ov.size.width + overlayOverhang, scale: scale)
                    let ovY = snap(max(0.5, symY - 2.0), scale: scale)
                    drawOverlayBadge(ov, at: CGPoint(x: ovX, y: ovY), in: ctx)
                }
            }
            x += metric.slotWidth + symbolToTextGap

            // Keep the mark and its value together. Spare digit space separates the next metric.
            let textX = snap(x, scale: scale)
            if let bottomLine = metric.secondaryLine {
                ctx.textPosition = CGPoint(x: textX, y: stackedTopBaselineY)
                CTLineDraw(metric.line, ctx)
                ctx.textPosition = CGPoint(x: textX, y: stackedBottomBaselineY)
                CTLineDraw(bottomLine, ctx)
            } else {
                ctx.textPosition = CGPoint(x: textX, y: digitBaselineY)
                CTLineDraw(metric.line, ctx)
            }
            x += metric.valueWidth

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

    static func specimen(_ item: MetricItem, scale: CGFloat) -> NSImage {
        let role = item.metric == .battery ? 3 : 0
        let key = SymbolCacheKey(mark: item.mark, role: role, colorKey: 0, scale: max(1, Int(scale.rounded())))
        if let hit = specimenCache[key] {
            return hit
        }
        guard let symbol = cachedSymbol(item.mark, role: role, colorKey: 0, color: .black, scale: scale) else {
            return NSImage(size: CGSize(width: 18, height: 18))
        }
        let image = NSImage(cgImage: symbol.cgImage, size: symbol.size)
        image.isTemplate = true
        specimenCache[key] = image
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
            let image = NSImage(cgImage: sym.cgImage, size: sym.size)
            image.isTemplate = false
            return image
        }

        let overhang: CGFloat = 3.0
        let padBottom: CGFloat = 2.0
        let totalW = ceil(sym.size.width + overhang)
        let totalH = ceil(sym.size.height + padBottom)
        guard let ctx = makeBitmapContext(width: totalW, height: totalH, scale: scale) else {
            let fallback = NSImage(cgImage: sym.cgImage, size: sym.size)
            fallback.isTemplate = false
            return fallback
        }
        ctx.interpolationQuality = .high
        ctx.draw(sym.cgImage, in: CGRect(x: 0, y: padBottom, width: sym.size.width, height: sym.size.height))

        let ovX = snap(sym.size.width - ov.size.width + overhang, scale: scale)
        let ovY = snap(max(0.5, padBottom - 2.0), scale: scale)
        drawOverlayBadge(ov, at: CGPoint(x: ovX, y: ovY), in: ctx)

        guard let cg = ctx.makeImage() else {
            let fallback = NSImage(cgImage: sym.cgImage, size: sym.size)
            fallback.isTemplate = false
            return fallback
        }
        let image = NSImage(cgImage: cg, size: NSSize(width: totalW, height: totalH))
        image.isTemplate = false
        return image
    }

    private static func cachedSymbol(
        _ mark: MetricMark,
        role: Int,
        colorKey: Int,
        color: NSColor,
        scale: CGFloat
    ) -> CachedSymbol? {
        let key = SymbolCacheKey(mark: mark, role: role, colorKey: colorKey, scale: Int(scale.rounded()))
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
            ctx.saveGState()
            ctx.translateBy(x: drawOrigin.x, y: drawOrigin.y)
            MenuBarMeterArtwork.draw(icon, level: level, in: ctx)
            ctx.restoreGState()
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
        let entry = CachedSymbol(cgImage: cg, size: ptSize)
        symbolCache[key] = entry
        return entry
    }

    private static func makeBitmapContext(width: CGFloat, height: CGFloat, scale: CGFloat) -> CGContext? {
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

    private static func drawOverlayBadge(_ ov: CachedSymbol, at origin: CGPoint, in ctx: CGContext) {
        let ovRect = CGRect(origin: origin, size: ov.size)
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: ovRect.insetBy(dx: -1.1, dy: -1.1))
        ctx.restoreGState()
        ctx.draw(ov.cgImage, in: ovRect)
    }
}
