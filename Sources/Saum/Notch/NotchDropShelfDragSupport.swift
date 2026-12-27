import AppKit
import SwiftUI
import SaumCore
import UniformTypeIdentifiers

func dropShelfFileIcon(at url: URL) -> CGImage? {
    guard !Task.isCancelled else { return nil }
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    var bounds = NSRect(x: 0, y: 0, width: 68, height: 68)
    guard let bitmap = icon.cgImage(forProposedRect: &bounds, context: nil, hints: nil) else { return nil }
    return makeSquareThumbnail(from: bitmap, pixelSide: 68, fillsBounds: false)
}

func makeSquareThumbnail(from image: CGImage, pixelSide: Int, fillsBounds: Bool = true) -> CGImage? {
    let side = CGFloat(pixelSide)
    let width = CGFloat(image.width)
    let height = CGFloat(image.height)
    guard width > 0, height > 0,
          let context = CGContext(data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let scale = fillsBounds ? max(side / width, side / height) : min(side / width, side / height)
    let drawWidth = width * scale
    let drawHeight = height * scale
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: (side - drawWidth) * 0.5, y: (side - drawHeight) * 0.5, width: drawWidth, height: drawHeight))
    return context.makeImage()
}

/// AppKit container view hosting the Notch SwiftUI hierarchy and receiving native macOS file drags
/// directly over the notch peninsula with zero idle CPU overhead.
@MainActor
final class NotchDropHostingContainerView: NSView {
    private var pointerArea: NSTrackingArea?
    var onPointerBoundary: (() -> Void)? {
        didSet {
            if let pointerArea { removeTrackingArea(pointerArea) }
            pointerArea = nil
            guard onPointerBoundary != nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            pointerArea = area
        }
    }

    override func mouseEntered(with event: NSEvent) { onPointerBoundary?() }
    override func mouseExited(with event: NSEvent) { onPointerBoundary?() }

