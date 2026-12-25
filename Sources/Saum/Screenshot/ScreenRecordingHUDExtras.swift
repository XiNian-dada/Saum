import AppKit
import QuartzCore
import SaumCore

/// Architecture: owns the countdown panel, keyboard monitor, and its prior-app focus restoration.
/// Coordinates: countdown frames use global AppKit bottom-left screen points.
/// Troubleshooting: close removes the event monitor before hiding the panel and restoring the previous app.
@MainActor
final class ScreenRecordingCountdown {
    private var panel: NSPanel?
    private var monitor: Any?
    private var skipRequested = false
    private var cancelRequested = false
    private var previousApp: NSRunningApplication?

    func makePanel(in region: NSRect, language: AppLanguage) -> (NSPanel, NSButton) {
        let horizontalInset: CGFloat = 20
        let hint = ScreenshotHUDChrome.makeLabel(
            L10n.string("screenshot.recording.countdown.hint", language: language),
            font: .systemFont(ofSize: NSFont.systemFontSize),
            color: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .white : .white.withAlphaComponent(0.87),
            alignment: .center
        )
        hint.sizeToFit()
        let cardWidth = max(264, ceil(hint.fittingSize.width) + 2 * horizontalInset)
        let cardHeight: CGFloat = 138
        var frame = NSRect(x: region.midX - cardWidth * 0.5, y: region.midY - cardHeight * 0.5, width: cardWidth, height: cardHeight)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(region) }) ?? NSScreen.main {
            let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            frame.origin.x = max(visible.minX, min(frame.minX.rounded(), visible.maxX - cardWidth))
            frame.origin.y = max(visible.minY, min(frame.minY.rounded(), visible.maxY - cardHeight))
        }
        let panel = CountdownPanel(
            contentRect: frame,
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        ScreenshotHUDChrome.configureWindow(
            panel,
            level: .statusBar,
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        )
        let surface = ScreenshotHUDChrome.makeDarkHUDContainer(cornerRadius: SaumRadius.panel)
        surface.frame = NSRect(x: 0, y: 0, width: cardWidth, height: cardHeight)
        let skipTitle = L10n.string("screenshot.recording.countdown.skip", language: language)
        let hintHeight = ceil(hint.fittingSize.height)
        hint.frame = NSRect(x: horizontalInset, y: 16, width: cardWidth - 2 * horizontalInset, height: hintHeight)
        let button = ScreenshotHUDButton(frame: NSRect(x: 8, y: hint.frame.maxY, width: cardWidth - 16, height: cardHeight - hint.frame.maxY - 8))
        button.isBordered = false
        button.title = "3"
        button.font = Self.makeCountdownFont(size: 68)
        ScreenshotHUDChrome.styleLayer(button, cornerRadius: SaumRadius.card)
        button.contentTintColor = .white
        button.target = self
        button.action = #selector(skip)
        button.toolTip = skipTitle
        button.setAccessibilityLabel(skipTitle)
        surface.contentContainer.addSubview(button)
        surface.contentContainer.addSubview(hint)
        panel.contentView = surface
        return (panel, button)
    }

    private static func makeCountdownFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .semibold)
        let rounded = base.fontDescriptor.withDesign(.rounded)?.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
            ]]
        ])
        return rounded.flatMap { NSFont(descriptor: $0, size: size) }
            ?? .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    func run(in region: NSRect, language: AppLanguage) async -> Bool {
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        skipRequested = false
        cancelRequested = false
        let (panel, button) = makePanel(in: region, language: language)
        self.panel = panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {
                self.cancelRequested = true
                return nil
            }
            if event.keyCode == 49 {
                self.skipRequested = true
                return nil
            }
            return event
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        defer { close() }
        let clock = ContinuousClock()
        var deadline = clock.now
        for number in [3, 2, 1] {
            if Task.isCancelled || cancelRequested { return false }
            if skipRequested { return true }
            button.title = String(number)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { animateTick(button) }
            deadline += .milliseconds(700)
            while clock.now < deadline {
                if Task.isCancelled || cancelRequested { return false }
                if skipRequested { return true }
                do { try await clock.sleep(until: min(deadline, clock.now + .milliseconds(50))) } catch { return false }
            }
        }
        return !Task.isCancelled && !cancelRequested
    }

    private func animateTick(_ button: NSButton) {
        guard let layer = button.layer else { return }
        let initialScale = CATransform3DMakeScale(0.95, 0.95, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        CATransaction.commit()
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: initialScale)
        scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.72
        opacity.toValue = 1
        let tick = CAAnimationGroup()
        tick.animations = [scale, opacity]
        tick.duration = 0.16
        tick.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(tick, forKey: "countdownTick")
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ScreenshotHUDChrome.closePanel(panel)
        panel = nil
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousApp?.activate()
        }
        previousApp = nil
    }

    @objc private func skip() { skipRequested = true }
}

