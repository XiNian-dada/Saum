import AppKit
import SaumCore
import VisionKit

/// Architecture: owns one movable reference panel and its temporary copy/zoom feedback tasks.
/// Troubleshooting: zoom anchors use global AppKit bottom-left screen points, not flipped image-view points.
@MainActor
final class ScreenshotPinWindowController: NSObject, NSWindowDelegate {
    var onClose: (() -> Void)?
    private var panel: ScreenshotReferencePanel?
    private var image: NSImage?
    private var liveText: ScreenshotLiveTextView?
    private var originalSize = NSSize.zero
    private var zoom: CGFloat = 1
    private var language: AppLanguage = .system
    private var copyButton: NSButton?
    private var copyButtonImage: NSImage?
    private var feedbackView: ScreenshotPinFeedbackView?
    private var feedbackTask: Task<Void, Never>?
    private var copyFeedbackTask: Task<Void, Never>?

    func present(
        image: NSImage,
        at rect: NSRect,
        language: AppLanguage,
        benchmarkWindowHost: BenchWindowHost? = nil
    ) {
        self.image = image
        self.language = language
        zoom = 1
        let minimumSide: CGFloat = 64
        let sourceSize = NSSize(width: max(1, rect.width), height: max(1, rect.height))
        let scale = max(1, minimumSide / min(sourceSize.width, sourceSize.height))
        originalSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let pinRect = NSRect(
            x: rect.midX - originalSize.width * 0.5, y: rect.midY - originalSize.height * 0.5,
            width: originalSize.width, height: originalSize.height
        )
        let panel = ScreenshotReferencePanel(contentRect: pinRect, styleMask: [.borderless], backing: .buffered, defer: false)
        if benchmarkWindowHost?.mode == .background {
            panel.styleMask = [.borderless, .nonactivatingPanel]
            panel.ignoresMouseEvents = true
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
            panel.collectionBehavior = [.stationary, .ignoresCycle]
        } else {
            ScreenshotHUDChrome.configureWindow(
                panel,
                level: .floating,
                collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary],
                movableByWindowBackground: true
            )
        }
        panel.delegate = self
        panel.onCopy = { [weak self] in
            guard let self else { return }
            guard let liveText = self.liveText, liveText.ownsCopyShortcut else {
                self.copyImage()
                return
            }
            let text = liveText.selectedText
            guard !text.isEmpty else {
                self.showFeedback(L10n.string("screenshot.ocr.copy_selected", language: self.language), symbol: "text.cursor")
                return
            }
            let copied = ScreenshotHUDChrome.writeTextToPasteboard(text)
            self.showFeedback(
                L10n.string(copied ? "footer.copied" : "clipboard.preview.copy_failed", language: self.language),
                symbol: copied ? "checkmark" : "exclamationmark.triangle"
            )
        }
        panel.onDismiss = { [weak self] in self?.close() }
        panel.onScroll = { [weak self] event in self?.scroll(event) }
        panel.onZoom = { [weak self] delta in self?.changeZoom(by: delta) }
        panel.onMagnify = { [weak self] delta in
            self?.changeZoom(by: delta, anchorScreenPoint: NSEvent.mouseLocation, discrete: false)
        }
        panel.onResetZoom = { [weak self] in self?.setZoom(1) }
        panel.onSave = { [weak self] in self?.saveImage() }
        let view = ScreenshotPinnedImageView(frame: CGRect(origin: .zero, size: originalSize))
        view.image = image
        view.onCopy = { [weak self] in self?.copyImage() }
        view.onSave = { [weak self] in self?.saveImage() }
        view.onClose = { [weak self] in self?.close() }
        view.onResetZoom = panel.onResetZoom
        view.copyTitle = L10n.string("screenshot.pin.copy", language: language)
        view.saveTitle = L10n.string("screenshot.action.save", language: language)
        view.closeTitle = L10n.string("screenshot.pin.close", language: language)
        view.imageScaling = .scaleAxesIndependently
        ScreenshotHUDChrome.styleLayer(
            view,
            cornerRadius: SaumRadius.insetRow,
            borderColor: .white.withAlphaComponent(0.6),
            borderWidth: 1 / (panel.screen?.backingScaleFactor ?? 2),
            masksToBounds: true
        )
        let controlSize: CGFloat = 24
        let controlInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
        let controls = ScreenshotHUDChrome.makeStack(
            spacing: 2, edgeInsets: controlInsets
        )
        ScreenshotHUDChrome.styleLayer(
            controls,
            cornerRadius: (controlSize + controlInsets.top + controlInsets.bottom) * 0.5,
            backgroundColor: .black.withAlphaComponent(0.82)
        )
        let specs = [
            ("doc.on.doc.fill", "screenshot.pin.copy", #selector(copyImage)),
            ("drop.halffull", "screenshot.pin.opacity_reset", #selector(resetOpacity)),
            ("xmark", "screenshot.pin.close", #selector(close))
        ]
        for (symbol, key, action) in specs {
            let title = L10n.string(key, language: language)
            let (button, image) = ScreenshotHUDChrome.makePlainSymbolButton(
                symbol: symbol,
                title: title,
                target: self,
                action: action,
                size: controlSize
            )
            controls.addArrangedSubview(button)
            if action == #selector(copyImage) {
                copyButton = button
                copyButtonImage = image
            }
        }
        view.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controls.topAnchor.constraint(equalTo: view.topAnchor, constant: 6)
        ])
        controls.alphaValue = 0
        controls.isHidden = true
        view.controls = controls
        let feedback = ScreenshotPinFeedbackView()
        let feedbackHeight: CGFloat = 28
        ScreenshotHUDChrome.styleLayer(
            feedback,
            cornerRadius: feedbackHeight * 0.5,
            backgroundColor: .black.withAlphaComponent(0.82)
        )
        feedback.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(feedback)
        NSLayoutConstraint.activate([
            feedback.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            feedback.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            feedback.heightAnchor.constraint(equalToConstant: feedbackHeight),
            feedback.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -12)
        ])
        feedback.alphaValue = 0
        feedbackView = feedback
        panel.contentView = view
        self.panel = panel
        if let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let text = ScreenshotLiveTextView(imageView: view)
            liveText = text
            view.liveText = text
            text.setMenuDelegate(view)
            text.start(image: raster)
        }
        if let benchmarkWindowHost {
            let placement: BenchWindowHost.Placement = benchmarkWindowHost.mode == .background
                ? .background(anchorWindowNumber: nil) : .interactive
            benchmarkWindowHost.present(panel, placement: placement)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func copyImage() {
        guard let image else { return }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let pngData = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            return
        }
        guard ScreenshotHUDChrome.writeDataToPasteboard(pngData, type: .png) else {
            showFeedback(L10n.string("clipboard.preview.copy_failed", language: language), symbol: "exclamationmark.triangle")
            return
        }
        copyFeedbackTask?.cancel()
        copyButton?.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        showFeedback(L10n.string("footer.copied", language: language), symbol: "checkmark")
        copyFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled, let self else { return }
            self.copyButton?.image = self.copyButtonImage
            self.copyFeedbackTask = nil
        }
    }

    @objc private func resetOpacity() {
        panel?.alphaValue = 1
        showFeedback("100%")
    }

    private func changeZoom(by delta: CGFloat, anchorScreenPoint: CGPoint? = nil, discrete: Bool = true) {
        var value = zoom + delta
        if discrete, (0.985...1.015).contains(value) || (zoom < 1 && value > 1) || (zoom > 1 && value < 1) {
            value = 1
        }
        setZoom(value, anchorScreenPoint: anchorScreenPoint)
    }

    private func setZoom(_ value: CGFloat, anchorScreenPoint: CGPoint? = nil) {
        let minimumZoom = 64 / max(1, min(originalSize.width, originalSize.height))
        zoom = min(3, max(minimumZoom, value))
        guard let panel else { return }
        let frame = panel.frame
        let anchor = anchorScreenPoint.flatMap { frame.contains($0) ? $0 : nil } ?? CGPoint(x: frame.midX, y: frame.midY)
        let u = (anchor.x - frame.minX) / max(1, frame.width)
        let v = (anchor.y - frame.minY) / max(1, frame.height)
        let size = NSSize(width: originalSize.width * zoom, height: originalSize.height * zoom)
        panel.setFrame(NSRect(x: anchor.x - size.width * u, y: anchor.y - size.height * v,
                              width: size.width, height: size.height), display: true)
        showFeedback("\(Int((zoom * 100).rounded()))%")
    }

    private func showFeedback(_ text: String, symbol: String? = nil) {
        feedbackTask?.cancel()
        guard let feedbackView else { return }
        feedbackView.layer?.removeAllAnimations()
        feedbackView.configure(text: text, symbol: symbol)
        feedbackView.alphaValue = 1
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
                self.feedbackView?.animator().alphaValue = 0
            }, completionHandler: nil)
            self.feedbackTask = nil
        }
    }

    @objc private func saveImage() {
        guard let image, let data = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = ScreenshotOverlayWindowController.defaultScreenshotFilename(language: language)
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }
        do {
            try pngData.write(to: url, options: .atomic)
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.string("screenshot.action.save", language: language)
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L10n.string("common.ok", language: language))
            alert.runModal()
        }
    }

    private func scroll(_ event: NSEvent) {
        guard let panel else { return }
        let delta = event.scrollingDeltaY
        guard delta != 0, event.hasPreciseScrollingDeltas || abs(delta) >= 0.01 else { return }
        let step: CGFloat = delta > 0 ? 1 : -1
        if event.modifierFlags.contains(.option) {
            let adjustment = event.hasPreciseScrollingDeltas ? delta * 0.005 : step * 0.08
            panel.alphaValue = min(1, max(0.3, panel.alphaValue + adjustment))
            showFeedback("\(Int((panel.alphaValue * 100).rounded()))%")
        } else {
            let adjustment = event.hasPreciseScrollingDeltas ? delta * 0.005 : step * 0.10
            changeZoom(by: adjustment, anchorScreenPoint: NSEvent.mouseLocation, discrete: !event.hasPreciseScrollingDeltas)
        }
    }

    @objc func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        liveText?.stop()
        liveText = nil
        feedbackTask?.cancel()
        copyFeedbackTask?.cancel()
        feedbackTask = nil
        copyFeedbackTask = nil
        feedbackView = nil
        copyButton = nil
        copyButtonImage = nil
        panel?.contentView = nil
        panel?.delegate = nil
        panel = nil
        image = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor
