import AppKit
import SwiftUI

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    /// Continue in the search scenario's live settings window before its owner closes it.
    func motionSettingsPreview(_ window: NSWindow) async {
        guard appState.suppressPreferencesPersistence, window.isVisible, let root = window.contentView else {
            recordAssertionFailure("settings-preview requires an isolated benchmark and a visible settings window")
            return
        }
        let previousSection = appState.selectedSettingsSection
        defer { appState.selectedSettingsSection = previousSection }

        guard let item = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "settings.notch" }),
              let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
            recordAssertionFailure("settings-preview could not select the notch toolbar item")
            return
        }
        await motionPause(450)

        guard let preview = appState.motionBindings?.settingsPreview,
              let scroll = findScrollView(in: root), let document = scroll.documentView else {
            recordAssertionFailure("Missing settings preview controls")
            return
        }
        let original = preview.wrappedValue
        defer { preview.wrappedValue = original }
        func setExpanded(_ expanded: Bool) {
            withAnimation(SaumMotion.disclosure) { preview.wrappedValue = expanded }
        }
        func scrollToEnd() {
            let clip = scroll.contentView
            let bottom = max(document.bounds.minY, document.bounds.maxY - clip.bounds.height)
            clip.scroll(to: NSPoint(x: 0, y: document.isFlipped ? bottom : document.bounds.minY))
            scroll.reflectScrolledClipView(clip)
        }
        preview.wrappedValue = false
        await motionPause(300)
        scrollToEnd()
        await motionPause(400)
        let height = document.bounds.height
        func verify(_ expanded: Bool) {
            if preview.wrappedValue != expanded || (document.bounds.height > height + 10) != expanded {
                self.recordAssertionFailure("Settings disclosure layout mismatch expanded=\(expanded)")
            }
        }
        await recordMotion("settings-preview", window, [
            (480, "preview-open", { setExpanded(true) }),
            (600, "verify-open", { verify(true) }),
            (350, "preview-last-categories", { scrollToEnd() }),
            (650, "preview-close", { setExpanded(false) }),
            (550, "verify-closed", { verify(false) }),
            (420, "preview-reopen", { setExpanded(true) }),
            (140, "reverse-close", { setExpanded(false) }),
            (650, "verify-final", { verify(false) })
        ])
    }
}
