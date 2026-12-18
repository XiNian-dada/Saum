import AppKit
import SaumCore
import UniformTypeIdentifiers

/// Reusable click-through translucent border drawn strictly outside a live capture region.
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
        frameWindow.level = .floating
        frameWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        frameWindow.backgroundColor = .clear
        frameWindow.isOpaque = false
        frameWindow.hasShadow = false
        frameWindow.ignoresMouseEvents = true
        frameWindow.isReleasedWhenClosed = false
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
        window?.orderOut(nil)
        window?.close()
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
        fatalError("init(coder:) has not been implemented")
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
@MainActor
final class ScreenRecordingHUDController {
    var onRecordingSaved: ((URL) -> Void)?
    var onStowRecording: ((URL) -> Void)?
    var onFinished: (() -> Void)?

    var isActive: Bool {
        hudPanel != nil || session.status == .recording || session.status == .paused || session.status == .finalizing
    }

    private let session = ScreenRecordingSession()
    private let regionFrame = CaptureRegionFrameWindow()
    private var hudPanel: NSPanel?
    private var toastPanel: NSPanel?
    private var startTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var gifExportTask: Task<Void, Never>?
    private var gifExportGeneration: UInt64 = 0
    private var toastAnchorRect: NSRect = .zero
    private var timer: DispatchSourceTimer?

    private var activeRegion: ScreenRecordingRegion?
    private var language: AppLanguage = .system
    private var captureAudio = true
    private var elapsedSeconds: TimeInterval = 0
    private var lastTickDate: Date?

    private var statusDotView: NSView?
    private var timerLabel: NSTextField?
    private var audioButton: NSButton?
    private var pauseButton: NSButton?
    private let countdown = ScreenRecordingCountdown()
    private var controls: [NSButton] = []
    private var savingSpinner: NSProgressIndicator?
    private var savingLabel: NSTextField?

    func start(region: ScreenRecordingRegion, language: AppLanguage, captureAudio: Bool = true) {
        dismissToast()
        self.activeRegion = region
        self.language = language
        self.captureAudio = captureAudio
        self.elapsedSeconds = 0
        self.lastTickDate = Date()

        session.onStatusChange = { [weak self] status in
            self?.refreshHUDState(status)
        }
        session.onError = { [weak self] detail in
            guard let self else { return }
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
                try await self.session.start(region: region, captureAudio: captureAudio)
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
        if session.status == .idle {
            cancelRecording()
            return
        }
        guard session.status == .recording || session.status == .paused else { return }
        stopElapsedTimer()
        let savedRegion = activeRegion
        let savedDuration = ScreenRecordingConfiguration.formatElapsed(elapsedSeconds)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let url = try await self.session.stop()
                self.tearDownLiveUI()
                self.writeFileURLToPasteboard(url)
                self.onRecordingSaved?(url)
                if let savedRegion {
                    self.showCompletionToast(url: url, durationText: savedDuration, anchorRect: savedRegion.globalAppKitRect)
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
        guard session.status != .finalizing else { return }
        startTask?.cancel()
        startTask = nil
        stopElapsedTimer()
        tearDownLiveUI()
        dismissToast()
        Task { @MainActor [self] in
            await self.session.cancel()
            self.onFinished?()
        }
    }

    private func presentHUD(for region: ScreenRecordingRegion) {
        let container = makeDarkHUDContainer()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(captureHUDDragGrip())

        let dot = NSView(frame: .zero)
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 9),
            dot.heightAnchor.constraint(equalToConstant: 9)
        ])
        statusDotView = dot
        stack.addArrangedSubview(dot)

        let timerText = NSTextField(labelWithString: "00:00")
        timerText.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timerText.textColor = .white
        timerLabel = timerText
        stack.addArrangedSubview(timerText)

        let pixelSize = region.evenPixelSize
        let resLabel = NSTextField(labelWithString: "\(Int(pixelSize.width))×\(Int(pixelSize.height))")
        resLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        resLabel.textColor = NSColor.white.withAlphaComponent(0.62)
        stack.addArrangedSubview(resLabel)

        let audioBtn = makeIconButton(
            symbol: captureAudio ? "speaker.wave.2.fill" : "speaker.slash.fill",
            tooltip: L10n.string(
                captureAudio ? "screenshot.recording.audio_on" : "screenshot.recording.audio_off",
                language: language
            ),
            action: #selector(handleToggleAudio)
        )
        audioButton = audioBtn
        stack.addArrangedSubview(audioBtn)

        let pauseBtn = makeIconButton(
            symbol: "pause.fill",
            tooltip: L10n.string("screenshot.recording.pause", language: language),
            action: #selector(handleTogglePause)
        )
        pauseButton = pauseBtn
        stack.addArrangedSubview(pauseBtn)