final class ScreenshotReferencePanel: NSPanel {
    var onCopy: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    var onZoom: ((CGFloat) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?
    var onResetZoom: (() -> Void)?
    var onSave: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = modifiers.contains(.command) && !modifiers.contains(.control)
        if command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "+", "=":
                onZoom?(0.1)
                return true
            case "-":
                onZoom?(-0.1)
                return true
            case "0":
                onResetZoom?()
                return true
            case "w":
                onDismiss?()
                return true
            case "s":
                onSave?()
                return true
            default: break
            }
        }
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            onCopy?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDismiss?() } else { super.keyDown(with: event) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let view = contentView as? ScreenshotPinnedImageView {
            let point = view.convert(event.locationInWindow, from: nil)
            let hitsControls = view.controls.map { !$0.isHidden && $0.frame.contains(point) } ?? false
            if !hitsControls, view.liveText?.hitTest(point) == nil {
                view.liveText?.clearSelection()
                if event.clickCount == 2 {
                    onDismiss?()
                    return
                }
            }
        }
        if event.type == .magnify {
            magnify(with: event)
            return
        }
        if event.type == .scrollWheel {
            onScroll?(event)
            return
        }
        super.sendEvent(event)
    }

    override func magnify(with event: NSEvent) { (onMagnify ?? onZoom)?(event.magnification) }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}

