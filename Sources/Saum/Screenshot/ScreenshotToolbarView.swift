import AppKit
import CoreGraphics
import SaumCore
import UniformTypeIdentifiers

private extension ScreenshotStrokeWidth {
    var localizationKey: String {
        switch self {
        case .thin: "thin"
        case .medium: "medium"
        case .thick: "thick"
        }
    }
}

// MARK: - Floating HUD Toolbar

@MainActor
final class ScreenshotToolbarView: NSVisualEffectView {
    var onSelectTool: ((ScreenshotToolKind) -> Void)?
    var onSelectColor: ((ScreenshotColorPreset) -> Void)?
    var onSelectStrokeWidth: ((ScreenshotStrokeWidth) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onSave: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?
    var onOCR: (() -> Void)?
    var onScrollCapture: (() -> Void)?
    var onRecord: (() -> Void)?
    var onPin: (() -> Void)?

    var toolButtons: [(ScreenshotToolKind, NSButton)] = []
    var colorButtons: [(ScreenshotColorPreset, ScreenshotSwatchButton)] = []
    var widthButtons: [(ScreenshotStrokeWidth, ScreenshotStrokeButton)] = []
    var undoButton: NSButton!
    var redoButton: NSButton!
    var ocrButton: NSButton!
    private var widthMenu: NSPopUpButton!

    init(language: AppLanguage, isStowEnabled: Bool) {
        super.init(frame: .zero)
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        material = .hudWindow
        blendingMode = .withinWindow
        state = reduceTransparency ? .inactive : .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        if reduceTransparency {
            layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        }
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.14).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let toolSpecs: [(ScreenshotToolKind, String, String)] = [
            (.select, "crop", L10n.string("screenshot.tool.select", language: language)),
            (.arrow, "arrow.up.right", L10n.string("screenshot.tool.arrow", language: language)),
            (.ellipse, "circle", L10n.string("screenshot.tool.ellipse", language: language)),
            (.rectangle, "rectangle", L10n.string("screenshot.tool.rectangle", language: language)),
            (.pen, "scribble.variable", L10n.string("screenshot.tool.pen", language: language)),
            (.mosaic, "checkerboard.rectangle", L10n.string("screenshot.tool.mosaic", language: language)),
            (.text, "textformat", L10n.string("screenshot.tool.text", language: language)),
            (.step, "1.circle", L10n.string("screenshot.tool.step", language: language)),
            (.eyedropper, "eyedropper", L10n.string("screenshot.tool.eyedropper", language: language))
        ]

        for (kind, symbol, tooltip) in toolSpecs {
            let btn = makeIconButton(symbolName: symbol, tooltip: tooltip)
            btn.setButtonType(.toggle)
            let shortcuts: [ScreenshotToolKind: String] = [
                .arrow: "1", .ellipse: "2", .rectangle: "3", .pen: "4", .mosaic: "5", .text: "6", .step: "7", .eyedropper: "8"
            ]
            if let shortcut = shortcuts[kind] {
                let labeled = "\(tooltip) (\(shortcut))"
                btn.toolTip = labeled
                btn.setAccessibilityLabel(labeled)
            }
            if kind == .mosaic {
                let mosaicHint = L10n.string("screenshot.tool.mosaic.brush_hint", language: language)
                btn.toolTip = mosaicHint
                btn.setAccessibilityLabel(mosaicHint)
            }
            btn.target = self
            btn.action = #selector(handleToolTap(_:))
            btn.tag = toolButtons.count
            toolButtons.append((kind, btn))
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(makeSeparator())

        for preset in ScreenshotColorPreset.allCases {
            let swatch = ScreenshotSwatchButton(preset: preset, language: language)
            swatch.target = self
            swatch.action = #selector(handleColorTap(_:))
            swatch.tag = colorButtons.count
            colorButtons.append((preset, swatch))
            stack.addArrangedSubview(swatch)
        }

        stack.addArrangedSubview(makeSeparator())

        widthMenu = NSPopUpButton(frame: .zero, pullsDown: false)
        widthMenu.controlSize = .small
        widthMenu.addItems(withTitles: ScreenshotStrokeWidth.allCases.map {
            L10n.string("screenshot.stroke.\($0.localizationKey)", language: language)
        })
        widthMenu.toolTip = L10n.string("screenshot.stroke.title", language: language)
        widthMenu.setAccessibilityLabel(widthMenu.toolTip ?? "")
        widthMenu.target = self
        widthMenu.action = #selector(handleWidthMenu(_:))
        stack.addArrangedSubview(widthMenu)

        stack.addArrangedSubview(makeSeparator())

        undoButton = makeIconButton(
            symbolName: "arrow.uturn.backward",
            tooltip: L10n.string("screenshot.action.undo", language: language)
        )
        undoButton.target = self
        undoButton.action = #selector(handleUndo)
        stack.addArrangedSubview(undoButton)

        redoButton = makeIconButton(
            symbolName: "arrow.uturn.forward",
            tooltip: L10n.string("screenshot.action.redo", language: language)
        )
        redoButton.target = self
        redoButton.action = #selector(handleRedo)
        stack.addArrangedSubview(redoButton)

        stack.addArrangedSubview(makeSeparator())

        let saveButton = makeIconButton(
            symbolName: "square.and.arrow.down",
            tooltip: L10n.string("screenshot.action.save", language: language)
        )
        saveButton.target = self
        saveButton.action = #selector(handleSave)
        stack.addArrangedSubview(saveButton)

        if isStowEnabled {
            let stowButton = makeIconButton(
                symbolName: "tray.and.arrow.down",
                tooltip: L10n.string("screenshot.action.stow", language: language)
            )
            stowButton.target = self
            stowButton.action = #selector(handleDone)
            stack.addArrangedSubview(stowButton)
        }

        ocrButton = makeIconButton(
            symbolName: "text.viewfinder",
            tooltip: L10n.string("screenshot.action.ocr", language: language)
        )
        ocrButton.target = self
        ocrButton.action = #selector(handleOCR)
        stack.addArrangedSubview(ocrButton)

        let scrollCaptureButton = makeIconButton(
            symbolName: "scroll",
            tooltip: L10n.string("screenshot.action.scroll_capture", language: language)
        )
        scrollCaptureButton.target = self
        scrollCaptureButton.action = #selector(handleScrollCapture)
        stack.addArrangedSubview(scrollCaptureButton)

        let recordButton = makeIconButton(
            symbolName: "record.circle",
            tooltip: L10n.string("screenshot.action.record", language: language)
        )
        recordButton.contentTintColor = NSColor.systemRed.withAlphaComponent(0.92)
        recordButton.target = self
        recordButton.action = #selector(handleRecord)
        stack.addArrangedSubview(recordButton)

        stack.addArrangedSubview(makeSeparator())

        let cancelButton = makeIconButton(
            symbolName: "xmark",
            tooltip: L10n.string("screenshot.action.cancel", language: language)
        )
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        stack.addArrangedSubview(cancelButton)

        let pinButton = makeIconButton(symbolName: "pin", tooltip: L10n.string("screenshot.action.pin", language: language) + " (P)")
        pinButton.target = self
        pinButton.action = #selector(handlePin)
        stack.addArrangedSubview(pinButton)

        let doneButton = makeDoneButton(title: L10n.string("screenshot.action.copy", language: language))
        doneButton.target = self
        doneButton.action = #selector(handleCopy)
        stack.addArrangedSubview(doneButton)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateState(
        selectedTool: ScreenshotToolKind,
        selectedColor: ScreenshotColorPreset,
        selectedWidth: ScreenshotStrokeWidth,
        canUndo: Bool,
        canRedo: Bool
    ) {
        for (kind, button) in toolButtons {
            let active = kind == selectedTool
            button.state = active ? .on : .off
            button.layer?.backgroundColor = active
                ? NSColor.white.withAlphaComponent(0.20).cgColor
                : NSColor.clear.cgColor
            button.contentTintColor = active ? .white : NSColor.white.withAlphaComponent(0.76)
        }
        for (preset, button) in colorButtons {
            button.isSelectedSwatch = (preset == selectedColor)
        }
        widthMenu.selectItem(at: ScreenshotStrokeWidth.allCases.firstIndex(of: selectedWidth) ?? 0)
        undoButton.isEnabled = canUndo
        undoButton.alphaValue = canUndo ? 1.0 : 0.36
        redoButton.isEnabled = canRedo
        redoButton.alphaValue = canRedo ? 1.0 : 0.36
    }

    func setOCRBusy(_ busy: Bool) {
        ocrButton.isEnabled = !busy
        ocrButton.alphaValue = busy ? 0.45 : 1
        ocrButton.image = NSImage(
            systemSymbolName: busy ? "hourglass" : "text.viewfinder",
            accessibilityDescription: ocrButton.toolTip
        )?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
    }

    func makeIconButton(symbolName: String, tooltip: String) -> NSButton {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryChange)
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.cornerCurve = .continuous
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.contentTintColor = NSColor.white.withAlphaComponent(0.84)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 26)
        ])
        return button
    }

    func makeDoneButton(title: String) -> NSButton {
        ScreenshotPillButton(
            title: title,
            symbolName: "doc.on.doc.fill",
            symbolPointSize: 12,
            symbolWeight: .semibold,
            font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            backgroundColor: .controlAccentColor,
            cornerRadius: 8,
            horizontalPadding: 11,
            fixedHeight: 26
        )
    }

    func makeSeparator() -> NSView {
        let sep = NSView(frame: .zero)
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sep.widthAnchor.constraint(equalToConstant: 1),
            sep.heightAnchor.constraint(equalToConstant: 18)
        ])
        return sep
    }

    @objc func handleToolTap(_ sender: NSButton) {
        guard toolButtons.indices.contains(sender.tag) else { return }
        onSelectTool?(toolButtons[sender.tag].0)
    }

    @objc func handleColorTap(_ sender: NSButton) {
        guard colorButtons.indices.contains(sender.tag) else { return }
        onSelectColor?(colorButtons[sender.tag].0)
    }

    @objc func handleWidthTap(_ sender: NSButton) {
        guard widthButtons.indices.contains(sender.tag) else { return }
        onSelectStrokeWidth?(widthButtons[sender.tag].0)
    }

    @objc private func handleWidthMenu(_ sender: NSPopUpButton) {
        guard ScreenshotStrokeWidth.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        onSelectStrokeWidth?(ScreenshotStrokeWidth.allCases[sender.indexOfSelectedItem])
    }

    @objc func handleUndo() { onUndo?() }
    @objc func handleRedo() { onRedo?() }
    @objc func handleSave() { onSave?() }
    @objc func handleCopy() { onCopy?() }
    @objc func handlePin() { onPin?() }
    @objc func handleOCR() { onOCR?() }
    @objc func handleScrollCapture() { onScrollCapture?() }
    @objc func handleRecord() { onRecord?() }
    @objc func handleCancel() { onCancel?() }
    @objc func handleDone() { onDone?() }
}

