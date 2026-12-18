import AppKit
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionRecordingHUD() async {
        guard let screen = NSScreen.main else {
            recordAssertionFailure("recording-hud missing main screen")
            return
        }
        let anchor = NSRect(x: screen.frame.midX - 320, y: screen.frame.midY - 90, width: 640, height: 180)
        let region = ScreenRecordingRegion(
            displayID: CGMainDisplayID(),
            displayLocalPointRect: NSRect(origin: .zero, size: anchor.size),
            globalAppKitRect: anchor,
            backingScale: screen.backingScaleFactor
        )
        let hud = ScreenRecordingHUDController()
        guard let window = hud.presentMotionBenchmark(region: region, language: .zhHans) else {
            recordAssertionFailure("recording-hud failed to present HUD window")
            return
        }
        defer { hud.closeMotionBenchmark() }
        await motionPause(220)
        log("MOTION_FIXTURE recording-hud synthetic=true capture=false audio=false")
        await recordMotion("recording-hud", window, [
            (260, "recording-pulse", {
                hud.updateMotionBenchmark(status: .recording, elapsedSeconds: 0, audioMuted: false)
            }),
            (780, "timer-tick", {
                hud.updateMotionBenchmark(status: .recording, elapsedSeconds: 1, audioMuted: false)
            }),
            (380, "audio-muted", {
                hud.updateMotionBenchmark(status: .recording, elapsedSeconds: 1, audioMuted: true)
            }),
            (400, "paused", {
                hud.updateMotionBenchmark(status: .paused, elapsedSeconds: 1, audioMuted: true)
            }),
            (620, "resumed", {
                hud.updateMotionBenchmark(status: .recording, elapsedSeconds: 2, audioMuted: true)
            }),
            (380, "pause-again", {
                hud.updateMotionBenchmark(status: .paused, elapsedSeconds: 2, audioMuted: true)
            }),
            (120, "reverse-resume", {
                hud.updateMotionBenchmark(status: .recording, elapsedSeconds: 2, audioMuted: true)
            }),
            (380, "audio-restored", {
                hud.updateMotionBenchmark(status: .recording, elapsedSeconds: 2, audioMuted: false)
            }),
            (420, "saving", {
                hud.updateMotionBenchmark(status: .finalizing, elapsedSeconds: 2, audioMuted: false)
            })
        ])
    }
}