        let stopBtn = makeStopButton(title: L10n.string("screenshot.recording.stop", language: language))
        stack.addArrangedSubview(stopBtn)

        let cancelBtn = makeIconButton(
            symbol: "xmark",
            tooltip: L10n.string("screenshot.recording.cancel", language: language),
            action: #selector(handleCancel)
        )
        stack.addArrangedSubview(cancelBtn)
        controls = [audioBtn, pauseBtn, stopBtn, cancelBtn]
        audioBtn.isEnabled = false
        audioBtn.alphaValue = 0.45
        pauseBtn.isEnabled = false
        pauseBtn.alphaValue = 0.45
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        savingSpinner = spinner
        stack.addArrangedSubview(spinner)
        let savingText = NSTextField(labelWithString: L10n.string("screenshot.recording.saving", language: language))
        savingText.font = .systemFont(ofSize: 11, weight: .medium)
        savingText.textColor = NSColor.white.withAlphaComponent(0.78)
        savingText.isHidden = true
        savingLabel = savingText
        stack.addArrangedSubview(savingText)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        container.layoutSubtreeIfNeeded()
        let size = container.fittingSize
        let panel = makeFloatingPanel(size: size, anchorRect: region.globalAppKitRect)
        panel.contentView = container
        panel.orderFrontRegardless()
        hudPanel = panel
    }

    private func showCompletionToast(url: URL, durationText: String, anchorRect: NSRect, isGIF: Bool = false) {
        dismissToast()
        toastAnchorRect = anchorRect
        let container = makeDarkHUDContainer()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let check = NSImageView()
        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        check.contentTintColor = .systemGreen
        stack.addArrangedSubview(check)

        let title = isGIF
            ? L10n.string("screenshot.recording.gif_ready", language: language)
            : String(format: L10n.string("screenshot.recording.saved", language: language), durationText)
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        stack.addArrangedSubview(label)

        if !isGIF {
            stack.addArrangedSubview(makeTextButton(
                title: L10n.string("screenshot.recording.save_as", language: language),
                action: #selector(handleSaveAs(_:)),
                representedURL: url
            ))
            let exportButton = makeTextButton(
                title: L10n.string("screenshot.recording.export_gif", language: language),
                action: #selector(handleExportGIF(_:)),
                representedURL: url
            )
            stack.addArrangedSubview(exportButton)
        }
        stack.addArrangedSubview(makeTextButton(
            title: L10n.string("screenshot.recording.reveal", language: language),
            action: #selector(handleRevealInFinder(_:)),
            representedURL: url
        ))
        stack.addArrangedSubview(makeTextButton(
            title: L10n.string("screenshot.recording.open", language: language),
            action: #selector(handleOpenRecording(_:)),
            representedURL: url
        ))
        if onStowRecording != nil {
            stack.addArrangedSubview(makeTextButton(
                title: L10n.string("screenshot.recording.stow", language: language),
                action: #selector(handleStowRecording(_:)),
                representedURL: url
            ))
        }

        let dismissBtn = makeIconButton(
            symbol: "xmark",
            tooltip: L10n.string("notch.dismiss", language: language),
            action: #selector(handleDismissToast)
        )
        stack.addArrangedSubview(dismissBtn)

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        container.layoutSubtreeIfNeeded()
        let panel = makeFloatingPanel(size: container.fittingSize, anchorRect: anchorRect)
        panel.contentView = container
        panel.orderFrontRegardless()
        toastPanel = panel

        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.dismissToast(notifyFinished: true)
        }
    }

    private func showErrorToast(_ message: String) {
        dismissToast()
        let anchor = activeRegion?.globalAppKitRect ?? NSScreen.main?.visibleFrame ?? .zero
        let container = makeDarkHUDContainer()
        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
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
            self.timerLabel?.stringValue = ScreenRecordingConfiguration.formatElapsed(self.elapsedSeconds)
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
        savingSpinner?.isHidden = !finalizing
        if finalizing { savingSpinner?.startAnimation(nil) }
        else { savingSpinner?.stopAnimation(nil) }
        savingLabel?.isHidden = !finalizing
        if let panel = hudPanel, let content = panel.contentView {
            content.layoutSubtreeIfNeeded()
            panel.setFrame(centeredCaptureHUDFrame(panel, fittingSize: content.fittingSize), display: true)
        }
        let isPaused = status == .paused
        statusDotView?.layer?.backgroundColor = (isPaused ? NSColor.systemOrange : NSColor.systemRed).cgColor
        statusDotView?.alphaValue = 1.0
        statusDotView?.layer?.removeAnimation(forKey: "recordingPulse")
        if !isPaused && status == .recording { animateRecordingDot() }
        let pauseLabel = L10n.string(
            isPaused ? "screenshot.recording.resume" : "screenshot.recording.pause",
            language: language
        )
        let pauseImg = NSImage(systemSymbolName: isPaused ? "play.fill" : "pause.fill", accessibilityDescription: pauseLabel)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        pauseImg?.isTemplate = true
        pauseButton?.image = pauseImg
        pauseButton?.toolTip = pauseLabel
        pauseButton?.setAccessibilityLabel(pauseLabel)
    }

    private func animateRecordingDot() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = statusDotView?.layer else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.62
        pulse.duration = 1.2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        layer.add(pulse, forKey: "recordingPulse")
    }

    private func tearDownLiveUI() {
        countdown.close()
        controls.removeAll()
        savingSpinner?.stopAnimation(nil)
        savingSpinner = nil
        savingLabel = nil
        stopElapsedTimer()
        regionFrame.close()
        hudPanel?.orderOut(nil)
        hudPanel?.close()
        hudPanel = nil
        statusDotView = nil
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
        toastDismissTask?.cancel()
        toastDismissTask = nil
        gifExportGeneration &+= 1
        gifExportTask?.cancel()
        gifExportTask = nil
        toastPanel?.orderOut(nil)
        toastPanel?.close()
        toastPanel = nil
        if notifyFinished && !isActive {
            onFinished?()
        }
    }

    private func writeFileURLToPasteboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    private func refreshAudioButton() {
        refreshAudioButton(available: session.isAudioAvailable, active: session.isAudioAvailable && !session.isAudioMuted)
    }

    private func refreshAudioButton(available: Bool, active: Bool) {
        guard session.status != .finalizing, let audioBtn = audioButton else { return }
        audioBtn.isEnabled = available
        audioBtn.alphaValue = available ? 1.0 : 0.45
        let symbol = active ? "speaker.wave.2.fill" : "speaker.slash.fill"
        let label = L10n.string(active ? "screenshot.recording.audio_on" : "screenshot.recording.audio_off", language: language)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        image?.isTemplate = true
        audioBtn.image = image
        audioBtn.contentTintColor = NSColor.white.withAlphaComponent(active ? 0.92 : 0.55)
        audioBtn.toolTip = label
        audioBtn.setAccessibilityLabel(label)
    }

    @objc private func handleToggleAudio() {
        guard session.status == .recording || session.status == .paused, session.isAudioAvailable else { return }
        session.setAudioMuted(!session.isAudioMuted)
        refreshAudioButton()
    }

    @objc private func handleTogglePause() { session.togglePause() }
    @objc private func handleStop() { stopRecording() }
    @objc private func handleCancel() { cancelRecording() }
    @objc private func handleDismissToast() { dismissToast(notifyFinished: true) }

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
            let newSize = content.fittingSize
            let originX = panel.frame.midX - newSize.width * 0.5
            panel.setFrame(NSRect(x: originX, y: panel.frame.origin.y, width: newSize.width, height: newSize.height), display: true)
        }
        gifExportTask = Task { @MainActor [weak self] in
            do {
                let gifURL = try await RecordingGIFExporter.exportGIF(from: url)
                guard let self, self.gifExportGeneration == generation, !Task.isCancelled else { return }
                self.gifExportTask = nil
                self.writeFileURLToPasteboard(gifURL)
                self.showCompletionToast(url: gifURL, durationText: "", anchorRect: self.toastAnchorRect, isGIF: true)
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
        let panel = NSPanel(
            contentRect: NSRect(origin: CGPoint(x: x, y: y), size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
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

    private func makeStopButton(title: String) -> NSButton {
        let button = ScreenshotPillButton(
            title: title,
            symbolName: "stop.fill",
            symbolPointSize: 10,
            symbolWeight: .semibold,
            font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            backgroundColor: .systemRed,
            cornerRadius: 6,
            horizontalPadding: 10,
            fixedHeight: 24,
            iconTitleSpacing: 5
        )
        button.target = self
        button.action = #selector(handleStop)
        return button
    }

    private func makeTextButton(title: String, action: Selector, representedURL: URL) -> NSButton {
        let button = ScreenshotPillButton(
            title: title,
            font: NSFont.systemFont(ofSize: 12, weight: .medium),
            backgroundColor: NSColor.white.withAlphaComponent(0.14),
            cornerRadius: 6,
            horizontalPadding: 10,
            fixedHeight: 24
        )
        button.target = self
        button.action = action
        button.cell?.representedObject = representedURL
        return button
    }
}
