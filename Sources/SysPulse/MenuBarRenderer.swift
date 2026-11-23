import AppKit

/// Renders and caches crisp Retina-ready menu bar status icons + per-metric SF Symbol pairs.
@MainActor
enum MenuBarRenderer {
    enum StatusTone: Equatable, Sendable {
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
    }

    private static let textFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
    private static let statusConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)

    private static var lastKey: RenderKey?
    private static var lastImage: NSImage?

    static func render(
        statusSymbol: String?,
        tone: StatusTone,
        items: [MetricItem],
        badgeCount: Int?
    ) -> NSImage {
        let key = RenderKey(
            statusSymbol: statusSymbol,
            tone: tone,
            items: items,
            badgeCount: badgeCount
        )
        if key == lastKey, let cached = lastImage {
            return cached
        }

        let canvasHeight: CGFloat = 18
        let horizontalMargin: CGFloat = 2
        let symbolToTextGap: CGFloat = 2.5
        let itemGap: CGFloat = 7.5
        let statusToItemsGap: CGFloat = 6

        var totalWidth: CGFloat = horizontalMargin

        var measuredStatusSize: NSSize?
        if let statusSymbol,
           let sym = NSImage(systemSymbolName: statusSymbol, accessibilityDescription: nil)?
               .withSymbolConfiguration(statusConfig) {
            measuredStatusSize = sym.size
            totalWidth += sym.size.width
        }

        var measuredBadgeSize: NSSize?
        if let badgeCount, badgeCount > 0 {
            let badgeText = "\(badgeCount)" as NSString
            let size = badgeText.size(withAttributes: [.font: badgeFont])
            measuredBadgeSize = size
            if measuredStatusSize != nil {
                totalWidth += 3
            }
            totalWidth += size.width
        }

        struct MeasuredMetric: Sendable {
            let symbolName: String
            let symbolWidth: CGFloat
            let symbolHeight: CGFloat
            let text: String
            let textWidth: CGFloat
            let textHeight: CGFloat
        }

        var measuredItems: [MeasuredMetric] = []
        measuredItems.reserveCapacity(items.count)
        for item in items {
            let symSize: NSSize = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)?.size ?? NSSize(width: 12, height: 12)
            let txtSize = (item.text as NSString).size(withAttributes: [.font: textFont])
            measuredItems.append(
                MeasuredMetric(
                    symbolName: item.symbolName,
                    symbolWidth: symSize.width,
                    symbolHeight: symSize.height,
                    text: item.text,
                    textWidth: txtSize.width,
                    textHeight: txtSize.height
                )
            )
        }

        if !measuredItems.isEmpty {
            if measuredStatusSize != nil || measuredBadgeSize != nil {
                totalWidth += statusToItemsGap
            }
            for (idx, metric) in measuredItems.enumerated() {
                totalWidth += metric.symbolWidth + symbolToTextGap + metric.textWidth
                if idx < measuredItems.count - 1 {
                    totalWidth += itemGap
                }
            }
        }

        totalWidth = max(18, ceil(totalWidth + horizontalMargin))
        let fontForText = textFont
        let fontForBadge = badgeFont

        let image = NSImage(size: NSSize(width: totalWidth, height: canvasHeight), flipped: false) { _ in
            let primaryColor: NSColor = (tone == .monochrome) ? .black : .labelColor
            let accentColor: NSColor = switch tone {
            case .monochrome: .black
            case .orange: .systemOrange
            case .red: .systemRed
            }

            let baseSymConfig = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [primaryColor]))
            let accentSymConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [accentColor]))

            var x = horizontalMargin

            if let statusSymbol,
               let sym = NSImage(systemSymbolName: statusSymbol, accessibilityDescription: nil)?
                   .withSymbolConfiguration(accentSymConfig) {
                let sz = sym.size
                let y = (canvasHeight - sz.height) / 2
                sym.draw(in: NSRect(x: x, y: y, width: sz.width, height: sz.height))
                x += sz.width
            }

            if let badgeCount, badgeCount > 0 {
                if statusSymbol != nil {
                    x += 3
                }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: fontForBadge,
                    .foregroundColor: accentColor
                ]
                let nsBadge = "\(badgeCount)" as NSString
                let sz = nsBadge.size(withAttributes: attrs)
                nsBadge.draw(at: NSPoint(x: x, y: (canvasHeight - sz.height) / 2), withAttributes: attrs)
                x += sz.width
            }

            if !measuredItems.isEmpty && (statusSymbol != nil || (badgeCount ?? 0) > 0) {
                x += statusToItemsGap
            }

            let textAttrs: [NSAttributedString.Key: Any] = [
                .font: fontForText,
                .foregroundColor: primaryColor
            ]

            for (idx, metric) in measuredItems.enumerated() {
                if let sym = NSImage(systemSymbolName: metric.symbolName, accessibilityDescription: nil)?
                    .withSymbolConfiguration(baseSymConfig) {
                    let symY = (canvasHeight - metric.symbolHeight) / 2
                    sym.draw(in: NSRect(x: x, y: symY, width: metric.symbolWidth, height: metric.symbolHeight))
                }
                x += metric.symbolWidth + symbolToTextGap

                let nsText = metric.text as NSString
                let txtY = (canvasHeight - metric.textHeight) / 2
                nsText.draw(at: NSPoint(x: x, y: txtY), withAttributes: textAttrs)
                x += metric.textWidth

                if idx < measuredItems.count - 1 {
                    x += itemGap
                }
            }

            return true
        }

        image.isTemplate = (tone == .monochrome)
        lastKey = key
        lastImage = image
        return image
    }
}
