import AppKit
import SwiftUI
import SysPulseCore

/// AppKit container view hosting the Notch SwiftUI hierarchy and receiving native macOS file drags
/// directly over the notch peninsula with zero idle CPU overhead.
@MainActor
final class NotchDropHostingContainerView: NSView {
    var isDropEnabled: () -> Bool = { false }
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
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func wantsPeriodicDraggingUpdates() -> Bool {
        false
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = canAccept(sender)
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
        let accepted = canAccept(sender)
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
        guard isDropEnabled() else { return false }
        let urls = extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    private func canAccept(_ info: any NSDraggingInfo) -> Bool {
        let seq = info.draggingSequenceNumber
        if seq == cachedDragSequence {
            return cachedDragAccepted
        }
        let pb = info.draggingPasteboard
        let accepted = pb.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) || (pb.types?.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType")) == true)
        cachedDragSequence = seq
        cachedDragAccepted = accepted
        return accepted
    }

    private func extractFileURLs(from info: any NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        if let objects = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !objects.isEmpty {
            return objects.filter(\.isFileURL)
        }
        if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String],
           !paths.isEmpty {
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
}

/// Native AppKit multi-file drag handle so dragging a file chip or the "Drag All" pill
/// delivers real `NSURL` drag items to Finder, Mail, Telegram, Slack, browsers, or any macOS target.
private struct NotchNativeFileDragOverlay: NSViewRepresentable {
    let urls: [URL]
    let previewIcon: NSImage?
    let onTap: (() -> Void)?

    func makeNSView(context: Context) -> DragSourceNSView {
        let view = DragSourceNSView()
        view.urls = urls
        view.previewIcon = previewIcon
        view.onTap = onTap
        return view
    }

    func updateNSView(_ nsView: DragSourceNSView, context: Context) {
        nsView.urls = urls
        nsView.previewIcon = previewIcon
        nsView.onTap = onTap
    }

    final class DragSourceNSView: NSView, NSDraggingSource {
        var urls: [URL] = []
        var previewIcon: NSImage?
        var onTap: (() -> Void)?
        private var mouseDownPoint: NSPoint?
        private var didStartDrag = false

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = convert(event.locationInWindow, from: nil)
            didStartDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didStartDrag, !urls.isEmpty, let start = mouseDownPoint else { return }
            let current = convert(event.locationInWindow, from: nil)
            let dist = hypot(current.x - start.x, current.y - start.y)
            guard dist >= 4.0 else { return }

            didStartDrag = true
            NotchDropShelfOutgoingDragState.isDraggingOut = true
            let dragItems: [NSDraggingItem] = urls.enumerated().map { idx, url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                let icon = (idx == 0 ? previewIcon : nil) ?? NSWorkspace.shared.icon(forFile: url.path)
                let img = (icon.copy() as? NSImage) ?? icon
                img.size = NSSize(width: 34, height: 34)
                let offset = CGFloat(min(idx, 3)) * 3.0
                let frame = NSRect(x: current.x - 17 + offset, y: current.y - 17 - offset, width: 34, height: 34)
                item.setDraggingFrame(frame, contents: img)
                return item
            }
            beginDraggingSession(with: dragItems, event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            if !didStartDrag {
                onTap?()
            }
            mouseDownPoint = nil
            didStartDrag = false
        }

        func draggingSession(
            _ session: NSDraggingSession,
            sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link] : .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            NotchDropShelfOutgoingDragState.isDraggingOut = false
        }
    }
}

/// Pure black Apple-minimalist Notch Drop Shelf rendered inside the expanded peninsula.
struct NotchDropShelfContentView: View {
    let items: [NotchDropItem]
    let iconsByID: [UUID: NSImage]
    let isDropTargeted: Bool
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasHardwareNotch: Bool
    let earRadius: CGFloat
    let reduceMotion: Bool

    let onRevealItem: (NotchDropItem) -> Void
    let onRemoveItem: (UUID) -> Void
    let onClearAll: () -> Void
    let onAirDropAll: () -> Void
    let onCollapse: () -> Void

