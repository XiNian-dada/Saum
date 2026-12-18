import AppKit
import SwiftUI
import SaumCore

/// AppKit container view hosting the Notch SwiftUI hierarchy and receiving native macOS file drags
/// directly over the notch peninsula with zero idle CPU overhead.
@MainActor
final class NotchDropHostingContainerView: NSView {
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
private struct NotchNativeFileDragOverlay: NSViewRepresentable {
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
                let icon = provided ?? NSWorkspace.shared.icon(forFile: url.path)
                let img = (icon.copy() as? NSImage) ?? icon
                img.size = NSSize(width: 36, height: 36)
                let stackSlot = Double(min(idx, visualCount - 1)) - centerIndex
                let xSpread = urls.count > 1 ? CGFloat(stackSlot * 6.5) : 0
                let yArc = urls.count > 1 ? CGFloat(-abs(stackSlot) * 2.4) : 0
                let frame = NSRect(x: current.x - 18 + xSpread, y: current.y - 18 + yArc, width: 36, height: 36)
                item.setDraggingFrame(frame, contents: img)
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
struct NotchDropShelfContentView: View {
    let items: [NotchDropItem]
    let iconsByID: [UUID: NSImage]
    let thumbnailIDs: Set<UUID>
    let isDropTargeted: Bool
    let statusMessage: String?
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasHardwareNotch: Bool
    let earRadius: CGFloat
    let reduceMotion: Bool

    let onPasteFromClipboard: () -> Void
    let onRevealItem: (NotchDropItem) -> Void
    let onRemoveItem: (UUID) -> Void
    let onClearAll: () -> Void
    let onAirDropAll: () -> Void
    let onCollapse: () -> Void
    var canUndoClear: Bool = false
    var onUndoClear: () -> Void = {}
    var onAddFiles: () -> Void = {}
    var onExportGIF: ((NotchDropItem) -> Void)? = nil
    var isBenchMode = false

    @State private var isDragAllPressed = false
    @State private var isEmptyHovered = false
    @State private var selection = NotchDropShelfSelection()
    @State private var previewActions = DropShelfTileActions()

