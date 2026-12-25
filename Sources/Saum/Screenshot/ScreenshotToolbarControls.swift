import AppKit
import SaumCore

// MARK: - Toolbar Custom Controls

/// Use a layer outline so hover never replaces the selected tool's fill or changes fitting size.
@MainActor
class ScreenshotHUDButton: NSButton {
    private var hoverArea: NSTrackingArea?
    private var hovered = false
    private var hasKeyboardFocus = false
    private static let sheen: NSGradient? = NSGradient(
        starting: NSColor.white.withAlphaComponent(0.14),
        ending: NSColor.white.withAlphaComponent(0.01)
    )

    var outlineColor: NSColor { .white }
    var showsToolSelection = false {
        didSet {
            guard oldValue != showsToolSelection else { return }
            refreshOutline()
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override var isEnabled: Bool {
        didSet {
            if isEnabled != oldValue { refreshOutline() }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hovered = false
            hasKeyboardFocus = false
        }
        refreshOutline()
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        hasKeyboardFocus = true
        refreshOutline()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        hasKeyboardFocus = false
        refreshOutline()
        return true
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        refreshOutline()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        refreshOutline()
    }

    private func refreshOutline() {
        guard let layer else { return }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if hasKeyboardFocus && isEnabled {
            // A layer border sits entirely inside the control, including at the edge of a clipped HUD.
            layer.borderWidth = 2
            layer.borderColor = outlineColor.cgColor
        } else if (hovered && isEnabled) || contrast {
            layer.borderWidth = SaumStroke.regular
            layer.borderColor = outlineColor.withAlphaComponent(contrast ? (hovered ? 0.95 : 0.5) : 0.45).cgColor
        } else {
            layer.borderWidth = showsToolSelection ? 1 / (window?.backingScaleFactor ?? 2) : 0
            layer.borderColor = outlineColor.withAlphaComponent(0.23).cgColor
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsToolSelection { drawSheen() }
        super.draw(dirtyRect)
    }

    fileprivate func drawSheen() {
        Self.sheen?.draw(in: bounds, angle: isFlipped ? 90 : -90)
    }
}

/// Retain the native pop-up cell, menu tracking and key-view loop at compact widths.
@MainActor
final class ScreenshotToolbarMenu: NSPopUpButton {
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        layer?.borderWidth = 2
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        layer?.borderWidth = 0
        return true
    }
}

/// Architecture: custom-draws compact controls to preserve optical centering and stable hit targets.
/// Troubleshooting: keep fixed dimensions and backing-scale pixel alignment in the drawing path.
/// Symmetrically padded pill button with exact optical centering for SF Symbol + label pairs.
@MainActor
final class ScreenshotPillButton: ScreenshotHUDButton {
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
    override var outlineColor: NSColor { labelColor }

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
        ScreenshotHUDChrome.styleLayer(self, cornerRadius: cornerRadius, backgroundColor: backgroundColor, masksToBounds: true)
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
        NSSize(width: buttonWidth(textWidth: labelAttributed.size().width), height: fixedHeight)
    }

    func width(forTitle title: String, symbol: String? = nil) -> CGFloat {
        let textWidth = (title as NSString).size(withAttributes: [.font: labelFont]).width
        guard let symbol, symbol != symbolName else { return buttonWidth(textWidth: textWidth) }
        let image = Self.makeSymbolImage(symbol, pointSize: symbolPointSize, weight: symbolWeight, color: labelColor, accessibilityDescription: title)
        return buttonWidth(textWidth: textWidth, imageWidth: image?.size.width ?? 0)
    }

    private func buttonWidth(textWidth: CGFloat, imageWidth: CGFloat? = nil) -> CGFloat {
        let iconWidth = imageWidth ?? symbolImage?.size.width ?? 0
        let contentWidth = (iconWidth > 0 ? iconWidth + iconTitleSpacing : 0) + ceil(textWidth)
        return ceil(contentWidth + horizontalPadding * 2)
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        let alpha = fillColor.alphaComponent
        let pressedAlpha = alpha < 0.5 ? min(0.3, alpha + 0.10) : alpha * 0.78
        layer?.backgroundColor = (flag ? fillColor.withAlphaComponent(pressedAlpha) : fillColor).cgColor
        needsDisplay = true
    }

    private func pixelAligned(_ value: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return (value * scale).rounded() / scale
    }

    override func draw(_ dirtyRect: NSRect) {
        drawSheen()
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
            x: pixelAligned(cursorX),
            y: pixelAligned((bounds.height - textSize.height) * 0.5)
        )
        labelAttributed.draw(at: textPoint)
    }
}

@MainActor
final class ScreenshotSwatchButton: ScreenshotHUDButton {
    let preset: ScreenshotColorPreset
    var isSelectedSwatch: Bool = false {
        didSet {
            if oldValue != isSelectedSwatch {
                setAccessibilitySelected(isSelectedSwatch)
                needsDisplay = true
            }
        }
    }

    init(preset: ScreenshotColorPreset, language: AppLanguage) {
        self.preset = preset
        super.init(frame: .zero)
        isBordered = false
        title = ""
        ScreenshotHUDChrome.styleLayer(self, cornerRadius: SaumRadius.control)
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
        // Reserve 2 pt for keyboard focus and a gap on each side of the selection ring.
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let selectionWidth: CGFloat = contrast ? 2 : 1
        let inset = 4 + selectionWidth
        let dotRect = backingAlignedRect(bounds.insetBy(dx: inset, dy: inset), options: .alignAllEdgesNearest)
        let c = preset.rgba
        let fillColor = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        fillColor.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        let line: CGFloat = contrast ? 1 : 1 / (window?.backingScaleFactor ?? 2)
        let edge: NSColor = preset == .white ? .black : .white
        let opacity: CGFloat = (preset == .black || preset == .white) ? 0.52 : 0.32
        edge.withAlphaComponent(contrast ? 0.85 : opacity).setStroke()
        let border = NSBezierPath(ovalIn: dotRect.insetBy(dx: line / 2, dy: line / 2))
        border.lineWidth = line
        border.stroke()

        if isSelectedSwatch {
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let outer = backingAlignedRect(bounds.insetBy(dx: 3, dy: 3), options: .alignAllEdgesNearest)
            let ring = NSBezierPath(ovalIn: outer.insetBy(dx: selectionWidth / 2, dy: selectionWidth / 2))
            ring.lineWidth = selectionWidth
            ring.stroke()
        }
        if isHighlighted {
            NSColor.black.withAlphaComponent(0.2).setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }
}