// MARK: - Toolbar Custom Controls

/// Symmetrically padded pill button with exact optical centering for SF Symbol + label pairs.
@MainActor
final class ScreenshotPillButton: NSButton {
    private let symbolImage: NSImage?
    private let labelAttributed: NSAttributedString
    private let horizontalPadding: CGFloat
    private let fixedHeight: CGFloat
    private let iconTitleSpacing: CGFloat
    private let fillColor: NSColor

    init(
        title: String,
        symbolName: String? = nil,
        symbolPointSize: CGFloat = 12,
        symbolWeight: NSFont.Weight = .semibold,
        font: NSFont = NSFont.systemFont(ofSize: 12, weight: .semibold),
        foregroundColor: NSColor = .white,
        backgroundColor: NSColor,
        cornerRadius: CGFloat = 7,
        horizontalPadding: CGFloat = 10,
        fixedHeight: CGFloat = 24,
        iconTitleSpacing: CGFloat = 5
    ) {
        if let symbolName {
            let config = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: symbolWeight)
                .applying(.init(paletteColors: [foregroundColor]))
            self.symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
                .withSymbolConfiguration(config)
        } else {
            self.symbolImage = nil
        }
        self.labelAttributed = NSAttributedString(
            string: title,
            attributes: [.font: font, .foregroundColor: foregroundColor]
        )
        self.horizontalPadding = horizontalPadding
        self.fixedHeight = fixedHeight
        self.iconTitleSpacing = iconTitleSpacing
        self.fillColor = backgroundColor
        super.init(frame: .zero)

        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        self.title = title
        setAccessibilityLabel(title)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = backgroundColor.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: fixedHeight)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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

@MainActor
final class ScreenshotStrokeButton: NSButton {
    let preset: ScreenshotStrokeWidth
    var isSelectedWidth: Bool = false {
        didSet {
            if oldValue != isSelectedWidth {
                layer?.backgroundColor = isSelectedWidth
                    ? NSColor.white.withAlphaComponent(0.20).cgColor
                    : NSColor.clear.cgColor
                needsDisplay = true
            }
        }
    }

    init(preset: ScreenshotStrokeWidth) {
        self.preset = preset
        super.init(frame: .zero)
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let diameter: CGFloat
        switch preset {
        case .thin: diameter = 4.5
        case .medium: diameter = 7.0
        case .thick: diameter = 10.5
        }
        let dotRect = NSRect(
            x: (bounds.width - diameter) * 0.5,
            y: (bounds.height - diameter) * 0.5,
            width: diameter,
            height: diameter
        )
        let alpha: CGFloat = isSelectedWidth ? 0.96 : 0.68
        NSColor.white.withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }
}
