import AppKit
import SaumCore

@MainActor
final class ScreenshotOCRResultPanel: NSObject, NSWindowDelegate, NSTextViewDelegate {
    var onClose: (() -> Void)?
    private var panel: ScreenshotOCRPanel?
    private weak var textView: NSTextView?
    private var openButton: NSButton?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var language: AppLanguage = .system

    @discardableResult
    func present(result: ScreenshotRecognitionResult, near anchor: NSRect, language: AppLanguage, forBenchmark: Bool = false) -> NSTextView {
        self.language = language
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor.insetBy(dx: -200, dy: -200)
        let size = NSSize(width: min(400, visible.width - 24), height: min(280, visible.height - 24))
        let origin = CGPoint(
            x: min(max(visible.minX + 12, anchor.midX - size.width / 2), visible.maxX - size.width - 12),
            y: min(max(visible.minY + 12, anchor.minY - size.height - 12), visible.maxY - size.height - 12)
        )
        let panel = ScreenshotOCRPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.onDismiss = { [weak self] in self?.close() }
        panel.onCopy = { [weak self] in self?.performCopySelected(dismissAfter: false) }
        panel.onCopyAll = { [weak self] in self?.copyAll() }
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        glass.material = .hudWindow
        glass.state = reduceTransparency ? .inactive : .active
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.wantsLayer = true
        glass.layer?.cornerRadius = SaumRadius.card
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        if reduceTransparency {
            glass.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        }
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.16).cgColor
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let text = NSTextView(frame: CGRect(x: 0, y: 0, width: size.width - 32, height: size.height - 70))
        text.isEditable = true
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.textColor = .white
        text.insertionPointColor = .white
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 0, height: 8)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.string = result.combinedText
        text.delegate = self
        text.setAccessibilityLabel(L10n.string("screenshot.ocr.result", language: language))
        scroll.documentView = text
        glass.addSubview(scroll)
        let actions = NSStackView()
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false
        for (key, symbol, prominent, action) in [
            ("screenshot.ocr.copy_selected", "selection.pin.in.out", false, #selector(copySelected)),
            ("screenshot.ocr.copy_all", "doc.on.doc.fill", true, #selector(copyAll)),
            ("screenshot.ocr.open_url", "arrow.up.right.square", false, #selector(openURL))
        ] {
            let button = ScreenshotPillButton(
                title: L10n.string(key, language: language),
                symbolName: symbol,
                backgroundColor: prominent ? .controlAccentColor : NSColor.white.withAlphaComponent(0.14),
                cornerRadius: 6,
                fixedHeight: 26
            )
            button.target = self
            button.action = action
            if key == "screenshot.ocr.open_url" {
                openButton = button
                button.isHidden = result.firstURL == nil
            }
            actions.addArrangedSubview(button)
        }
        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(separator)
        let contentInset: CGFloat = 16
        let separatorHeight = 1 / (NSScreen.main?.backingScaleFactor ?? 2)
        glass.addSubview(actions)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: contentInset),
            scroll.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -contentInset),
            scroll.topAnchor.constraint(equalTo: glass.topAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -8),
            separator.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 12),
            separator.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -12),
            separator.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -8),
            separator.heightAnchor.constraint(equalToConstant: separatorHeight),
            actions.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: contentInset),
            actions.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -14),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: glass.trailingAnchor, constant: -12)
        ])
        panel.contentView = glass
        self.panel = panel
        textView = text
        if forBenchmark {
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
            panel.makeFirstResponder(text)
            return text
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.window !== self?.panel { self?.close() }
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(text)
        return text
    }

    func textDidChange(_ notification: Notification) {
        openButton?.isHidden = ScreenshotRecognitionResult(text: textView?.string ?? "", barcodes: []).firstURL == nil
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            close()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           NSEvent.modifierFlags.contains(.command), !NSEvent.modifierFlags.contains(.shift) {
            copyAll()
            return true
        }
        return false
    }

    @objc private func copySelected() { performCopySelected(dismissAfter: true) }

    private func performCopySelected(dismissAfter: Bool) {
        guard let textView else { return }
        let selection = textView.selectedRange()
        let content = selection.length > 0 ? (textView.string as NSString).substring(with: selection) : textView.string
        copy(content)
        if dismissAfter { close() }
    }

    @objc private func copyAll() {
        copy(textView?.string ?? "")
        close()
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func openURL() {
        guard let url = ScreenshotRecognitionResult(text: textView?.string ?? "", barcodes: []).firstURL else { return }
        NSWorkspace.shared.open(url)
    }

    func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        textView?.delegate = nil
        panel?.contentView = nil
        panel?.delegate = nil
        panel = nil
        textView = nil
        openButton = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor
private final class ScreenshotOCRPanel: NSPanel {
    var onCopy: (() -> Void)?
    var onCopyAll: (() -> Void)?
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            onDismiss?()
            return true
        }
        if [36, 76].contains(event.keyCode), event.modifierFlags.contains(.command),
           !event.modifierFlags.contains(.shift) {
            onCopyAll?()
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            onCopy?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}
