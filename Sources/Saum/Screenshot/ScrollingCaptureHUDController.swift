import AppKit
import SaumCore
import UniformTypeIdentifiers

/// Manages the live scrolling long-screenshot session, outer border frame, floating HUD, and PNG export.
@MainActor
final class ScrollingCaptureHUDController {
    var onCompleteStow: ((_ pngData: Data, _ image: NSImage, _ sourceScreenRect: NSRect) -> Void)?
    var onFinished: (() -> Void)?

    var isActive: Bool { session?.isActive == true || hudPanel != nil }

    private var session: ScrollingCaptureSession?
    private let regionFrame = CaptureRegionFrameWindow()
    private var hudPanel: NSPanel?
    private var toastPanel: NSPanel?
    private var startTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    private var activeRegion: ScreenRecordingRegion?
    private var language: AppLanguage = .system
    private var latestProgress: ScrollingCaptureProgress?

    private var metricsLabel: NSTextField?
    private var hintLabel: NSTextField?
    private var autoScrollButton: NSButton?
    private var previewPanel: NSPanel?
    private var previewImageView: NSImageView?
    private var busyIndicator: NSProgressIndicator?
    private var isFinishing = false
    private var previewHidden = false

    func start(region: ScreenRecordingRegion, language: AppLanguage) {
        dismissToast()
        self.activeRegion = region
        self.language = language
        self.latestProgress = nil
        isFinishing = false

        let captureSession = ScrollingCaptureSession()
        captureSession.onProgress = { [weak self] progress in
            self?.latestProgress = progress
            self?.refreshHUD()
        }
        captureSession.onAutoScrollChanged = { [weak self] _ in
            self?.refreshHUD()
        }
        captureSession.onError = { [weak self] detail in
            guard let self else { return }
            let message = String(format: L10n.string("screenshot.scroll.failed", language: self.language), detail)
            self.tearDownLiveUI()
            self.showToast(message)
        }
        self.session = captureSession

        regionFrame.show(around: region.globalAppKitRect, accentColor: .controlAccentColor)
        presentHUD(for: region, session: captureSession)

        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await captureSession.start(region: region)
                guard !Task.isCancelled, captureSession.isActive else { return }
                self.refreshHUD()
            } catch {
                guard !Task.isCancelled else { return }
                let message = String(
                    format: L10n.string("screenshot.scroll.failed", language: self.language),
                    (error as? ScreenRecordingError)?.localizedMessage(language: self.language)
                        ?? error.localizedDescription
                )
                self.tearDownLiveUI()
                self.showToast(message)
            }
        }
    }

    func finishAndCopy() {
        guard let captureSession = session, let savedRegion = activeRegion else { return }
        guard captureSession.isActive else {
            cancel()
            return
        }
        session = nil
        setFinishing()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await captureSession.finish()
            self.tearDownLiveUI()
            if let result {
                self.writePNGToPasteboard(result.pngData)
                let message = String(
                    format: L10n.string("screenshot.scroll.copied", language: self.language),
                    result.pixelWidth,
                    result.pixelHeight
                )
                self.showToast(message)
                self.onCompleteStow?(result.pngData, result.image, savedRegion.globalAppKitRect)
            } else {
                self.onFinished?()
            }
        }
    }

    func finishAndSave() {
        guard let captureSession = session else { return }
        guard captureSession.isActive else {
            cancel()
            return
        }
        session = nil
        setFinishing()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await captureSession.finish()
            self.tearDownLiveUI()
            if let result {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.png]
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = ScreenRecordingConfiguration.defaultScrollingScreenshotFilename()
                NSApp.activate()
                if panel.runModal() == .OK, let destination = panel.url {
                    do {
                        try result.pngData.write(to: destination, options: .atomic)
                    } catch {
                        let alert = NSAlert()
                        alert.messageText = L10n.string("screenshot.scroll.save", language: self.language)
                        alert.informativeText = error.localizedDescription
                        alert.addButton(withTitle: L10n.string("common.ok", language: self.language))
                        alert.runModal()
                    }
                }
            }
            self.onFinished?()
        }
    }

    func cancel() {
        guard !isFinishing else { return }
        startTask?.cancel()
        startTask = nil
        let captureSession = session
        session = nil
        tearDownLiveUI()
        dismissToast()
        Task { @MainActor [self] in
            await captureSession?.cancel()
            self.onFinished?()
        }
    }

    private func presentHUD(for region: ScreenRecordingRegion, session: ScrollingCaptureSession) {
        let container = makeDarkHUDContainer()
        let rootStack = NSStackView()
        rootStack.orientation = .horizontal
        rootStack.alignment = .centerY
        rootStack.spacing = 10
        rootStack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(captureHUDDragGrip())

        let icon = NSImageView()
        icon.image = NSImage(
            systemSymbolName: "scroll",
            accessibilityDescription: L10n.string("screenshot.action.scroll_capture", language: language)
        )?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        icon.contentTintColor = .controlAccentColor
        rootStack.addArrangedSubview(icon)

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let metrics = NSTextField(labelWithString: L10n.string("screenshot.scroll.title", language: language))
        metrics.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        metrics.textColor = .white
        metricsLabel = metrics
        textStack.addArrangedSubview(metrics)

        let hint = NSTextField(labelWithString: L10n.string("screenshot.scroll.hint.manual", language: language))
        hint.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        hint.textColor = NSColor.white.withAlphaComponent(0.68)
        hintLabel = hint
        textStack.addArrangedSubview(hint)
        rootStack.addArrangedSubview(textStack)

        if session.canAutoScroll {
            let toggleBtn = makeIconButton(
                symbol: "pause.fill",
                tooltip: L10n.string("screenshot.scroll.auto_pause", language: language),
                action: #selector(handleToggleAutoScroll)
            )
            autoScrollButton = toggleBtn
            rootStack.addArrangedSubview(toggleBtn)
        } else {
            let unavailable = makeIconButton(
                symbol: "hand.draw",
                tooltip: L10n.string("screenshot.scroll.auto_unavailable", language: language),
                action: #selector(handleUnavailableAutoScroll)
            )
            unavailable.alphaValue = 0.42
            rootStack.addArrangedSubview(unavailable)
        }

        let saveBtn = makeIconButton(
            symbol: "square.and.arrow.down",
            tooltip: L10n.string("screenshot.scroll.save", language: language),
            action: #selector(handleSave)
        )
        rootStack.addArrangedSubview(saveBtn)

        let doneBtn = makeDoneButton(title: L10n.string("screenshot.scroll.done", language: language))
        rootStack.addArrangedSubview(doneBtn)

        let cancelBtn = makeIconButton(
            symbol: "xmark",
            tooltip: L10n.string("screenshot.scroll.cancel", language: language),
            action: #selector(handleCancel)
        )
        rootStack.addArrangedSubview(cancelBtn)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        busyIndicator = spinner
        rootStack.addArrangedSubview(spinner)
        let busyLabel = NSTextField(labelWithString: "")
        busyLabel.identifier = NSUserInterfaceItemIdentifier("scroll-busy-label")
        busyLabel.font = .systemFont(ofSize: 10, weight: .medium)
        busyLabel.textColor = NSColor.white.withAlphaComponent(0.7)
        busyLabel.isHidden = true
        rootStack.addArrangedSubview(busyLabel)
        rootStack.addArrangedSubview(makeIconButton(
            symbol: "rectangle.rightthird.inset.filled",
            tooltip: L10n.string("screenshot.scroll.preview_toggle", language: language),
            action: #selector(handleTogglePreview)
        ))

        container.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: container.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        container.layoutSubtreeIfNeeded()
        let panel = makeFloatingPanel(size: container.fittingSize, anchorRect: region.globalAppKitRect)
        panel.contentView = container
        panel.isMovableByWindowBackground = true
        panel.orderFrontRegardless()
        hudPanel = panel
        presentPreviewPanel(anchorRect: region.globalAppKitRect)
    }

    private func refreshHUD() {
        if let progress = latestProgress, progress.frameCount > 0 {
            let framesText = String(format: L10n.string("screenshot.scroll.frames", language: language), progress.frameCount)
            metricsLabel?.stringValue = "\(progress.pixelWidth)×\(progress.pixelHeight) · \(framesText)"
            if let preview = progress.previewImage {
                previewImageView?.image = NSImage(
                    cgImage: preview,
                    size: NSSize(width: preview.width, height: preview.height)
                )
            }
        }

        let hintKey: String
        if latestProgress?.reachedHeightLimit == true {
            hintKey = "screenshot.scroll.hint.limit"
        } else if latestProgress?.reachedBottom == true {
            hintKey = "screenshot.scroll.hint.bottom"
        } else if session?.isAutoScrolling == true {
            hintKey = "screenshot.scroll.hint.auto"
        } else {
            hintKey = "screenshot.scroll.hint.manual"
        }
        hintLabel?.stringValue = L10n.string(hintKey, language: language)
        if isFinishing, let hintLabel {
            hintLabel.stringValue = L10n.string("screenshot.scroll.stitching", language: language)
        }
        busyIndicator?.isHidden = !isFinishing
        if let label = hudPanel?.contentView?.subviews.compactMap({ $0 as? NSStackView })
            .flatMap(\.arrangedSubviews).compactMap({ $0 as? NSTextField })
            .first(where: { $0.identifier?.rawValue == "scroll-busy-label" }) {
            label.isHidden = !isFinishing
            if isFinishing {
                label.stringValue = L10n.string("screenshot.scroll.stitching", language: language)
            }
        }

        if let autoBtn = autoScrollButton {
            let autoOn = session?.isAutoScrolling == true
            let label = L10n.string(
                autoOn ? "screenshot.scroll.auto_pause" : "screenshot.scroll.auto_resume",
                language: language
            )
            let autoImg = NSImage(
                systemSymbolName: autoOn ? "pause.fill" : "play.fill",
                accessibilityDescription: label
            )?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            autoImg?.isTemplate = true
            autoBtn.image = autoImg
            autoBtn.toolTip = label
            autoBtn.setAccessibilityLabel(label)
        }

        if let panel = hudPanel, let container = panel.contentView {
            container.layoutSubtreeIfNeeded()
            let fitted = container.fittingSize
            if abs(panel.frame.width - fitted.width) > 4 {
                panel.setFrame(centeredCaptureHUDFrame(panel, fittingSize: fitted), display: true)
            }
        }
    }

    private func showToast(_ message: String) {
        dismissToast()
        let anchor = activeRegion?.globalAppKitRect ?? NSScreen.main?.visibleFrame ?? .zero
        let container = makeDarkHUDContainer()
        let label = NSTextField(labelWithString: message)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -9)
        ])
        container.layoutSubtreeIfNeeded()
        let panel = makeFloatingPanel(size: container.fittingSize, anchorRect: anchor)
        panel.contentView = container
        panel.orderFrontRegardless()
        toastPanel = panel

        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.dismissToast(notifyFinished: true)
        }
    }

    private func tearDownLiveUI() {
        latestProgress = nil
        regionFrame.close()
        hudPanel?.orderOut(nil)
        hudPanel?.close()
        hudPanel = nil
        previewPanel?.orderOut(nil)
        previewPanel?.close()
        previewPanel = nil
        previewImageView?.image = nil
        previewImageView = nil
        busyIndicator?.stopAnimation(nil)
        busyIndicator = nil
        metricsLabel = nil
        hintLabel = nil
        autoScrollButton = nil
    }

    private func dismissToast(notifyFinished: Bool = false) {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastPanel?.orderOut(nil)
        toastPanel?.close()
        toastPanel = nil
        if notifyFinished && !isActive {
            onFinished?()
        }
    }

    private func writePNGToPasteboard(_ pngData: Data) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
    }

    @objc private func handleToggleAutoScroll() { session?.toggleAutoScroll() }
    @objc private func handleSave() { finishAndSave() }
    @objc private func handleDone() { finishAndCopy() }
    @objc private func handleCancel() { cancel() }
    @objc private func handleUnavailableAutoScroll() {
        let alert = NSAlert()
        alert.messageText = L10n.string("screenshot.scroll.auto_unavailable", language: language)
        alert.informativeText = L10n.string("screenshot.scroll.hint.manual", language: language)
        alert.addButton(withTitle: L10n.string("screenshot.action.open_settings", language: language))
        alert.addButton(withTitle: L10n.string("common.cancel", language: language))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func handleTogglePreview() {
        previewHidden.toggle()
        if previewHidden { previewPanel?.orderOut(nil) }
        else { previewPanel?.orderFrontRegardless() }
    }

    private func setFinishing() {
        isFinishing = true
        previewPanel?.orderOut(nil)
        previewPanel?.close()
        previewPanel = nil
        previewImageView?.image = nil
        previewImageView = nil
        latestProgress = nil
        hudPanel?.contentView?.subviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
            .forEach {
                $0.isEnabled = false
                $0.alphaValue = 0.35
            }
        busyIndicator?.startAnimation(nil)
        refreshHUD()
    }

    private func presentPreviewPanel(anchorRect: NSRect) {
        let preview = NSImageView(frame: NSRect(x: 0, y: 0, width: 96, height: 180))
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 8
        preview.layer?.cornerCurve = .continuous
        preview.layer?.masksToBounds = true
        preview.layer?.borderWidth = 1
        let previewBorderAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.42 : 0.22
        preview.layer?.borderColor = NSColor.black.withAlphaComponent(previewBorderAlpha).cgColor
        let panel = makeFloatingPanel(size: NSSize(width: 104, height: 188), anchorRect: anchorRect)
        panel.ignoresMouseEvents = true
        panel.contentView = preview
        let visible = NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? anchorRect
        let x = min(max(visible.minX + 8, anchorRect.maxX + 10), visible.maxX - panel.frame.width - 8)
        let y = min(max(visible.minY + 8, anchorRect.maxY - panel.frame.height), visible.maxY - panel.frame.height - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        previewHidden = false
        panel.orderFrontRegardless()
        previewImageView = preview
        previewPanel = panel
    }

    private func makeDarkHUDContainer() -> NSVisualEffectView {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let view = NSVisualEffectView(frame: .zero)
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = reduceTransparency ? .inactive : .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = SaumRadius.card
        view.layer?.cornerCurve = .continuous
        if reduceTransparency {
            view.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        }
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.16).cgColor
        return view
    }

    private func makeFloatingPanel(size: NSSize, anchorRect: NSRect) -> NSPanel {
        let origin = makePanelOrigin(size: size, anchorRect: anchorRect)
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func makePanelOrigin(size: NSSize, anchorRect: NSRect) -> CGPoint {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(visible.minX + 12, anchorRect.midX - size.width * 0.5), visible.maxX - size.width - 12)
        let belowY = anchorRect.minY - size.height - 14
        let aboveY = anchorRect.maxY + 14
        let y: CGFloat
        if belowY >= visible.minY + 12 {
            y = belowY
        } else if aboveY + size.height <= visible.maxY - 12 {
            y = aboveY
        } else {
            y = visible.minY + 24
        }
        return CGPoint(x: x, y: y)
    }

    private func makeIconButton(symbol: String, tooltip: String, action: Selector) -> NSButton {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryChange)
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.target = self
        button.action = action
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.cornerCurve = .continuous
        button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = .white
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 24)
        ])
        return button
    }

    private func makeDoneButton(title: String) -> NSButton {
        let button = ScreenshotPillButton(
            title: title,
            symbolName: "checkmark",
            symbolPointSize: 11,
            symbolWeight: .bold,
            font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            backgroundColor: .controlAccentColor,
            cornerRadius: 6,
            horizontalPadding: 10,
            fixedHeight: 24,
            iconTitleSpacing: 5
        )
        button.target = self
        button.action = #selector(handleDone)
        return button
    }
}
