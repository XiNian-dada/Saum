import AppKit
import os
import SaumCore
import UniformTypeIdentifiers

/// Reusable click-through translucent border drawn strictly outside a live capture region.
/// Architecture: the frame uses global AppKit points and never participates in input delivery.
/// Troubleshooting: keep hit testing disabled or the capture target can lose pointer events.
@MainActor
final class CaptureRegionFrameWindow {
    private var window: NSWindow?

    func show(around globalAppKitRect: NSRect, accentColor: NSColor) {
        close()
        let borderThickness: CGFloat = 2
        let padding: CGFloat = 3
        let outerRect = globalAppKitRect.insetBy(dx: -(borderThickness + padding), dy: -(borderThickness + padding))
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(globalAppKitRect) }) ?? NSScreen.main

        let frameWindow = NSWindow(
            contentRect: outerRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        ScreenshotHUDChrome.configureWindow(
            frameWindow,
            level: .floating,
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient],
            hasShadow: false,
            ignoresMouseEvents: true
        )
        frameWindow.setFrame(outerRect, display: true)

        let borderView = CaptureRegionBorderView(
            frame: NSRect(origin: .zero, size: outerRect.size),
            borderThickness: borderThickness,
            accentColor: accentColor
        )
        frameWindow.contentView = borderView
        frameWindow.orderFrontRegardless()
        window = frameWindow
    }

    func close() {
        ScreenshotHUDChrome.closePanel(window)
        window = nil
    }
}

@MainActor
private final class CaptureRegionBorderView: NSView {
    private let borderThickness: CGFloat
    private let accentColor: NSColor

    init(frame: NSRect, borderThickness: CGFloat, accentColor: NSColor) {
        self.borderThickness = borderThickness
        self.accentColor = accentColor
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        preconditionFailure("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset = borderThickness * 0.5 + 0.5
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        path.lineWidth = borderThickness
        accentColor.withAlphaComponent(0.92).setStroke()
        path.stroke()
    }
}

/// Manages the live region recording session, click-through frame, compact floating HUD, and completion toast.
/// Architecture: coordinates one ScreenCaptureKit session with transient UI that follows the selected region.
/// Troubleshooting: tear down timers, panels, countdown monitors, and generation-bound export tasks together.
@MainActor
final class ScreenRecordingHUDController {
    var onRecordingSaved: ((URL) -> Void)?
    var onStowRecording: ((URL) -> Void)?
    var onFinished: (() -> Void)?
    var onSystemAudioPreferenceChanged: ((Bool) -> Void)?
    var isActive: Bool {
        hudPanel != nil || session.status == .recording || session.status == .paused || session.status == .finalizing
    }

    private let session = ScreenRecordingSession()
    private let regionFrame = CaptureRegionFrameWindow()
    private var hudPanel: NSPanel?
    private var toastPanel: NSPanel?
    private var startTask: Task<Void, Never>?
    private var isFinishing = false
    private var isConfirmingDiscard = false
    private var toastDismissTask: Task<Void, Never>?
    private var gifExportTask: Task<Void, Never>?
    private var gifExportGeneration: UInt64 = 0
    private var toastAnchorRect: NSRect = .zero
    private var copyRetry: (durationText: String, isGIF: Bool, gifWasTrimmed: Bool)?
    private var timer: DispatchSourceTimer?

    private var activeRegion: ScreenRecordingRegion?
    private var language: AppLanguage = .system
    private var capturesSystemAudio = UserPreferences.load().screenRecordingCapturesSystemAudio
    private var isBenchmarkMode: Bool {
        Bundle.main.bundleIdentifier == "com.leeinx.saum.benchmark"
            || ProcessInfo.processInfo.arguments.contains { $0 == "--benchmark" || $0.hasPrefix("--ui-bench") || $0 == "--gpu-bench" }
    }
    private var elapsedSeconds: TimeInterval = 0
    private var lastTickDate: Date?

