import AppKit
import SaumCore
import SwiftUI

/// Exercises preset replacement, short-timer completion, keep-awake, and privacy
/// indicators. Check the failing step and restored model state before adjusting timing.
@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionTimer(_ c: NotchIslandController, _ island: NSWindow) async {
        let restoreState = [
            benchmarkRestoration(c.model, \.activeTimer),
            benchmarkRestoration(c.model, \.keepAwakeState),
            benchmarkRestoration(c.model, \.privacySensorSnapshot)
        ]
        let originalPhase = c.model.phase
        defer {
            c.cancelTimer()
            restoreState.forEach { $0() }
            c.model.showTimerPresetBar = false
            c.model.showKeepAwakePresetBar = false
            c.model.phase = originalPhase
            c.model.clockTick = Date()
        }

        c.previewExpand()
        c.cancelTimer()
        c.model.keepAwakeState = nil
        c.model.privacySensorSnapshot = PrivacySensorSnapshot()
        await motionPause(350)
        await recordMotion("timer", island, [
            (450, "timer-presets", { c.toggleTimerPresetBar() }),
            motionCheck(620, "timer-presets-check", c.model.showTimerPresetBar, "timer presets did not open"),
            (480, "keep-awake-presets", { c.toggleKeepAwakePresetBar() }),
            motionCheck(620, "keep-awake-presets-check", c.model.showKeepAwakePresetBar && !c.model.showTimerPresetBar, "keep-awake presets did not replace timer presets"),
            (480, "synthetic-keep-awake", {
                let start = Date()
                c.model.keepAwakeState = KeepAwakeState(
                    mode: .timed(duration: 1800, startedAt: start, endDate: start.addingTimeInterval(1800))
                )
                c.model.showKeepAwakePresetBar = false
            }),
            motionCheck(650, "keep-awake-state-check", c.model.keepAwakeState != nil, "synthetic keep-awake state missing"),
            (450, "keep-awake-ended", { c.model.keepAwakeState = nil }),
            (450, "timer-presets-return", { c.toggleTimerPresetBar() }),
            (500, "short-timer", { c.startTimer(duration: 2.4) }),
            motionCheck(1050, "countdown-check", c.model.activeTimer != nil, "short timer finished before countdown sample"),
            (2100, "completion-check", {
                guard c.model.phase == .systemEvent, c.model.activeTimer == nil else {
                    self.recordAssertionFailure("short timer did not reach completion card")
                    return
                }
                guard case .timerComplete? = c.model.systemEvent else {
                    self.recordAssertionFailure("timer completion card has unexpected event")
                    return
                }
            }),
            (650, "completion-dismiss", { c.previewCollapse() })
        ])

        c.previewCollapse()
        c.model.privacySensorSnapshot = PrivacySensorSnapshot()
        await motionPause(350)
        func showPrivacy(_ sample: PrivacySensorSnapshot) {
            withAnimation(c.notchAnimation(SaumMotion.Notch.morph)) {
                c.model.privacySensorSnapshot = sample
            }
        }
        await recordMotion("privacy", island, [
            (450, "camera-active", {
                showPrivacy(PrivacySensorSnapshot(cameraActive: true, cameraDeviceName: "Sample camera"))
            }),
            motionCheck(650, "camera-check", c.model.showsPrivacyDotOnRightEar, "camera privacy dot not visible"),
            (470, "microphone-and-screen-active", {
                showPrivacy(PrivacySensorSnapshot(
                    microphoneActive: true, microphoneDeviceName: "Sample microphone",
                    screenRecordingActive: true, screenRecordingSourceName: "Sample display"
                ))
            }),
            (650, "multiple-sensors-check", {
                let sample = c.model.privacySensorSnapshot
                self.checkBenchmark(
                    sample.microphoneActive && sample.screenRecordingActive && !sample.cameraActive,
                    "multiple privacy sensor sample not applied"
                )
            }),
            (470, "all-sensors-active", {
                showPrivacy(PrivacySensorSnapshot(
                    cameraActive: true, cameraDeviceName: "Sample camera",
                    microphoneActive: true, microphoneDeviceName: "Sample microphone",
                    screenRecordingActive: true, screenRecordingSourceName: "Sample display"
                ))
            }),
            motionCheck(650, "all-sensors-check", c.model.privacySensorSnapshot.hasAnyActive, "privacy sensor indicators disappeared"),
            (470, "sensors-clear", {
                showPrivacy(PrivacySensorSnapshot())
            }),
            motionCheck(600, "clear-check", !c.model.showsPrivacyDotOnRightEar, "privacy dot remained after sample cleared")
        ])
    }
}