    var isDropEnabled: () -> Bool = { false }
    var isDropPointAccepted: (CGPoint) -> Bool = { _ in true }
    var onDragHoverChanged: ((Bool) -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    private var isDropActive = false
    private var cachedDragSequence: Int = -1
    private var cachedDragAccepted = false

    static let acceptedDraggedTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        NSPasteboard.PasteboardType("public.file-url"),
        NSPasteboard.PasteboardType("NSFilenamesPboardType")
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(Self.acceptedDraggedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = canAccept(sender) && isDropPointAccepted(screenPoint(for: sender))
        guard isDropEnabled(), accepted else {
            if isDropActive {
                isDropActive = false
                onDragHoverChanged?(false)
            }
            return []
        }
        if !isDropActive {
            isDropActive = true
            onDragHoverChanged?(true)
        }
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = canAccept(sender) && isDropPointAccepted(screenPoint(for: sender))
        guard isDropEnabled(), accepted else {
            if isDropActive {
                isDropActive = false
                onDragHoverChanged?(false)
            }
            return []
        }
        if !isDropActive {
            isDropActive = true
            onDragHoverChanged?(true)
        }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if isDropActive {
            isDropActive = false
            onDragHoverChanged?(false)
        }
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        cachedDragSequence = -1
        cachedDragAccepted = false
        if isDropActive {
            isDropActive = false
            onDragHoverChanged?(false)
        }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer {
            cachedDragSequence = -1
            cachedDragAccepted = false
            if isDropActive {
                isDropActive = false
                onDragHoverChanged?(false)
            }
        }
        guard isDropEnabled(), isDropPointAccepted(screenPoint(for: sender)) else { return false }
        let urls = extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    private func screenPoint(for info: any NSDraggingInfo) -> CGPoint {
        window?.convertPoint(toScreen: info.draggingLocation) ?? info.draggingLocation
    }

    private func canAccept(_ info: any NSDraggingInfo) -> Bool {
        let seq = info.draggingSequenceNumber
        if seq == cachedDragSequence { return cachedDragAccepted }
        let pb = info.draggingPasteboard
        let accepted = pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || (pb.types?.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType")) == true)
        cachedDragSequence = seq
        cachedDragAccepted = accepted
        return accepted
    }

    private func extractFileURLs(from info: any NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        if let objects = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !objects.isEmpty {
            return objects.filter(\.isFileURL)
        }
        if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String], !paths.isEmpty {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return []
    }
}

/// Tracks whether an outgoing drag session originated from inside the Drop Shelf so the shelf
/// never re-targets or swallows its own dragged-out files.
@MainActor
enum NotchDropShelfOutgoingDragState {
    static var isDraggingOut = false
    static var isBenchMode: Bool {
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--ui-bench") || $0 == "--benchmark" }
    }

    static func performPickupHaptic(isBenchMode: Bool) {
        guard !isBenchMode, !Self.isBenchMode else { return }
        performNotchHaptic(.alignment, enabled: true)
    }
}

/// Native file dragging with Finder-style multi-item previews and tactile press callbacks.
struct NotchNativeFileDragOverlay: NSViewRepresentable {
    let urls: [URL]
    let previewIcons: [NSImage?]
    let onTap: (() -> Void)?
    var onCommandClick: (() -> Void)? = nil
    var onPressChanged: ((Bool) -> Void)? = nil
    var isBenchMode = false
    func makeNSView(context: Context) -> DragSourceNSView {
        let view = DragSourceNSView()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ nsView: DragSourceNSView, context: Context) {
        nsView.urls = urls
        nsView.previewIcons = previewIcons
        nsView.onTap = onTap
        nsView.onCommandClick = onCommandClick
        nsView.onPressChanged = onPressChanged
        nsView.isBenchMode = isBenchMode
    }

    final class DragSourceNSView: NSView, NSDraggingSource {
        var urls: [URL] = []
        var previewIcons: [NSImage?] = []
        var onTap: (() -> Void)?
        var onCommandClick: (() -> Void)?
        var onPressChanged: ((Bool) -> Void)?
        var isBenchMode = false
        private var mouseDownPoint: NSPoint?
        private var didStartDrag = false
        private var didCommandClick = false
        private var dragLease: UUID?

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = convert(event.locationInWindow, from: nil)
            didStartDrag = false
            didCommandClick = event.modifierFlags.contains(.command)
            if didCommandClick {
                onCommandClick?()
                return
            }
            onPressChanged?(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didStartDrag, !urls.isEmpty, let start = mouseDownPoint else { return }
            let current = convert(event.locationInWindow, from: nil)
            let dist = hypot(current.x - start.x, current.y - start.y)
            guard dist >= 4.0 else { return }

            didStartDrag = true
            dragLease = DropShelfFileAccess.retain(urls)
            onPressChanged?(false)
            NotchDropShelfOutgoingDragState.isDraggingOut = true
            NotchDropShelfOutgoingDragState.performPickupHaptic(isBenchMode: isBenchMode)
            let visualCount = min(urls.count, 4)
            let centerIndex = Double(visualCount - 1) * 0.5
            let dragItems: [NSDraggingItem] = urls.enumerated().map { idx, url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                let provided = idx < previewIcons.count ? previewIcons[idx] : nil
                let type = UTType(filenameExtension: url.pathExtension) ?? (url.hasDirectoryPath ? .folder : .item)
                let icon = provided ?? NSWorkspace.shared.icon(for: type)
                let stackSlot = Double(min(idx, visualCount - 1)) - centerIndex
                let xSpread = urls.count > 1 ? CGFloat(stackSlot * 6.5) : 0
                let yArc = urls.count > 1 ? CGFloat(-abs(stackSlot) * 2.4) : 0
                let frame = NSRect(x: current.x - 18 + xSpread, y: current.y - 18 + yArc, width: 36, height: 36)
                item.setDraggingFrame(frame, contents: icon)
                return item
            }
            beginDraggingSession(with: dragItems, event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            onPressChanged?(false)
            if !didStartDrag && !didCommandClick {
                onTap?()
            }
            mouseDownPoint = nil
            didStartDrag = false
            didCommandClick = false
        }
        func draggingSession(
            _ session: NSDraggingSession,
            sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link] : .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            NotchDropShelfOutgoingDragState.isDraggingOut = false
            if let dragLease {
                DropShelfFileAccess.release(dragLease, after: .seconds(2))
                self.dragLease = nil
            }
            onPressChanged?(false)
        }
    }
}

/// Pure black Apple-minimalist Notch Drop Shelf rendered inside the expanded peninsula.
