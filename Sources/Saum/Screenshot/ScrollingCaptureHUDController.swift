import AppKit
import SaumCore
import UniformTypeIdentifiers

/// Manages the live scrolling long-screenshot session, outer border frame, floating HUD, and PNG export.
/// Architecture: keeps capture callbacks, preview panel, and progress controls scoped to one session.
/// Troubleshooting: finish disables every HUD action before the session drains and stitches its final frames.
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
    private var hudButtons: [NSButton] = []
    private var previewPanel: NSPanel?
    private var previewImageView: NSImageView?
    private var busyIndicator: NSProgressIndicator?
    private var busyLabel: NSTextField?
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
        let container = ScreenshotHUDChrome.makeDarkHUDContainer()
        let rootStack = ScreenshotHUDChrome.makeStack(spacing: 10)
        rootStack.addArrangedSubview(captureHUDDragGrip())

        let icon = NSImageView()
        icon.image = NSImage(
            systemSymbolName: "scroll",
            accessibilityDescription: L10n.string("screenshot.action.scroll_capture", language: language)
        )?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        icon.contentTintColor = .controlAccentColor
        rootStack.addArrangedSubview(icon)

        let textStack = ScreenshotHUDChrome.makeStack(
            orientation: .vertical, alignment: .leading, spacing: 1
        )

        let metrics = ScreenshotHUDChrome.makeLabel(
            L10n.string("screenshot.scroll.title", language: language),
            font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        )
        metricsLabel = metrics
        textStack.addArrangedSubview(metrics)

        let hint = ScreenshotHUDChrome.makeLabel(
            L10n.string("screenshot.scroll.hint.manual", language: language),
            font: .systemFont(ofSize: 11, weight: .regular),
            color: .white.withAlphaComponent(0.68)
        )
        hintLabel = hint
        textStack.addArrangedSubview(hint)
        rootStack.addArrangedSubview(textStack)

        if session.canAutoScroll {
            let toggleBtn = ScreenshotHUDChrome.addIconButton(
                to: rootStack, symbol: "pause.fill", titleKey: "screenshot.scroll.auto_pause",
                language: language, target: self, action: #selector(handleToggleAutoScroll)
            )
            autoScrollButton = toggleBtn
        } else {
            let unavailable = ScreenshotHUDChrome.addIconButton(
                to: rootStack, symbol: "hand.draw", titleKey: "screenshot.scroll.auto_unavailable",
                language: language, target: self, action: #selector(handleUnavailableAutoScroll)
            )
            unavailable.alphaValue = 0.42
        }

        ScreenshotHUDChrome.addIconButton(
            to: rootStack, symbol: "square.and.arrow.down", titleKey: "screenshot.scroll.save",
            language: language, target: self, action: #selector(handleSave)
        )

        let doneBtn = ScreenshotHUDChrome.makeDoneButton(
            title: L10n.string("screenshot.scroll.done", language: language),
            target: self,
            action: #selector(handleDone)
        )
        rootStack.addArrangedSubview(doneBtn)

        ScreenshotHUDChrome.addIconButton(
            to: rootStack, symbol: "xmark", titleKey: "screenshot.scroll.cancel",
            language: language, target: self, action: #selector(handleCancel)
        )
        let spinner = ScreenshotHUDChrome.makeSpinner()
        busyIndicator = spinner
        rootStack.addArrangedSubview(spinner)
        let busyLabel = ScreenshotHUDChrome.makeLabel(
            "", font: .systemFont(ofSize: 10, weight: .medium), color: .white.withAlphaComponent(0.7)
        )
        self.busyLabel = busyLabel
        busyLabel.identifier = NSUserInterfaceItemIdentifier("scroll-busy-label")
        busyLabel.isHidden = true
        rootStack.addArrangedSubview(busyLabel)
        ScreenshotHUDChrome.addIconButton(
            to: rootStack, symbol: "rectangle.rightthird.inset.filled",
            titleKey: "screenshot.scroll.preview_toggle", language: language,
            target: self, action: #selector(handleTogglePreview)
        )
        hudButtons = rootStack.arrangedSubviews.compactMap { $0 as? NSButton }

        container.contentContainer.addSubview(rootStack)
        ScreenshotHUDChrome.pinToEdges(
            rootStack,
            of: container.contentContainer,
            insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        )

        let panel = ScreenshotHUDChrome.presentFloatingPanel(
            containing: container,
            anchorRect: region.globalAppKitRect,
            movableByWindowBackground: true
        )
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
        busyLabel?.isHidden = !isFinishing
        if isFinishing {
            busyLabel?.stringValue = L10n.string("screenshot.scroll.stitching", language: language)
        }

        if let autoBtn = autoScrollButton {
            let autoOn = session?.isAutoScrolling == true
            let label = L10n.string(
                autoOn ? "screenshot.scroll.auto_pause" : "screenshot.scroll.auto_resume",
                language: language
            )
            ScreenshotHUDChrome.updateIconButton(
                autoBtn, symbol: autoOn ? "pause.fill" : "play.fill", tooltip: label
            )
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
        let toast = ScreenshotHUDChrome.presentToast(
            message: message,
            font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            anchorRect: anchor,
            duration: .seconds(3)
        ) { [weak self] in
            self?.dismissToast(notifyFinished: true)
        }
        toastPanel = toast.panel
        toastDismissTask = toast.dismissalTask
    }

    private func tearDownLiveUI() {
        latestProgress = nil
        regionFrame.close()
        ScreenshotHUDChrome.closePanel(hudPanel)
        hudPanel = nil
        ScreenshotHUDChrome.closePanel(previewPanel)
        previewPanel = nil
        previewImageView?.image = nil
        previewImageView = nil
        busyIndicator?.stopAnimation(nil)
        busyIndicator = nil
        busyLabel = nil
        metricsLabel = nil
        hintLabel = nil
        autoScrollButton = nil
        hudButtons.removeAll()
    }

    private func dismissToast(notifyFinished: Bool = false) {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        ScreenshotHUDChrome.closePanel(toastPanel)
        toastPanel = nil
        if notifyFinished && !isActive {
            onFinished?()
        }
    }

    private func writePNGToPasteboard(_ pngData: Data) {
        ScreenshotHUDChrome.writeToPasteboard(pngData, type: .png)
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
        ScreenshotHUDChrome.closePanel(previewPanel)
        previewPanel = nil
        previewImageView?.image = nil
        previewImageView = nil
        latestProgress = nil
        hudButtons.forEach {
            $0.isEnabled = false
            $0.alphaValue = 0.35
        }
        busyIndicator?.startAnimation(nil)
        refreshHUD()
    }

    private func presentPreviewPanel(anchorRect: NSRect) {
        let preview = NSImageView(frame: NSRect(x: 0, y: 0, width: 96, height: 180))
        preview.imageScaling = .scaleProportionallyUpOrDown
        let previewBorderAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.42 : 0.22
        ScreenshotHUDChrome.styleLayer(
            preview,
            cornerRadius: SaumRadius.row,
            borderColor: .black.withAlphaComponent(previewBorderAlpha),
            borderWidth: 1,
            masksToBounds: true
        )
        let panel = ScreenshotHUDChrome.makeFloatingPanel(size: NSSize(width: 104, height: 188), anchorRect: anchorRect)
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

}