@MainActor
private final class ScreenshotPinFeedbackView: NSView {
    let iconView: NSImageView = {
        let view = NSImageView()
        view.contentTintColor = .systemGreen
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    let label = ScreenshotHUDChrome.makeLabel(
        "", font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium), alignment: .center
    )
    private let stack = ScreenshotHUDChrome.makeStack(spacing: 5)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingTail
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
    }

    func configure(text: String, symbol: String? = nil) {
        label.stringValue = text
        if let symbol {
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class ScreenshotPinnedImageView: NSImageView, ImageAnalysisOverlayViewDelegate {
    weak var controls: NSView?
    weak var liveText: ScreenshotLiveTextView?
    var onResetZoom: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?
    var copyTitle = ""
    var saveTitle = ""
    var closeTitle = ""
    private var hoverTracking: NSTrackingArea?
    private var isHovering = false

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) { setControlsVisible(true) }
    override func mouseExited(with event: NSEvent) { setControlsVisible(false) }

    private func setControlsVisible(_ visible: Bool) {
        isHovering = visible
        guard let controls else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            controls.alphaValue = visible ? 1 : 0
            controls.isHidden = !visible
            return
        }
        if visible {
            controls.isHidden = false
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            controls.animator().alphaValue = visible ? 1 : 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isHovering else { return }
                self.controls?.isHidden = true
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: copyTitle, action: #selector(copyImage), keyEquivalent: "")
        menu.addItem(withTitle: saveTitle, action: #selector(saveImage), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        appendPinActions(to: menu)
        return menu
    }

    func overlayView(
        _ overlayView: ImageAnalysisOverlayView, updatedMenuFor menu: NSMenu, for event: NSEvent, at point: CGPoint
    ) -> NSMenu {
        // Leave VisionKit's selection, Copy and data detector targets intact.
        appendPinActions(to: menu)
        return menu
    }

    private func appendPinActions(to menu: NSMenu) {
        guard !menu.items.contains(where: { $0.target === self && $0.action == #selector(closePin) }) else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let reset = menu.addItem(withTitle: 1.0.formatted(.percent), action: #selector(resetZoom), keyEquivalent: "0")
        reset.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        reset.target = self
        menu.addItem(withTitle: closeTitle, action: #selector(closePin), keyEquivalent: "").target = self
    }

    @objc private func resetZoom() { onResetZoom?() }

    @objc private func copyImage() { onCopy?() }
    @objc private func saveImage() { onSave?() }
    @objc private func closePin() { onClose?() }
}