    private var statusIndicator: RecordingStatusIndicator?
    private var timerLabel: NSTextField?
    private var audioButton: NSButton?
    private var pauseButton: NSButton?
    private let countdown = ScreenRecordingCountdown()
    private var controls: [NSButton] = []
    private var savingLabel: NSTextField?

    func start(
        region: ScreenRecordingRegion,
        language: AppLanguage,
        capturesSystemAudio: Bool = UserPreferences.load().screenRecordingCapturesSystemAudio
    ) {
        dismissToast()
        self.activeRegion = region
        self.language = language
        self.capturesSystemAudio = capturesSystemAudio
        self.elapsedSeconds = 0
        self.lastTickDate = Date()

        session.onStatusChange = { [weak self] status in
            self?.refreshHUDState(status)
        }
        session.onError = { [weak self] error in
            guard let self else { return }
            let detail = error.localizedMessage(language: self.language)
            let message = String(format: L10n.string("screenshot.recording.failed", language: self.language), detail)
            self.tearDownLiveUI()
            self.showErrorToast(message)
        }

        regionFrame.show(around: region.globalAppKitRect, accentColor: .systemRed)
        presentHUD(for: region)

        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard await self.countdown.run(in: region.globalAppKitRect, language: language) else {
                    if !Task.isCancelled { self.cancelRecording() }
                    return
                }
                guard !Task.isCancelled else { return }
                try await self.session.start(
                    region: region,
                    configuration: ScreenRecordingConfiguration(capturesSystemAudio: self.capturesSystemAudio)
                )
                guard !Task.isCancelled, self.session.status == .recording else { return }
                self.refreshAudioButton()
                self.startElapsedTimer()
            } catch {
                guard !Task.isCancelled else { return }
                let message = String(
                    format: L10n.string("screenshot.recording.failed", language: self.language),
                    (error as? ScreenRecordingError)?.localizedMessage(language: self.language)
                        ?? error.localizedDescription
                )
                self.tearDownLiveUI()
                self.showErrorToast(message)
            }
        }
    }

    func presentMotionBenchmark(region: ScreenRecordingRegion, language: AppLanguage) -> NSWindow? {
        self.language = language
        presentHUD(for: region)
        for control in controls {
            control.target = nil
            control.action = nil
        }
        return hudPanel
    }

    func updateMotionBenchmark(status: ScreenRecordingStatus, elapsedSeconds: TimeInterval, audioMuted: Bool) {
        timerLabel?.stringValue = ScreenRecordingConfiguration.formatElapsed(elapsedSeconds)
        refreshHUDState(status)
        if status != .finalizing { refreshAudioButton(available: true, active: !audioMuted) }
    }

    func closeMotionBenchmark() {
        tearDownLiveUI()
    }

    func stopRecording() {
        guard !isFinishing, !isConfirmingDiscard else { return }
        if session.status == .idle {
            cancelRecording()
            return
        }
        guard session.status.hasUnsavedRecording else { return }
        // Reserve the action before scheduling the task. The hotkey and HUD can fire in the same turn.
        isFinishing = true
        stopElapsedTimer()
        let savedRegion = activeRegion
        let savedDuration = ScreenRecordingConfiguration.formatElapsed(elapsedSeconds)

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isFinishing = false }
            do {
                let url = try await self.session.stop()
                self.tearDownLiveUI()
                let copied = self.writeFileURLToPasteboard(url)
                self.onRecordingSaved?(url)
                if let savedRegion {
                    self.showCompletionToast(
                        url: url,
                        durationText: savedDuration,
                        anchorRect: savedRegion.globalAppKitRect,
                        clipboardCopied: copied
                    )
                } else {
                    self.onFinished?()
                }
            } catch {
                let message = String(
                    format: L10n.string("screenshot.recording.failed", language: self.language),
                    (error as? ScreenRecordingError)?.localizedMessage(language: self.language)
                        ?? error.localizedDescription
                )
                self.tearDownLiveUI()
                self.showErrorToast(message)
            }
        }
    }

    func cancelRecording() {
        guard !isFinishing, session.status != .finalizing else { return }
        isFinishing = true
        let pendingStart = startTask
        pendingStart?.cancel()
        startTask = nil
        stopElapsedTimer()
        tearDownLiveUI()
        dismissToast()
        Task { @MainActor [self] in
            await self.session.cancel()
            await pendingStart?.value
            self.isFinishing = false
            self.onFinished?()
        }
    }

    @MainActor
    func discardRecordingForTermination() async {
        let pendingStart = startTask
        pendingStart?.cancel()
        startTask = nil
        tearDownLiveUI()
        dismissToast()
        // ScreenCaptureKit's stop callback can outlive the quit deadline.
        let (completion, signal) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        Task { @MainActor [session] in
            await session.cancel()
            await pendingStart?.value
            signal.yield(true)
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            signal.yield(false)
        }
        var events = completion.makeAsyncIterator()
        if await events.next() == false {
            Logger(subsystem: "com.leeinx.saum", category: "screen-recording")
                .error("Recording cleanup timed out during termination")
        }
        timeout.cancel()
        signal.finish()
        isFinishing = false
    }

    func canTerminate() -> Bool {
        guard !isFinishing, !isConfirmingDiscard, session.status != .finalizing else { return false }
        return !session.status.hasUnsavedRecording || confirmDiscard(quitting: true)
    }

    private func confirmDiscard(quitting: Bool) -> Bool {
        guard !isConfirmingDiscard else { return false }
        isConfirmingDiscard = true
        defer { isConfirmingDiscard = false }
        let alert = NSAlert()
        alert.messageText = L10n.string("screenshot.recording.discard.title", language: language)
        alert.informativeText = L10n.string("screenshot.recording.discard.detail", language: language)
        alert.addButton(withTitle: L10n.string("screenshot.recording.keep", language: language))
        let key = quitting ? "screenshot.recording.discard.quit" : "screenshot.recording.discard"
        alert.addButton(withTitle: L10n.string(key, language: language)).hasDestructiveAction = true
        alert.window.level = .statusBar
        let response = alert.runModal()
        return response == .alertSecondButtonReturn && session.status.hasUnsavedRecording
    }

    private func presentHUD(for region: ScreenRecordingRegion) {
        let container = ScreenshotHUDChrome.makeCapsuleHUDContainer()
        let stack = ScreenshotHUDChrome.makeStack(spacing: 8)
        let cancelBtn = ScreenshotHUDChrome.addCircularIconButton(
            to: stack, symbol: "xmark", titleKey: "screenshot.recording.cancel",
            language: language, diameter: 28, target: self, action: #selector(handleCancel)
        )
        stack.addArrangedSubview(captureHUDDragGrip())

        let indicator = RecordingStatusIndicator(diameter: 16)
        statusIndicator = indicator
        stack.addArrangedSubview(indicator)
        stack.setCustomSpacing(4, after: indicator)

        let savingText = ScreenshotHUDChrome.makeLabel(
            L10n.string("screenshot.recording.saving", language: language),
            font: .systemFont(ofSize: 12, weight: .medium)
        )
        savingText.isHidden = true
        savingLabel = savingText
        stack.addArrangedSubview(savingText)

        let timerText = ScreenshotHUDChrome.makeLabel(
            "00:00",
            font: .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        )
        timerLabel = timerText
        stack.addArrangedSubview(timerText)

        let pixelSize = region.evenPixelSize
        let resLabel = ScreenshotHUDChrome.makeLabel(
            "\(Int(pixelSize.width))×\(Int(pixelSize.height))",
            font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            color: .white.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0.78)
        )
        stack.addArrangedSubview(resLabel)
        stack.setCustomSpacing(12, after: resLabel)

        let audioBtn = ScreenshotHUDChrome.addCircularIconButton(
            to: stack,
            symbol: capturesSystemAudio ? "speaker.wave.2" : "speaker.slash",
            titleKey: capturesSystemAudio ? "screenshot.recording.audio_on" : "screenshot.recording.audio_off",
            language: language,
            diameter: 28,
            target: self,
            action: #selector(handleToggleAudio)
        )
        audioButton = audioBtn

        let pauseBtn = ScreenshotHUDChrome.addCircularIconButton(
            to: stack, symbol: "pause.fill", titleKey: "screenshot.recording.pause",
            language: language, diameter: 28, target: self, action: #selector(handleTogglePause)
        )
        pauseButton = pauseBtn

        let stopHeight: CGFloat = 28
        let stopBtn = ScreenshotHUDChrome.makeStopButton(
            title: L10n.string("screenshot.recording.stop", language: language),
            target: self,
            action: #selector(handleStop),
            cornerRadius: stopHeight * 0.5,
            fixedHeight: stopHeight,
            horizontalPadding: 12
        )
        stack.addArrangedSubview(stopBtn)

        controls = [cancelBtn, audioBtn, pauseBtn, stopBtn]
        for button in [pauseBtn, stopBtn] {
            button.isEnabled = false
            button.alphaValue = 0.45
        }
        let content = container.contentContainer
        content.addSubview(stack)
        ScreenshotHUDChrome.pinToEdges(stack, of: content, insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
        ScreenshotHUDChrome.constrainSize(container, height: 40)

        let panel = ScreenshotHUDChrome.presentFloatingPanel(
            containing: container,
            anchorRect: region.globalAppKitRect,
            movableByWindowBackground: true,
            onEscape: { [weak self] in self?.stopRecording() }
        )
        hudPanel = panel
    }

    private func showCompletionToast(
        url: URL,
        durationText: String,
        anchorRect: NSRect,
        isGIF: Bool = false,
        clipboardCopied: Bool = true,
        gifWasTrimmed: Bool = false
    ) {
        dismissToast()
        toastAnchorRect = anchorRect
        let status = ScreenshotHUDChrome.makeStack(spacing: 8)
        let check = NSImageView()
        let symbol = clipboardCopied ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        check.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        check.contentTintColor = clipboardCopied ? .systemGreen : .systemOrange
        status.addArrangedSubview(check)

        let title: String
        if isGIF {
            if gifWasTrimmed {
                let trimmed = L10n.format("screenshot.recording.gif_trimmed", language: language, Int(GIFExportPolicy.maxDurationSeconds))
                let failed = L10n.string("clipboard.preview.copy_failed", language: language)
                title = clipboardCopied ? trimmed : "\(trimmed) · \(failed)"
            } else if !clipboardCopied {
                title = L10n.string("screenshot.recording.gif_copy_failed", language: language)
            } else {
                title = L10n.string("screenshot.recording.gif_ready", language: language)
            }
        } else if clipboardCopied {
            title = String(format: L10n.string("screenshot.recording.saved", language: language), durationText)
        } else {
            title = String(format: L10n.string("screenshot.recording.saved_copy_failed", language: language), durationText)
        }
        status.addArrangedSubview(ScreenshotHUDChrome.makeLabel(
            title, font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        ))

        var actions: [(String, Selector)] = isGIF ? [] : [
            ("screenshot.recording.save_as", #selector(handleSaveAs(_:))),
            ("screenshot.recording.export_gif", #selector(handleExportGIF(_:)))
        ]
        if !clipboardCopied {
            copyRetry = (durationText, isGIF, gifWasTrimmed)
            actions.insert(("screenshot.action.copy", #selector(handleRetryCopy(_:))), at: 0)
        }
        actions += [
            ("screenshot.recording.reveal", #selector(handleRevealInFinder(_:))),
            ("screenshot.recording.open", #selector(handleOpenRecording(_:)))
        ]
        if onStowRecording != nil { actions.append(("screenshot.recording.stow", #selector(handleStowRecording(_:)))) }
        let actionHeight: CGFloat = 28
        let buttons = actions.map { key, action in
            ScreenshotHUDChrome.makeTextButton(
                title: L10n.string(key, language: language),
                action: action,
                representedURL: url,
                target: self,
                cornerRadius: actionHeight * 0.5,
                fixedHeight: actionHeight,
                horizontalPadding: 11
            )
        }

        let dismiss = ScreenshotHUDChrome.makeCircularIconButton(
            symbol: "xmark", tooltip: L10n.string("notch.dismiss", language: language),
            diameter: actionHeight, target: self, action: #selector(handleDismissToast)
        )
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) }) ?? NSScreen.main
        let rowWidth = (screen?.visibleFrame.width ?? .greatestFiniteMagnitude) - 24 - 12 - 6
        let widths = buttons.map { button -> CGFloat in
            let width = button.intrinsicContentSize.width
            guard button.action == #selector(handleExportGIF(_:)), let pill = button as? ScreenshotPillButton else { return width }
            return max(width, pill.width(forTitle: L10n.string("screenshot.recording.exporting_gif", language: language)))
        }
        let spacing = status.spacing
        let totalWidth = status.fittingSize.width + actionHeight + widths.reduce(0, +) + CGFloat(buttons.count + 1) * spacing
        let wraps = totalWidth > rowWidth
        let container = ScreenshotHUDChrome.makeDarkHUDContainer(cornerRadius: SaumRadius.panel, isCapsule: !wraps)
        let stack = ScreenshotHUDChrome.makeStack(orientation: .vertical, alignment: .centerX, spacing: spacing)
        stack.addArrangedSubview(status)
        if wraps { status.addArrangedSubview(dismiss) }
        var row = status
        var remaining: CGFloat = 0
        for (button, width) in zip(buttons, widths) {
            if wraps && remaining < width {
                row = ScreenshotHUDChrome.makeStack(spacing: spacing)
                stack.addArrangedSubview(row)
                remaining = rowWidth
            }
            row.addArrangedSubview(button)
            remaining -= width + spacing
        }
        if !wraps { status.addArrangedSubview(dismiss) }
        container.contentContainer.addSubview(stack)
        ScreenshotHUDChrome.pinToEdges(
            stack,
            of: container.contentContainer,
            insets: NSEdgeInsets(top: 6, left: wraps ? 6 : 12, bottom: 6, right: 6)
        )

        let panel = ScreenshotHUDChrome.presentFloatingPanel(
            containing: container,
            anchorRect: anchorRect,
            movableByWindowBackground: true
        )
        toastPanel = panel

        if clipboardCopied {
            toastDismissTask = ScreenshotHUDChrome.makeDismissTask(after: .seconds(6)) { [weak self] in
                self?.dismissToast(notifyFinished: true)
            }
        }
    }

    private func showErrorToast(_ message: String) {
        dismissToast()
        let anchor = activeRegion?.globalAppKitRect ?? NSScreen.main?.visibleFrame ?? .zero
        let toast = ScreenshotHUDChrome.presentToast(
            message: message,
            font: .systemFont(ofSize: 12, weight: .medium),
            anchorRect: anchor,
            movableByWindowBackground: true,
            duration: .seconds(3)
        ) { [weak self] in
            self?.dismissToast(notifyFinished: true)
        }
        toastPanel = toast.panel
        toastDismissTask = toast.dismissalTask
    }

    private func startElapsedTimer() {
        stopElapsedTimer()
        lastTickDate = Date()
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            if self.session.status == .recording, let previous = self.lastTickDate {
                self.elapsedSeconds += now.timeIntervalSince(previous)
            }
            self.lastTickDate = now
            guard let label = self.timerLabel else { return }
            let elapsed = ScreenRecordingConfiguration.formatElapsed(self.elapsedSeconds)
            guard elapsed != label.stringValue else { return }
            let grows = elapsed.count > label.stringValue.count
            label.stringValue = elapsed
            if grows { self.resizeHUD() }
        }
        timer = source
        source.resume()
    }

    private func stopElapsedTimer() {
        timer?.cancel()
        timer = nil
        lastTickDate = nil
    }

    private func refreshHUDState(_ status: ScreenRecordingStatus) {
        let finalizing = status == .finalizing
        controls.forEach { $0.isEnabled = !finalizing }
        controls.forEach { $0.alphaValue = finalizing ? 0.35 : 1 }
        let cancelKey = status.hasUnsavedRecording ? "screenshot.recording.discard" : "screenshot.recording.cancel"
        ScreenshotHUDChrome.updateIconButton(controls.first, symbol: "xmark", tooltip: L10n.string(cancelKey, language: language))
        if status.hasUnsavedRecording { refreshAudioButton() }
        statusIndicator?.update(status)
        savingLabel?.isHidden = !finalizing
        resizeHUD()
        let isPaused = status == .paused
        let pauseLabel = L10n.string(
            isPaused ? "screenshot.recording.resume" : "screenshot.recording.pause",
            language: language
        )
        ScreenshotHUDChrome.updateIconButton(
            pauseButton, symbol: isPaused ? "play.fill" : "pause.fill", tooltip: pauseLabel
        )
    }

    private func resizeHUD() {
        guard let panel = hudPanel, let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        panel.setFrame(centeredCaptureHUDFrame(panel, fittingSize: content.fittingSize), display: true)
    }

    private func tearDownLiveUI() {
        countdown.close()
        controls.removeAll()
        statusIndicator?.update(.idle)
        statusIndicator = nil
        savingLabel = nil
        stopElapsedTimer()
        regionFrame.close()
        ScreenshotHUDChrome.closePanel(hudPanel)
        hudPanel = nil
        timerLabel = nil
        audioButton = nil
        pauseButton = nil
    }

    @objc private func handleStowRecording(_ sender: NSButton) {
        guard let url = sender.cell?.representedObject as? URL else { return }
        onStowRecording?(url)
        dismissToast(notifyFinished: true)
    }

    private func dismissToast(notifyFinished: Bool = false) {
        copyRetry = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        gifExportGeneration &+= 1
        gifExportTask?.cancel()
        gifExportTask = nil
        ScreenshotHUDChrome.closePanel(toastPanel)
        toastPanel = nil
        if notifyFinished && !isActive {
            onFinished?()
        }
    }

    @discardableResult
    private func writeFileURLToPasteboard(_ url: URL) -> Bool {
        ScreenshotHUDChrome.writeToPasteboard([url as NSURL])
    }

    private func refreshAudioButton() {
        if session.status == .idle {
            refreshAudioButton(available: true, active: capturesSystemAudio)
            return
        }
        refreshAudioButton(available: session.isAudioAvailable, active: session.isAudioAvailable && !session.isAudioMuted)
    }

    private func refreshAudioButton(available: Bool, active: Bool) {
        guard session.status != .finalizing, let audioBtn = audioButton else { return }
        audioBtn.isEnabled = available
        audioBtn.alphaValue = available ? 1.0 : 0.45
        let symbol = active ? "speaker.wave.2" : "speaker.slash"
        let label = L10n.string(active ? "screenshot.recording.audio_on" : "screenshot.recording.audio_off", language: language)
        ScreenshotHUDChrome.updateIconButton(
            audioBtn,
            symbol: symbol,
            tooltip: label,
            tint: .white.withAlphaComponent(active ? 0.92 : 0.55)
        )
    }

    @objc private func handleToggleAudio() {
        if session.status == .idle {
            capturesSystemAudio.toggle()
            if let onSystemAudioPreferenceChanged {
                onSystemAudioPreferenceChanged(capturesSystemAudio)
            } else if !isBenchmarkMode {
                var preferences = UserPreferences.load()
                preferences.screenRecordingCapturesSystemAudio = capturesSystemAudio
                preferences.save()
            }
            refreshAudioButton(available: true, active: capturesSystemAudio)
            return
        }
        guard session.status == .recording || session.status == .paused, session.isAudioAvailable else { return }
        session.setAudioMuted(!session.isAudioMuted)
        refreshAudioButton()
    }

    @objc private func handleTogglePause() { session.togglePause() }
    @objc private func handleStop() { stopRecording() }
    @objc private func handleCancel() {
        guard !isFinishing, session.status != .finalizing else { return }
        if session.status.hasUnsavedRecording, !confirmDiscard(quitting: false) { return }
        cancelRecording()
    }
    @objc private func handleDismissToast() { dismissToast(notifyFinished: true) }

    @objc private func handleRetryCopy(_ sender: NSButton) {
        guard let retry = copyRetry, let url = sender.cell?.representedObject as? URL,
              writeFileURLToPasteboard(url) else { return }
        showCompletionToast(
            url: url, durationText: retry.durationText, anchorRect: toastAnchorRect,
            isGIF: retry.isGIF, gifWasTrimmed: retry.gifWasTrimmed
        )
    }

    @objc private func handleExportGIF(_ sender: NSButton) {
        guard let url = sender.cell?.representedObject as? URL else { return }
        toastDismissTask?.cancel()
        toastDismissTask = nil
        gifExportTask?.cancel()
        gifExportGeneration &+= 1
        let generation = gifExportGeneration
        sender.title = L10n.string("screenshot.recording.exporting_gif", language: language)
        sender.isEnabled = false
        if let panel = toastPanel, let content = panel.contentView {
            content.layoutSubtreeIfNeeded()
            panel.setFrame(centeredCaptureHUDFrame(panel, fittingSize: content.fittingSize), display: true)
        }
        gifExportTask = Task { @MainActor [weak self] in
            do {
                let export = try await RecordingGIFExporter.exportGIFResult(from: url)
                let gifURL = export.url
                guard let self, self.gifExportGeneration == generation, !Task.isCancelled else { return }
                self.gifExportTask = nil
                let copied = self.writeFileURLToPasteboard(gifURL)
                self.showCompletionToast(
                    url: gifURL,
                    durationText: "",
                    anchorRect: self.toastAnchorRect,
                    isGIF: true,
                    clipboardCopied: copied,
                    gifWasTrimmed: export.wasTrimmedToCap
                )
            } catch {
                guard let self, self.gifExportGeneration == generation, !Task.isCancelled else { return }
                self.gifExportTask = nil
                self.showErrorToast(L10n.string("screenshot.recording.gif_failed", language: self.language))
            }
        }
    }

    @objc private func handleRevealInFinder(_ sender: NSButton) {
        guard let url = sender.cell?.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        dismissToast(notifyFinished: true)
    }

    @objc private func handleOpenRecording(_ sender: NSButton) {
        guard let url = sender.cell?.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
        dismissToast(notifyFinished: true)
    }

    @objc private func handleSaveAs(_ sender: NSButton) {
        guard let sourceURL = sender.cell?.representedObject as? URL else { return }
        dismissToast(notifyFinished: false)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = sourceURL.lastPathComponent
        NSApp.activate()
        if panel.runModal() == .OK, let destination = panel.url {
            do {
                try ScreenRecordingConfiguration.saveRecordingCopy(from: sourceURL, to: destination)
            } catch {
                let alert = NSAlert()
                alert.messageText = L10n.string("screenshot.recording.save_failed", language: language)
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: L10n.string("common.ok", language: language))
                alert.runModal()
            }
        }
        if !isActive {
            onFinished?()
        }
    }


}
