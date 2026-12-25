import AppKit
import SaumCore

@MainActor
final class ScreenshotOCRResultPanel: NSObject, NSWindowDelegate, NSTextViewDelegate {
    var onClose: (() -> Void)?
    private var panel: ScreenshotOCRPanel?
    private weak var textView: NSTextView?
    private var countLabel: NSTextField?
    private var copyButton: ScreenshotPillButton?
    private var copyFeedbackTask: Task<Void, Never>?
    private var openButton: ScreenshotPillButton?
    private var availableOpenWidth: CGFloat = 0
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var language: AppLanguage = .system

    @discardableResult
    func present(result: ScreenshotRecognitionResult, near anchor: NSRect, language: AppLanguage, forBenchmark: Bool = false) -> NSTextView {
        self.language = language
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor.insetBy(dx: -200, dy: -200)
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let contentInset: CGFloat = 14
        let textHeightAllowance: CGFloat = 100
        let textFont = NSFont.systemFont(ofSize: 13)
        let scrollerWidth = NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        var size = NSSize(width: min(400, visible.width - 24), height: 0)
        let measuredTextHeight = (result.combinedText as NSString).boundingRect(
            with: NSSize(width: size.width - 2 * contentInset - scrollerWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: textFont]
        ).height
        size.height = min(min(300, visible.height - 24), max(154, ceil(measuredTextHeight) + textHeightAllowance))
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

        let surface = ScreenshotHUDChrome.makeDarkHUDContainer(cornerRadius: SaumRadius.card, borderOpacity: 0.16)
        surface.frame = NSRect(origin: .zero, size: size)
        let content = surface.contentContainer

        let header = ScreenshotHUDChrome.makeStack(alignment: .firstBaseline, spacing: 8)
        let titleLabel = ScreenshotHUDChrome.makeLabel(
            L10n.string("screenshot.ocr.result", language: language),
            font: .systemFont(ofSize: 13, weight: .semibold)
        )
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let countLabel = ScreenshotHUDChrome.makeLabel(
            "",
            font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            color: .white.withAlphaComponent(highContrast ? 1 : 0.78)
        )
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.countLabel = countLabel
        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(countLabel)
        content.addSubview(header)

        let closeTitle = L10n.string("clipboard.preview.close", language: language)
        let closeButton = ScreenshotHUDChrome.makeCircularIconButton(
            symbol: "xmark",
            tooltip: closeTitle,
            diameter: 24,
            target: self,
            action: #selector(close)
        )
        closeButton.contentTintColor = .white.withAlphaComponent(highContrast ? 1 : 0.84)
        content.addSubview(closeButton)

        // Place the inset surface behind the scroll view so the glyphs stay on the header and button axis.
        let well = NSView()
        well.translatesAutoresizingMaskIntoConstraints = false
        let hairline = 1 / (screen?.backingScaleFactor ?? 2)
        ScreenshotHUDChrome.styleLayer(
            well,
            cornerRadius: SaumRadius.tile,
            backgroundColor: .black.withAlphaComponent(highContrast ? 0.26 : 0.15),
            borderColor: .white.withAlphaComponent(highContrast ? 0.46 : 0.13),
            borderWidth: highContrast ? SaumStroke.increased : hairline
        )
        content.addSubview(well)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.focusRingType = .none
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let text = NSTextView(frame: CGRect(x: 0, y: 0, width: size.width - 2 * contentInset, height: max(48, size.height - textHeightAllowance)))
        text.isEditable = true
        text.isSelectable = true
        text.isRichText = false
        text.focusRingType = .none
        text.drawsBackground = false
        text.textColor = .white
        text.insertionPointColor = .white
        text.font = textFont
        text.textContainerInset = NSSize(width: 0, height: 4)
        text.textContainer?.lineFragmentPadding = 0
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.string = result.combinedText
        text.delegate = self
        text.setAccessibilityLabel(L10n.string("screenshot.ocr.result", language: language))
        scroll.documentView = text
        content.addSubview(scroll)

        let actions = ScreenshotHUDChrome.makeStack(spacing: 8)
        let actionHeight: CGFloat = 28
        let copyButton = ScreenshotPillButton(
            title: L10n.string("screenshot.ocr.copy_all", language: language),
            symbolName: "doc.on.doc.fill",
            backgroundColor: .controlAccentColor,
            cornerRadius: actionHeight / 2,
            horizontalPadding: 12,
            fixedHeight: actionHeight
        )
        copyButton.target = self
        copyButton.action = #selector(copyAndClose)
        self.copyButton = copyButton
        actions.addArrangedSubview(copyButton)

        let openButton = ScreenshotPillButton(
            title: L10n.string("screenshot.ocr.open_url", language: language),
            symbolName: "arrow.up.right.square",
            backgroundColor: NSColor.white.withAlphaComponent(highContrast ? 0.20 : 0.10),
            cornerRadius: actionHeight / 2,
            horizontalPadding: 12,
            fixedHeight: actionHeight
        )
        openButton.target = self
        openButton.action = #selector(openURL)
        self.openButton = openButton
        actions.addArrangedSubview(openButton)

        // Keep the URL action under the pointer across selection and copy feedback changes.
        let copyStates = [
            ("screenshot.ocr.copy_all", "doc.on.doc.fill"), ("screenshot.ocr.copy_selected", "doc.on.doc.fill"),
            ("footer.copied", "checkmark"), ("clipboard.preview.copy_failed", "exclamationmark.triangle")
        ]
        let copyWidths = copyStates.map { key, symbol in
            copyButton.width(forTitle: L10n.string(key, language: language), symbol: symbol)
        }
        let copyWidth = copyWidths.max() ?? copyButton.intrinsicContentSize.width
        copyButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        copyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: copyWidth).isActive = true
        availableOpenWidth = size.width - 2 * contentInset - actions.spacing - copyWidth
        if openButton.intrinsicContentSize.width > availableOpenWidth {
            actions.orientation = .vertical
            actions.alignment = .leading
            availableOpenWidth = size.width - 2 * contentInset
        }
        let controlInset: CGFloat = 8
        content.addSubview(actions)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: contentInset),
            header.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            header.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),
            closeButton.topAnchor.constraint(equalTo: content.topAnchor, constant: controlInset),
            closeButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -controlInset),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: contentInset),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -contentInset),
            scroll.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -12),
            well.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: -8),
            well.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 8),
            well.topAnchor.constraint(equalTo: scroll.topAnchor, constant: -2),
            well.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 2),
            actions.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: contentInset),
            actions.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -contentInset)
        ])
        panel.contentView = surface
        self.panel = panel
        textView = text
        updateCharCount()
        updateCopyButton()
        updateOpenButton(for: result.firstURL)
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
        updateCharCount()
        updateCopyButton()
        let firstURL = ScreenshotRecognitionResult(text: textView?.string ?? "", barcodes: []).firstURL
        updateOpenButton(for: firstURL)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateCopyButton()
    }

    private func updateCharCount() {
        let count = textView?.string.count ?? 0
        countLabel?.stringValue = L10n.format("screenshot.ocr.char_count_fmt", language: language, count)
    }

    private func updateOpenButton(for url: URL?) {
        guard let openButton else { return }
        guard let url else {
            openButton.isHidden = true
            return
        }
        var title = L10n.string("screenshot.ocr.open_url", language: language)
        if let host = url.host, !host.isEmpty {
            let hostTitle = L10n.format("screenshot.ocr.open_host_fmt", language: language, host)
            if openButton.width(forTitle: hostTitle) <= availableOpenWidth { title = hostTitle }
        }
        if openButton.title != title { openButton.title = title }
        openButton.toolTip = url.absoluteString
        openButton.setAccessibilityHelp(url.absoluteString)
        openButton.isHidden = false
    }

    private func updateCopyButton() {
        guard let textView, let copyButton else { return }
        let enabled = !textView.string.isEmpty
        if copyButton.isEnabled != enabled {
            copyButton.isEnabled = enabled
            copyButton.alphaValue = enabled ? 1 : 0.45
        }
        guard copyFeedbackTask == nil else { return }
        let key = textView.selectedRange().length > 0 ? "screenshot.ocr.copy_selected" : "screenshot.ocr.copy_all"
        let title = L10n.string(key, language: language)
        if copyButton.title != title { copyButton.title = title }
        copyButton.toolTip = "\(title) (⌘↩)"
        copyButton.setSymbol("doc.on.doc.fill")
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
        let copied = ScreenshotHUDChrome.writeTextToPasteboard(content)
        if dismissAfter && copied {
            close()
            return
        }
        copyFeedbackTask?.cancel()
        copyButton?.title = L10n.string(copied ? "footer.copied" : "clipboard.preview.copy_failed", language: language)
        copyButton?.setSymbol(copied ? "checkmark" : "exclamationmark.triangle")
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
        countLabel = nil
        copyButton = nil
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
