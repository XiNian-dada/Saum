import AppKit
import CoreText
import SaumCore

/// An outline shared by Settings and the status item. The live fill stays inside its SVG aperture.
enum MeterGlyph: String, Hashable, Sendable {
    case processor = "metric-processor"
    case memory = "metric-memory"

    @MainActor private static var outlines: [Self: NSImage] = [:]

    @MainActor var outline: NSImage? {
        if let cached = Self.outlines[self] { return cached }
        guard let url = Bundle.saumResources.url(forResource: rawValue, withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        Self.outlines[self] = image
        return image
    }

    @MainActor static func releaseOutlines() {
        outlines.removeAll()
    }

    var fallbackSymbol: String { self == .processor ? "cpu" : "memorychip" }

    // Coordinates use the unflipped bitmap context into which the SVG was drawn.
    func fillRect(level: Int) -> CGRect {
        let fraction = CGFloat(min(4, max(0, level))) / 4
        switch self {
        case .processor: return CGRect(x: 6, y: 6, width: 6, height: 6 * fraction)
        case .memory: return CGRect(x: 4, y: 8, width: 14 * fraction, height: 4)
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
            let value = percent.isFinite ? min(100, max(0, percent)) : 0
            let level = Int((value / 25).rounded())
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

        var isEmpty: Bool { criticalCount <= 0 && warningCount <= 0 }
    }

    struct AppearanceKey: Hashable {
        let name: NSAppearance.Name
        let increasedContrast: Bool
    }

    // AppKit may give high-contrast and standard appearances the same name. Sample the
    // accessibility preference once for the whole strip and share it with every symbol.
    @MainActor struct RasterAppearance {
        let value: NSAppearance
        let key: AppearanceKey

        init(_ appearance: NSAppearance, darkSurface: Bool = false) {
            let name = appearance.name
            let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                || name == .accessibilityHighContrastAqua
                || name == .accessibilityHighContrastDarkAqua
                || name == .accessibilityHighContrastVibrantLight
                || name == .accessibilityHighContrastVibrantDark
            if darkSurface {
                let darkName: NSAppearance.Name = increased ? .accessibilityHighContrastDarkAqua : .darkAqua
                let dark = NSAppearance(named: darkName) ?? appearance
                value = dark
                key = AppearanceKey(name: dark.name, increasedContrast: increased)
            } else {
                value = appearance
                key = AppearanceKey(name: name, increasedContrast: increased)
            }
        }
    }

    private struct RenderKey: Equatable {
        let statusSymbol: String?
        let tone: StatusTone
        let alertSummary: AlertSummary?
        let items: [MetricItem]
        let isDarkAppearance: Bool
        let appearance: AppearanceKey
        let scale: CGFloat
    }

    // Keep template ink independent of appearance. Resolve dynamic colors only on a
    // cache miss, using the same appearance that identifies the cached bitmap.
    enum Ink: Hashable {
        case black, white
        case accent(StatusTone)

        @MainActor
        func color(in appearance: NSAppearance, forAlertSymbol: Bool = false) -> NSColor {
            switch self {
            case .black: return .black
            case .white: return .white
            case let .accent(tone):
                let base: NSColor = tone == .orange ? .systemOrange : .systemRed
                var resolved = base
                appearance.performAsCurrentDrawingAppearance {
                    resolved = NSColor(cgColor: base.cgColor) ?? base
                }
                guard forAlertSymbol else { return resolved }
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                // Red needs more lift on dark material, orange more depth on light material.
                let amount: CGFloat = dark ? (tone == .red ? 0.32 : 0.16) : (tone == .red ? 0.36 : 0.48)
                return resolved.blended(withFraction: amount, of: dark ? .white : .black) ?? resolved
            }
        }
    }

    enum SymbolRole: Hashable {
        case metric, status, overlay, battery, alert
    }

    struct SymbolCacheKey: Hashable {
        let mark: MetricMark
        let role: SymbolRole
        let ink: Ink
        // AppKit can vary the symbol mask with contrast even for black template specimens.
        let appearance: AppearanceKey
        let scale: CGFloat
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
        // A reading just below 100M can round to 100.0M before the formatter drops the decimal.
        map[.networkRate] = ceil(("↓888.8M" as NSString).size(withAttributes: [.font: stackedRateFont]).width)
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
        // Lines are monochrome and measured in points, independent of the symbol tint and scale.
        let white: Bool
    }

    static var symbolCache = BoundedCache<SymbolCacheKey, CachedSymbol>(capacity: 96)
    static var specimenCache = BoundedCache<SymbolCacheKey, NSImage>(capacity: 64)
    static var textLineCache = BoundedCache<TextLineKey, (line: CTLine, width: CGFloat)>(capacity: 128)
    private static var lastKey: RenderKey?
    private static var lastImage: NSImage?

    @MainActor
    static func releaseIdleCaches() {
        // The status button owns the displayed image. Do not pin a separate preview strip.
        lastImage = nil
        lastKey = nil
        specimenCache.removeAll()
        symbolCache.removeAll()
        textLineCache.removeAll()
        MeterGlyph.releaseOutlines()
    }

    static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        let s = max(1, scale)
        return (value * s).rounded() / s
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
        let effectiveAppearance = appearance ?? NSApp.effectiveAppearance
        let raster = RasterAppearance(effectiveAppearance)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        let key = RenderKey(
            statusSymbol: activeAlerts == nil ? statusSymbol : nil,
            tone: activeAlerts == nil ? tone : .monochrome,
            alertSummary: activeAlerts,
            items: items,
            isDarkAppearance: isDark,
            appearance: raster.key,
            scale: scale
        )
        if key == lastKey, let cached = lastImage {
            return cached
        }

        let canvasHeight: CGFloat = 22
        let midY = canvasHeight / 2
        let horizontalMargin: CGFloat = 3
        let symbolToTextGap: CGFloat = 3
        let itemGap: CGFloat = 8
        let statusToItemsGap: CGFloat = activeAlerts == nil ? 10 : 12
        let hasSemanticTint = activeAlerts != nil || tone != .monochrome || items.contains { $0.symbolTone != .monochrome }
        let whiteText = hasSemanticTint && isDark
        let primary: Ink = whiteText ? .white : .black
        func ink(for tone: StatusTone) -> Ink {
            tone == .monochrome ? primary : .accent(tone)
        }
        var complete = true
        func resolveSymbol(_ mark: MetricMark, role: SymbolRole, ink: Ink, complete: inout Bool) -> CachedSymbol? {
            let result = cachedSymbol(mark, role: role, ink: ink, appearance: raster, scale: scale)
            if result == nil { complete = false }
            return result
        }

        struct PreparedAlertSegment {
            let symbol: CachedSymbol?
            let line: CTLine
            let width: CGFloat
            let contentInset: CGFloat
            let symbolLift: CGFloat
        }

        let alertPillPadX: CGFloat = 5
        let alertIconToCountGap: CGFloat = 2
        let alertSegmentGap: CGFloat = 8
        var preparedAlertSegments: [PreparedAlertSegment] = []
        var alertPillWidth: CGFloat = 0

        func appendAlertSegment(
            count: Int,
            tone: StatusTone,
            symbolName: String,
            segments: inout [PreparedAlertSegment],
            pillWidth: inout CGFloat,
            complete: inout Bool
        ) {
            guard count > 0 else { return }
            let icon = resolveSymbol(.symbol(symbolName), role: .alert, ink: ink(for: tone), complete: &complete)
            let measured = makeTextLine("\(count)", font: badgeFont, white: whiteText)
            // Center icon and count as one unit inside the stable two-digit reservation.
            let countSlot = max(badgeCountWidth, ceil(measured.width))
            let width = countSlot + (icon.map { $0.size.width + alertIconToCountGap } ?? 0)
            let inset = snap((countSlot - measured.width) / 2, scale: scale)
            pillWidth += segments.isEmpty ? 2 * alertPillPadX : alertSegmentGap
            pillWidth += width
            // The warning triangle carries most of its ink below the geometric center.
            segments.append(PreparedAlertSegment(
                symbol: icon, line: measured.line, width: width, contentInset: inset, symbolLift: tone == .orange ? 0.5 : 0
            ))
        }

        if let alerts = activeAlerts {
            preparedAlertSegments.reserveCapacity(2)
            appendAlertSegment(
                count: alerts.criticalCount, tone: .red, symbolName: "exclamationmark.octagon.fill",
                segments: &preparedAlertSegments, pillWidth: &alertPillWidth, complete: &complete
            )
            appendAlertSegment(
                count: alerts.warningCount, tone: .orange, symbolName: "exclamationmark.triangle.fill",
                segments: &preparedAlertSegments, pillWidth: &alertPillWidth, complete: &complete
            )
        }

        let resolvedStatus: CachedSymbol? = (activeAlerts == nil)
            ? statusSymbol.flatMap { resolveSymbol(.symbol($0), role: .status, ink: ink(for: tone), complete: &complete) }
            : nil
        let leadingWidth = resolvedStatus?.size.width ?? alertPillWidth
        let hasLeadingChrome = leadingWidth > 0
        var totalWidth = 2 * horizontalMargin + leadingWidth
        if !items.isEmpty && hasLeadingChrome { totalWidth += statusToItemsGap }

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
            let itemInk = ink(for: item.symbolTone)
            // Keep slot width invariant across every icon style of a given metric so switching icons in Settings
            // never shifts the status bar anchor.
            let slotW: CGFloat = switch item.metric {
            case .cpu, .gpu: 18
            case .memory: 22
            case .battery: 28
            default: 19
            }
            let sym = resolveSymbol(item.mark, role: item.metric == .battery ? .battery : .metric, ink: itemInk, complete: &complete)
            let ov = item.overlaySymbol.flatMap {
                resolveSymbol(.symbol($0), role: .overlay, ink: itemInk, complete: &complete)
            }

            let line: CTLine
            let secondaryLine: CTLine?
            let valueWidth: CGFloat
            if item.format == .networkRate {
                let split = item.text.firstIndex(of: "\n")
                let topText = split.map { String(item.text[..<$0]) } ?? item.text
                let bottomText = split.map { String(item.text[item.text.index(after: $0)...]) } ?? ""
                let top = makeTextLine(topText, font: stackedRateFont, white: whiteText)
                let bottom = makeTextLine(bottomText, font: stackedRateFont, white: whiteText)
                line = top.line
                secondaryLine = bottom.line
                valueWidth = max(valueWidths[.networkRate] ?? 0, ceil(max(top.width, bottom.width)))
            } else {
                let value = makeTextLine(item.text, font: textFont, white: whiteText)
                line = value.line
                secondaryLine = nil
                valueWidth = max(valueWidths[item.format] ?? 0, ceil(value.width))
            }
            if !preparedItems.isEmpty { totalWidth += itemGap }
            totalWidth += slotW + symbolToTextGap + valueWidth
            preparedItems.append(PreparedMetric(
                symbol: sym, overlay: ov, slotWidth: slotW, line: line,
                secondaryLine: secondaryLine, valueWidth: valueWidth
            ))
        }

        totalWidth = max(canvasHeight, ceil(totalWidth))
        guard let ctx = makeBitmapContext(width: totalWidth, height: canvasHeight, scale: scale) else {
            return NSImage(size: NSSize(width: totalWidth, height: canvasHeight))
        }
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(false)

        // Center a lone status mark when the minimum square is wider than its contents.
        var x = preparedItems.isEmpty ? snap((totalWidth - leadingWidth) / 2, scale: scale) : horizontalMargin

        if alertPillWidth > 0, let alerts = activeAlerts {
            let pillHeight: CGFloat = 18
            let strokeWidth = 1 / max(1, scale)
            let pillRect = CGRect(x: x, y: midY - pillHeight / 2, width: alertPillWidth, height: pillHeight)
                .insetBy(dx: strokeWidth * 0.5, dy: strokeWidth * 0.5)
            let pillPath = CGPath(
                roundedRect: pillRect,
                cornerWidth: pillRect.height / 2.0,
                cornerHeight: pillRect.height / 2.0,
                transform: nil
            )
            withSavedGraphicsState(of: ctx) {
                effectiveAppearance.performAsCurrentDrawingAppearance {
                    // A red wash reduces contrast for the adjacent orange warning.
                    let mixed = alerts.criticalCount > 0 && alerts.warningCount > 0
                    let pillTone = (alerts.criticalCount > 0 ? NSColor.systemRed : NSColor.systemOrange).cgColor
                    let neutral: NSColor = isDark ? .black : .white
                    ctx.setFillColor(mixed ? neutral.cgColor : pillTone)
                    ctx.setStrokeColor(pillTone)
                }
                ctx.addPath(pillPath)
                ctx.setAlpha(isDark ? 0.16 : 0.10)
                ctx.fillPath()
                ctx.addPath(pillPath)
                ctx.setAlpha(raster.key.increasedContrast ? 0.72 : (isDark ? 0.44 : 0.34))
                ctx.setLineWidth(strokeWidth)
                ctx.strokePath()
            }

            var segX = x + alertPillPadX
            let halfCap = badgeFont.capHeight / 2
            let badgeBaselineY = snap(midY - halfCap, scale: scale)
            let badgeCenterY = badgeBaselineY + halfCap
            for (idx, seg) in preparedAlertSegments.enumerated() {
                var contentX = segX + seg.contentInset
                if let sym = seg.symbol {
                    drawCentered(sym, x: contentX, centerY: badgeCenterY + seg.symbolLift, scale: scale, in: ctx)
                    contentX += sym.size.width + alertIconToCountGap
                }
                drawText(seg.line, at: CGPoint(x: contentX, y: badgeBaselineY), in: ctx)
                segX += seg.width
                if idx < preparedAlertSegments.count - 1 {
                    drawHairline(
                        x: segX + alertSegmentGap * 0.5,
                        centerY: midY,
                        height: 10,
                        color: primary.color(in: effectiveAppearance),
                        alpha: raster.key.increasedContrast ? 0.48 : (isDark ? 0.26 : 0.20),
                        scale: scale,
                        in: ctx
                    )
                    segX += alertSegmentGap
                }
            }
            x += alertPillWidth
        } else if let sym = resolvedStatus {
            drawCentered(sym, x: x, centerY: midY, scale: scale, in: ctx)
            x += sym.size.width
        }

        if !preparedItems.isEmpty && hasLeadingChrome {
            let dividerAlpha: CGFloat = hasSemanticTint ? (isDark ? 0.22 : 0.18) : 0.24
            drawHairline(
                x: x + statusToItemsGap * 0.5,
                centerY: midY,
                height: 12,
                color: primary.color(in: effectiveAppearance),
                alpha: raster.key.increasedContrast ? 0.44 : dividerAlpha,
                scale: scale,
                in: ctx
            )
            x += statusToItemsGap
        }

        let halfDigitCap = textFont.capHeight / 2
        let digitBaselineY = snap(midY - halfDigitCap, scale: scale)
        // Snap each baseline independently, so rounding the lower line cannot shift the upper one.
        let stackedLineGap: CGFloat = 3
        let stackedCap = stackedRateFont.capHeight
        let stackedBottomBaselineY = snap(midY - stackedLineGap / 2 - stackedCap, scale: scale)
        let stackedTopBaselineY = snap(midY + stackedLineGap / 2, scale: scale)
        // An odd number of pixels can land on either side of the strip center. Choose
        // the side nearest the actual cap center after CoreText baseline snapping.
        let digitCenterY = digitBaselineY + halfDigitCap
        let stackedCenterY = (stackedTopBaselineY + stackedCap + stackedBottomBaselineY) / 2

        for (idx, metric) in preparedItems.enumerated() {
            if let sym = metric.symbol {
                let spare = max(0, metric.slotWidth - sym.size.width)
                let overhang = metric.overlay == nil ? 0 : min(3, spare)
                // Keep narrow marks such as the upright battery close to their digits.
                let slack = spare - overhang
                let symX = snap(x + slack - min(2, slack / 2), scale: scale)
                let centerY = metric.secondaryLine == nil ? digitCenterY : stackedCenterY
                let symY = snap(centerY - sym.size.height / 2, scale: scale)
                ctx.draw(sym.cgImage, in: CGRect(origin: CGPoint(x: symX, y: symY), size: sym.size))

                if let ov = metric.overlay {
                    // Punch a crisp knockout halo in the bottom-right corner before drawing the micro-badge.
                    let ovX = symX + sym.size.width - ov.size.width + overhang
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

        let size = NSSize(width: totalWidth, height: canvasHeight)
        guard let cgImage = ctx.makeImage() else { return NSImage(size: size) }
        let image = NSImage(cgImage: cgImage, size: size)
        image.isTemplate = !hasSemanticTint

        // Keep available text visible, but retry missing glyphs on the next render.
        guard complete else { return image }
        lastKey = key
        lastImage = image
        return image
    }

}
