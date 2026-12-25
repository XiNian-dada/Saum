import AppKit
import SwiftUI
import SaumCore

/// Architecture: Displays the Drop Shelf shell and item tiles while controller extensions own file operations.
/// Geometry invariant: The central hardware-notch spacer and tile well keep their fixed hit regions during morphs.
/// Lifecycle invariant: Tile anchors own preview and drag interactions and are dismantled with the tile view.
/// Troubleshooting: Check selection IDs, anchor updates, and drop-target state before changing tile transitions.

private func dropShelfControlTransition(reduceMotion: Bool) -> AnyTransition {
    reduceMotion ? .opacity : .asymmetric(
        insertion: .opacity.combined(with: .scale(scale: 0.96)).animation(SaumMotion.Notch.content.delay(0.05)),
        removal: .opacity.animation(SaumMotion.Notch.exit)
    )
}

@MainActor
private func dropShelfUndoButton(
    language: AppLanguage,
    action: @escaping () -> Void
) -> some View {
    Button(action: action) {
        Text(verbatim: L10n.string("notch.drop.undo", language: language))
            .font(NotchType.captionSemibold)
            .foregroundStyle(NotchInk.primary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .notchControlChrome(in: Capsule())
    }
    .buttonStyle(NotchTactileButtonStyle())
    .notchInsetFocus(in: Capsule())
}

private struct DropShelfWell: ViewModifier {
    let targeted: Bool
    let empty: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        content
            .background {
                if targeted {
                    shape.fill(LinearGradient(
                        colors: [Color.accentColor.opacity(0.20), Color.accentColor.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                }
            }
            .clipShape(shape)
            .notchGlassInset(in: shape)
            .overlay {
                if targeted {
                    shape.strokeBorder(Color.accentColor, lineWidth: SaumStroke.glyph)
                        .allowsHitTesting(false)
                } else if empty {
                    shape.inset(by: 4)
                        .stroke(NotchInk.quaternary, style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 5]))
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(empty && targeted && !reduceMotion ? 1.015 : 1)
            .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: targeted)
    }
}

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
    @State private var selection = NotchDropShelfSelection()
    @State private var previewActions = DropShelfTileActions()

    private var shelfControlTransition: AnyTransition { dropShelfControlTransition(reduceMotion: reduceMotion) }

    var body: some View {
        let topBarHeight: CGFloat = hasHardwareNotch ? max(notchHeight, 32) : 30

        VStack(alignment: .leading, spacing: 10) {
            // Top flanking header bar (aligned with physical hardware notch)
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "tray.full.fill")
                        .font(NotchType.captionSemibold)
                        .foregroundStyle(isDropTargeted ? Color.accentColor : NotchInk.secondary)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    Text(verbatim: L10n.string("notch.drop.title", language: language))
                        .font(NotchType.calloutTitle(for: language))
                        .foregroundStyle(NotchInk.primary)
                        .lineLimit(1)
                    if !items.isEmpty {
                        Text(verbatim: "\(items.count)")
                            .font(NotchType.micro)
                            .monospacedDigit()
                            .foregroundStyle(NotchInk.secondary)
                            .appleNumericRoll(value: Double(items.count))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .notchGlassInset(in: Capsule(), fill: NotchSurface.tileFill)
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
                    .notchInsetFocus(in: Circle())

                    if !items.isEmpty {
                        Button(action: onClearAll) {
                            Text(verbatim: L10n.string("notch.drop.clear", language: language))
                                .font(NotchType.caption)
                                .foregroundStyle(NotchInk.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .notchControlChrome(in: Capsule())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .notchInsetFocus(in: Capsule())
                        .transition(shelfControlTransition)
                    }

                    NotchCircleIconButton(
                        systemName: "chevron.up",
                        fontSize: 10,
                        helpText: L10n.string("notch.action.collapse", language: language),
                        action: onCollapse
                    )
                    .notchInsetFocus(in: Circle())
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)

            if items.isEmpty {
                emptyWell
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
                        .padding(4)
                    }
                    .frame(height: 84)
                    .background(DropShelfTileAnchor(actions: previewActions, selectedURLs: selectedItems.map(\.url)))
                    .modifier(DropShelfWell(targeted: isDropTargeted, empty: false, reduceMotion: reduceMotion))

                    HStack(spacing: 6) {
                        Text(verbatim: statusMessage ?? L10n.string(selectedItems.isEmpty ? "notch.drop.drag_out_hint" : "notch.drop.space_preview", language: language))
                            .font(NotchType.caption)
                            .foregroundStyle(statusMessage != nil ? SaumPalette.warning : NotchInk.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .id(statusMessage != nil)
                            .transition(.opacity)
                        if canUndoClear {
                            dropShelfUndoButton(language: language, action: onUndoClear)
                        }
                        Spacer(minLength: 4)
                        Button(action: onAirDropAll) {
                            shelfActionLabel(
                                symbol: "dot.radiowaves.left.and.right",
                                title: "AirDrop",
                                tint: .accentColor,
                                fill: Color.accentColor.opacity(0.16)
                            )
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .notchInsetFocus(in: Capsule())
                        .help(L10n.string("notch.drop.airdrop_help", language: language))
                        .transition(shelfControlTransition)

                        if items.count >= 2 {
                            dragAllPill.transition(shelfControlTransition)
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

    private func shelfActionLabel(symbol: String, title: String, tint: Color, fill: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(NotchType.iconCompact)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(NotchType.captionSemibold)
                .monospacedDigit()
                .foregroundStyle(NotchInk.primary)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12))
        .notchGlassInset(in: Capsule(), fill: fill)
        .clipShape(Capsule())
        .contentShape(Capsule())
    }

    private var dragAllPill: some View {
        shelfActionLabel(
            symbol: "doc.on.doc.fill",
            title: L10n.format("notch.drop.drag_all_fmt", language: language, items.count),
            tint: NotchInk.secondary,
            fill: NotchSurface.tileFill
        )
        .overlay(
            NotchNativeFileDragOverlay(
                urls: items.map(\.url),
                previewIcons: items.map { iconsByID[$0.id] },
                onTap: nil,
                onPressChanged: { pressed in if isDragAllPressed != pressed { isDragAllPressed = pressed } },
                isBenchMode: isBenchMode
            )
        )
        .scaleEffect(isDragAllPressed && !reduceMotion ? 0.94 : 1)
        .animation(reduceMotion ? nil : SaumMotion.Notch.press, value: isDragAllPressed)
    }

    private var emptyLabel: String {
        if isDropTargeted { return L10n.string("notch.drop.release_hint", language: language) }
        if let statusMessage, !statusMessage.isEmpty { return statusMessage }
        return L10n.string("notch.drop.empty_hint", language: language)
    }

    private var emptyWell: some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        let addLabel = L10n.string("notch.drop.add_files", language: language)
        return ZStack {
            // Undo stays a sibling so activating it never presents the file picker.
            Button(action: onAddFiles) {
                Color.clear
                    .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.subcard, hoverColor: .white, hoverAlpha: 0.04))
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .notchInsetFocus(in: shape)
            .accessibilityLabel(addLabel)
            .accessibilityValue(emptyLabel)
            .help(addLabel)

            VStack(spacing: 6) {
                Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                    .font(NotchType.iconHero)
                    .foregroundStyle(isDropTargeted ? Color.accentColor : NotchInk.secondary)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(height: 24)
                    .scaleEffect(isDropTargeted && !reduceMotion ? 1.09 : 1)
                    .offset(y: isDropTargeted && !reduceMotion ? 2 : 0)
                    .animation(reduceMotion ? nil : SaumMotion.Notch.emphasis, value: isDropTargeted)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                HStack(spacing: 7) {
                    Text(verbatim: emptyLabel)
                        .font(NotchType.calloutMedium)
                        .foregroundStyle(isDropTargeted ? NotchInk.primary : NotchInk.secondary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if canUndoClear {
                        dropShelfUndoButton(language: language, action: onUndoClear)
                    }
                }
            }
            .padding(.horizontal, SaumSpace.content)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 82)
        .modifier(DropShelfWell(targeted: isDropTargeted, empty: true, reduceMotion: reduceMotion))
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
    @State private var actions = DropShelfTileActions()
    @State private var isCopied = false

    private var fileIcon: some View {
        let preview = RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
        return Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: isThumbnail ? .fill : .fit)
                    .frame(width: 40, height: 40)
                    .clipShape(preview)
                    .overlay {
                        if isThumbnail {
                            NotchTopLitBorder(shape: preview, topOpacity: 0.26, bottomOpacity: 0.10)
                        }
                    }
                    .transition(.opacity.animation(SaumMotion.Notch.exit))
            } else {
                Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                    .font(NotchType.iconHero)
                    .imageScale(.large)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(item.isDirectory ? Color.accentColor : NotchInk.secondary)
            }
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
        let removeLabel = L10n.string("notch.drop.remove_item", language: language)
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                fileIcon
                Text(verbatim: item.fileName)
                    .font(NotchType.caption)
                    .foregroundStyle(NotchInk.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 84)
            }
            .frame(width: 100, height: 76)
            .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.row, hoverColor: .white, hoverAlpha: 0.08))
            .background(Color.accentColor.opacity(isSelected ? 0.15 : 0), in: tile)
            .notchGlassInset(in: tile, fill: NotchSurface.tileFill)
            .overlay {
                if isSelected {
                    tile.strokeBorder(Color.accentColor, lineWidth: SaumStroke.glyph)
                        .overlay(alignment: .topLeading) {
                            Image(systemName: "checkmark")
                                .font(NotchType.micro)
                                .foregroundStyle(NotchInk.primary)
                                .frame(width: 16, height: 16)
                                .background(Color.accentColor, in: Circle())
                                .padding(5)
                        }
                        .allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: isSelected)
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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: item.fileName))
            .accessibilityHint(L10n.string("notch.drop.reveal", language: language))
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction { onReveal() }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(NotchType.micro)
                    .foregroundStyle(NotchInk.secondary)
                    .frame(width: 16, height: 16)
                    .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16))
                    .notchGlassInset(in: Circle(), fill: .black.opacity(0.38))
                    .clipShape(Circle())
                    .padding(5)
                    .contentShape(Circle())
            }
            .buttonStyle(NotchTactileButtonStyle())
            .notchInsetFocus(in: Circle())
            .help(removeLabel)
            .accessibilityLabel(Text(verbatim: "\(removeLabel) · \(item.fileName)"))
        }
        .scaleEffect(isPressed && !reduceMotion ? 0.94 : 1)
        .animation(reduceMotion ? nil : SaumMotion.Notch.press, value: isPressed)
        .help("\(item.fileName) · \(ByteCountFormatter.string(fromByteCount: item.fileSizeBytes ?? 0, countStyle: .file))")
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
    }
}
