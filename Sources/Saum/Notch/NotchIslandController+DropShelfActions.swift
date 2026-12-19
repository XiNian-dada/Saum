import AppKit
import Quartz
import SwiftUI

/// Architecture: Hosts Quick Look, sharing, and open-panel anchors used by Drop Shelf tiles.
/// Geometry invariant: Anchor views are hit-test transparent and inherit the tile's layout without resizing it.
/// Lifecycle invariant: Preview leases are released when the panel or anchor is dismantled.
/// Troubleshooting: Check first responder status, preview lease ownership, and panel data source identity.

@MainActor
final class DropShelfTileActions: NSView, @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate {
    private var previewURLs: [URL] = []
    private var previewLease: UUID?
    private weak var previewPanel: QLPreviewPanel?
    private static weak var active: DropShelfTileActions?
    var selectedURLs: [URL] = []

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func focusSelection() {
        guard !NotchDropShelfOutgoingDragState.isBenchMode, let window, window.canBecomeKey else { return }
        window.makeKey()
        window.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49, event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty,
              let window, event.window === window, window.isKeyWindow, !selectedURLs.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if !event.isARepeat, !Self.dismissPreview(in: window) { showPreview(urls: selectedURLs) }
    }

    static func isPreviewing(in window: NSWindow?) -> Bool {
        guard let window, let active, active.window === window else { return false }
        return active.previewPanel?.isVisible == true
    }

    @discardableResult
    static func dismissPreview(in window: NSWindow?) -> Bool {
        guard isPreviewing(in: window), let active else { return false }
        active.closePreview()
        return true
    }

    func closePreview() {
        if let panel = previewPanel, panel.dataSource === self {
            panel.orderOut(nil)
            if panel.dataSource === self {
                panel.dataSource = nil
                panel.delegate = nil
            }
        }
        releasePreview()
    }

    func showPreview(urls: [URL]) {
        guard !NotchDropShelfOutgoingDragState.isBenchMode, let window, window.canBecomeKey,
              !urls.isEmpty, urls.allSatisfy(\.isFileURL), let panel = QLPreviewPanel.shared() else { return }
        focusSelection()
        guard window.firstResponder === self else { return }
        releasePreview()
        previewURLs = urls
        previewLease = DropShelfFileAccess.retain(urls)
        panel.updateController()
        guard panel.dataSource === self else {
            releasePreview()
            return
        }
        Self.active = self
        previewPanel = panel
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    private func releasePreview() {
        if Self.active === self { Self.active = nil }
        previewPanel = nil
        previewURLs = []
        if let previewLease { DropShelfFileAccess.release(previewLease) }
        previewLease = nil
    }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !previewURLs.isEmpty }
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
            releasePreview()
        }
    }

    func share(urls: [URL]) {
        guard !NotchDropShelfOutgoingDragState.isBenchMode, window != nil else { return }
        DropShelfSharingSession.show(urls: urls, anchor: self)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        previewURLs[index] as NSURL
    }

}

struct DropShelfTileAnchor: NSViewRepresentable {
    let actions: DropShelfTileActions
    var selectedURLs: [URL] = []

    func makeNSView(context: Context) -> DropShelfTileActions { actions }

    func updateNSView(_ nsView: DropShelfTileActions, context: Context) {
        nsView.selectedURLs = selectedURLs
    }

    static func dismantleNSView(_ nsView: DropShelfTileActions, coordinator: ()) {
        nsView.closePreview()
    }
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
