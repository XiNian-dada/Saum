import AppKit
import SaumCore

@MainActor
final class ScreenRecordingCountdown {
    private var panel: NSPanel?
    private var monitor: Any?
    private var skipRequested = false
    private var cancelRequested = false
    private var previousApp: NSRunningApplication?

    func run(in region: NSRect, language: AppLanguage) async -> Bool {
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        skipRequested = false
        cancelRequested = false
        let panel = CountdownPanel(
            contentRect: NSRect(x: region.midX - 90, y: region.midY - 70, width: 180, height: 140),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let glass = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 180, height: 140))
        glass.material = .hudWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 24
        glass.layer?.masksToBounds = true
        let button = NSButton(frame: NSRect(x: 0, y: 34, width: 180, height: 100))
        button.isBordered = false
        button.font = .monospacedDigitSystemFont(ofSize: 60, weight: .medium)
        button.contentTintColor = .white
        button.target = self
        button.action = #selector(skip)
        button.toolTip = L10n.string("screenshot.recording.countdown.skip", language: language)
        glass.addSubview(button)
        let hint = NSTextField(labelWithString: L10n.string("screenshot.recording.countdown.hint", language: language))
        hint.frame = NSRect(x: 8, y: 12, width: 164, height: 18)
        hint.alignment = .center
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        glass.addSubview(hint)
        panel.contentView = glass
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
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let steps = reduced ? [0] : [3, 2, 1]
        for number in steps {
            button.title = number == 0
                ? L10n.string("screenshot.recording.starting", language: language) : String(number)
            button.font = .monospacedDigitSystemFont(ofSize: number == 0 ? 20 : 60, weight: .medium)
            for _ in 0..<(reduced ? 4 : 14) {
                if Task.isCancelled || cancelRequested { return false }
                if skipRequested { return true }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
            }
        }
        return !Task.isCancelled && !cancelRequested
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.orderOut(nil)
        panel?.close()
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

@MainActor
func captureHUDDragGrip() -> NSImageView {
    let grip = NSImageView()
    grip.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
    grip.contentTintColor = NSColor.white.withAlphaComponent(0.28)
    grip.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        grip.widthAnchor.constraint(equalToConstant: 12),
        grip.heightAnchor.constraint(equalToConstant: 16)
    ])
    return grip
}
