import AppKit
import SaumCore

@MainActor
final class ScreenshotOCRResultPanel: NSObject, NSWindowDelegate, NSTextViewDelegate {
    var onClose: (() -> Void)?
    private var panel: ScreenshotOCRPanel?
    private weak var textView: NSTextView?
    private var copyButton: NSButton?
    private var copyButtonImage: NSImage?
    private var copyFeedbackTask: Task<Void, Never>?
    private var openButton: NSButton?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var language: AppLanguage = .system

    @discardableResult
    func present(result: ScreenshotRecognitionResult, near anchor: NSRect, language: AppLanguage, forBenchmark: Bool = false) -> NSTextView {
        self.language = language
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor.insetBy(dx: -200, dy: -200)
        var size = NSSize(width: min(400, visible.width - 24), height: 0)
        let measuredTextHeight = (result.combinedText as NSString).boundingRect(
            with: NSSize(width: size.width - 36, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 13)]
        ).height
        size.height = min(min(300, visible.height - 24), max(136, ceil(measuredTextHeight) + 86))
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
        panel.onCopy = { [weak self] dismissAfter in self?.performCopy(dismissAfter: dismissAfter) }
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
        let closeTitle = L10n.string("clipboard.preview.close", language: language)
        let closeButton = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: closeTitle) ?? NSImage(),
            target: self, action: #selector(close)
        )
        closeButton.isBordered = false
        closeButton.contentTintColor = NSColor.white.withAlphaComponent(0.7)
        closeButton.toolTip = closeTitle
        closeButton.setAccessibilityLabel(closeTitle)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(closeButton)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let text = NSTextView(frame: CGRect(x: 0, y: 0, width: size.width - 32, height: size.height - 86))
        text.isEditable = true
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.textColor = .white
        text.insertionPointColor = .white
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 0, height: 4)
        text.textContainer?.lineFragmentPadding = 2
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
        let copyButton = ScreenshotPillButton(
            title: L10n.string("screenshot.ocr.copy_all", language: language),
            symbolName: "doc.on.doc.fill",
            backgroundColor: .controlAccentColor,
            cornerRadius: 6,
            fixedHeight: 26
        )
        copyButton.target = self
        copyButton.action = #selector(copyAndClose)
        self.copyButton = copyButton
        copyButtonImage = copyButton.image
        actions.addArrangedSubview(copyButton)
        let openButton = ScreenshotPillButton(
            title: L10n.string("screenshot.ocr.open_url", language: language),
            symbolName: "arrow.up.right.square",
            backgroundColor: NSColor.white.withAlphaComponent(0.14),
            cornerRadius: 6,
            fixedHeight: 26
        )
        openButton.target = self
        openButton.action = #selector(openURL)
        openButton.isHidden = result.firstURL == nil
        self.openButton = openButton
        actions.addArrangedSubview(openButton)
        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(separator)
        let contentInset: CGFloat = 16
        let separatorHeight = 1 / (NSScreen.main?.backingScaleFactor ?? 2)
        glass.addSubview(actions)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: glass.topAnchor, constant: 4),
            closeButton.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -6),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),
            scroll.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: contentInset),
            scroll.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -contentInset),
            scroll.topAnchor.constraint(equalTo: glass.topAnchor, constant: 28),
            scroll.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -4),
            separator.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 12),
            separator.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -12),
            separator.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -6),
            separator.heightAnchor.constraint(equalToConstant: separatorHeight),
            actions.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: contentInset),
            actions.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -10),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: glass.trailingAnchor, constant: -12)
        ])
        panel.contentView = glass
        self.panel = panel
        textView = text
        updateCopyButton()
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
        updateCopyButton()
        openButton?.isHidden = ScreenshotRecognitionResult(text: textView?.string ?? "", barcodes: []).firstURL == nil
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateCopyButton()
    }

    private func updateCopyButton() {
        guard let textView, let copyButton else { return }
        copyButton.isEnabled = !textView.string.isEmpty
        guard copyFeedbackTask == nil else { return }
        let key = textView.selectedRange().length > 0 ? "screenshot.ocr.copy_selected" : "screenshot.ocr.copy_all"
        let title = L10n.string(key, language: language)
        if copyButton.title != title {
            copyButton.title = title
            copyButton.toolTip = "\(title) (⌘↩)"
        }
        copyButton.image = copyButtonImage
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            close()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           NSEvent.modifierFlags.contains(.command), !NSEvent.modifierFlags.contains(.shift) {
            copyAndClose()
            return true
        }
        return false
    }

    @objc private func copyAndClose() { performCopy(dismissAfter: true) }

    private func performCopy(dismissAfter: Bool) {
        guard let textView, !textView.string.isEmpty else { return }
        let selection = textView.selectedRange()
        let content = selection.length > 0 ? (textView.string as NSString).substring(with: selection) : textView.string
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        if dismissAfter {
            close()
            return
        }
        copyFeedbackTask?.cancel()
        copyButton?.title = L10n.string("footer.copied", language: language)
        copyButton?.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        copyFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            self.copyFeedbackTask = nil
            self.updateCopyButton()
        }
    }

    @objc private func openURL() {
        guard let url = ScreenshotRecognitionResult(text: textView?.string ?? "", barcodes: []).firstURL else { return }
        NSWorkspace.shared.open(url)
        close()
    }

    @objc func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        textView?.delegate = nil
        panel?.contentView = nil
        panel?.delegate = nil
        panel = nil
        textView = nil
        copyButton = nil
        copyButtonImage = nil
        openButton = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor
private final class ScreenshotOCRPanel: NSPanel {
    var onCopy: ((Bool) -> Void)?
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
            onCopy?(true)
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            onCopy?(false)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}
