import AppKit
import CoreGraphics
import SaumCore
import UniformTypeIdentifiers

// MARK: - Floating Liquid-Glass Toolbar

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

    var toolButtons: [(ScreenshotToolKind, NSButton)] = []
    var colorButtons: [(ScreenshotColorPreset, ScreenshotSwatchButton)] = []
    var widthButtons: [(ScreenshotStrokeWidth, ScreenshotStrokeButton)] = []
    var undoButton: NSButton!
    var redoButton: NSButton!
    var ocrButton: NSButton!

    init(language: AppLanguage) {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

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
            (.eyedropper, "eyedropper", L10n.string("screenshot.tool.eyedropper", language: language))
        ]

        for (kind, symbol, tooltip) in toolSpecs {
            let btn = makeIconButton(symbolName: symbol, tooltip: tooltip)
            btn.target = self
            btn.action = #selector(handleToolTap(_:))
            btn.tag = toolButtons.count
            toolButtons.append((kind, btn))
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(makeSeparator())

        for preset in ScreenshotColorPreset.allCases {
            let swatch = ScreenshotSwatchButton(preset: preset)
            swatch.target = self
            swatch.action = #selector(handleColorTap(_:))
            swatch.tag = colorButtons.count
            colorButtons.append((preset, swatch))
            stack.addArrangedSubview(swatch)
        }

        stack.addArrangedSubview(makeSeparator())

        for widthPreset in ScreenshotStrokeWidth.allCases {
            let dotButton = ScreenshotStrokeButton(preset: widthPreset)
            dotButton.target = self
            dotButton.action = #selector(handleWidthTap(_:))
            dotButton.tag = widthButtons.count
            widthButtons.append((widthPreset, dotButton))
            stack.addArrangedSubview(dotButton)
        }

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

        let copyButton = makeIconButton(
            symbolName: "doc.on.doc",
            tooltip: L10n.string("screenshot.action.copy", language: language)
        )
        copyButton.target = self
        copyButton.action = #selector(handleCopy)
        stack.addArrangedSubview(copyButton)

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

        let cancelButton = makeIconButton(
            symbolName: "xmark",
            tooltip: L10n.string("screenshot.action.cancel", language: language)
        )
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        stack.addArrangedSubview(cancelButton)

        let doneButton = makeDoneButton(title: L10n.string("screenshot.action.stow", language: language))
        doneButton.target = self
        doneButton.action = #selector(handleDone)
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
            button.layer?.backgroundColor = active
                ? NSColor.white.withAlphaComponent(0.20).cgColor
                : NSColor.clear.cgColor
            button.contentTintColor = active ? .white : NSColor.white.withAlphaComponent(0.76)
        }
        for (preset, button) in colorButtons {
            button.isSelectedSwatch = (preset == selectedColor)
        }
        for (preset, button) in widthButtons {
            button.isSelectedWidth = (preset == selectedWidth)
        }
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
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryChange)
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        button.layer?.cornerRadius = 8
        button.layer?.cornerCurve = .continuous
        button.title = " \(title)"
        button.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.contentTintColor = .white
        button.attributedTitle = NSAttributedString(
            string: " \(title) ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 26),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 78)
        ])
        return button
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

    @objc func handleUndo() { onUndo?() }
    @objc func handleRedo() { onRedo?() }
    @objc func handleSave() { onSave?() }
    @objc func handleCopy() { onCopy?() }
    @objc func handleOCR() { onOCR?() }
    @objc func handleScrollCapture() { onScrollCapture?() }
    @objc func handleRecord() { onRecord?() }
    @objc func handleCancel() { onCancel?() }
    @objc func handleDone() { onDone?() }
}

// MARK: - Toolbar Custom Controls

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

    init(preset: ScreenshotColorPreset) {
        self.preset = preset
        super.init(frame: .zero)
        isBordered = false
        title = ""
        toolTip = preset.rawValue.capitalized
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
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
