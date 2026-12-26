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
    private var pendingCopy: ScrollingCaptureResult?

    private var metricsLabel: NSTextField?
    private var hintLabel: NSTextField?
    private var captureIcon: NSImageView?
    private var autoScrollButton: NSButton?
    private var hudButtons: [NSButton] = []
    private var previewPanel: NSPanel?
    private var previewImageView: NSImageView?
    private var busyIndicator: NSProgressIndicator?
    private var isFinishing = false

    func start(region: ScreenRecordingRegion, language: AppLanguage) {
        dismissToast()
        self.activeRegion = region
        self.language = language
        self.latestProgress = nil
        isFinishing = false

        let captureSession = ScrollingCaptureSession()
        captureSession.onProgress = { [weak self] progress in
            guard let self, !self.isFinishing else { return }
            if let previous = self.latestProgress, progress.previewImage == nil,
               previous.frameCount == progress.frameCount, previous.pixelWidth == progress.pixelWidth,
               previous.pixelHeight == progress.pixelHeight, previous.reachedBottom == progress.reachedBottom,
               previous.reachedHeightLimit == progress.reachedHeightLimit,
               previous.stopHintKey == progress.stopHintKey { return }
            self.latestProgress = progress
            self.refreshHUD()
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
        finish(copy: true)
    }

    func finishAndSave() {
        finish(copy: false)
    }

    private func finish(copy: Bool) {
        guard !isFinishing, let region = activeRegion else { return }
        if let pendingCopy {
            deliver(pendingCopy, copy: copy, region: region)
            return
        }
        guard let captureSession = session else { return }
        guard captureSession.isActive else {
            cancel()
            return
        }
        session = nil
        setFinishing()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isFinishing = false }
            do {
                let result = try await captureSession.finish()
                self.deliver(result, copy: copy, region: region)
            } catch {
                let detail = (error as? ScrollingCaptureOutputError).map {
                    L10n.string($0.localizationKey, language: self.language)
                } ?? error.localizedDescription
                self.tearDownLiveUI()
                self.showToast(L10n.format("screenshot.scroll.failed", language: self.language, detail))
            }
        }
    }

    private func deliver(_ result: ScrollingCaptureResult, copy: Bool, region: ScreenRecordingRegion) {
        if copy {
            guard ScreenshotHUDChrome.writeDataToPasteboard(result.pngData, type: .png) else {
                pendingCopy = result
                regionFrame.close()
                busyIndicator?.stopAnimation(nil)
                busyIndicator?.isHidden = true
                captureIcon?.isHidden = false
                for button in hudButtons {
                    let retryActions = [#selector(handleDone), #selector(handleSave), #selector(handleCancel)]
                    button.isEnabled = button.action.map(retryActions.contains) ?? false
                    button.alphaValue = button.isEnabled ? 1 : 0.35
                    if button.action == #selector(handleDone) {
                        button.title = L10n.string("screenshot.action.copy", language: language)
                    }
                }
                refreshHUD()
                return
            }
            tearDownLiveUI()
            showToast(L10n.format("screenshot.scroll.copied", language: language, result.pixelWidth, result.pixelHeight))
            onCompleteStow?(result.pngData, result.image, region.globalAppKitRect)
            return
        }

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
                alert.messageText = L10n.string("screenshot.scroll.save", language: language)
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: L10n.string("common.ok", language: language))
                alert.runModal()
                if pendingCopy != nil { return }
            }
        } else if pendingCopy != nil {
            return
        }
        tearDownLiveUI()
        onFinished?()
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
        let container = ScreenshotHUDChrome.makeCapsuleHUDContainer()
        let rootStack = ScreenshotHUDChrome.makeStack(spacing: 8)
        let controlHeight: CGFloat = 30
        rootStack.addArrangedSubview(captureHUDDragGrip())

        let icon = NSImageView()
        icon.image = NSImage(
            systemSymbolName: "scroll",
            accessibilityDescription: L10n.string("screenshot.action.scroll_capture", language: language)
        )?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        icon.contentTintColor = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .white : .controlAccentColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        ScreenshotHUDChrome.constrainSize(icon, width: 16, height: 16)
        captureIcon = icon
        rootStack.addArrangedSubview(icon)
        let spinner = ScreenshotHUDChrome.makeSpinner()
        busyIndicator = spinner
        rootStack.addArrangedSubview(spinner)

        let textStack = ScreenshotHUDChrome.makeStack(
            orientation: .vertical, alignment: .leading, spacing: 1
        )

        let metrics = ScreenshotHUDChrome.makeLabel(
            L10n.string("screenshot.scroll.title", language: language),
            font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        )
        metricsLabel = metrics
        textStack.addArrangedSubview(metrics)

        let hintFont = NSFont.systemFont(ofSize: 11)
        let hint = ScreenshotHUDChrome.makeLabel(
            L10n.string("screenshot.scroll.hint.manual", language: language),
            font: hintFont,
            color: .white.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0.78)
        )
        hintLabel = hint
        textStack.addArrangedSubview(hint)
        // Keep the controls under the pointer when auto-scroll pauses or reaches the bottom.
        let hintKeys = ["screenshot.scroll.hint.manual", "screenshot.scroll.hint.auto", "screenshot.scroll.hint.bottom",
                        "screenshot.scroll.hint.limit", "screenshot.scroll.stitching"]
        let hintWidth = hintKeys.map { key in
            (L10n.string(key, language: language) as NSString).size(withAttributes: [.font: hintFont]).width
        }.max() ?? 0
        textStack.widthAnchor.constraint(greaterThanOrEqualToConstant: ceil(hintWidth) + 4).isActive = true
        rootStack.addArrangedSubview(textStack)
        rootStack.setCustomSpacing(12, after: textStack)

        if session.canAutoScroll {
            let toggleBtn = ScreenshotHUDChrome.addCircularIconButton(
                to: rootStack, symbol: "pause.fill", titleKey: "screenshot.scroll.auto_pause",
                language: language, diameter: controlHeight, target: self, action: #selector(handleToggleAutoScroll)
            )
            autoScrollButton = toggleBtn
        } else {
            let unavailable = ScreenshotHUDChrome.addCircularIconButton(
                to: rootStack, symbol: "hand.draw", titleKey: "screenshot.scroll.auto_unavailable",
                language: language, diameter: controlHeight, target: self, action: #selector(handleUnavailableAutoScroll)
            )
            unavailable.setAccessibilityHelp(L10n.string("screenshot.scroll.hint.manual", language: language))
        }

        ScreenshotHUDChrome.addCircularIconButton(
            to: rootStack, symbol: "square.and.arrow.down", titleKey: "screenshot.scroll.save",
            language: language, diameter: controlHeight, target: self, action: #selector(handleSave)
        )

        let doneBtn = ScreenshotHUDChrome.makeDoneButton(
            title: L10n.string("screenshot.scroll.done", language: language),
            target: self,
            action: #selector(handleDone),
            cornerRadius: controlHeight * 0.5,
            fixedHeight: controlHeight,
            horizontalPadding: 12
        )
        rootStack.addArrangedSubview(doneBtn)

        ScreenshotHUDChrome.addCircularIconButton(
            to: rootStack, symbol: "xmark", titleKey: "screenshot.scroll.cancel",
            language: language, diameter: controlHeight, target: self, action: #selector(handleCancel)
        )
        let previewToggle = ScreenshotHUDChrome.addCircularIconButton(
            to: rootStack, symbol: "rectangle.rightthird.inset.filled",
            titleKey: "screenshot.scroll.preview_toggle", language: language, diameter: controlHeight,
            target: self, action: #selector(handleTogglePreview(_:))
        )
        previewToggle.setButtonType(.pushOnPushOff)
        previewToggle.state = .on
        hudButtons = rootStack.arrangedSubviews.compactMap { $0 as? NSButton }

        container.contentContainer.addSubview(rootStack)
        ScreenshotHUDChrome.pinToEdges(
            rootStack,
            of: container.contentContainer,
            insets: NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 8)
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
        var needsResize = false
        if let progress = latestProgress, progress.frameCount > 0 {
            let framesText = String(format: L10n.string("screenshot.scroll.frames", language: language), progress.frameCount)
            let dimensions = "\(progress.pixelWidth)×\(progress.pixelHeight)"
            let metrics = "\(dimensions) · \(framesText)"
            if let label = metricsLabel, label.stringValue != metrics {
                needsResize = label.stringValue.count != metrics.count
                let text = NSMutableAttributedString(string: metrics, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: NSColor.white
                ])
                text.addAttributes([
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.white.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0.82)
                ], range: NSRange(location: 0, length: dimensions.utf16.count))
                label.attributedStringValue = text
            }
            if let preview = progress.previewImage {
                previewImageView?.image = NSImage(
                    cgImage: preview,
                    size: NSSize(width: preview.width, height: preview.height)
                )
            }
        }

        let hintKey: String
        if pendingCopy != nil {
            hintKey = "clipboard.preview.copy_failed"
        } else if isFinishing {
            hintKey = "screenshot.scroll.stitching"
        } else if let stopHint = latestProgress?.stopHintKey {
            hintKey = stopHint
        } else if latestProgress?.reachedHeightLimit == true {
            hintKey = "screenshot.scroll.hint.limit"
        } else if latestProgress?.reachedBottom == true {
            hintKey = "screenshot.scroll.hint.bottom"
        } else if session?.isAutoScrolling == true {
            hintKey = "screenshot.scroll.hint.auto"
        } else {
            hintKey = "screenshot.scroll.hint.manual"
        }
        let hint = L10n.string(hintKey, language: language)
        if hintLabel?.stringValue != hint {
            hintLabel?.stringValue = hint
            needsResize = true
        }

        if !isFinishing, let autoBtn = autoScrollButton {
            autoBtn.isEnabled = pendingCopy == nil && latestProgress?.reachedHeightLimit != true
            autoBtn.alphaValue = autoBtn.isEnabled ? 1 : 0.35
            let autoOn = session?.isAutoScrolling == true
            let label = L10n.string(
                autoOn ? "screenshot.scroll.auto_pause" : "screenshot.scroll.auto_resume",
                language: language
            )
            if autoBtn.toolTip != label {
                ScreenshotHUDChrome.updateIconButton(
                    autoBtn, symbol: autoOn ? "pause.fill" : "play.fill", tooltip: label
                )
            }
        }

        if needsResize, let panel = hudPanel, let container = panel.contentView {
            container.layoutSubtreeIfNeeded()
            let size = container.fittingSize
            let fitted = NSSize(width: ceil(size.width), height: ceil(size.height))
            if panel.frame.width < fitted.width || panel.frame.width - fitted.width > 4 {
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
        pendingCopy = nil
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
        captureIcon = nil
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
    @objc private func handleTogglePreview(_ sender: NSButton) {
        if sender.state == .on { previewPanel?.orderFrontRegardless() }
        else { previewPanel?.orderOut(nil) }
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
        captureIcon?.isHidden = true
        busyIndicator?.isHidden = false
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
        panel.orderFrontRegardless()
        previewImageView = preview
        previewPanel = panel
    }

}
