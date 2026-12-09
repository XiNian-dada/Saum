import AppKit
import SaumCore

extension AppDelegate {
    func configureCleaningModeCallbacks() {
        cleaningModeController.onActiveChanged = { [weak self] active in
            self?.notchIslandController?.setSuppressedForCleaningMode(active)
        }
    }

    @objc func toggleCleaningMode() {
        guard let state = appState, !isBenchMode, !state.suppressPreferencesPersistence else { return }
        if cleaningModeController.isActive {
            cleaningModeController.exit()
        } else {
            popover?.close()
            cleaningModeController.enter(language: state.language, suppressPreferencesPersistence: state.suppressPreferencesPersistence)
        }
    }
}
