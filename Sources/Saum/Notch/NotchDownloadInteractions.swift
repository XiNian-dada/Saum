import AppKit
import SwiftUI
import SaumCore

extension NotchType {
    @MainActor
    static func appKitCaption(in environment: EnvironmentValues, monospacedDigits: Bool = false) -> NSFont {
        if #available(macOS 26, *) {
            let font = monospacedDigits ? caption.monospacedDigit() : caption
            return font.resolve(in: environment.fontResolutionContext).ctFont as NSFont
        }
        let size = NSFont.smallSystemFontSize
        return monospacedDigits ? .monospacedDigitSystemFont(ofSize: size, weight: .medium) : .systemFont(ofSize: size, weight: .medium)
    }
}

/// Architecture: Bridges SwiftUI download controls to native drag sessions and a compact selection menu.
/// Geometry invariant: Native overlays consume the control's existing frame and never alter card sizing.
/// Lifecycle invariant: Press state and outgoing-drag state reset on mouse-up or drag-session completion.
/// Troubleshooting: Check captured closures, drag threshold, and interaction callbacks before changing gestures.

struct NotchDownloadFileDragSource: NSViewRepresentable {
    let fileURL: () -> URL?
    let onReveal: () -> Void
    let onInteractionChanged: (Bool) -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.fileURL = fileURL
        view.onReveal = onReveal
        view.onInteractionChanged = onInteractionChanged
    }

    final class DragView: NSView, NSDraggingSource {
        var fileURL: (() -> URL?)?
        var onReveal: (() -> Void)?
        var onInteractionChanged: ((Bool) -> Void)?
        private var mouseDownPoint: NSPoint?
        private var pressedURL: (() -> URL?)?
        private var pressedReveal: (() -> Void)?
        private var didStartDrag = false

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = convert(event.locationInWindow, from: nil)
            pressedURL = fileURL
            pressedReveal = onReveal
            didStartDrag = false
            onInteractionChanged?(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didStartDrag, let start = mouseDownPoint else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - start.x, point.y - start.y) >= 4, let url = pressedURL?() else { return }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(NSRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36), contents: icon)
            didStartDrag = true
            NotchDropShelfOutgoingDragState.isDraggingOut = true
            beginDraggingSession(with: [item], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            guard !didStartDrag else { return }
            let reveal = pressedReveal
            pressedReveal = nil
            pressedURL = nil
            mouseDownPoint = nil
            onInteractionChanged?(false)
            if bounds.contains(convert(event.locationInWindow, from: nil)) { reveal?() }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            mouseDownPoint = nil
            pressedReveal = nil
            pressedURL = nil
            didStartDrag = false
            NotchDropShelfOutgoingDragState.isDraggingOut = false
            onInteractionChanged?(false)
        }
    }
}

struct NotchDownloadPicker: NSViewRepresentable {
    let items: [DownloadProgressItem]
    let displayed: DownloadProgressItem
    let otherCount: Int
    let accessibilityTitle: String
    let onSelect: (DownloadProgressItem) -> Void
    let onInteractionChanged: (Bool) -> Void

    func makeNSView(context: Context) -> PickerButton {
        let button = PickerButton()
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.target = button
        button.action = #selector(PickerButton.openMenu)
        return button
    }

    func updateNSView(_ button: PickerButton, context: Context) {
        button.font = NotchType.appKitCaption(in: context.environment, monospacedDigits: true)
        button.title = "+\(otherCount)"
        button.setAccessibilityLabel(accessibilityTitle)
        button.toolTip = accessibilityTitle
        button.items = items
        button.displayed = displayed
        button.onSelect = onSelect
        button.onInteractionChanged = onInteractionChanged
    }

    final class PickerButton: NSButton {
        var items: [DownloadProgressItem] = []
        var displayed: DownloadProgressItem?
        var onSelect: ((DownloadProgressItem) -> Void)?
        var onInteractionChanged: ((Bool) -> Void)?

        @objc func openMenu() {
            onInteractionChanged?(true)
            defer { onInteractionChanged?(false) }
            let menu = NSMenu()
            for item in items {
                let progress = item.percentInt.map { "\($0)%" } ?? item.formattedSizeSummary
                let row = NSMenuItem(title: "\(item.displayName)  ·  \(progress)", action: #selector(selectDownload(_:)), keyEquivalent: "")
                row.target = self
                row.representedObject = item
                row.state = item.id == displayed?.id && item.startedAt == displayed?.startedAt ? .on : .off
                menu.addItem(row)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.minY), in: self)
        }

        @objc private func selectDownload(_ sender: NSMenuItem) {
            guard let picked = sender.representedObject as? DownloadProgressItem,
                  items.contains(where: { $0.id == picked.id && $0.startedAt == picked.startedAt }) else { return }
            onSelect?(picked)
        }
    }
}
