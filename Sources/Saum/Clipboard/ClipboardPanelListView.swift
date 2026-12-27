import AppKit
import SaumCore
import SwiftUI

struct ClipboardResultSnapshot: Equatable, Sendable {
    let generation: UInt64
    let rows: [ClipboardItem]
    let indexByID: [UUID: Int]

    init(generation: UInt64, rows: [ClipboardItem]) {
        self.generation = generation
        self.rows = rows
        indexByID = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
    }
}

/// Concentric list pane with 4pt inset row selection, uniform 28pt leading slots,
/// double-click activation, and a shared context menu mirroring preview actions.
@MainActor
struct ClipboardPanelListView: View {
    let monitor: ClipboardMonitor
    let appState: AppState
    let snapshot: ClipboardResultSnapshot
    let query: String
    let isSearching: Bool
    let willAutoPaste: Bool
    let isHighContrast: Bool
    @Binding var selectedID: UUID?
    let onRowSelected: (UUID) -> Void
    let onSelect: (ClipboardItem, Bool) -> Void
    let onCopyOnly: (ClipboardItem) -> Void
    let onSendToDropShelf: (ClipboardItem) -> Void

    private var items: [ClipboardItem] { snapshot.rows }

    var body: some View {
        Group {
            if items.isEmpty {
                if isSearching {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if monitor.items.isEmpty {
                    ContentUnavailableView {
                        Label(appState.t("clipboard.empty.title"), systemImage: "doc.on.clipboard")
                    } description: {
                        Text(appState.t("clipboard.empty.subtitle"))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label(
                            appState.t("clipboard.empty.no_results"),
                            systemImage: query.isEmpty ? "line.3.horizontal.decrease.circle" : "magnifyingglass"
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollViewReader { proxy in
                    List(items, id: \.id) { item in
                        let index = snapshot.indexByID[item.id] ?? 0
                        let isSelected = (selectedID ?? items.first?.id) == item.id
                        ClipboardItemRowView(
                            monitor: monitor,
                            appState: appState,
                            item: item,
                            index: index,
                            isSelected: isSelected,
                            isHighContrast: isHighContrast,
                            language: appState.language
                        )
                        .equatable()
                        .id(item.id)
                        .modifier(ClipboardDragModifier(item: item, monitor: monitor))
                        .listRowInsets(EdgeInsets(
                            top: 1,
                            leading: ClipboardPanelMetrics.paneRadius - ClipboardPanelMetrics.rowRadius,
                            bottom: 2,
                            trailing: ClipboardPanelMetrics.paneRadius - ClipboardPanelMetrics.rowRadius
                        ))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityAction {
                            onRowSelected(item.id)
                            onSelect(item, false)
                        }
                        .onTapGesture(count: 2) {
                            onRowSelected(item.id)
                            onSelect(item, false)
                        }
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                onRowSelected(item.id)
                            }
                        )
                        .contextMenu {
                            rowContextMenu(for: item)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .clipboardFocus(in: RoundedRectangle(cornerRadius: ClipboardPanelMetrics.paneRadius, style: .continuous))
                    .contentMargins(.top, 3, for: .scrollContent)
                    .contentMargins(.bottom, 2, for: .scrollContent)
                    .onChange(of: selectedID) { _, nextID in
                        if let nextID { proxy.scrollTo(nextID) }
                    }
                }
            }
        }
        .frame(width: ClipboardPanelMetrics.listWidth)
        .frame(maxHeight: .infinity)
        .modifier(ClipboardPane())
    }

    @ViewBuilder
    private func rowContextMenu(for item: ClipboardItem) -> some View {
        Button { onSelect(item, false) } label: {
            Label(
                appState.t(willAutoPaste ? "clipboard.action.paste" : "clipboard.action.copy"),
                systemImage: "return"
            )
        }
        if willAutoPaste {
            Button { onCopyOnly(item) } label: {
                Label(appState.t("clipboard.action.copy_only"), systemImage: "doc.on.doc")
            }
        }
        if item.hasRichFormatting {
            Button { onSelect(item, true) } label: {
                Label(
                    appState.t(willAutoPaste ? "clipboard.action.paste_plain" : "clipboard.action.copy_plain"),
                    systemImage: "doc.plaintext"
                )
            }
        }
        if item.kind == .link,
           let url = ClipboardItem.browserURL(from: item.textContent ?? item.previewText) {
            Button { _ = NSWorkspace.shared.open(url) } label: {
                Label(appState.t("clipboard.preview.open_browser"), systemImage: "arrow.up.right.square")
            }
        }
        if item.kind == .file, !item.filePaths.isEmpty {
            Button { revealInFinder(item.filePaths) } label: {
                Label(appState.t("clipboard.preview.reveal_finder"), systemImage: "folder")
            }
        }
        if item.kind == .file || item.kind == .image {
            Button { onSendToDropShelf(item) } label: {
                Label(appState.t("clipboard.action.send_to_shelf"), systemImage: "tray.and.arrow.down")
            }
        }
        Divider()
        Button { monitor.togglePin(id: item.id) } label: {
            Label(
                appState.t(item.isPinned ? "clipboard.action.unpin" : "clipboard.action.pin"),
                systemImage: item.isPinned ? "pin.slash" : "pin"
            )
        }
        Divider()
        Button(role: .destructive) { monitor.delete(id: item.id) } label: {
            Label(appState.t("clipboard.action.delete"), systemImage: "trash")
        }
    }

    private func revealInFinder(_ paths: [String]) {
        Task { @MainActor in
            let existing = await Task.detached(priority: .userInitiated) {
                paths.filter { FileManager.default.fileExists(atPath: $0) }
            }.value
            if !existing.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(existing.map { URL(fileURLWithPath: $0) })
            }
        }
    }
}

struct ClipboardItemRowView: View, @MainActor Equatable {
    let monitor: ClipboardMonitor
    let appState: AppState
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    let isHighContrast: Bool
    let language: AppLanguage
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.index == rhs.index && lhs.isSelected == rhs.isSelected
            && lhs.isHighContrast == rhs.isHighContrast && lhs.language.rawValue == rhs.language.rawValue
    }

    var body: some View {
        let ink = Color(nsColor: .alternateSelectedControlTextColor)
        let detail = isSelected ? ink : ClipboardPanelMetrics.detailText(highContrast: isHighContrast)
        let badgeTint = scheme == .light ? Color.black : ink
        let rowShape = RoundedRectangle(cornerRadius: ClipboardPanelMetrics.rowRadius, style: .continuous)

        HStack(spacing: 8) {
            leadingSlot(ink: ink, detail: detail)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(appState.t(item.kind.localizationKey))
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                Text(rowTitle)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isSelected ? ink : Color.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(rowSubtitle)
                    .font(.footnote)
                    .foregroundStyle(detail)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.isPinned || index < 9 {
                HStack(spacing: SaumSpace.xs) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.footnote)
                            .accessibilityLabel(appState.t("clipboard.filter.pinned"))
                    }
                    if index < 9 {
                        let badge = RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous)
                        Text("⌘\(index + 1)")
                            .font(.footnote.weight(.medium))
                            .monospacedDigit()
                            .frame(minWidth: 30, minHeight: 18)
                            .background((isSelected ? badgeTint : Color.primary).opacity(isSelected ? 0.12 : 0.055), in: badge)
                            .overlay {
                                badge.strokeBorder(detail.opacity(isHighContrast ? 0.6 : 0.20), lineWidth: 1 / scale)
                            }
                    }
                }
                .foregroundStyle(detail)
                .fixedSize()
            }
        }
        .padding(.horizontal, SaumSpace.sm)
        .padding(.vertical, 5)
        .frame(minHeight: 40)
        .background {
            if isSelected {
                rowShape.fill(Color(nsColor: .selectedContentBackgroundColor))
                if isHighContrast {
                    rowShape.strokeBorder(ink, lineWidth: SaumStroke.increased)
                } else {
                    let top = scheme == .light ? Color.black.opacity(0.08) : Color.white.opacity(0.07)
                    rowShape.fill(LinearGradient(colors: [top, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom))
                    rowShape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.32), .black.opacity(0.15)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1 / scale
                    )
                }
            } else {
                HoverHighlightBackdrop(cornerRadius: ClipboardPanelMetrics.rowRadius)
            }
        }
        .contentShape(rowShape)
    }

    @ViewBuilder
    private func leadingSlot(ink: Color, detail: Color) -> some View {
        let slotSize = ClipboardPanelMetrics.leadingSlot
        let slotShape = RoundedRectangle(cornerRadius: SaumRadius.menuItem, style: .continuous)
        if item.kind == .image {
            ClipboardThumbnail(monitor: monitor, item: item, isLargePreview: false)
                .frame(width: slotSize, height: slotSize)
        } else if item.kind == .color, let hex = item.colorHex {
            let border = ClipboardPanelMetrics.swatchBorder(scheme: scheme, highContrast: isHighContrast)
            ZStack {
                slotShape.fill(isSelected ? ink.opacity(0.16) : Color.primary.opacity(0.055))
                Circle()
                    .fill(ClipboardColorParser.swatchColor(fromHex: hex))
                    .overlay(Circle().strokeBorder(border, lineWidth: SaumStroke.regular))
                    .frame(width: 18, height: 18)
            }
            .frame(width: slotSize, height: slotSize)
        } else {
            ZStack {
                slotShape.fill(isSelected ? ink.opacity(0.16) : Color.primary.opacity(0.055))
                Image(systemName: item.kind.symbolName)
                    .font(.callout)
                    .foregroundStyle(detail)
            }
            .frame(width: slotSize, height: slotSize)
        }
    }

    private var rowTitle: String {
        if !item.previewText.isEmpty { return item.previewText }
        if item.kind == .image, let w = item.imageWidth, let h = item.imageHeight {
            return "\(w)×\(h)"
        }
        return item.sourceAppName ?? appState.t(item.kind.localizationKey)
    }

    private var rowSubtitle: String {
        let timeText = item.lastUsedAt.formatted(date: .omitted, time: .shortened)
        if let app = item.sourceAppName, !app.isEmpty {
            return "\(app) · \(timeText)"
        }
        return timeText
    }
}

struct ClipboardThumbnail: View {
    let monitor: ClipboardMonitor
    let item: ClipboardItem
    let isLargePreview: Bool
    @State private var image: NSImage?

    var body: some View {
        let slotSize = ClipboardPanelMetrics.leadingSlot
        Group {
            if let image {
                if isLargePreview {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 200)
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: slotSize, height: slotSize)
                }
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
                    .frame(width: isLargePreview ? 120 : slotSize, height: isLargePreview ? 80 : slotSize)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isLargePreview ? SaumRadius.tile : SaumRadius.menuItem, style: .continuous))
        .task(id: "\(item.imageBlobFilename ?? "")-\(isLargePreview)") {
            image = nil
            let loaded = await monitor.thumbnail(for: item, maxPixelSize: isLargePreview ? 560 : 120)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}
