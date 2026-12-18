import AppKit
import CoreGraphics
import SaumCore
import UniformTypeIdentifiers

extension ScreenshotStrokeWidth {
    fileprivate var localizationKey: String {
        switch self {
        case .thin: "thin"
        case .medium: "medium"
        case .thick: "thick"
        }
    }

    var textPointSize: CGFloat {
        switch self {
        case .thin: 14
        case .medium: 18
        case .thick: 24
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
    private let groups = NSStackView()
    private let toolRow = NSStackView()
    private let actionRow = NSStackView()
    private let palette = NSStackView()
    private let colorMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private var colorDivider: NSView!
    private var widthDivider: NSView!
    private var actionDivider: NSView!
    private let language: AppLanguage
    private var layoutTool: ScreenshotToolKind?
    private var layoutWidth: CGFloat = 0
    private var wrapsActions = false
    private var usesColorMenu = false
    private var pendingWrapTransition = false
    private var pendingColorTransition = false
    private struct LayoutPresentation {
        let position: CGPoint
        let bounds: CGRect
        let actionOpacity: Float
        let paletteOpacity: Float
        let colorMenuOpacity: Float
    }
    private var pendingLayoutPresentation: LayoutPresentation?
    var undoButton: NSButton!
    var redoButton: NSButton!
    var ocrButton: NSButton!
    private var widthMenu: NSPopUpButton!

    init(language: AppLanguage, isStowEnabled: Bool) {
        self.language = language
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
        layer?.masksToBounds = true
        if reduceTransparency {
            layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        }
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.14).cgColor

        for row in [groups, toolRow, palette, actionRow] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 4
            row.translatesAutoresizingMaskIntoConstraints = false
        }
        groups.addArrangedSubview(toolRow)
        actionDivider = makeSeparator()
        groups.addArrangedSubview(actionDivider)
        groups.addArrangedSubview(actionRow)

        let toolSpecs: [(ScreenshotToolKind, String, String)] = [
            (.select, "crop", L10n.string("screenshot.tool.select", language: language)),
            (.arrow, "arrow.up.right", L10n.string("screenshot.tool.arrow", language: language)),
            (.ellipse, "circle", L10n.string("screenshot.tool.ellipse", language: language)),
            (.rectangle, "rectangle", L10n.string("screenshot.tool.rectangle", language: language)),
            (.pen, "scribble.variable", L10n.string("screenshot.tool.pen", language: language)),
            (.mosaic, "checkerboard.rectangle", L10n.string("screenshot.tool.mosaic", language: language)),
            (.text, "text.rectangle", L10n.string("screenshot.tool.text", language: language)),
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
            toolRow.addArrangedSubview(btn)
        }

        colorDivider = makeSeparator()
        toolRow.addArrangedSubview(colorDivider)
        toolRow.addArrangedSubview(palette)
        colorMenu.controlSize = .small
        colorMenu.imagePosition = .imageOnly
        colorMenu.target = self
        colorMenu.action = #selector(handleColorMenu(_:))
        colorMenu.toolTip = L10n.string("screenshot.color.title", language: language)
        colorMenu.setAccessibilityLabel(colorMenu.toolTip ?? "")
        colorMenu.widthAnchor.constraint(equalToConstant: 44).isActive = true
        toolRow.addArrangedSubview(colorMenu)

        for preset in ScreenshotColorPreset.allCases {
            let swatch = ScreenshotSwatchButton(preset: preset, language: language)
            swatch.target = self
            swatch.action = #selector(handleColorTap(_:))
            swatch.tag = colorButtons.count
            colorButtons.append((preset, swatch))
            palette.addArrangedSubview(swatch)
            colorMenu.addItem(withTitle: swatch.toolTip ?? "")
            let rgba = preset.rgba
            let color = NSColor(srgbRed: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
            let symbol = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: swatch.toolTip)
            colorMenu.lastItem?.image = symbol?.withSymbolConfiguration(.init(paletteColors: [color]))
        }

        widthDivider = makeSeparator()
        toolRow.addArrangedSubview(widthDivider)

        widthMenu = NSPopUpButton(frame: .zero, pullsDown: false)
        widthMenu.controlSize = .small
        widthMenu.target = self
        widthMenu.action = #selector(handleWidthMenu(_:))
        toolRow.addArrangedSubview(widthMenu)

        undoButton = makeIconButton(
            symbolName: "arrow.uturn.backward",
            tooltip: L10n.string("screenshot.action.undo", language: language)
        )
        undoButton.target = self
        undoButton.action = #selector(handleUndo)
        actionRow.addArrangedSubview(undoButton)

        redoButton = makeIconButton(
            symbolName: "arrow.uturn.forward",
            tooltip: L10n.string("screenshot.action.redo", language: language)
        )
        redoButton.target = self
        redoButton.action = #selector(handleRedo)
        actionRow.addArrangedSubview(redoButton)

        actionRow.addArrangedSubview(makeSeparator())

        let saveButton = makeIconButton(
            symbolName: "square.and.arrow.down",
            tooltip: L10n.string("screenshot.action.save", language: language)
        )
        saveButton.target = self
        saveButton.action = #selector(handleSave)
        actionRow.addArrangedSubview(saveButton)

        if isStowEnabled {
            let stowButton = makeIconButton(
                symbolName: "tray.and.arrow.down",
                tooltip: L10n.string("screenshot.action.stow", language: language)
            )
            stowButton.target = self
            stowButton.action = #selector(handleDone)
            actionRow.addArrangedSubview(stowButton)
        }

        ocrButton = makeIconButton(
            symbolName: "text.viewfinder",
            tooltip: L10n.string("screenshot.action.ocr", language: language)
        )
        ocrButton.target = self
        ocrButton.action = #selector(handleOCR)
        actionRow.addArrangedSubview(ocrButton)

        let scrollCaptureButton = makeIconButton(
            symbolName: "scroll",
            tooltip: L10n.string("screenshot.action.scroll_capture", language: language)
        )
        scrollCaptureButton.target = self
        scrollCaptureButton.action = #selector(handleScrollCapture)
        actionRow.addArrangedSubview(scrollCaptureButton)

        let recordButton = makeIconButton(
            symbolName: "record.circle",
            tooltip: L10n.string("screenshot.action.record", language: language)
        )
        recordButton.contentTintColor = NSColor.systemRed.withAlphaComponent(0.92)
        recordButton.target = self
        recordButton.action = #selector(handleRecord)
        actionRow.addArrangedSubview(recordButton)

        actionRow.addArrangedSubview(makeSeparator())

        let cancelButton = makeIconButton(
            symbolName: "xmark",
            tooltip: L10n.string("screenshot.action.cancel", language: language)
        )
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        actionRow.addArrangedSubview(cancelButton)

        let pinButton = makeIconButton(symbolName: "pin", tooltip: L10n.string("screenshot.action.pin", language: language) + " (P)")
        pinButton.target = self
        pinButton.action = #selector(handlePin)
        actionRow.addArrangedSubview(pinButton)

        let doneButton = makeDoneButton(title: L10n.string("screenshot.action.copy", language: language))
        doneButton.target = self
        doneButton.action = #selector(handleCopy)
        actionRow.addArrangedSubview(doneButton)

        addSubview(groups)
        NSLayoutConstraint.activate([
            groups.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            groups.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            groups.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            groups.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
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
        canRedo: Bool,
        availableWidth: CGFloat
    ) -> Bool {
        let didChangeLayout = layoutTool != selectedTool || layoutWidth != availableWidth
        if didChangeLayout {
            layoutTool = selectedTool
            layoutWidth = availableWidth
            arrangeControls(for: selectedTool, availableWidth: availableWidth)
        }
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
            if button.isSelectedSwatch { colorMenu.selectItem(at: button.tag) }
        }
        if !widthMenu.isHidden {
            widthMenu.selectItem(at: ScreenshotStrokeWidth.allCases.firstIndex(of: selectedWidth) ?? 0)
        }
        undoButton.isEnabled = canUndo
        undoButton.alphaValue = canUndo ? 1.0 : 0.36
        redoButton.isEnabled = canRedo
        redoButton.alphaValue = canRedo ? 1.0 : 0.36
        return didChangeLayout
    }

    private func arrangeControls(for tool: ScreenshotToolKind, availableWidth: CGFloat) {
        let presentation = captureLayoutPresentation()
        let previousWrapsActions = wrapsActions
        let previousColorMenu = usesColorMenu
        let draws = tool != .select && tool != .eyedropper
        let showsColor = draws && tool != .mosaic
        let showsWidth = draws && tool != .step
        colorDivider.isHidden = !showsColor
        palette.isHidden = !showsColor
        colorMenu.isHidden = true
        widthDivider.isHidden = !showsWidth
        widthMenu.isHidden = !showsWidth
        if showsWidth {
            widthMenu.removeAllItems()
            widthMenu.addItems(withTitles: ScreenshotStrokeWidth.allCases.map { width in
                if tool == .text {
                    return L10n.format("screenshot.text.size_fmt", language: language, Int(width.textPointSize))
                }
                return L10n.string("screenshot.stroke.\(width.localizationKey)", language: language)
            })
            widthMenu.toolTip = L10n.string(tool == .text ? "screenshot.text.size" : "screenshot.stroke.title", language: language)
            widthMenu.setAccessibilityLabel(widthMenu.toolTip ?? "")
        }
        groups.orientation = .horizontal
        groups.alignment = .centerY
        actionDivider.isHidden = false
        usesColorMenu = showsColor && fittingSize.width > availableWidth
        if usesColorMenu {
            palette.isHidden = true
            colorMenu.isHidden = false
        }
        wrapsActions = fittingSize.width > availableWidth
        if wrapsActions {
            actionDivider.isHidden = true
            groups.orientation = .vertical
            groups.alignment = .leading
        }
        groups.spacing = wrapsActions ? 6 : 4
        pendingWrapTransition = previousWrapsActions != wrapsActions
        pendingColorTransition = previousColorMenu != usesColorMenu
        pendingLayoutPresentation = presentation
    }

    /// Keep tools leading-aligned and briefly clear only the action row while it crosses rows.
    func setLayoutFrame(_ targetFrame: CGRect, animated: Bool) {
        let presentation = pendingLayoutPresentation
        let wrapTransition = pendingWrapTransition
        let colorTransition = pendingColorTransition
        pendingLayoutPresentation = nil
        pendingWrapTransition = false
        pendingColorTransition = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = targetFrame
        layoutSubtreeIfNeeded()
        for view in [self, toolRow, actionRow, palette, colorMenu] {
            for key in ["position", "bounds", "opacity"] {
                view.layer?.removeAnimation(forKey: "saum.toolbarLayout.\(key)")
            }
        }
        CATransaction.commit()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let presentation, let layer else { return }
        let startTime = CACurrentMediaTime()
        animateLayout(layer, keyPath: "position", from: presentation.position, to: layer.position, startTime: startTime)
        animateLayout(layer, keyPath: "bounds", from: presentation.bounds, to: layer.bounds, startTime: startTime)
        if wrapTransition {
            animateRowAvoidance(actionRow, from: presentation.actionOpacity, startTime: startTime)
        }
        if colorTransition {
            let incoming = usesColorMenu ? colorMenu : palette
            let from = usesColorMenu ? presentation.colorMenuOpacity : presentation.paletteOpacity
            if let incomingLayer = incoming.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                incomingLayer.opacity = 1
                CATransaction.commit()
                animateLayout(incomingLayer, keyPath: "opacity", from: from, to: 1, startTime: startTime)
            }
        }
    }

