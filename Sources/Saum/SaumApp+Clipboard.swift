import AppKit
import SaumCore

@MainActor
extension AppDelegate {
    func setupClipboard(state: AppState) {
        let monitor = ClipboardMonitor()
        clipboardMonitor = monitor
        let panel = ClipboardPanelController(monitor: monitor, appState: state)
        panel.onClose = { [weak self] in self?.scheduleAuxiliaryWindowReclaim() }
        panel.onSendToDropShelf = { [weak self] urls in
            self?.notchIslandController?.handleDroppedFiles(urls)
        }
        panel.onEnableClipboard = { [weak self] in
            guard let self, let state = self.appState else { return }
            state.prefs.clipboardHistoryEnabled = true
            self.syncClipboardState()
        }
        panel.onOpenSettings = { [weak self] in
            guard let state = self?.appState else { return }
            state.openSettings(section: .clipboard)
        }
        clipboardPanelController = panel
        syncClipboardState()
    }

    func syncClipboardState() {
        guard let state = appState else { return }
        clipboardMonitor?.sync(prefs: state.prefs, isBenchMode: isBenchMode)
        hotkeyManager.sync(prefs: state.prefs, isBenchMode: isBenchMode)
    }

    func toggleClipboardPanel() {
        clipboardPanelController?.toggle()
    }

    func tearDownClipboard() {
        clipboardPanelController?.tearDown()
        clipboardPanelController = nil
        clipboardMonitor?.stop()
        clipboardMonitor = nil
    }
}
