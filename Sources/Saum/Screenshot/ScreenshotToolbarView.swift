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

/// Architecture: composes input controls and stages layout changes so animated tool rows remain continuous.
/// Lifecycle: callbacks remain weakly bound to the canvas owner to avoid retaining capture sessions.
/// Troubleshooting: keep selection state in the canvas and let this view report actions through callbacks.
@MainActor
final class ScreenshotToolbarView: NSView {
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
    private let chrome: ScreenshotHUDSurfaceView
    private let groups = ScreenshotHUDChrome.makeStack(spacing: 4)
    private let toolRow = ScreenshotHUDChrome.makeStack(spacing: 4)
    private let toolOptions = ScreenshotHUDChrome.makeStack(spacing: 4)
    private let actionRow = ScreenshotHUDChrome.makeStack(spacing: 4)
    private let editingActions = ScreenshotHUDChrome.makeStack(spacing: 4)
    private let actionSpacer = NSView(frame: .zero)
    private lazy var stackedActionWidth = actionRow.widthAnchor.constraint(equalTo: groups.widthAnchor)
    private let palette = ScreenshotHUDChrome.makeStack(spacing: 4)
    private let colorMenu = ScreenshotToolbarMenu(frame: .zero, pullsDown: false)
    private let widthMenu = ScreenshotToolbarMenu(frame: .zero, pullsDown: false)
    private var toolDivider: NSView!
    private var widthDivider: NSView!
    private var actionDivider: NSView!
    private var trailingDivider: NSView!
    private static let edgeInset: CGFloat = 8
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
        let chromeBounds: CGRect?
        let backingBounds: CGRect?
        let actionOpacity: Float
        let paletteOpacity: Float
        let colorMenuOpacity: Float
    }
    private var pendingLayoutPresentation: LayoutPresentation?
    var undoButton: NSButton!
    var redoButton: NSButton!
    var ocrButton: NSButton!

    init(language: AppLanguage, isStowEnabled: Bool) {
        self.language = language
        self.chrome = ScreenshotHUDChrome.makeDarkHUDContainer(
            cornerRadius: SaumRadius.card,
            blendingMode: .withinWindow,
            borderOpacity: 0.14
        )
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        chrome.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chrome)
        ScreenshotHUDChrome.pinToEdges(chrome, of: self)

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

        let shortcuts: [ScreenshotToolKind: String] = [
            .arrow: "1", .ellipse: "2", .rectangle: "3", .pen: "4",
            .mosaic: "5", .text: "6", .step: "7", .eyedropper: "8"
        ]
        let toolIcons = ScreenshotHUDChrome.makeStack(spacing: 4)
        toolRow.addArrangedSubview(toolIcons)
        for (kind, symbol, tooltip) in toolSpecs {
            let labeled = shortcuts[kind].map { "\(tooltip) (\($0))" } ?? tooltip
            let title: String
            if kind == .mosaic {
                let mosaicHint = L10n.string("screenshot.tool.mosaic.brush_hint", language: language)
                // The localized hint already includes the shortcut. Separate it from the brush instruction.
                title = mosaicHint.replacingOccurrences(
                    of: #"\s*[（(]5[;；]\s*(.+)[）)]$"#,
                    with: " (5) · $1",
                    options: .regularExpression
                )
            } else {
                title = labeled
            }
            let btn = makeIconButton(symbolName: symbol, tooltip: title)
            btn.setButtonType(.toggle)
            btn.layer?.cornerRadius = 13
            btn.layer?.masksToBounds = true
            btn.target = self
            btn.action = #selector(handleToolTap(_:))
            btn.tag = toolButtons.count
            toolButtons.append((kind, btn))
            toolIcons.addArrangedSubview(btn)
        }

        toolDivider = makeSeparator()
        toolRow.addArrangedSubview(toolDivider)
        toolRow.addArrangedSubview(toolOptions)
        toolOptions.addArrangedSubview(palette)
        for menu in [colorMenu, widthMenu] {
            menu.controlSize = .small
            menu.focusRingType = .none
            ScreenshotHUDChrome.styleLayer(menu, cornerRadius: SaumRadius.menuItem, borderColor: .white)
        }
        colorMenu.imagePosition = .imageOnly
        colorMenu.target = self
        colorMenu.action = #selector(handleColorMenu(_:))
        colorMenu.toolTip = L10n.string("screenshot.color.title", language: language)
        colorMenu.setAccessibilityLabel(colorMenu.toolTip ?? "")
        colorMenu.widthAnchor.constraint(equalToConstant: 44).isActive = true
        toolOptions.addArrangedSubview(colorMenu)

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
        toolOptions.addArrangedSubview(widthDivider)

        widthMenu.target = self
        widthMenu.action = #selector(handleWidthMenu(_:))
        toolOptions.addArrangedSubview(widthMenu)

        actionRow.addArrangedSubview(editingActions)
        undoButton = addActionIconButton(symbolName: "arrow.uturn.backward", key: "screenshot.action.undo", action: #selector(handleUndo))
        redoButton = addActionIconButton(symbolName: "arrow.uturn.forward", key: "screenshot.action.redo", action: #selector(handleRedo))

        editingActions.addArrangedSubview(makeSeparator())

        addActionIconButton(symbolName: "square.and.arrow.down", key: "screenshot.action.save", action: #selector(handleSave))

        if isStowEnabled {
            addActionIconButton(symbolName: "tray.and.arrow.down", key: "screenshot.action.stow", action: #selector(handleDone))
        }

        ocrButton = addActionIconButton(symbolName: "text.viewfinder", key: "screenshot.action.ocr", action: #selector(handleOCR))

        addActionIconButton(symbolName: "scroll", key: "screenshot.action.scroll_capture", action: #selector(handleScrollCapture))

        addActionIconButton(symbolName: "record.circle", key: "screenshot.action.record", action: #selector(handleRecord))

        actionSpacer.translatesAutoresizingMaskIntoConstraints = false
        actionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actionSpacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
        actionSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        actionRow.addArrangedSubview(actionSpacer)
        actionRow.setCustomSpacing(0, after: actionSpacer)
        actionSpacer.isHidden = true
        trailingDivider = makeSeparator()
        actionRow.addArrangedSubview(trailingDivider)

        let trailingActions = ScreenshotHUDChrome.makeStack(spacing: 4)
        actionRow.addArrangedSubview(trailingActions)
        addActionIconButton(symbolName: "xmark", key: "screenshot.action.cancel", action: #selector(handleCancel), in: trailingActions)
        addActionIconButton(
            symbolName: "pin", key: "screenshot.action.pin", action: #selector(handlePin), tooltipSuffix: " (P)", in: trailingActions
        )

        let doneButton = makeActionDoneButton(
            title: L10n.string("screenshot.action.copy", language: language),
            action: #selector(handleCopy)
        )
        trailingActions.addArrangedSubview(doneButton)

        chrome.contentContainer.addSubview(groups)
        let inset = Self.edgeInset
        ScreenshotHUDChrome.pinToEdges(
            groups, of: chrome.contentContainer, insets: NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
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
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        for (kind, button) in toolButtons {
            let active = kind == selectedTool
            button.state = active ? .on : .off
            (button as? ScreenshotHUDButton)?.showsToolSelection = active
            button.layer?.backgroundColor = active
                ? NSColor.white.withAlphaComponent(highContrast ? 0.28 : 0.14).cgColor
                : NSColor.clear.cgColor
            button.contentTintColor = active || highContrast ? .white : NSColor.white.withAlphaComponent(0.84)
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
        // Remove stacked constraints before measuring the next tool, including rapid reversals.
        stackedActionWidth.isActive = false
        actionSpacer.isHidden = true
        actionRow.distribution = .gravityAreas
        for row in [groups, toolRow, actionRow] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 4
        }
        actionDivider.isHidden = false
        trailingDivider.isHidden = false
        toolDivider.isHidden = !draws
        toolOptions.isHidden = !draws
        palette.isHidden = !showsColor
        colorMenu.isHidden = true
        widthDivider.isHidden = !showsColor || !showsWidth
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
        usesColorMenu = showsColor && fittingSize.width > availableWidth
        if usesColorMenu {
            palette.isHidden = true
            colorMenu.isHidden = false
        }
        wrapsActions = fittingSize.width > availableWidth
        if wrapsActions {
            let rowWidth = availableWidth - 2 * Self.edgeInset
            let splitTools = draws && toolRow.fittingSize.width > rowWidth
            let splitActions = actionRow.fittingSize.width > rowWidth
            actionDivider.isHidden = true
            groups.orientation = .vertical
            groups.alignment = splitTools || splitActions ? .centerX : .leading
            groups.spacing = 6
            if splitTools {
                toolDivider.isHidden = true
                toolRow.orientation = .vertical
                toolRow.alignment = .centerX
                toolRow.spacing = 6
            }
            if splitActions {
                trailingDivider.isHidden = true
                actionRow.orientation = .vertical
                actionRow.alignment = .centerX
                actionRow.spacing = 6
            } else {
                actionSpacer.isHidden = false
                actionRow.distribution = .fill
                stackedActionWidth.isActive = true
            }
        }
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
        let animatedViews: [NSView] = [self, chrome, toolRow, actionRow, palette, colorMenu]
            + (chrome.surfaceBackingView.map { [$0] } ?? [])
        for view in animatedViews {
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
        if let chromeLayer = chrome.layer, let fromBounds = presentation.chromeBounds {
            animateLayout(chromeLayer, keyPath: "bounds", from: fromBounds, to: chromeLayer.bounds, startTime: startTime)
        }
        if let backingLayer = chrome.surfaceBackingView?.layer, let fromBounds = presentation.backingBounds {
            animateLayout(backingLayer, keyPath: "bounds", from: fromBounds, to: backingLayer.bounds, startTime: startTime)
        }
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
        let chromeBounds = (chrome.layer?.presentation() ?? chrome.layer)?.bounds
        let backingBounds = (chrome.surfaceBackingView?.layer?.presentation() ?? chrome.surfaceBackingView?.layer)?.bounds
        return LayoutPresentation(
            position: visibleLayer.position,
            bounds: visibleLayer.bounds,
            chromeBounds: chromeBounds,
            backingBounds: backingBounds,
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
        let label = L10n.string(busy ? "screenshot.ocr.recognizing" : "screenshot.action.ocr", language: language)
        ocrButton.toolTip = label
        ocrButton.setAccessibilityLabel(label)
        ocrButton.image = NSImage(
            systemSymbolName: busy ? "hourglass" : "text.viewfinder",
            accessibilityDescription: label
        )?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
    }

    @discardableResult
    private func addActionIconButton(
        symbolName: String, key: String, action: Selector, tooltipSuffix: String = "", in stack: NSStackView? = nil
    ) -> NSButton {
        let tooltip = L10n.string(key, language: language) + tooltipSuffix
        let button = makeIconButton(symbolName: symbolName, tooltip: tooltip)
        button.target = self
        button.action = action
        (stack ?? editingActions).addArrangedSubview(button)
        return button
    }

    private func makeActionDoneButton(title: String, action: Selector) -> NSButton {
        let button = makeDoneButton(title: title)
        button.target = self
        button.action = action
        return button
    }

    func makeIconButton(symbolName: String, tooltip: String) -> NSButton {
        let button = ScreenshotHUDChrome.makeToolbarIconButton(symbol: symbolName, tooltip: tooltip)
        button.imagePosition = .imageOnly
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
            cornerRadius: SaumRadius.control,
            horizontalPadding: 11,
            fixedHeight: 26
        )
    }

    func makeSeparator() -> NSView {
        let sep = ScreenshotToolbarDivider(frame: .zero)
        sep.translatesAutoresizingMaskIntoConstraints = false
        ScreenshotHUDChrome.constrainSize(sep, width: 1, height: 16)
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

/// Keep the same stack footprint in both orientations, with softer ends near the glass rim.
@MainActor
private final class ScreenshotToolbarDivider: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let end = NSColor.white.withAlphaComponent(contrast ? 0.38 : 0.09)
        let middle = NSColor.white.withAlphaComponent(contrast ? 0.65 : 0.28)
        let gradient: NSGradient? = NSGradient(colors: [end, middle, end])
        gradient?.draw(in: bounds, angle: 90)
    }
}
