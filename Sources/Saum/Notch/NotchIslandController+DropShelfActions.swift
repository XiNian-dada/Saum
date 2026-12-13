import AppKit
import Quartz
import SwiftUI

@MainActor
final class DropShelfTileActions: NSView, @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate {
    private var previewURL: URL?
    private var previewLease: UUID?

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func showPreview(url: URL) {
        guard !NotchDropShelfOutgoingDragState.isBenchMode, let window, let panel = QLPreviewPanel.shared() else { return }
        if let previewLease { DropShelfFileAccess.release(previewLease) }
        previewURL = url
        previewLease = DropShelfFileAccess.retain([url])
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(self)
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { previewURL != nil }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
            previewURL = nil
            if let previewLease { DropShelfFileAccess.release(previewLease) }
            previewLease = nil
        }
    }

    func share(urls: [URL]) {
        guard !NotchDropShelfOutgoingDragState.isBenchMode, window != nil else { return }
        DropShelfSharingSession.show(urls: urls, anchor: self)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int { 1 }

    func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        (previewURL ?? URL(fileURLWithPath: "/")) as NSURL
    }

}

struct DropShelfTileAnchor: NSViewRepresentable {
    let actions: DropShelfTileActions

    func makeNSView(context: Context) -> DropShelfTileActions { actions }

    func updateNSView(_ nsView: DropShelfTileActions, context: Context) {}
}

extension NotchIslandController {
    func addFilesToDropShelf() {
        guard !isPreviewSurface else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            self?.handleDroppedFiles(panel.urls, fromDragDrop: false)
        }
    }
}
