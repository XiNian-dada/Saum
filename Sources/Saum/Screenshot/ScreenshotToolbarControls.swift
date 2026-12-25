import AppKit
import SaumCore

// MARK: - Toolbar Custom Controls

/// Architecture: custom-draws compact controls to preserve optical centering and stable hit targets.
/// Troubleshooting: keep fixed dimensions and backing-scale pixel alignment in the drawing path.
/// Symmetrically padded pill button with exact optical centering for SF Symbol + label pairs.
@MainActor
final class ScreenshotPillButton: NSButton {
    private var symbolName: String?
    private var symbolImage: NSImage?
    private var symbolPointSize: CGFloat
    private var symbolWeight: NSFont.Weight
    private var labelAttributed: NSAttributedString
    private let labelFont: NSFont
    private let labelColor: NSColor
    private let horizontalPadding: CGFloat
    private let fixedHeight: CGFloat
    private let iconTitleSpacing: CGFloat
    private let fillColor: NSColor

    override var title: String {
        didSet {
            labelAttributed = NSAttributedString(
                string: title,
                attributes: [.font: labelFont, .foregroundColor: labelColor]
            )
            setAccessibilityLabel(title)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    init(
        title: String,
        symbolName: String? = nil,
        symbolPointSize: CGFloat = 12,
        symbolWeight: NSFont.Weight = .semibold,
        font: NSFont = NSFont.systemFont(ofSize: 12, weight: .semibold),
        foregroundColor: NSColor = .white,
        backgroundColor: NSColor,
        cornerRadius: CGFloat = SaumRadius.control,
        horizontalPadding: CGFloat = 10,
        fixedHeight: CGFloat = 24,
        iconTitleSpacing: CGFloat = 5
    ) {
        self.symbolName = symbolName
        self.symbolPointSize = symbolPointSize
        self.symbolWeight = symbolWeight
        self.labelFont = font
        self.labelColor = foregroundColor
        self.labelAttributed = NSAttributedString(
            string: title,
            attributes: [.font: font, .foregroundColor: foregroundColor]
        )
        self.horizontalPadding = horizontalPadding
        self.fixedHeight = fixedHeight
        self.iconTitleSpacing = iconTitleSpacing
        self.fillColor = backgroundColor
        self.symbolImage = Self.makeSymbolImage(
            symbolName,
            pointSize: symbolPointSize,
            weight: symbolWeight,
            color: foregroundColor,
            accessibilityDescription: title
        )
        super.init(frame: .zero)

        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        self.title = title
        setAccessibilityLabel(title)
        ScreenshotHUDChrome.styleLayer(self, cornerRadius: cornerRadius, backgroundColor: backgroundColor)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        ScreenshotHUDChrome.constrainSize(self, height: fixedHeight)
    }

    func setSymbol(
        _ name: String?,
        pointSize: CGFloat? = nil,
        weight: NSFont.Weight? = nil,
        accessibilityDescription: String? = nil
    ) {
        let nextPointSize = pointSize ?? symbolPointSize
        let nextWeight = weight ?? symbolWeight
        if name == symbolName && nextPointSize == symbolPointSize && nextWeight == symbolWeight {
            return
        }
        symbolName = name
        symbolPointSize = nextPointSize
        symbolWeight = nextWeight
        symbolImage = Self.makeSymbolImage(
            name,
            pointSize: symbolPointSize,
            weight: symbolWeight,
            color: labelColor,
            accessibilityDescription: accessibilityDescription ?? title
        )
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private static func makeSymbolImage(
        _ name: String?,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        accessibilityDescription: String?
    ) -> NSImage? {
        guard let name else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(config)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let textSize = labelAttributed.size()
        let iconWidth = symbolImage?.size.width ?? 0
        let contentWidth = (iconWidth > 0 ? iconWidth + iconTitleSpacing : 0) + ceil(textSize.width)
        return NSSize(
            width: ceil(contentWidth + horizontalPadding * 2),
            height: fixedHeight
        )
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        layer?.backgroundColor = (flag ? fillColor.withAlphaComponent(0.78) : fillColor).cgColor
        needsDisplay = true
    }

    private func pixelAligned(_ value: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return (value * scale).rounded() / scale
    }

    override func draw(_ dirtyRect: NSRect) {
        let textSize = labelAttributed.size()
        let iconSize = symbolImage?.size ?? .zero
        let hasIcon = symbolImage != nil && iconSize.width > 0
        let contentWidth = (hasIcon ? iconSize.width + iconTitleSpacing : 0) + textSize.width
        var cursorX = pixelAligned((bounds.width - contentWidth) * 0.5)

        if let symbolImage, hasIcon {
            let iconRect = NSRect(
                x: cursorX,
                y: pixelAligned((bounds.height - iconSize.height) * 0.5),
                width: iconSize.width,
                height: iconSize.height
            )
            symbolImage.draw(in: iconRect)
            cursorX += iconSize.width + iconTitleSpacing
        }

        let textPoint = NSPoint(
            x: cursorX,
            y: pixelAligned((bounds.height - textSize.height) * 0.5)
        )
        labelAttributed.draw(at: textPoint)
    }
}

@MainActor
final class ScreenshotSwatchButton: NSButton {
    let preset: ScreenshotColorPreset
    var isSelectedSwatch: Bool = false {
        didSet {
            if oldValue != isSelectedSwatch {
                needsDisplay = true
            }
        }
    }

    init(preset: ScreenshotColorPreset, language: AppLanguage) {
        self.preset = preset
        super.init(frame: .zero)
        isBordered = false
        title = ""
        toolTip = L10n.string("screenshot.color.\(preset.rawValue)", language: language)
        setAccessibilityLabel(toolTip ?? "")
        translatesAutoresizingMaskIntoConstraints = false
        ScreenshotHUDChrome.constrainSize(self, width: 24, height: 24)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let dotRect = bounds.insetBy(dx: 4, dy: 4)
        let c = preset.rgba
        let fillColor = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        fillColor.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        if preset == .black || preset == .white {
            NSColor.white.withAlphaComponent(0.28).setStroke()
            let border = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            border.stroke()
        }

        if isSelectedSwatch {
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
            ring.lineWidth = 1.75
            ring.stroke()
        }
    }
}
