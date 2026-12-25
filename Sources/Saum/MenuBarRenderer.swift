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

/// Architecture: Rasterizes menu-bar metrics into a cached AppKit image using CoreText and CoreGraphics.
/// Performance: Cache keys include scale and appearance. The status item never hosts SwiftUI.
/// Troubleshooting: Check item identity, backing scale, and effective appearance when glyphs or widths appear stale.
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

    struct SymbolCacheKey: Hashable {
        let mark: MetricMark
        let role: Int // 0 = metric, 1 = leading status, 2 = micro overlay, 3 = battery metric, 4 = alert pill symbol
        let colorKey: Int // Distinguishes the semantic tone and effective menu bar appearance.
        let scale: Int
    }

    struct CachedSymbol {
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
    static let colorSpace = CGColorSpaceCreateDeviceRGB()
    static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    // FIFO eviction keeps cache hits read-only and avoids shifting keys on each miss.
    struct BoundedCache<Key: Hashable, Value> {
        private let capacity: Int
        private var values: [Key: Value] = [:]
        private var keys: [Key] = []
        private var oldest = 0

        init(capacity: Int) {
            precondition(capacity > 0)
            self.capacity = capacity
        }

        subscript(key: Key) -> Value? { values[key] }

        mutating func insert(_ value: Value, for key: Key) {
            if values[key] == nil {
                if keys.count == capacity {
                    values.removeValue(forKey: keys[oldest])
                    keys[oldest] = key
                    oldest = (oldest + 1) % capacity
                } else {
                    keys.append(key)
                }
            }
            values[key] = value
        }

        mutating func removeAll() {
            values.removeAll()
            keys.removeAll()
            oldest = 0
        }
    }

    struct TextLineKey: Hashable {
        let text: String
        let font: NSFont
        let colorKey: Int
    }

    static var symbolCache = BoundedCache<SymbolCacheKey, CachedSymbol>(capacity: 96)
    static var specimenCache = BoundedCache<SymbolCacheKey, NSImage>(capacity: 64)
    static var textLineCache = BoundedCache<TextLineKey, (line: CTLine, width: CGFloat)>(capacity: 128)
    private static var lastKey: RenderKey?
    private static var lastImage: NSImage?

    @MainActor
    static func releaseIdleCaches() {
        specimenCache.removeAll()
        symbolCache.removeAll()
        textLineCache.removeAll()
    }

    static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        let s = max(1, scale)
        return (value * s).rounded() / s
    }

    static func resolveColor(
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

        func appendAlertSegment(count: Int, tone: StatusTone, symbolName: String) {
            guard count > 0 else { return }
            let tint = resolveColor(
                for: tone,
                isDark: isDark,
                primaryColorKey: primaryColorKey,
                primaryColor: primaryColor,
                appearance: effectiveAppearance
            )
            let symbol = cachedSymbol(.symbol(symbolName), role: 4, colorKey: tint.key, color: tint.color, scale: scale)
            let measured = makeTextLine("\(count)", font: badgeFont, colorKey: tint.key, color: tint.color)
            preparedAlertSegments.append(PreparedAlertSegment(symbol: symbol, line: measured.line, textWidth: measured.width))
        }

        if let alerts = activeAlerts {
            appendAlertSegment(count: alerts.criticalCount, tone: .red, symbolName: "exclamationmark.octagon.fill")
            appendAlertSegment(count: alerts.warningCount, tone: .orange, symbolName: "exclamationmark.triangle.fill")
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

            let line: CTLine
            let secondaryLine: CTLine?
            let valueWidth: CGFloat
            if item.format == .networkRate {
                let parts = item.text.split(separator: "\n", maxSplits: 1).map(String.init)
                let topText = parts.first ?? item.text
                let bottomText = parts.count > 1 ? parts[1] : ""
                let top = makeTextLine(topText, font: stackedRateFont, colorKey: primaryColorKey, color: primaryColor)
                let bottom = makeTextLine(bottomText, font: stackedRateFont, colorKey: primaryColorKey, color: primaryColor)
                line = top.line
                secondaryLine = bottom.line
                valueWidth = max(valueWidths[.networkRate] ?? 0, max(top.width, bottom.width))
            } else {
                let value = makeTextLine(item.text, font: textFont, colorKey: primaryColorKey, color: primaryColor)
                line = value.line
                secondaryLine = nil
                valueWidth = max(valueWidths[item.format] ?? 0, value.width)
            }
            preparedItems.append(PreparedMetric(
                symbol: sym, overlay: ov, slotWidth: slotW, line: line,
                secondaryLine: secondaryLine, valueWidth: valueWidth
            ))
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
        guard let ctx = makeBitmapContext(width: totalWidth, height: canvasHeight, scale: scale) else {
            return NSImage(size: NSSize(width: totalWidth, height: canvasHeight))
        }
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
            withSavedGraphicsState(of: ctx) {
                ctx.addPath(pillPath)
                ctx.setFillColor(pillTone.withAlphaComponent(isDark ? 0.20 : 0.12).cgColor)
                ctx.fillPath()
                ctx.addPath(pillPath)
                ctx.setStrokeColor(pillTone.withAlphaComponent(isDark ? 0.44 : 0.34).cgColor)
                ctx.setLineWidth(strokeWidth)
                ctx.strokePath()
            }

            var segX = pillX + alertPillPadX
            let badgeBaselineY = snap((canvasHeight - badgeFont.capHeight) / 2.0, scale: scale)
            for (idx, seg) in preparedAlertSegments.enumerated() {
                if let sym = seg.symbol {
                    drawCentered(sym, x: segX, centerY: canvasHeight * 0.5, scale: scale, in: ctx)
                    segX += sym.size.width + alertIconToCountGap
                }
                let countSlot = max(badgeCountWidth, seg.textWidth)
                drawText(
                    seg.line,
                    at: CGPoint(x: snap(segX + (countSlot - seg.textWidth) / 2, scale: scale), y: badgeBaselineY),
                    in: ctx
                )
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
            drawCentered(sym, x: x, centerY: canvasHeight * 0.5, scale: scale, in: ctx)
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
                drawCentered(sym, x: symX, centerY: canvasHeight * 0.5, scale: scale, in: ctx)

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
                drawText(metric.line, at: CGPoint(x: textX, y: stackedTopBaselineY), in: ctx)
                drawText(bottomLine, at: CGPoint(x: textX, y: stackedBottomBaselineY), in: ctx)
            } else {
                drawText(metric.line, at: CGPoint(x: textX, y: digitBaselineY), in: ctx)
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

}
