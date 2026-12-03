import AppKit
import SwiftUI
import SaumCore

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
/// delivers real `NSURL` drag items to Finder, Mail, Telegram, Slack, browsers, or any macOS target,
/// with tactile press callbacks and Apple Finder-style fanned multi-item drag previews.
private struct NotchNativeFileDragOverlay: NSViewRepresentable {
    let urls: [URL]
    let previewIcons: [NSImage?]
    let onTap: (() -> Void)?
    var onPressChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> DragSourceNSView {
        let view = DragSourceNSView()
        view.urls = urls
        view.previewIcons = previewIcons
        view.onTap = onTap
        view.onPressChanged = onPressChanged
        return view
    }

    func updateNSView(_ nsView: DragSourceNSView, context: Context) {
        nsView.urls = urls
        nsView.previewIcons = previewIcons
        nsView.onTap = onTap
        nsView.onPressChanged = onPressChanged
    }

    final class DragSourceNSView: NSView, NSDraggingSource {
        var urls: [URL] = []
        var previewIcons: [NSImage?] = []
        var onTap: (() -> Void)?
        var onPressChanged: ((Bool) -> Void)?
        private var mouseDownPoint: NSPoint?
        private var didStartDrag = false

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = convert(event.locationInWindow, from: nil)
            didStartDrag = false
            onPressChanged?(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard !didStartDrag, !urls.isEmpty, let start = mouseDownPoint else { return }
            let current = convert(event.locationInWindow, from: nil)
            let dist = hypot(current.x - start.x, current.y - start.y)
            guard dist >= 4.0 else { return }

            didStartDrag = true
            onPressChanged?(false)
            NotchDropShelfOutgoingDragState.isDraggingOut = true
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

    @State private var isDragAllPressed = false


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
                        .font(NotchType.callout.weight(.semibold))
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
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()
                    .frame(width: hasHardwareNotch ? notchWidth + 16 : 8)

                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Button(action: onPasteFromClipboard) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.10))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    .help(L10n.string("notch.drop.paste_help", language: language))
                    .accessibilityLabel(L10n.string("notch.drop.paste", language: language))

                    if !items.isEmpty {
                        Button(action: onClearAll) {
                            Text(verbatim: L10n.string("notch.drop.clear", language: language))
                                .font(NotchType.caption)
                                .foregroundStyle(.white.opacity(0.78))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    ZStack {
                                        Capsule().fill(Color.white.opacity(0.10))
                                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                    }
                                )
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
                    }

                    Button(action: onCollapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.70))
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.10))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    .help(L10n.string("notch.action.collapse", language: language))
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
                        .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.24), value: isDropTargeted)
                    let emptyLabel: String = {
                        if isDropTargeted {
                            return L10n.string("notch.drop.release_hint", language: language)
                        }
                        if let statusMessage, !statusMessage.isEmpty {
                            return statusMessage
                        }
                        return L10n.string("notch.drop.empty_hint", language: language)
                    }()
                    Text(verbatim: emptyLabel)
                        .font(NotchType.callout.weight(.medium))
                        .foregroundStyle(
                            isDropTargeted
                                ? .white.opacity(0.96)
                                : (statusMessage != nil ? SaumPalette.warning.opacity(0.92) : .white.opacity(0.64))
                        )
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 82)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.white.opacity(0.05))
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
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.18), value: isDropTargeted)
            } else {
                // Horizontal scrollable file chips + bottom drag-all strip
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
                                onRemove: { onRemoveItem(item.id) }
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
                                            .animation(.easeOut(duration: 0.14))
                                    )
                            )
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                }
                .frame(height: 84)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.white.opacity(0.045))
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
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor.opacity(0.72) : Color.white.opacity(0.10),
                            lineWidth: isDropTargeted ? 1.15 : 0.5
                        )
                )
                .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.14), value: isDropTargeted)

                HStack(spacing: 6) {
                    Text(verbatim: statusMessage ?? L10n.string("notch.drop.drag_out_hint", language: language))
                        .font(NotchType.caption)
                        .foregroundStyle(
                            statusMessage != nil
                                ? SaumPalette.warning.opacity(0.92)
                                : .white.opacity(0.54)
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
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
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    .help(L10n.string("notch.drop.airdrop_help", language: language))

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
                                    Capsule().fill(Color.white.opacity(0.13))
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                                }
                            )
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                            .clipShape(Capsule())
                            .overlay(
                                NotchNativeFileDragOverlay(
                                    urls: items.map(\.url),
                                    previewIcons: items.map { iconsByID[$0.id] },
                                    onTap: nil,
                                    onPressChanged: { pressed in
                                        if isDragAllPressed != pressed { isDragAllPressed = pressed }
                                    }
                                )
                            )
                        }
                        .fixedSize()
                        .scaleEffect(isDragAllPressed && !reduceMotion ? 0.94 : 1.0)
                        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.24), value: isDragAllPressed)
                    }
                }
            }
        }
        .padding(.horizontal, earRadius + 14)
        .padding(.bottom, 12)
        .accessibilityIdentifier("notch.drop.shelf")
    }
}

/// Individual stowed file tile with QuickLook thumbnail framing, single-shot arrival sheen,
/// pure-CALayer hover highlight, and tactile press compression.
private struct DropShelfItemTile: View {
    let item: NotchDropItem
    let icon: NSImage?
    let isThumbnail: Bool
    let language: AppLanguage
    let reduceMotion: Bool
    let onReveal: () -> Void
    let onRemove: () -> Void

    @State private var isPressed = false
    @State private var sheenProgress: CGFloat = 0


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
                            .transition(.opacity.animation(.easeOut(duration: 0.20)))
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
                        .fill(Color.white.opacity(0.075))
                    HoverHighlightBackdrop(cornerRadius: SaumRadius.row, hoverColor: .white, hoverAlpha: 0.085)
                    if !reduceMotion {
                        DropTileArrivalSheen(progress: sheenProgress)
                            .clipShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            )
            .overlay(
                NotchNativeFileDragOverlay(
                    urls: [item.url],
                    previewIcons: [icon],
                    onTap: onReveal,
                    onPressChanged: { pressed in
                        if isPressed != pressed { isPressed = pressed }
                    }
                )
            )
            .scaleEffect(isPressed && !reduceMotion ? 0.94 : 1.0)
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.26), value: isPressed)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .scaleEffect(0.75)
                    .foregroundStyle(.white.opacity(0.84))
                    .frame(width: 16, height: 16)
                    .background(Color.black.opacity(0.78), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5))
            }
            .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
            .offset(x: 3, y: -3)
            .help(L10n.string("notch.drop.remove_item", language: language))
        }
        .padding(.top, 3)
        .padding(.trailing, 3)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.40).delay(0.05)) {
                sheenProgress = 1.0
            }
        }
    }
}

/// Strictly clipped single-shot specular sweep across a newly absorbed drop shelf tile.
private struct DropTileArrivalSheen: View, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let alpha = sin(Double(p) * .pi) * 0.11
        GeometryReader { geo in
            let w = geo.size.width
            let bandW: CGFloat = 24
            LinearGradient(
                colors: [
                    .clear,
                    Color.white.opacity(alpha * 0.45),
                    Color.white.opacity(alpha),
                    Color.white.opacity(alpha * 0.45),
                    .clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: bandW)
            .rotationEffect(.degrees(16))
            .offset(x: -bandW + (w + bandW * 2) * p)
        }
        .allowsHitTesting(false)
    }
}