    private func captureLayoutPresentation() -> LayoutPresentation? {
        guard !isHiddenOrHasHiddenAncestor, window?.isVisible == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else { return nil }
        let visibleLayer = layer.presentation() ?? layer
        return LayoutPresentation(
            position: visibleLayer.position,
            bounds: visibleLayer.bounds,
            actionOpacity: presentationOpacity(of: actionRow),
            paletteOpacity: presentationOpacity(of: palette),
            colorMenuOpacity: presentationOpacity(of: colorMenu)
        )
    }

    private func presentationOpacity(of view: NSView) -> Float {
        guard !view.isHiddenOrHasHiddenAncestor else { return 0 }
        return (view.layer?.presentation() ?? view.layer)?.opacity ?? 1
    }

    private func animateRowAvoidance(_ row: NSView, from opacity: Float, startTime: CFTimeInterval) {
        guard let layer = row.layer else { return }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [opacity, 0, 0, 1]
        animation.keyTimes = [0, 0.12, 0.62, 1]
        animation.duration = 0.15
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeOut), count: 3)
        animation.beginTime = layer.convertTime(startTime, from: nil)
        layer.add(animation, forKey: "saum.toolbarLayout.opacity")
    }

    private func animateLayout<Value: Equatable>(
        _ layer: CALayer,
        keyPath: String,
        from: Value,
        to: Value,
        startTime: CFTimeInterval
    ) {
        guard from != to else { return }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = 0.15
        animation.beginTime = layer.convertTime(startTime, from: nil)
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "saum.toolbarLayout.\(keyPath)")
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
        button.layer?.cornerRadius = 6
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
            cornerRadius: 6,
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

    @objc private func handleColorMenu(_ sender: NSPopUpButton) {
        guard colorButtons.indices.contains(sender.indexOfSelectedItem) else { return }
        onSelectColor?(colorButtons[sender.indexOfSelectedItem].0)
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
        cornerRadius: CGFloat = 6,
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
