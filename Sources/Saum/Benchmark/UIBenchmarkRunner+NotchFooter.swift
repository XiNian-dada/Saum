import AppKit
import SaumCore

extension UIBenchmarkRunner {
    func auditBusyNotchFooter(_ preview: NotchIslandController, view: NSView) async {
        let model = preview.model
        let savedTimer = model.activeTimer
        let savedAwake = model.keepAwakeState
        let savedTrack = model.nowPlayingTrack
        let savedTools = appState.prefs.notchPinnedTools
        defer {
            model.activeTimer = savedTimer
            model.keepAwakeState = savedAwake
            model.nowPlayingTrack = savedTrack
            appState.prefs.notchPinnedTools = savedTools
        }
        appState.prefs.notchPinnedTools = [.screenshot, .shelf, .mirror, .timer]
        model.activeTimer = NotchTimerState(totalDuration: 7_200)
        model.keepAwakeState = KeepAwakeState(mode: .indefinite(startedAt: Date()))
        model.nowPlayingTrack = NowPlayingTrack(
            source: .appleMusic, trackID: "preview", title: "Saum", artist: "Saum",
            duration: 180, elapsedAtSnapshot: 30, isPlaying: true
        )
        try? await Task.sleep(for: .milliseconds(350))
        view.window?.layoutIfNeeded()
        view.window?.displayIfNeeded()
        captureViewSnapshot(view, filename: "va_08_notch_expanded_busy_footer.png")
    }
}
