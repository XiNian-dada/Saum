import AppKit
import SwiftUI
import SaumCore

/// Compares normal and reduced-motion notch transitions side by side. A mismatch
/// reports its side and expected phase so the matching timeline is easy to inspect.
@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionAccessibility() async {
        let normal = NotchIslandController(appState: appState, isEmbeddedShowcase: true)
        let reduced = NotchIslandController(appState: appState, isEmbeddedShowcase: true)
        let controllers = [normal, reduced]
        let comparison = HStack(alignment: .top, spacing: 16) {
            motionAccessibilityColumn(normal, reduceMotionOverride: false)
            motionAccessibilityColumn(reduced, reduceMotionOverride: true)
        }
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .dark)
        let panel = motionPanel(comparison, width: 1136, height: 520)
        panel.appearance = NSAppearance(named: .darkAqua)
        defer {
            for controller in controllers { controller.teardownEmbeddedShowcase() }
            panel.close()
        }

        func preview(_ effect: NotchPreviewEffect) {
            for (index, controller) in controllers.enumerated() {
                controller.motionAccessibilityOverride = index == 1
                controller.model.reduceAudioPreviewMotion = index == 1
                controller.playEmbeddedShowcase(effect)
            }
        }
        func update(_ action: (NotchIslandController) -> Void) {
            for controller in controllers { action(controller) }
        }
        func dismiss() {
            update { $0.showEmbeddedDisabledNotch() }
        }
        func check(_ phase: NotchIslandPhase) {
            for (index, controller) in controllers.enumerated() {
                if controller.model.phase != phase {
                    self.recordAssertionFailure(
                        "accessibility side=\(index) expected=\(phase) actual=\(controller.model.phase)"
                    )
                } else if phase != .collapsed, controller.model.currentHeight <= controller.model.notchHeight {
                    self.recordAssertionFailure(
                        "accessibility side=\(index) phase=\(phase) unexpanded height=\(controller.model.currentHeight)"
                    )
                }
            }
        }

        log("MOTION_ACCESSIBILITY left=normal right=reduced override=benchmark-local")
        preview(.expand)
        dismiss()
        await motionPause(400)
        await recordMotion("accessibility", panel, [
            (450, "expand", { preview(.expand) }),
            (650, "expand-check", { check(.expanded) }),
            (300, "rubber-stretch", { update { $0.handleRubberBandChange(18, isDiscreteWheel: false) } }),
            (450, "rubber-release", { update { $0.resetRubberBandStretch(animated: true) } }),
            (450, "collapse", { update { $0.previewCollapse() } }),
            (100, "reverse-expand", { update { $0.previewExpand() } }),
            (650, "reverse-check", { check(.expanded) }),
            (350, "collapsed", { dismiss() }),
            (550, "volume-rise", { preview(.volumeUp) }),
            (950, "volume-muted", { update { $0.presentVolumeHUD(.init(level: 0.74, isMuted: true)) } }),
            (650, "brightness", { preview(.brightnessDisplay) }),
            (900, "brightness-check", { check(.volumeHUD) }),
            (400, "hud-dismiss", { dismiss() }),
            (600, "usb-mounted", { preview(.usbDrive) }),
            (1200, "usb-check", { check(.usbConnection) }),
            (350, "usb-dismiss", { dismiss() }),
            (600, "download-progress", { preview(.downloadProgress) }),
            (1100, "download-complete", {
                update { controller in
                    guard var item = controller.model.downloadCardItem else {
                        self.recordAssertionFailure("accessibility missing download fixture")
                        return
                    }
                    item.phase = .completed
                    item.bytesReceived = item.totalBytes ?? item.bytesReceived
                    item.bytesPerSecond = nil
                    item.updatedAt = .now
                    item.completedAt = .now
                    controller.showDownload(item)
                }
            }),
            (1200, "download-check", { check(.downloadProgress) }),
            (350, "download-dismiss", { dismiss() }),
            (600, "notifications", { preview(.notificationPair) }),
            (1300, "notifications-dismiss", { update { $0.dismissAllNotifications(userInitiated: true) } }),
            (600, "lyrics", {
                preview(.nowPlaying)
                update { controller in
                    if !controller.model.showLyrics { controller.toggleNowPlayingLyrics() }
                }
            }),
            (1800, "lyrics-hide", { update { $0.toggleNowPlayingLyrics() } }),
            (700, "lyrics-show", { update { $0.toggleNowPlayingLyrics() } }),
            (1800, "music-check", { check(.nowPlaying) }),
            (350, "music-dismiss", { dismiss() }),
            (600, "airpods-sequence", { preview(.airPodsConnect) }),
            (900, "airpods-check", { check(.audioConnection) }),
            (1500, "airpods-dismiss", { dismiss() }),
            (600, "airpods-case", { preview(.airPodsCaseOpen) }),
            (5800, "airpods-case-dismiss", { dismiss() }),
            (600, "timer-complete", { preview(.timerComplete) }),
            (1500, "timer-check", { check(.systemEvent) }),
            (350, "cancel", { dismiss() }),
            (700, "cancel-check", { check(.collapsed) })
        ])
    }

    private func motionAccessibilityColumn(
        _ controller: NotchIslandController,
        reduceMotionOverride: Bool
    ) -> some View {
        controller.makeEmbeddedSurfaceView(reduceMotionOverride: reduceMotionOverride)
            .frame(width: 544, height: 488, alignment: .top)
    }
}
