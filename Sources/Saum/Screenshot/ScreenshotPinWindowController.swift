import AppKit
import SaumCore

@MainActor
final class ScreenshotPinWindowController: NSObject, NSWindowDelegate {
    var onClose: (() -> Void)?
    private var panel: ScreenshotReferencePanel?
    private var image: NSImage?
    private var originalSize = NSSize.zero
    private var zoom: CGFloat = 1

    func present(image: NSImage, at rect: NSRect, language: AppLanguage) {
        self.image = image
        originalSize = rect.size
        let panel = ScreenshotReferencePanel(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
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
        let view = ScreenshotPinnedImageView(frame: CGRect(origin: .zero, size: rect.size))
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        view.layer?.cornerRadius = 3
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1 / (panel.screen?.backingScaleFactor ?? 2)
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
        let controls = NSStackView()
        controls.orientation = .horizontal
        controls.spacing = 2
        controls.wantsLayer = true
        controls.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        controls.layer?.cornerRadius = 12
        controls.edgeInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
        let specs = [
            ("doc.on.doc", "screenshot.pin.copy", #selector(copyImage)),
            ("circle.lefthalf.filled", "screenshot.pin.opacity_reset", #selector(resetOpacity)),
            ("xmark", "screenshot.pin.close", #selector(close))
        ]
        for (symbol, key, action) in specs {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(), target: self, action: action)
            button.isBordered = false
            button.contentTintColor = .white
            button.toolTip = L10n.string(key, language: language)
            button.setAccessibilityLabel(L10n.string(key, language: language))
            controls.addArrangedSubview(button)
        }
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controls.topAnchor.constraint(equalTo: view.topAnchor, constant: 6)
        ])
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

    private func scroll(_ event: NSEvent) {
        guard let panel else { return }
        let delta = event.scrollingDeltaY
        if event.modifierFlags.contains(.option) {
            panel.alphaValue = min(1, max(0.3, panel.alphaValue + delta * 0.005))
        } else {
            zoom = min(3, max(0.25, zoom * exp(delta * 0.005)))
            let size = NSSize(width: originalSize.width * zoom, height: originalSize.height * zoom)
            let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
            panel.setFrame(NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), display: true)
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
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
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
            onDismiss?()
            return
        }
        if event.type == .scrollWheel {
            onScroll?(event)
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
private final class ScreenshotPinnedImageView: NSImageView {
    weak var controls: NSView?
    private var hoverTracking: NSTrackingArea?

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

    override func mouseEntered(with event: NSEvent) { controls?.isHidden = false }
    override func mouseExited(with event: NSEvent) { controls?.isHidden = true }
}