private final class CountdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A fixed status slot keeps the time and resolution aligned. Only the halo pulses,
/// so the live recording mark stays legible even at the trough of the animation.
@MainActor
final class RecordingStatusIndicator: NSView {
    private let halo = NSView()
    private let glyph = NSImageView()
    private let spinner = ScreenshotHUDChrome.makeSpinner()
    private var status: ScreenRecordingStatus?

    init(diameter: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        ScreenshotHUDChrome.constrainSize(self, width: diameter, height: diameter)
        ScreenshotHUDChrome.styleLayer(halo, cornerRadius: diameter * 0.5)
        glyph.imageScaling = .scaleNone
        glyph.setAccessibilityElement(false)
        let views: [NSView] = [halo, glyph, spinner]
        for view in views {
            view.frame = bounds
            addSubview(view)
        }
        update(.idle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NSWorkspace.shared.notificationCenter
        let name = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        center.removeObserver(self, name: name, object: nil)
        if window != nil {
            center.addObserver(self, selector: #selector(displayOptionsChanged(_:)), name: name, object: nil)
        }
        refreshPulse()
    }

    @objc private func displayOptionsChanged(_ notification: Notification) {
        refreshPulse()
    }

    func update(_ next: ScreenRecordingStatus) {
        guard status != next else { return }
        status = next
        refreshPulse()
        halo.isHidden = !next.hasUnsavedRecording
        glyph.isHidden = next == .finalizing
        spinner.isHidden = next != .finalizing
        if next == .finalizing {
            spinner.startAnimation(nil)
            return
        }
        spinner.stopAnimation(nil)
        let paused = next == .paused
        let tint: NSColor = paused ? .systemOrange : (next == .recording ? .systemRed : .secondaryLabelColor)
        glyph.image = NSImage(systemSymbolName: paused ? "pause.fill" : "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        glyph.contentTintColor = tint
        effectiveAppearance.performAsCurrentDrawingAppearance {
            halo.layer?.backgroundColor = tint.withAlphaComponent(0.24).cgColor
        }
    }

    private func refreshPulse() {
        guard window != nil, status == .recording, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            halo.layer?.removeAnimation(forKey: "recordingPulse")
            return
        }
        guard halo.layer?.animation(forKey: "recordingPulse") == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.34
        pulse.duration = 1.2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        halo.layer?.add(pulse, forKey: "recordingPulse")
    }
}

@MainActor
func centeredCaptureHUDFrame(_ panel: NSWindow, fittingSize: NSSize) -> NSRect {
    guard let screen = panel.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) ?? NSScreen.main else {
        return NSRect(x: panel.frame.midX - fittingSize.width * 0.5, y: panel.frame.minY,
                      width: fittingSize.width, height: fittingSize.height)
    }
    let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
    let width = min(fittingSize.width, visible.width)
    let height = min(fittingSize.height, visible.height)
    let centerX = min(max(panel.frame.midX, visible.minX + width * 0.5), visible.maxX - width * 0.5)
    let originY = min(max(panel.frame.minY, visible.minY), visible.maxY - height)
    return NSRect(x: centerX - width * 0.5, y: originY, width: width, height: height)
}

@MainActor
func captureHUDDragGrip() -> NSImageView {
    let grip = NSImageView()
    grip.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
    grip.contentTintColor = NSColor.white.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.76 : 0.42)
    grip.setAccessibilityElement(false)
    grip.translatesAutoresizingMaskIntoConstraints = false
    ScreenshotHUDChrome.constrainSize(grip, width: 12, height: 16)
    return grip
}
