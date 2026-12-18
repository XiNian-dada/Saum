import AppKit
import SwiftUI
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionClipboardDetails() async {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaumMotion-\(UUID().uuidString)", isDirectory: true)
        let store = ClipboardHistoryStore(directoryURL: folder)
        let board = NSPasteboard.withUniqueName()
        let preferences = appState.prefs
        defer {
            appState.prefs = preferences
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
            monitor.sync(prefs: appState.prefs, isBenchMode: false)
            for _ in 0..<40 where !monitor.hasVerifiedStoreContents { await motionPause(25) }
            guard monitor.hasVerifiedStoreContents else {
                recordAssertionFailure("motion clipboard store did not load")
                monitor.stop()
                await store.close()
                return
            }

            let view = ClipboardPanelView(
                monitor: monitor, appState: appState,
                onSelect: { _, _ in }, onCopyOnly: { _ in }, onSendToDropShelf: { _ in },
                onEnable: {}, onSettings: {}, onClose: {}
            )
            let panel = motionPanel(view, width: 580, height: 440)
            panel.ignoresMouseEvents = false
            panel.makeKeyAndOrderFront(nil)
            await motionPause(450)

            func pressKey(_ keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = []) {
                guard let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
                ) else { return }
                panel.sendEvent(event)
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
                (400, "check-pin-visible", {
                    if !monitor.items.contains(where: \.isPinned) {
                        self.recordAssertionFailure("motion clipboard pin did not persist")
                    }
                }),
                (620, "show-pinned", { pressKey(124, characters: "\u{F703}", modifiers: .command) }),
                (620, "return-to-history", { pressKey(123, characters: "\u{F702}", modifiers: .command) })
            ]
            await recordMotion("clipboard-details", panel, steps)
            panel.close()
        } catch {
            recordAssertionFailure("motion clipboard details \(error)")
        }
        monitor.stop()
        await store.close()
    }
}
