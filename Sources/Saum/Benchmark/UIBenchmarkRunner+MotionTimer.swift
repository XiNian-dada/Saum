import AppKit
import SaumCore
import SwiftUI

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionTimer(_ c: NotchIslandController, _ island: NSWindow) async {
        let originalTimer = c.model.activeTimer
        let originalKeepAwake = c.model.keepAwakeState
        let originalPrivacy = c.model.privacySensorSnapshot
        let originalPhase = c.model.phase
        defer {
            c.cancelTimer()
            c.model.activeTimer = originalTimer
            c.model.keepAwakeState = originalKeepAwake
            c.model.privacySensorSnapshot = originalPrivacy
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
            (620, "timer-presets-check", {
                if !c.model.showTimerPresetBar { self.recordAssertionFailure("timer presets did not open") }
            }),
            (480, "keep-awake-presets", { c.toggleKeepAwakePresetBar() }),
            (620, "keep-awake-presets-check", {
                if !c.model.showKeepAwakePresetBar || c.model.showTimerPresetBar {
                    self.recordAssertionFailure("keep-awake presets did not replace timer presets")
                }
            }),
            (480, "synthetic-keep-awake", {
                let start = Date()
                c.model.keepAwakeState = KeepAwakeState(
                    mode: .timed(duration: 1800, startedAt: start, endDate: start.addingTimeInterval(1800))
                )
                c.model.showKeepAwakePresetBar = false
            }),
            (650, "keep-awake-state-check", {
                if c.model.keepAwakeState == nil { self.recordAssertionFailure("synthetic keep-awake state missing") }
            }),
            (450, "keep-awake-ended", { c.model.keepAwakeState = nil }),
            (450, "timer-presets-return", { c.toggleTimerPresetBar() }),
            (500, "short-timer", { c.startTimer(duration: 2.4) }),
            (1050, "countdown-check", {
                if c.model.activeTimer == nil { self.recordAssertionFailure("short timer finished before countdown sample") }
            }),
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
        await recordMotion("privacy", island, [
            (450, "camera-active", {
                withAnimation(c.notchAnimation(SaumMotion.Notch.morph)) {
                    c.model.privacySensorSnapshot = PrivacySensorSnapshot(cameraActive: true, cameraDeviceName: "Sample camera")
                }
            }),
            (650, "camera-check", {
                if !c.model.showsPrivacyDotOnRightEar { self.recordAssertionFailure("camera privacy dot not visible") }
            }),
            (470, "microphone-and-screen-active", {
                withAnimation(c.notchAnimation(SaumMotion.Notch.morph)) {
                    c.model.privacySensorSnapshot = PrivacySensorSnapshot(
                        microphoneActive: true, microphoneDeviceName: "Sample microphone",
                        screenRecordingActive: true, screenRecordingSourceName: "Sample display"
                    )
                }
            }),
            (650, "multiple-sensors-check", {
                let sample = c.model.privacySensorSnapshot
                if !sample.microphoneActive || !sample.screenRecordingActive || sample.cameraActive {
                    self.recordAssertionFailure("multiple privacy sensor sample not applied")
                }
            }),
            (470, "all-sensors-active", {
                withAnimation(c.notchAnimation(SaumMotion.Notch.morph)) {
                    c.model.privacySensorSnapshot = PrivacySensorSnapshot(
                        cameraActive: true, cameraDeviceName: "Sample camera",
                        microphoneActive: true, microphoneDeviceName: "Sample microphone",
                        screenRecordingActive: true, screenRecordingSourceName: "Sample display"
                    )
                }
            }),
            (650, "all-sensors-check", {
                if !c.model.privacySensorSnapshot.hasAnyActive {
                    self.recordAssertionFailure("privacy sensor indicators disappeared")
                }
            }),
            (470, "sensors-clear", {
                withAnimation(c.notchAnimation(SaumMotion.Notch.morph)) {
                    c.model.privacySensorSnapshot = PrivacySensorSnapshot()
                }
            }),
            (600, "clear-check", {
                if c.model.showsPrivacyDotOnRightEar { self.recordAssertionFailure("privacy dot remained after sample cleared") }
            })
        ])
    }
}