    private var shelfControlTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96)).animation(SaumMotion.Notch.content.delay(0.05)),
            removal: .opacity.animation(SaumMotion.Notch.exit)
        )
    }

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30

        VStack(alignment: .leading, spacing: 10) {
            // Top flanking header bar (aligned with physical hardware notch)
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "tray.full.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isDropTargeted ? Color.accentColor : .white.opacity(0.86))
                        .contentTransition(.symbolEffect(.replace))
                    Text(verbatim: L10n.string("notch.drop.title", language: language))
                        .font(NotchType.calloutTitle(for: language))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    if !items.isEmpty {
                        Text(verbatim: "\(items.count)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.86))
                            .appleNumericRoll(value: Double(items.count))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                            .transition(shelfControlTransition)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
                    .frame(width: hasHardwareNotch ? notchWidth + 16 : 8)

                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    NotchCircleIconButton(
                        systemName: "doc.on.clipboard",
                        helpText: L10n.string("notch.drop.paste_help", language: language),
                        accessibilityText: L10n.string("notch.drop.paste", language: language),
                        action: onPasteFromClipboard
                    )

                    if !items.isEmpty {
                        Button(action: onClearAll) {
                            Text(verbatim: L10n.string("notch.drop.clear", language: language))
                                .font(NotchType.caption)
                                .foregroundStyle(NotchInk.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .notchControlChrome(in: Capsule())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .transition(shelfControlTransition)
                    }

                    NotchCircleIconButton(
                        systemName: "chevron.up",
                        fontSize: 10,
                        helpText: L10n.string("notch.action.collapse", language: language),
                        action: onCollapse
                    )
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)

            if items.isEmpty {
                // Clean Apple magnetic dashed drop well
                VStack(spacing: 6) {
                    Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isDropTargeted ? Color.accentColor : .white.opacity(0.62))
                        .contentTransition(.symbolEffect(.replace))
                        .scaleEffect(isDropTargeted && !reduceMotion ? 1.09 : 1.0)
                        .offset(y: isDropTargeted && !reduceMotion ? 2.5 : 0)
                        .animation(reduceMotion ? nil : SaumMotion.Notch.emphasis, value: isDropTargeted)
                    let emptyLabel: String = {
                        if isDropTargeted {
                            return L10n.string("notch.drop.release_hint", language: language)
                        }
                        if let statusMessage, !statusMessage.isEmpty {
                            return statusMessage
                        }
                        return L10n.string("notch.drop.empty_hint", language: language)
                    }()
                    HStack(spacing: 7) {
                        Text(verbatim: emptyLabel)
                            .font(NotchType.callout.weight(.medium))
                            .foregroundStyle(isDropTargeted ? .white.opacity(0.96) : .white.opacity(0.64))
                            .lineLimit(1)
                        if canUndoClear {
                            Button(action: onUndoClear) {
                                Text(verbatim: L10n.string("notch.drop.undo", language: language))
                                    .font(NotchType.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 82)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.white.opacity(isEmptyHovered ? 0.09 : 0.05))
                        if isDropTargeted {
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.18), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor.opacity(0.76) : Color.white.opacity(0.16),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.25 : 1.05, dash: [5, 4])
                        )
                )
                .scaleEffect(isDropTargeted && !reduceMotion ? 1.015 : 1.0)
                .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isDropTargeted)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onTapGesture(perform: onAddFiles)
                .onHover { isEmptyHovered = $0 }
                .help(L10n.string("notch.drop.add_files", language: language))
                .transition(shelfControlTransition)
            } else {
                let selectedItems = selection.selectedItems(in: items)
                VStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            DropShelfItemTile(
                                item: item,
                                icon: iconsByID[item.id],
                                isThumbnail: thumbnailIDs.contains(item.id),
                                language: language,
                                reduceMotion: reduceMotion,
                                onReveal: { onRevealItem(item) },
                                onExportGIF: onExportGIF,
                                onRemove: { onRemoveItem(item.id) },
                                isSelected: selection.selectedIDs.contains(item.id),
                                dragItems: selection.selectedIDs.contains(item.id) && !selectedItems.isEmpty ? selectedItems : [item],
                                onCommandClick: {
                                    selection.click(id: item.id, extending: true)
                                    if !isBenchMode { previewActions.focusSelection() }
                                },
                                isBenchMode: isBenchMode
                            )
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity
                                            .combined(with: .scale(scale: 0.94, anchor: .top))
                                            .combined(with: .offset(y: -6)),
                                        removal: .opacity
                                            .combined(with: .scale(scale: 0.94))
                                            .animation(SaumMotion.Notch.exit)
                                    )
                            )
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                }
                .frame(height: 84)
                .background(DropShelfTileAnchor(actions: previewActions, selectedURLs: selectedItems.map(\.url)))
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : NotchSurface.wellFill)
                        if isDropTargeted {
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.14), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                )
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.72), lineWidth: 1.15)
                    } else {
                        NotchTopLitBorder(shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isDropTargeted)

                HStack(spacing: 6) {
                    Text(verbatim: statusMessage ?? L10n.string(selectedItems.isEmpty ? "notch.drop.drag_out_hint" : "notch.drop.space_preview", language: language))
                        .font(NotchType.caption)
                        .foregroundStyle(statusMessage != nil ? SaumPalette.warning.opacity(0.92) : .white.opacity(0.54))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(statusMessage != nil)
                        .transition(.opacity)
                    if canUndoClear {
                        Button(action: onUndoClear) {
                            Text(verbatim: L10n.string("notch.drop.undo", language: language))
                                .font(NotchType.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 4)
                    Button(action: onAirDropAll) {
                        HStack(spacing: 4) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 10, weight: .semibold))
                            Text(verbatim: "AirDrop")
                                .font(NotchType.caption.weight(.semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            ZStack {
                                Capsule().fill(Color.accentColor.opacity(0.16))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                            }
                        )
                        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.5))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(L10n.string("notch.drop.airdrop_help", language: language))
                    .transition(shelfControlTransition)

                    if items.count >= 2 {
                        ZStack {
                            HStack(spacing: 4.5) {
                                Image(systemName: "doc.on.doc.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(verbatim: L10n.format("notch.drop.drag_all_fmt", language: language, items.count))
                                    .font(NotchType.caption.weight(.semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 9.5)
                            .padding(.vertical, 4)
                            .background(
                                ZStack {
                                    Capsule().fill(Color.white.opacity(0.12))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                }
                            )
                            .overlay(NotchTopLitBorder(shape: Capsule(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                            .clipShape(Capsule())
                            .overlay(
                                NotchNativeFileDragOverlay(
                                    urls: items.map(\.url),
                                    previewIcons: items.map { iconsByID[$0.id] },
                                    onTap: nil,
                                    onPressChanged: { pressed in if isDragAllPressed != pressed { isDragAllPressed = pressed } },
                                    isBenchMode: isBenchMode
                                )
                            )
                        }
                        .fixedSize()
                        .scaleEffect(isDragAllPressed && !reduceMotion ? 0.93 : 1.0)
                        .animation(reduceMotion ? nil : SaumMotion.Notch.press, value: isDragAllPressed)
                        .transition(shelfControlTransition)
                    }
                }
                }
                .transition(shelfControlTransition)
            }
        }
        .padding(.horizontal, earRadius + 12)
        .padding(.bottom, 12)
        .accessibilityIdentifier("notch.drop.shelf")
    }
}
private struct DropShelfItemTile: View {
    let item: NotchDropItem
    let icon: NSImage?
    let isThumbnail: Bool
    let language: AppLanguage
    let reduceMotion: Bool
    let onReveal: () -> Void
    var onExportGIF: ((NotchDropItem) -> Void)? = nil
    let onRemove: () -> Void
    let isSelected: Bool
    let dragItems: [NotchDropItem]
    let onCommandClick: () -> Void
    var isBenchMode = false
    @State private var isPressed = false
    @State private var sheenProgress: CGFloat = 0
    @State private var isHovered = false
    @State private var actions = DropShelfTileActions()
    @State private var isCopied = false

    private var shelfControlTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96)).animation(SaumMotion.Notch.content.delay(0.05)),
            removal: .opacity.animation(SaumMotion.Notch.exit)
        )
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                Group {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: isThumbnail ? .fill : .fit)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: isThumbnail ? 7 : 4, style: .continuous))
                            .overlay {
                                if isThumbnail {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
                                }
                            }
                            .transition(.opacity.animation(SaumMotion.Notch.exit))
                    } else {
                        Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(item.isDirectory ? Color.accentColor : .white.opacity(0.84))
                            .frame(width: 34, height: 34)
                    }
                }
                .frame(width: 34, height: 34)

                Text(verbatim: item.fileName)
                    .font(NotchType.micro.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 84)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .fill(NotchSurface.tileFill)
                    HoverHighlightBackdrop(cornerRadius: SaumRadius.row, hoverColor: .white, hoverAlpha: 0.10)
                    if !reduceMotion {
                        SaumSpecularSheen(
                            progress: sheenProgress,
                            peakOpacity: SaumEdgeLight.tileSheenOpacity,
                            bandWidthFraction: 0.28,
                            minBandWidth: 20,
                            maxBandWidth: 28
                        )
                        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                    }
                }
            )
            .overlay(NotchTopLitBorder(shape: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)))
            .overlay(
                NotchNativeFileDragOverlay(
                    urls: dragItems.map(\.url),
                    previewIcons: dragItems.map { $0.id == item.id ? icon : nil },
                    onTap: onReveal,
                    onCommandClick: onCommandClick,
                    onPressChanged: { pressed in if isPressed != pressed { isPressed = pressed } },
                    isBenchMode: isBenchMode
                )
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1.2)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(isPressed && !reduceMotion ? 0.93 : 1.0)
            .animation(reduceMotion ? nil : SaumMotion.Notch.press, value: isPressed)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .scaleEffect(0.78)
                    .foregroundStyle(NotchInk.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.black.opacity(0.78), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5))
            }
            .buttonStyle(NotchTactileButtonStyle())
            .offset(x: 3, y: -3)
            .help(L10n.string("notch.drop.remove_item", language: language))
            .contentShape(Circle())
            .opacity(isHovered ? 1 : 0.48)
        }
        .padding(.top, 3)
        .padding(.trailing, 3)
        .help("\(item.fileName) · \(ByteCountFormatter.string(fromByteCount: item.fileSizeBytes ?? 0, countStyle: .file))")
        .onHover { isHovered = $0 }
        .background(DropShelfTileAnchor(actions: actions))
        .overlay(alignment: .bottom) {
            if isCopied {
                Text(verbatim: L10n.string("notch.drop.copied", language: language))
                    .font(NotchType.caption)
                    .padding(4)
                    .background(.black, in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .task(id: isCopied) {
            guard isCopied else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            isCopied = false
        }
        .contextMenu {
            Button(L10n.string("notch.drop.quick_look", language: language), systemImage: "eye") {
                guard !isBenchMode else { return }
                actions.showPreview(urls: dragItems.map(\.url))
            }
            Button(L10n.string("notch.drop.copy", language: language), systemImage: "doc.on.doc") {
                guard !isBenchMode, !NotchDropShelfOutgoingDragState.isBenchMode else { return }
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.writeObjects([item.url as NSURL]) else { return }
                if let image = NSImage(contentsOf: item.url), let data = image.tiffRepresentation {
                    NSPasteboard.general.setData(data, forType: .tiff)
                }
                isCopied = true
                NotchDropShelfOutgoingDragState.performPickupHaptic(isBenchMode: isBenchMode)
            }
            if !item.isDirectory, GIFExportPolicy.isSupportedVideoExtension(item.url.pathExtension),
               let onExportGIF {
                Button(L10n.string("notch.drop.export_gif", language: language), systemImage: "photo.on.rectangle.angled") {
                    guard !isBenchMode else { return }
                    onExportGIF(item)
                }
            }
            Button(L10n.string("notch.drop.reveal", language: language), systemImage: "folder") { onReveal() }
            Button(
                isSelected
                    ? L10n.format("notch.drop.share_selected", language: language, dragItems.count)
                    : L10n.string("notch.drop.share", language: language),
                systemImage: "square.and.arrow.up"
            ) {
                guard !isBenchMode else { return }
                actions.share(urls: isSelected ? dragItems.map(\.url) : [item.url])
            }
            Divider()
            Button(L10n.string("notch.drop.remove_item", language: language), systemImage: "xmark", role: .destructive) { onRemove() }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: SaumEdgeLight.compactSweepDuration).delay(SaumChoreography.wingDelay)) {
                sheenProgress = 1.0
            }
        }
    }
}
