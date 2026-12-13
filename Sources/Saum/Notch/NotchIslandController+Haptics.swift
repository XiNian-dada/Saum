import AppKit

@MainActor
func performNotchHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern, enabled: Bool) {
    guard enabled, let state = AppDelegate.sharedDelegate.appState,
          state.prefs.hapticFeedbackEnabled, !state.suppressPreferencesPersistence else { return }
    NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
}

extension NotchIslandController {
    func performNotchHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence, appState.prefs.hapticFeedbackEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