    private static let accentBlue = Color(red: 0.30, green: 0.64, blue: 1.0)

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30

        VStack(alignment: .leading, spacing: 10) {
            // Top flanking header bar (aligned with physical hardware notch)
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "tray.full.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isDropTargeted ? Self.accentBlue : .white.opacity(0.86))
                    Text(verbatim: L10n.string("notch.drop.title", language: language))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    if !items.isEmpty {
                        Text(verbatim: "\(items.count)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.86))
                            .monospacedDigit()
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: hasHardwareNotch ? notchWidth : 0)

                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    if !items.isEmpty {
                        Button(action: onClearAll) {
                            Text(verbatim: L10n.string("notch.drop.clear", language: language))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color.white.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))
                    }

                    Button(action: onCollapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.70))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                    .help(L10n.string("notch.action.collapse", language: language))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)

            if items.isEmpty {
                // Clean Apple dashed drop well
                VStack(spacing: 6) {
                    Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isDropTargeted ? Self.accentBlue : .white.opacity(0.62))
                        .scaleEffect(isDropTargeted ? 1.08 : 1.0)
                        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.22), value: isDropTargeted)
                    Text(verbatim: L10n.string(isDropTargeted ? "notch.drop.release_hint" : "notch.drop.empty_hint", language: language))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isDropTargeted ? .white.opacity(0.95) : .white.opacity(0.64))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 82)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isDropTargeted ? Self.accentBlue.opacity(0.13) : Color.white.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Self.accentBlue.opacity(0.72) : Color.white.opacity(0.16),
                            style: StrokeStyle(lineWidth: 1.1, dash: [5, 4])
                        )
                )
            } else {
                // Horizontal scrollable file chips + bottom drag-all strip
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            dropItemTile(item)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
                .frame(height: 80)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isDropTargeted ? Self.accentBlue.opacity(0.12) : Color.white.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Self.accentBlue.opacity(0.68) : Color.white.opacity(0.10),
                            lineWidth: isDropTargeted ? 1.1 : 0.6
                        )
                )

                HStack(spacing: 6) {
                    Text(verbatim: L10n.string("notch.drop.drag_out_hint", language: language))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.54))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button(action: onAirDropAll) {
                        HStack(spacing: 4) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(verbatim: "AirDrop")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(Self.accentBlue)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Self.accentBlue.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.92))
                    .help(L10n.string("notch.drop.airdrop_help", language: language))

                    if items.count >= 2 {
                        ZStack {
                            HStack(spacing: 4.5) {
                                Image(systemName: "doc.on.doc.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(verbatim: L10n.format("notch.drop.drag_all_fmt", language: language, items.count))
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 9.5)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.13), in: Capsule())
                            .overlay(
                                NotchNativeFileDragOverlay(
                                    urls: items.map(\.url),
                                    previewIcon: items.first.flatMap { iconsByID[$0.id] },
                                    onTap: nil
                                )
                            )
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .padding(.horizontal, earRadius + 14)
        .padding(.bottom, 12)
        .accessibilityIdentifier("notch.drop.shelf")
    }

    private func dropItemTile(_ item: NotchDropItem) -> some View {
        let icon = iconsByID[item.id]
        return ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                Group {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(item.isDirectory ? Self.accentBlue : .white.opacity(0.84))
                    }
                }
                .frame(width: 34, height: 34)

                Text(verbatim: item.fileName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 84)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                NotchNativeFileDragOverlay(
                    urls: [item.url],
                    previewIcon: icon,
                    onTap: { onRevealItem(item) }
                )
            )

            Button {
                onRemoveItem(item.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 15, height: 15)
                    .background(Color.black.opacity(0.76), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .offset(x: 3, y: -3)
            .help(L10n.string("notch.drop.remove_item", language: language))
        }
        .padding(.top, 3)
        .padding(.trailing, 3)
    }
}
