import AppKit
import SwiftUI
import SaumCore

/// Host the real view without activating the app, accepting hardware input or invoking paste actions.
@MainActor
private final class ClipboardMotionPanel: NSPanel, NSWindowDelegate {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private weak var monitor: ClipboardMonitor?

    init(monitor: ClipboardMonitor, appState: AppState) {
        let size = ClipboardPanelMetrics.panelSize
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.monitor = monitor
        delegate = self
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        collectionBehavior = [.stationary, .ignoresCycle]
        let host = NSHostingController(rootView: ClipboardPanelView(
            monitor: monitor, appState: appState,
            onSelect: { _, _ in }, onCopyOnly: { _ in }, onSendToDropShelf: { _ in },
            onEnable: {}, onSettings: {}, onClose: { [weak self] in self?.dismissClipboard() }
        ))
        host.sizingOptions = []
        contentViewController = host
        setContentSize(size)
        center()
        monitor.setPanelVisible(true)
        orderBack(nil)
    }

    required init?(coder: NSCoder) { nil }

    func windowDidResignKey(_ notification: Notification) {
        guard notification.object as? NSWindow === self, isVisible, attachedSheet == nil else { return }
        dismissClipboard()
    }

    func dismissClipboard() {
        orderOut(nil)
        contentViewController = nil
        monitor?.setPanelVisible(false)
    }
}

/// Tests an isolated clipboard store, keyboard navigation, pinning, and pause
/// states. Diagnose store failures separately from visible panel transitions.
@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionClipboardDetails() async {
        guard Bundle.main.bundleIdentifier == AppDelegate.benchmarkBundleID, AppDelegate.benchArgument != nil else {
            recordAssertionFailure("motion clipboard requires the isolated UI benchmark bundle")
            return
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaumMotion-\(UUID().uuidString)", isDirectory: true)
        let store = ClipboardHistoryStore(directoryURL: folder)
        let board = NSPasteboard.withUniqueName()
        let restorePreferences = benchmarkRestoration(appState, \.prefs)
        defer {
            restorePreferences()
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }

        let monitor = ClipboardMonitor(store: store, pasteboard: board)
        do {
            try await store.openIfNeeded()
            let samples = [
                "Meeting notes: review the motion capture on Friday.",
                "A second note keeps keyboard selection visible.",
                "#34C759",
                "https://example.com/clipboard-motion"
            ]
            for sample in samples {
                guard let item = ClipboardItem.makeText(
                    sample,
                    sourceAppName: "Saum",
                    sourceAppBundleID: Bundle.main.bundleIdentifier
                ) else {
                    recordAssertionFailure("motion clipboard sample could not be created")
                    monitor.stop()
                    await store.close()
                    return
                }
                _ = try await store.upsert(item)
            }

            appState.prefs.clipboardHistoryEnabled = true
            appState.prefs.clipboardAutoPaste = false
            monitor.setPanelVisible(true)
            monitor.sync(prefs: appState.prefs, isBenchMode: false)
            for _ in 0..<40 where !monitor.hasVerifiedStoreContents { await motionPause(25) }
            guard monitor.hasVerifiedStoreContents else {
                recordAssertionFailure("motion clipboard store did not load")
                monitor.stop()
                await store.close()
                return
            }

            let panel = ClipboardMotionPanel(monitor: monitor, appState: appState)
            await motionPause(450)

            func pressKey(_ keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], target: NSWindow? = nil) {
                let window = target ?? panel
                guard let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
                ) else {
                    recordAssertionFailure("motion clipboard could not create key event")
                    return
                }
                window.sendEvent(event)
            }

            let steps: [MotionStep] = [
                (500, "filter-link", {
                    for character in "example.com" {
                        pressKey(0, characters: String(character))
                    }
                }),
                (620, "clear-filter", { pressKey(53, characters: "\u{1B}") }),
                (540, "detail-next", { pressKey(125, characters: "\u{F701}") }),
                (540, "detail-return", { pressKey(126, characters: "\u{F700}") }),
                (620, "pin-selected", { pressKey(35, characters: "p", modifiers: .command) }),
                motionCheck(400, "check-pin-visible", monitor.items.contains(where: \.isPinned), "motion clipboard pin did not persist"),
                (620, "show-pinned", { pressKey(124, characters: "\u{F703}", modifiers: .command) }),
                (620, "return-to-history", { pressKey(123, characters: "\u{F702}", modifiers: .command) })
            ]
            await recordMotion("clipboard-details", panel, steps)
            panel.dismissClipboard()
            panel.close()

            // W6-09: each fresh view starts with an empty query and the All category.
            await checkClipboardDismissal(monitor, reason: "Escape") { window in
                pressKey(53, characters: "\u{1B}", target: window)
            }
            await checkClipboardDismissal(monitor, reason: "resign key") { window in
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            }
        } catch {
            recordAssertionFailure("motion clipboard details \(error)")
        }
        monitor.stop()
        await store.close()
    }

    private func checkClipboardDismissal(_ monitor: ClipboardMonitor, reason: String, trigger: (NSWindow) -> Void) async {
        // The production controller requests key focus. Only exercise it with explicit interactive opt-in.
        let interactive = CommandLine.arguments.contains("--ui-bench-mode=interactive")
        let controller = interactive ? ClipboardPanelController(monitor: monitor, appState: appState) : nil
        let background = interactive ? nil : ClipboardMotionPanel(monitor: monitor, appState: appState)
        defer {
            controller?.tearDown()
            background?.dismissClipboard()
            background?.close()
        }
        controller?.show()
        let window: NSWindow?
        if let controller {
            window = NSApp.windows.first { $0.delegate === controller }
            window?.ignoresMouseEvents = true
        } else {
            window = background
        }
        await motionPause(250)
        guard let panel = window, panel.isVisible, panel.contentViewController != nil, monitor.isPanelVisible else {
            recordAssertionFailure("motion clipboard panel was not ready before \(reason)")
            return
        }
        if !interactive {
            _ = checkBenchmark(!panel.isKeyWindow && !panel.isMainWindow && panel.ignoresMouseEvents, "motion clipboard claimed background input")
        }

        trigger(panel)
        await motionPause(150)
        _ = checkBenchmark(controller?.isVisible != true && !panel.isVisible, "motion clipboard remained visible after \(reason)")
        _ = checkBenchmark(panel.contentViewController == nil, "motion clipboard retained its content controller after \(reason)")
        _ = checkBenchmark(!monitor.isPanelVisible, "motion clipboard kept visible-panel monitoring after \(reason)")
    }
}
