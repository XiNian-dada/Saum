import AppKit
import CoreAudio
import SwiftUI
import SaumCore

extension NotchIslandController {
    // MARK: - On-Demand CoreAudio Output Switcher & Hardware Mic Mute

    func refreshAudioRoutingSnapshot() {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        model.audioRoutingSnapshot = audioRoutingController.refreshSnapshot()
    }

    func audioOutputDevicesForMenu() -> [AudioOutputDeviceInfo] {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return [] }
        let snapshot = audioRoutingController.refreshSnapshot()
        model.audioRoutingSnapshot = snapshot
        return snapshot.outputDevices
    }

    func selectAudioOutputDevice(id: UInt32) {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        performNotchHaptic(.alignment)
        model.audioRoutingSnapshot = audioRoutingController.selectOutputDevice(id: AudioDeviceID(id))
    }

    func toggleDefaultMicMute() {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        performNotchHaptic(.alignment)
        model.audioRoutingSnapshot = audioRoutingController.toggleDefaultInputMute()
    }

    func setAudioOutputMenuPresented(_ presented: Bool) {
        isAudioOutputMenuPresented = presented
        if presented {
            hoverLeaveTask?.cancel()
            hoverLeaveTask = nil
            syncPanelMousePassThrough()
        } else {
            evaluatePointerLocation()
            syncPanelMousePassThrough()
        }
    }

    // MARK: - Pre-Meeting Notch Mirror (Lazy Camera, Instant Teardown)

    func openMirror() {
        guard isSurfaceActive else { return }
        let previousPhase = model.phase
        let previousWidth = model.currentWidth
        let previousHeight = model.currentHeight
        resetRubberBandStretch(animated: false)
        cancelTransientPhaseTasks(includeDelayedNotifications: true, includeNowPlayingTick: true)
        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)
        notificationIcons.removeAll(keepingCapacity: false)

        let isLateralSheetSwap = (previousPhase == .expanded || previousPhase == .nowPlaying || previousPhase == .dropShelf)
        withAnimation(notchAnimation(isLateralSheetSwap ? SaumMotion.Notch.morph : SaumMotion.Notch.expand)) {
            model.clearTransientPayloads([.allTransients, .expandedControls])
            model.phase = .mirror
        }
        armCardShrinkAnchorIfNeeded(
            fromPreviousPhase: previousPhase,
            previousWidth: previousWidth,
            previousHeight: previousHeight
        )
        syncPanelMousePassThrough()
        if !isPreviewSurface && !appState.suppressPreferencesPersistence {
            installDismissMonitors()
        }
    }

    func stopMirrorIfNeeded() {
        guard mirrorController.isCameraActiveForPrivacySuppression || mirrorController.status != .idle else { return }
        if mirrorController.isCameraActiveForPrivacySuppression {
            mirrorPrivacySuppressionUntil = ContinuousClock.now + .seconds(2)
        }
        mirrorController.stop()
    }

    func shouldSuppressCameraPrivacyNotice() -> Bool {
        if mirrorController.isCameraActiveForPrivacySuppression { return true }
        if let until = mirrorPrivacySuppressionUntil, ContinuousClock.now < until {
            return true
        }
        return false
    }

    // MARK: - Drop Shelf Video to GIF Export

    func exportDropShelfItemToGIF(_ item: NotchDropItem) {
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        guard !item.isDirectory, GIFExportPolicy.isSupportedVideoExtension(item.url.pathExtension) else { return }
        dropShelfGIFExportTask?.cancel()
        showDropShelfTransientStatus(appState.t("notch.drop.exporting_gif"))
        let sourceURL = item.url
        dropShelfGIFExportTask = Task { [weak self] in
            do {
                let gifURL = try await RecordingGIFExporter.exportGIF(from: sourceURL)
                guard !Task.isCancelled, let self else { return }
                self.dropShelfGIFExportTask = nil
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([gifURL as NSURL])
                if self.model.phase == .dropShelf {
                    self.handleDroppedFiles([gifURL])
                    self.showDropShelfTransientStatus(self.appState.t("notch.drop.gif_ready"))
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([gifURL])
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.dropShelfGIFExportTask = nil
                if self.model.phase == .dropShelf {
                    self.showDropShelfTransientStatus(self.appState.t("notch.drop.gif_failed"))
                }
            }
        }
    }
}
