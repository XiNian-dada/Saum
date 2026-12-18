import AppKit
import SaumCore

@MainActor
final class ScreenshotPinWindowController: NSObject, NSWindowDelegate {
    var onClose: (() -> Void)?
    private var panel: ScreenshotReferencePanel?
    private var image: NSImage?
    private var originalSize = NSSize.zero
    private var zoom: CGFloat = 1
    private var language: AppLanguage = .system

    func present(image: NSImage, at rect: NSRect, language: AppLanguage) {
        self.image = image
        self.language = language
        let minimumSide: CGFloat = 64
        let sourceSize = NSSize(width: max(1, rect.width), height: max(1, rect.height))
        let scale = max(1, minimumSide / min(sourceSize.width, sourceSize.height))
        originalSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let pinRect = NSRect(
            x: rect.midX - originalSize.width * 0.5, y: rect.midY - originalSize.height * 0.5,
            width: originalSize.width, height: originalSize.height
        )
        let panel = ScreenshotReferencePanel(contentRect: pinRect, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.onCopy = { [weak self] in self?.copyImage() }
        panel.onDismiss = { [weak self] in self?.close() }
        panel.onScroll = { [weak self] event in self?.scroll(event) }
        panel.onZoom = { [weak self] delta in self?.changeZoom(by: delta) }
        panel.onResetZoom = { [weak self] in self?.setZoom(1) }
        panel.onSave = { [weak self] in self?.saveImage() }
        let view = ScreenshotPinnedImageView(frame: CGRect(origin: .zero, size: originalSize))
        view.image = image
        view.onCopy = { [weak self] in self?.copyImage() }
        view.onSave = { [weak self] in self?.saveImage() }
        view.onClose = { [weak self] in self?.close() }
        view.copyTitle = L10n.string("screenshot.pin.copy", language: language)
        view.saveTitle = L10n.string("screenshot.action.save", language: language)
        view.closeTitle = L10n.string("screenshot.pin.close", language: language)
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1 / (panel.screen?.backingScaleFactor ?? 2)
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
        let controls = NSStackView()
        controls.orientation = .horizontal
        controls.spacing = 2
        controls.wantsLayer = true
        controls.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        controls.layer?.cornerRadius = 15
        controls.layer?.cornerCurve = .continuous
        controls.edgeInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
        let specs = [
            ("doc.on.doc.fill", "screenshot.pin.copy", #selector(copyImage)),
            ("drop.halffull", "screenshot.pin.opacity_reset", #selector(resetOpacity)),
            ("xmark", "screenshot.pin.close", #selector(close))
        ]
        for (symbol, key, action) in specs {
            let title = L10n.string(key, language: language)
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            image?.isTemplate = true
            let button = NSButton(image: image ?? NSImage(), target: self, action: action)
            button.isBordered = false
            button.contentTintColor = .white
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 24),
                button.heightAnchor.constraint(equalToConstant: 24)
            ])
            controls.addArrangedSubview(button)
        }
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controls.topAnchor.constraint(equalTo: view.topAnchor, constant: 6)
        ])
        controls.alphaValue = 0
        controls.isHidden = true
        view.controls = controls
        panel.contentView = view
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func copyImage() {
        guard let image else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    @objc private func resetOpacity() { panel?.alphaValue = 1 }

    private func changeZoom(by delta: CGFloat) {
        setZoom(zoom + delta)
    }

    private func setZoom(_ value: CGFloat) {
        let minimumZoom = 64 / max(1, min(originalSize.width, originalSize.height))
        zoom = min(3, max(minimumZoom, value))
        guard let panel else { return }
        let size = NSSize(width: originalSize.width * zoom, height: originalSize.height * zoom)
        panel.setFrame(NSRect(x: panel.frame.midX - size.width / 2, y: panel.frame.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
    }

    @objc private func saveImage() {
        guard let image, let data = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = ScreenshotOverlayWindowController.defaultScreenshotFilename()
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
        if event.modifierFlags.contains(.option) {
            panel.alphaValue = min(1, max(0.3, panel.alphaValue + delta * 0.005))
        } else {
            changeZoom(by: delta * 0.005)
        }
    }

    @objc func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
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
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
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
        if event.type == .leftMouseDown, event.clickCount == 2 {
            if let pinnedView = contentView as? ScreenshotPinnedImageView,
               let controls = pinnedView.controls,
               !controls.isHidden {
                let pointInContent = pinnedView.convert(event.locationInWindow, from: nil)
                if controls.frame.contains(pointInContent) {
                    super.sendEvent(event)
                    return
                }
            }
            onDismiss?()
            return
        }
        if event.type == .scrollWheel {
            onScroll?(event)
            return
        }
        super.sendEvent(event)
    }

    override func magnify(with event: NSEvent) { onZoom?(event.magnification) }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}

@MainActor
private final class ScreenshotPinnedImageView: NSImageView {
    weak var controls: NSView?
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
        menu.addItem(.separator())
        menu.addItem(withTitle: closeTitle, action: #selector(closePin), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        return menu
    }

    @objc private func copyImage() { onCopy?() }
    @objc private func saveImage() { onSave?() }
    @objc private func closePin() { onClose?() }
}
