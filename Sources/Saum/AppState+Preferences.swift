import Foundation

extension AppState {
    public func flushPendingPreferencesSave() {
        guard !suppressPreferencesPersistence else {
            pendingPrefsSaveTask?.cancel()
            pendingPrefsSaveTask = nil
            return
        }
        if pendingPrefsSaveTask != nil {
            pendingPrefsSaveTask?.cancel()
            pendingPrefsSaveTask = nil
            prefs.save()
        }
    }

    func schedulePreferencesSave() {
        guard !suppressPreferencesPersistence else { return }
        pendingPrefsSaveTask?.cancel()
        let snapshot = prefs
        pendingPrefsSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            snapshot.save()
            self?.pendingPrefsSaveTask = nil
        }
    }

}
