import AppKit
import ApplicationServices
import SaumCore
import SwiftUI

@MainActor
struct ClipboardPanelView: View {
    let monitor: ClipboardMonitor
    let appState: AppState
    let onSelect: (ClipboardItem, Bool) -> Void
    let onCopyOnly: (ClipboardItem) -> Void
    let onSendToDropShelf: (ClipboardItem) -> Void
    let onEnable: () -> Void
    let onSettings: () -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var category: ClipboardFilterCategory = .all
    @State private var filteredResults: [ClipboardItem] = []
    @State private var selectedID: UUID?
    @State private var clearConfirmation = false
    @State private var clearConfirmationID = UUID()
    @State private var quickLookURL: URL?
    @State private var resolvedTextItemID: UUID?
    @State private var resolvedText: String?
    @State private var listNavigated = false
    @FocusState private var searchFocused: Bool
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    private var isHighContrast: Bool { colorSchemeContrast == .increased }
    private var gentleAnimation: Animation { SaumMotion.adaptive(SaumMotion.gentle, reduceMotion: reduceMotion) }

    private var paneFill: Color {
        if reduceTransparency { return Color(nsColor: .controlBackgroundColor) }
        return colorScheme == .dark ? Color.primary.opacity(0.04) : Color.primary.opacity(0.045)
    }

    private var paneStroke: Color {
        Color.primary.opacity(isHighContrast ? 0.36 : (colorScheme == .dark ? 0.08 : 0.10))
    }

    private var selected: ClipboardItem? {
        filteredResults.first(where: { $0.id == selectedID }) ?? filteredResults.first
    }

