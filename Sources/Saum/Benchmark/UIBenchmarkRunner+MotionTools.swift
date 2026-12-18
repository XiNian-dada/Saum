import AppKit
import SwiftUI
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionTools() async {
        await motionClipboard()
        let cleaning = CleaningModeOverlayState()
        cleaning.language = .zhHans
        let overlay = motionPanel(CleaningModeOverlayView(state: cleaning), width: 640, height: 400)
        overlay.backgroundColor = .black
        await motionPause(250)
        var steps: [MotionStep] = [(400, "hold", { cleaning.isHolding = true })]
        for index in 1...30 {
            steps.append((35, "progress", { cleaning.progress = Double(index) / 30 }))
        }
        steps.append((150, "release", {
            cleaning.isHolding = false
            cleaning.progress = 0
        }))
        steps.append((420, "finish", { cleaning.isVisible = false }))
        await recordMotion("cleaning", overlay, steps)
        overlay.close()

        let panel = ScreenshotOCRResultPanel()
        let result = ScreenshotRecognitionResult(text: "Saum\nCPU 42%\nMemory pressure normal", barcodes: [])
        let text = panel.present(result: result, near: NSRect(x: 300, y: 300, width: 20, height: 20), language: .zhHans, forBenchmark: true)
        await motionPause(260)
        if let window = text.window, window.isVisible, text.string == result.combinedText {
            await recordMotion("ocr", window, [
                (400, "select", { text.setSelectedRange(NSRange(location: 0, length: 4)) }),
                (550, "extend", { text.selectAll(nil) }),
                (540, "clear", { text.setSelectedRange(NSRange(location: 0, length: 0)) })
            ])
        } else {
            recordAssertionFailure("motion OCR panel missing")
        }
        panel.close()

        // Only the standalone countdown, never start a screen or audio recording session.
        let countdown = ScreenRecordingCountdown()
        let (window, number) = countdown.makePanel(in: NSRect(x: 320, y: 320, width: 420, height: 320), language: .zhHans)
        number.title = "3"
        window.orderFrontRegardless()
        await motionPause(220)
        await recordMotion("countdown", window, [(700, "two", { number.title = "2" }), (700, "one", { number.title = "1" })])
        window.close()
        await motionOverflow()
        await motionPin()
    }

    private func motionOverflow() async {
        let items = ["folder", "safari", "calendar", "music.note", "gearshape"].enumerated().map { index, symbol in
            let snapshot = StatusBarWindowSnapshot(windowID: UInt32(700 + index), ownerPID: getpid(), ownerName: symbol,
                bounds: CGRect(x: 0, y: 0, width: 42, height: 24), isOnscreen: true)
            return CapturedOverflowItem(snapshot: snapshot, image: nil, fallbackAppIcon: nil,
                fallbackSymbolName: symbol, resolvedAppName: symbol, resolvedPID: getpid(), axMenuBarItem: nil)
        }
        let view = OverflowShelfPanelView(state: appState, items: items, isLoading: false,
            hasScreenRecording: true, hasAccessibility: true, forwardingFeedback: nil, isSettingsPreview: false,
            onClickItem: { _, _, _, _ in }, onClose: {}, onCloseButtonFrameChange: { _ in }, onYieldNativeBar: {},
            onRefresh: {}, onOpenSettings: {}, onRequestScreenRecording: {}, onRequestAccessibility: {})
        let panel = motionPanel(view, width: 530, height: 90)
        defer { panel.close() }
        await motionPause(350)
        func tiles(_ view: NSView) -> [OverflowClickCatcherNSView] {
            if let tile = view as? OverflowClickCatcherNSView { return [tile] }
            return view.subviews.flatMap { tiles($0) }
        }
        guard let root = panel.contentView else { return }
        var steps: [MotionStep] = []
        let buttons = tiles(root)
        if buttons.count != items.count { recordAssertionFailure("motion overflow missing tiles") }
        for tile in buttons {
            steps.append((260, "press", { tile.onPressChanged?(true) }))
            steps.append((180, "release", { tile.onPressChanged?(false) }))
        }
        await recordMotion("overflow", panel, steps)
    }

    private func motionPin() async {
        let pin = ScreenshotPinWindowController()
        let image = NotchNowPlayingArtworkFactory.previewCover(variant: 0).image
        pin.present(image: image, at: NSRect(x: 320, y: 320, width: 300, height: 300), language: .zhHans)
        defer { pin.close() }
        await motionPause(250)
        guard let panel = NSApp.windows.compactMap({ $0 as? ScreenshotReferencePanel }).first(where: { $0.isVisible }),
              let root = panel.contentView else {
            recordAssertionFailure("motion pin missing")
            return
        }
        func hover(_ entered: Bool) {
            let type: NSEvent.EventType = entered ? .mouseEntered : .mouseExited
            if let event = NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil) {
                if entered { root.mouseEntered(with: event) } else { root.mouseExited(with: event) }
            }
        }
        await recordMotion("pin", panel, [
            (400, "enter", { hover(true) }), (510, "exit", { hover(false) }),
            (35, "reverse", { hover(true) }), (500, "leave", { hover(false) })
        ])
    }

    private func motionClipboard() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SaumMotion-\(UUID().uuidString)")
        let store = ClipboardHistoryStore(directoryURL: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: board)
        let prefs = appState.prefs
        defer { appState.prefs = prefs }
        do {
            try await store.openIfNeeded()
            for value in ["Saum", "#34C759", "https://example.com"] {
                if let item = ClipboardItem.makeText(value, sourceAppName: "Saum", sourceAppBundleID: Bundle.main.bundleIdentifier) {
                    _ = try await store.upsert(item)
                }
            }
            appState.prefs.clipboardHistoryEnabled = true
            monitor.sync(prefs: appState.prefs, isBenchMode: false)
            for _ in 0..<40 where !monitor.hasVerifiedStoreContents { await motionPause(25) }
            let view = ClipboardPanelView(monitor: monitor, appState: appState, onSelect: { _, _ in },
                onCopyOnly: { _ in }, onSendToDropShelf: { _ in }, onEnable: {}, onSettings: {}, onClose: {})
            let panel = motionPanel(view, width: 580, height: 440)
            await motionPause(250)
            await recordMotion("clipboard", panel, [
                (450, "pause", { monitor.updateRecording(.pause(.untilUnlock)) }),
                (720, "resume", { monitor.updateRecording(.resume) }),
                (610, "timed", { monitor.updateRecording(.pause(.until(Date().addingTimeInterval(600)))) }),
                (640, "resume", { monitor.updateRecording(.resume) })
            ])
            if !monitor.recording.canRecord { recordAssertionFailure("motion clipboard failed to resume") }
            panel.close()
        } catch {
            recordAssertionFailure("motion clipboard \(error)")
        }
        monitor.stop()
        await store.close()
    }
}
