import AppKit
import SaumCore

extension UIBenchmarkRunner {
    func auditDownloadHandoff() async {
        guard appState.hasHardwareNotchScreen, let hooks = featureHooks else { return }
        appState.onPreviewNotchEffect?(.downloadProgress)
        defer { hooks.endSettingsPreview() }
        guard let preview = hooks.settingsPreviewController(),
              let view = preview.panelContentViewForBench,
              var item = preview.model.downloadCardItem else {
            recordAssertionFailure("Download preview unavailable")
            return
        }
        item.displayName = "Saum-Developer-Preview-Universal-macOS-Apple-Silicon.dmg"
        preview.showDownload(item)
        try? await Task.sleep(for: .milliseconds(450))
        captureViewSnapshot(view, filename: "va_download_progress.png")
        item.phase = .completed
        item.bytesReceived = item.totalBytes ?? item.bytesReceived
        item.completedAt = .now
        preview.showDownload(item)
        try? await Task.sleep(for: .milliseconds(400))
        captureViewSnapshot(view, filename: "va_download_complete.png")

        preview.previewFocusHUD()
        guard preview.model.phase == .focusHUD else {
            recordAssertionFailure("Focus HUD did not appear before download handoff")
            return
        }
        try? await Task.sleep(for: .milliseconds(340))
        captureViewSnapshot(view, filename: "va_download_focus.png")
        preview.pendingCompletedDownload = item
        preview.collapse()
        try? await Task.sleep(for: .milliseconds(340))
        captureViewSnapshot(view, filename: "va_download_handoff.png")
        if preview.model.phase != .downloadProgress || preview.model.downloadCardItem != item || preview.pendingCompletedDownload != nil {
            recordAssertionFailure("Pending download did not replace the outgoing card")
        }
        preview.pendingCompletedDownload = item
        preview.collapse(userInitiated: true)
        if preview.model.phase != .collapsed || preview.pendingCompletedDownload != nil {
            recordAssertionFailure("Manual dismissal replayed a queued download")
        }
        item.completedAt = Date.now.addingTimeInterval(-31)
        preview.pendingCompletedDownload = item
        preview.collapse()
        if preview.model.phase != .collapsed || preview.pendingCompletedDownload != nil {
            recordAssertionFailure("Expired download survived collapse")
        }
    }
}