    private var willAutoPaste: Bool {
        appState.prefs.clipboardAutoPaste && ClipboardPanelController.canSynthesizePaste
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            if let storeError = monitor.storeError {
                storeErrorBanner(storeError)
            }
            if !appState.prefs.clipboardHistoryEnabled {
                disabledView
            } else {
                if monitor.items.isEmpty, !monitor.hasVerifiedStoreContents, !monitor.isLoadingHistory {
                    storeErrorEmptyState
                } else {
                    searchField
                    filters
                    if monitor.items.isEmpty && monitor.isLoadingHistory {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        HStack(spacing: 12) {
                            itemList
                            preview
                        }
                        footer
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 580, height: 440)
        .background {
            let panelShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            if reduceTransparency { panelShape.fill(Color(nsColor: .windowBackgroundColor)) }
            else { panelShape.fill(.regularMaterial) }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(isHighContrast ? 0.36 : 0.12), lineWidth: isHighContrast ? 1.1 : 0.8)
        )
        .task {
            refreshResults()
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            listNavigated = false
            refreshResults()
        }
        .onChange(of: searchFocused) { _, focused in
            if focused { listNavigated = false }
        }
        .onChange(of: category) { _, _ in refreshResults() }
        .onChange(of: monitor.items) { _, _ in refreshResults() }
        .onChange(of: filteredResults.map(\.id)) { _, ids in
            if let current = selectedID, ids.contains(current) { return }
            selectedID = ids.first
        }
        .onDisappear { undoManager?.removeAllActions(withTarget: monitor) }
        .onKeyPress(.upArrow) { moveSelection(-1) }
        .onKeyPress(.downArrow) { moveSelection(1) }
        .onKeyPress(keys: [.return], phases: .down) { press in
            activateSelection(option: press.modifiers.contains(.option), shift: press.modifiers.contains(.shift))
            return .handled
        }
        .onKeyPress(.escape) {
            handleEscape()
            return .handled
        }
        .onKeyPress(keys: [.delete], phases: .down) { press in
            guard press.modifiers.contains(.command), (listNavigated || !searchFocused || query.isEmpty),
                  !(searchFocused && Self.hasNativeTextSelection), let selected else { return .ignored }
            monitor.delete(id: selected.id, undoManager: undoManager)
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "123456789"), phases: .down) { press in
            guard press.modifiers.contains(.command), let digit = press.characters.first?.wholeNumberValue else { return .ignored }
            selectByIndex(digit - 1)
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "pP"), phases: .down) { press in
            guard press.modifiers.contains(.command), let selected else { return .ignored }
            monitor.togglePin(id: selected.id)
            return .handled
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: .down) { press in
            guard press.modifiers.contains(.command), !press.modifiers.contains(.shift),
                  (listNavigated || !searchFocused || query.isEmpty) else { return .ignored }
            switchCategory(press.key == .leftArrow ? -1 : 1)
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "cC"), phases: .down) { press in
            guard press.modifiers.contains(.command), !Self.hasNativeTextSelection, let selected else { return .ignored }
            onCopyOnly(selected)
            return .handled
        }
        .onKeyPress(.space) {
            guard !searchFocused || query.isEmpty, openQuickLook() else { return .ignored }
            return .handled
        }
        .sheet(isPresented: Binding(get: { quickLookURL != nil }, set: { if !$0 { quickLookURL = nil } })) {
            if let quickLookURL {
                VStack(spacing: 12) {
                    ClipboardQuickLookView(url: quickLookURL)
                        .frame(width: 540, height: 360)
                    Button(L10n.string("clipboard.preview.close", language: appState.language)) { self.quickLookURL = nil }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(16)
            }
        }
        .task(id: clearConfirmationID) {
            guard clearConfirmation else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            clearConfirmation = false
        }
    }

    private var header: some View {
        HStack {
            Label(appState.t("clipboard.panel.title"), systemImage: "doc.on.clipboard")
                .font(.title3.weight(.semibold))
            Spacer()
            if appState.prefs.clipboardHistoryEnabled && appState.prefs.clipboardAutoPaste && !willAutoPaste {
                Button {
                    appState.onRequestAccessibilityPermission?()
                } label: {
                    Label(appState.t("clipboard.autopaste.needs_ax"), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(SaumPalette.warning)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(SaumPalette.warning.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(appState.t("settings.clipboard.auto_paste.needs_ax"))
            }
            if monitor.isMonitoring {
                ClipboardRecordingControl(monitor: monitor, appState: appState)
            }
            headerIconButton("gearshape", labelKey: "settings.title", action: onSettings)
            headerIconButton("xmark", labelKey: "clipboard.preview.close", action: onClose)
        }
    }

    private func headerIconButton(_ symbol: String, labelKey: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.callout.weight(.medium))
                .frame(width: 24, height: 24)
                .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(appState.t(labelKey))
        .accessibilityLabel(appState.t(labelKey))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.subheadline)
                .foregroundStyle(.secondary)
            TextField(appState.t("clipboard.search.placeholder"), text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(appState.t("processes.clear_search"))
                .accessibilityLabel(appState.t("processes.clear_search"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(minHeight: 34)
        .liquidGlassSurface(in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ClipboardFilterCategory.allCases, id: \.self) { filter in
                    Button {
                        withAnimation(gentleAnimation) { category = filter }
                    } label: {
                        Text(appState.t(filterLocalizationKey(filter)))
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background {
                                ZStack {
                                    Capsule().fill(category == filter ? Color.accentColor.opacity(isHighContrast ? 0.24 : 0.18) : .clear)
                                    HoverHighlightBackdrop(isCapsule: true)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(category == filter ? .isSelected : [])
                }
            }
        }
        .frame(height: 28)
    }

    private func storeErrorBanner(_ error: ClipboardStoreFailure) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(SaumPalette.warning)
                .accessibilityHidden(true)
            Text(appState.t(error.localizationKey))
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(appState.t("clipboard.store_error.retry")) { monitor.retryStoreOperation() }
                .buttonStyle(.bordered).controlSize(.small)
            Button(appState.t("clipboard.store_error.dismiss")) { monitor.dismissStoreError() }
                .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(SaumPalette.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var storeErrorEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title)
                .foregroundStyle(SaumPalette.warning)
                .accessibilityHidden(true)
            Text(appState.t("clipboard.store_error.title"))
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
            Button(appState.t("clipboard.store_error.retry")) { monitor.retryStoreOperation() }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var itemList: some View {
        Group {
            if filteredResults.isEmpty {
                VStack(spacing: 6) {
                    Text(monitor.items.isEmpty ? appState.t("clipboard.empty.title") : appState.t("clipboard.empty.no_results"))
                        .font(.body.weight(.medium))
                    if monitor.items.isEmpty {
                        Text(appState.t("clipboard.empty.subtitle"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(Array(filteredResults.enumerated()), id: \.element.id) { index, item in
                        itemRow(item, index: index)
                            .id(item.id)
                            .modifier(ClipboardDragModifier(item: item, monitor: monitor))
                            .listRowInsets(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                            .listRowSeparator(.hidden)
                            .listRowBackground(
                                ZStack {
                                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                                        .fill(selected?.id == item.id ? Color.accentColor.opacity(isHighContrast ? 0.22 : 0.14) : .clear)
                                    HoverHighlightBackdrop(cornerRadius: SaumRadius.row)
                                }
                            )
                            .contentShape(Rectangle())
                            .accessibilityAddTraits(selected?.id == item.id ? .isSelected : [])
                            .onTapGesture {
                                listNavigated = true
                                selectedID = item.id
                                searchFocused = false
                                if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { onSelect(item, false) }
                            }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onChange(of: selectedID) { _, selectedID in
                        if let selectedID { proxy.scrollTo(selectedID, anchor: .center) }
                    }
                }
            }
        }
        .frame(width: 264)
        .background(paneFill, in: RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous).strokeBorder(paneStroke, lineWidth: isHighContrast ? 1.1 : 0.6))
    }

    @ViewBuilder
    private func itemRow(_ item: ClipboardItem, index: Int) -> some View {
        HStack(spacing: 9) {
            if item.kind == .image {
                ClipboardThumbnail(monitor: monitor, item: item, isLargePreview: false)
            } else if item.kind == .color, let hex = item.colorHex {
                Circle()
                    .fill(swatchColor(fromHex: hex))
                    .overlay(Circle().stroke(.primary.opacity(0.2), lineWidth: 0.75))
                    .frame(width: 18, height: 18).frame(width: 20, height: 20)
            } else {
                Image(systemName: symbol(for: item))
                    .frame(width: 20)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(rowTitle(for: item))
                    .font(.callout)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(rowSubtitle(for: item))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let selected {
                HStack(spacing: 6) {
                    if selected.kind == .color, let hex = selected.colorHex {
                        Circle()
                            .fill(swatchColor(fromHex: hex))
                            .overlay(Circle().stroke(.primary.opacity(0.2), lineWidth: 0.75))
                            .frame(width: 12, height: 12)
                    }
                    Text(selected.sourceAppName ?? appState.t(kindLocalizationKey(selected.kind)))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(metaSummary(for: selected))
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                ClipboardPreviewActionsView(item: selected, monitor: monitor, language: appState.language)
                    .id(selected.id)
                if selected.kind == .image {
                    ClipboardThumbnail(monitor: monitor, item: selected, isLargePreview: true).id(selected.id)
                        .modifier(ClipboardDragModifier(item: selected, monitor: monitor))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ClipboardLazyTextView(
                        itemID: selected.id,
                        text: resolvedTextItemID == selected.id ? resolvedText ?? previewBody(for: selected) : previewBody(for: selected),
                        isMonospaced: selected.kind == .color,
                        language: appState.language,
                        onNavigate: { offset in _ = moveSelection(offset) },
                        onAction: handlePreviewAction
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: selected.id) {
                        resolvedTextItemID = selected.id
                        resolvedText = nil
                        guard selected.isPayloadDeferred,
                              let text = await monitor.loadFullText(for: selected), !Task.isCancelled else { return }
                        resolvedText = text
                    }
                }
                Spacer(minLength: 0)
                actionButtons(selected)
            } else {
                Text(appState.t("clipboard.empty.no_results"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(paneFill, in: RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous).strokeBorder(paneStroke, lineWidth: isHighContrast ? 1.1 : 0.6))
    }

    private func actionButtons(_ item: ClipboardItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                action(willAutoPaste ? "clipboard.action.paste" : "clipboard.action.copy", icon: "doc.on.doc") {
                    onSelect(item, false)
                }
                if item.hasRichFormatting {
                    action(willAutoPaste ? "clipboard.action.paste_plain" : "clipboard.action.copy_plain", icon: "doc.plaintext") {
                        onSelect(item, true)
                    }
                }
            }
            HStack(spacing: 6) {
                action(item.isPinned ? "clipboard.action.unpin" : "clipboard.action.pin", icon: item.isPinned ? "pin.slash" : "pin") {
                    monitor.togglePin(id: item.id)
                }
                if item.kind == .file || item.kind == .image {
                    action("clipboard.action.send_to_shelf", icon: "tray.and.arrow.down") {
                        onSendToDropShelf(item)
                    }
                }
                action("clipboard.action.delete", icon: "trash") {
                    monitor.delete(id: item.id, undoManager: undoManager)
                }
            }
        }
        .font(.footnote)
    }

    @ViewBuilder
    private func action(_ key: String, icon: String, perform: @escaping () -> Void) -> some View {
        if key == "clipboard.action.delete" {
            Button(role: .destructive, action: perform) {
                Label(appState.t(key), systemImage: icon)
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else if key == "clipboard.action.copy" || key == "clipboard.action.paste" {
            Button(action: perform) {
                Label(appState.t(key), systemImage: icon)
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.defaultAction)
        } else {
            Button(action: perform) {
                Label(appState.t(key), systemImage: icon)
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            SaumHairlineDivider()
            HStack {
                Text(appState.f("clipboard.count.items", filteredResults.count)).monospacedDigit()
                Spacer()
                if !clearConfirmation {
                    ClipboardShortcutHints(appState: appState, kind: selected?.kind, searching: !query.isEmpty,
                                           filtered: category != .all, autoPaste: willAutoPaste)
                }
                if willAutoPaste, let selected {
                    Button { onCopyOnly(selected) } label: {
                        Image(systemName: "doc.on.doc")
                            .frame(width: 22, height: 22)
                            .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.chip))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("clipboard.action.copy_only", language: appState.language))
                    .accessibilityLabel(L10n.string("clipboard.action.copy_only", language: appState.language))
                }
                if clearConfirmation {
                    Text(L10n.string("clipboard.clear.confirm_question", language: appState.language))
                    Button(L10n.string("clipboard.clear.cancel", language: appState.language)) {
                        withAnimation(gentleAnimation) { clearConfirmation = false }
                    }
                    Button(L10n.string("clipboard.clear.confirm", language: appState.language), role: .destructive) {
                        withAnimation(gentleAnimation) { clearConfirmation = false }
                        monitor.clearUnpinned()
                    }
                } else {
                    Button(appState.t("clipboard.action.clear_unpinned")) {
                        withAnimation(gentleAnimation) { clearConfirmation = true }
                        clearConfirmationID = UUID()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var disabledView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "doc.on.clipboard")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(appState.t("clipboard.disabled.title"))
                .font(.title3.weight(.semibold))
            Text(appState.t("clipboard.disabled.subtitle"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(appState.t("clipboard.disabled.enable_now"), action: onEnable)
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func rowTitle(for item: ClipboardItem) -> String {
        if !item.previewText.isEmpty {
            return item.previewText
        }
        if item.kind == .image, let w = item.imageWidth, let h = item.imageHeight {
            return "\(w)×\(h)"
        }
        return item.sourceAppName ?? appState.t(kindLocalizationKey(item.kind))
    }

    private func rowSubtitle(for item: ClipboardItem) -> String {
        let timeText = item.lastUsedAt.formatted(date: .omitted, time: .shortened)
        if let app = item.sourceAppName, !app.isEmpty {
            return "\(app) · \(timeText)"
        }
        return timeText
    }

    private func previewBody(for item: ClipboardItem) -> String {
        if let text = item.textContent, !text.isEmpty {
            return text
        }
        if !item.filePaths.isEmpty {
            return item.filePaths.joined(separator: "\n")
        }
        return item.previewText
    }

    private func metaSummary(for item: ClipboardItem) -> String {
        switch item.kind {
        case .image:
            if let w = item.imageWidth, let h = item.imageHeight {
                let bytes = ByteCountFormatter.string(fromByteCount: Int64(item.imageByteCount ?? 0), countStyle: .file)
                return "\(w)×\(h) · \(bytes)"
            }
            return ""
        case .file:
            return appState.f("clipboard.files_count", item.filePaths.count)
        case .text, .link, .color:
            return appState.f("clipboard.chars", item.characterCount)
        }
    }

    private func symbol(for item: ClipboardItem) -> String {
        switch item.kind {
        case .link: return "link"
        case .file: return "doc"
        case .image: return "photo"
        case .color: return "circle.lefthalf.filled"
        case .text: return "text.alignleft"
        }
    }

    private func kindLocalizationKey(_ kind: ClipboardItemKind) -> String {
        switch kind {
        case .text: return "clipboard.filter.text"
        case .image: return "clipboard.filter.image"
        case .link: return "clipboard.filter.link"
        case .color: return "clipboard.filter.color"
        case .file: return "clipboard.filter.file"
        }
    }

    private func filterLocalizationKey(_ filter: ClipboardFilterCategory) -> String {
        switch filter {
        case .all: return "clipboard.filter.all"
        case .pinned: return "clipboard.filter.pinned"
        case .text: return "clipboard.filter.text"
        case .image: return "clipboard.filter.image"
        case .link: return "clipboard.filter.link"
        case .color: return "clipboard.filter.color"
        case .file: return "clipboard.filter.file"
        }
    }

    private func swatchColor(fromHex hex: String) -> Color {
        guard let rgb = ClipboardColorParser.rgbComponents(fromHex: hex) else { return .clear }
        return Color(.sRGB, red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255, opacity: 1)
    }

    private func moveSelection(_ offset: Int) -> KeyPress.Result {
        guard !filteredResults.isEmpty else { return .handled }
        listNavigated = true
        let index = filteredResults.firstIndex(where: { $0.id == selected?.id }) ?? 0
        let next = min(max(index + offset, 0), filteredResults.count - 1)
        selectedID = filteredResults[next].id
        return .handled
    }

    private func refreshResults() {
        filteredResults = ClipboardSearchEngine.filter(monitor.items, query: query, category: category)
    }

    private static var hasNativeTextSelection: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().length ?? 0 > 0
    }

    private func choose(plain: Bool) {
        if let selected { onSelect(selected, plain && selected.kind.supportsPlainText) }
    }

    private func activateSelection(option: Bool, shift: Bool) {
        if option, let selected { onCopyOnly(selected) } else { choose(plain: shift) }
    }

    private func handleEscape() {
        if clearConfirmation { clearConfirmation = false }
        else if !query.isEmpty { query = "" }
        else if category != .all { category = .all }
        else { onClose() }
    }

    private func switchCategory(_ offset: Int) {
        let categories = ClipboardFilterCategory.allCases
        let index = categories.firstIndex(of: category) ?? 0
        withAnimation(reduceMotion ? nil : SaumMotion.snappy) { category = categories[(index + offset + categories.count) % categories.count] }
    }

    private func selectByIndex(_ index: Int) {
        guard filteredResults.indices.contains(index) else { return }
        selectedID = filteredResults[index].id
        choose(plain: false)
    }

    @discardableResult
    private func openQuickLook() -> Bool {
        guard let selected, selected.kind == .file,
              let path = selected.filePaths.first, FileManager.default.fileExists(atPath: path) else { return false }
        quickLookURL = URL(fileURLWithPath: path)
        return true
    }

    private func handlePreviewAction(_ action: ClipboardPreviewAction) {
        switch action {
        case let .activate(option, shift): activateSelection(option: option, shift: shift)
        case .escape: handleEscape()
        case .quickLook: openQuickLook()
        case .copyItem: if let selected { onCopyOnly(selected) }
        case .deleteItem: if let selected { monitor.delete(id: selected.id, undoManager: undoManager) }
        case .togglePin: if let selected { monitor.togglePin(id: selected.id) }
        case let .switchCategory(offset): switchCategory(offset)
        case let .selectIndex(index): selectByIndex(index)
        }
    }
}

private struct ClipboardThumbnail: View {
    let monitor: ClipboardMonitor
    let item: ClipboardItem
    let isLargePreview: Bool
    @State private var image: NSImage?

    var body: some View {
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
                        .frame(width: 40, height: 40)
                }
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
                    .frame(width: isLargePreview ? 120 : 40, height: isLargePreview ? 80 : 40)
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
