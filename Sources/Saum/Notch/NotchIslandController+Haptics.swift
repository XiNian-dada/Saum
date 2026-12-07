import AppKit

@MainActor
func performNotchHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern, enabled: Bool) {
    guard enabled else { return }
    NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
}

extension NotchIslandController {
    func performNotchHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
