import AppKit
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

    private struct SearchRequestKey: Equatable {
        let query: String
        let category: ClipboardFilterCategory
        let historyRevision: UInt64
        let retryToken: UInt64
    }

    @State private var query = ""
    @State private var category: ClipboardFilterCategory = .all
    @State private var resultSnapshot = ClipboardResultSnapshot(generation: 0, rows: [])
    @State private var isSearching = false
    @State private var searchGeneration: UInt64 = 0
    @State private var searchRetryToken: UInt64 = 0
    @State private var lastSearchedQuery = ""
    @State private var failedSearchKey: SearchRequestKey?
    @State private var completedSearchKey: SearchRequestKey?
    @State private var selectedID: UUID?
    @State private var clearConfirmation = false
    @State private var clearConfirmationID = UUID()
    @State private var quickLookURL: URL?
    @State private var categoryAnimationReset: UUID?
    @State private var resolvedTextItemID: UUID?
    @State private var resolvedText: String?
    @State private var listNavigated = false
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var isHighContrast: Bool { colorSchemeContrast == .increased }
    private var gentleAnimation: Animation { SaumMotion.adaptive(SaumMotion.gentle, reduceMotion: reduceMotion) }

    private var selected: ClipboardItem? { resultSnapshot.rows.first(where: { $0.id == selectedID }) ?? resultSnapshot.rows.first }

    private var willAutoPaste: Bool {
        appState.prefs.clipboardAutoPaste && ClipboardPanelController.canSynthesizePaste
    }

    private var storeUnavailable: Bool {
        monitor.items.isEmpty && !monitor.hasVerifiedStoreContents && !monitor.isLoadingHistory
    }

    private var hasUnpinnedItems: Bool {
        monitor.items.contains { !$0.isPinned }
    }

    private var searchRequestKey: SearchRequestKey {
        SearchRequestKey(
            query: query, category: category, historyRevision: monitor.historyRevision, retryToken: searchRetryToken
        )
    }

    private var canActivateSearchResult: Bool { completedSearchKey == searchRequestKey }

    var body: some View {
        VStack(spacing: SaumSpace.md) {
            header
            if let storeError = monitor.storeError {
                storeErrorBanner(storeError)
            }
            if clearConfirmation {
                clearConfirmationBanner
                    .transition(.opacity)
            }
            if !appState.prefs.clipboardHistoryEnabled {
                disabledView
            } else if storeUnavailable {
                storeErrorEmptyState
            } else {
                ClipboardFilterBar(
                    appState: appState,
                    selection: $category,
                    suppressSelectionAnimation: categoryAnimationReset != nil
                )
                if monitor.items.isEmpty && monitor.isLoadingHistory {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failedSearchKey == searchRequestKey {
                    searchErrorState
                } else {
                    HStack(spacing: SaumSpace.md) {
                        ClipboardPanelListView(
                            monitor: monitor,
                            appState: appState,
                            snapshot: resultSnapshot,
                            query: query,
                            isSearching: isSearching,
                            willAutoPaste: willAutoPaste,
                            isHighContrast: isHighContrast,
                            selectedID: $selectedID,
                            onRowSelected: { id in
                                listNavigated = true
                                selectedID = id
                                searchFocused = false
                            },
                            onSelect: selectSearchResult,
                            onCopyOnly: copySearchResult,
                            onSendToDropShelf: onSendToDropShelf
                        )
                        preview
                    }
                    ClipboardPanelFooter(
                        appState: appState,
                        itemCount: resultSnapshot.rows.count,
                        canUndoDelete: monitor.canUndoDelete,
                        confirmingClear: clearConfirmation,
                        selectedKind: selected?.kind,
                        searching: !query.isEmpty,
                        filtered: category != .all,
                        autoPaste: willAutoPaste,
                        onUndo: performUndoDelete
                    )
                }
            }
        }
        .padding(SaumSpace.md)
        .frame(width: ClipboardPanelMetrics.panelSize.width)
        .frame(
            minHeight: 440,
            idealHeight: ClipboardPanelMetrics.panelSize.height,
            maxHeight: ClipboardPanelMetrics.panelSize.height
        )
        .background {
            let panelShape = RoundedRectangle(cornerRadius: SaumRadius.panel, style: .continuous)
            if reduceTransparency {
                panelShape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(
                        panelShape.strokeBorder(
                            Color.primary.opacity(isHighContrast ? 0.36 : 0.14),
                            lineWidth: SaumStroke.regular
                        )
                    )
            } else {
                Color.clear.liquidGlassSurface(in: panelShape)
                    .overlay(
                        panelShape.strokeBorder(
                            Color.primary.opacity(isHighContrast ? 0.36 : 0),
                            lineWidth: isHighContrast ? SaumStroke.increased : 0
                        )
                    )
            }
        }
        .animation(gentleAnimation, value: clearConfirmation)
        .onAppear {
            searchFocused = true
            if ClipboardSearchEngine.searchWords(from: query).isEmpty {
                applySearchResults(
                    ClipboardSearchEngine.filter(monitor.items, query: "", category: category),
                    generation: searchGeneration,
                    searching: false
                )
            }
        }
        .task(id: searchRequestKey) {
            await runSearch()
        }
        .onChange(of: query) { _, _ in
            listNavigated = false
        }
        .onChange(of: searchFocused) { _, focused in
            if focused { listNavigated = false }
        }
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
            monitor.delete(id: selected.id)
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "zZ"), phases: .down) { press in
            guard press.modifiers.contains(.command),
                  !press.modifiers.contains(.shift),
                  !press.modifiers.contains(.option),
                  !press.modifiers.contains(.control),
                  monitor.canUndoDelete,
                  (listNavigated || !searchFocused || query.isEmpty) else { return .ignored }
            performUndoDelete()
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
            copySearchResult(selected)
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
                        .clipboardFocus()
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
        HStack(spacing: SaumSpace.sm) {
            if appState.prefs.clipboardHistoryEnabled && !storeUnavailable {
                searchField
            } else {
                Label(appState.t("clipboard.panel.title"), systemImage: "doc.on.clipboard")
                    .font(.headline)
                Spacer()
            }
            if appState.prefs.clipboardHistoryEnabled && monitor.isMonitoring {
                ClipboardRecordingControl(monitor: monitor, appState: appState).fixedSize()
            }
            if appState.prefs.clipboardHistoryEnabled && monitor.isMonitoring && !storeUnavailable {
                headerMoreMenu
            } else {
                headerIconButton("gearshape", labelKey: "settings.title", action: onSettings)
            }
            headerIconButton("xmark", labelKey: "clipboard.preview.close", action: onClose)
        }
    }

    private var headerMoreMenu: some View {
        Menu {
            Button(role: .destructive) {
                withAnimation(gentleAnimation) { clearConfirmation = true }
                clearConfirmationID = UUID()
            } label: {
                Label(appState.t("clipboard.action.clear_unpinned"), systemImage: "trash")
            }
            .disabled(!hasUnpinnedItems)
            Divider()
            Button(action: onSettings) {
                Label(appState.t("settings.title"), systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.callout.weight(.medium))
                .frame(width: 24, height: 24)
                .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.control))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .clipboardFocus()
        .help(appState.t("footer.more"))
        .accessibilityLabel(appState.t("footer.more"))
    }

    private func headerIconButton(_ symbol: String, labelKey: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.callout.weight(.medium))
                .frame(width: 24, height: 24)
                .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clipboardFocus()
        .help(appState.t(labelKey))
        .accessibilityLabel(appState.t(labelKey))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.subheadline)
                .foregroundStyle(searchFocused ? Color.accentColor : Color.readableSecondary)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            TextField(appState.t("clipboard.search.placeholder"), text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .focusEffectDisabled()
                .accessibilityLabel(appState.t("clipboard.search.placeholder"))
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(HoverHighlightBackdrop(isCapsule: true))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .clipboardFocus(in: Circle())
                .help(appState.t("processes.clear_search"))
                .accessibilityLabel(appState.t("processes.clear_search"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 34)
        .background {
            let shape = RoundedRectangle(cornerRadius: ClipboardPanelMetrics.paneRadius, style: .continuous)
            if reduceTransparency {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            } else {
                Color.clear.liquidGlassSurface(in: shape)
            }
            Color.clear.contentShape(shape).onTapGesture { searchFocused = true }
            let edge = isHighContrast ? Color.primary : Color.accentColor
            shape.strokeBorder(
                searchFocused ? edge.opacity(isHighContrast ? 1 : 0.68) : Color.primary.opacity(isHighContrast ? 0.36 : 0.10),
                lineWidth: searchFocused && isHighContrast ? SaumStroke.ring : SaumStroke.regular
            )
            .animation(reduceMotion ? nil : SaumMotion.quickFade, value: searchFocused)
            .allowsHitTesting(false)
        }
    }

    private var clearConfirmationBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "trash")
                .foregroundStyle(SaumPalette.critical)
                .accessibilityHidden(true)
            Text(L10n.string("clipboard.clear.confirm_question", language: appState.language))
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.string("clipboard.clear.cancel", language: appState.language)) {
                withAnimation(gentleAnimation) { clearConfirmation = false }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .clipboardFocus()
            Button(L10n.string("clipboard.clear.confirm", language: appState.language), role: .destructive) {
                withAnimation(gentleAnimation) { clearConfirmation = false }
                monitor.clearUnpinned()
            }
            .buttonStyle(.borderedProminent).tint(SaumPalette.critical).controlSize(.small)
            .clipboardFocus(in: Capsule(), prominent: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(SaumPalette.critical.opacity(0.09), in: RoundedRectangle(cornerRadius: ClipboardPanelMetrics.paneRadius, style: .continuous))
        .accessibilityElement(children: .contain)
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
            if error != .writeFailed {
                Button(appState.t("clipboard.store_error.retry")) { monitor.retryStoreOperation() }
                    .buttonStyle(.bordered).controlSize(.small)
                    .clipboardFocus()
            }
            Button(appState.t("clipboard.store_error.dismiss")) { monitor.dismissStoreError() }
                .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                .padding(.horizontal, SaumSpace.xs)
                .padding(.vertical, SaumSpace.xxs)
                .clipboardFocus()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(SaumPalette.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: ClipboardPanelMetrics.paneRadius, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var searchErrorState: some View {
        ContentUnavailableView {
            Label(appState.t("clipboard.store_error.search_failed"), systemImage: "exclamationmark.triangle.fill")
        } actions: {
            Button(appState.t("clipboard.store_error.retry")) {
                searchRetryToken &+= 1
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .clipboardFocus()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var storeErrorEmptyState: some View {
        ContentUnavailableView {
            Label(appState.t("clipboard.store_error.title"), systemImage: "exclamationmark.triangle.fill")
        } actions: {
            Button(appState.t("clipboard.store_error.retry")) { monitor.retryStoreOperation() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .clipboardFocus()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let selected {
                HStack(spacing: 6) {
                    Text(selected.sourceAppName ?? appState.t(selected.kind.localizationKey))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(metaSummary(for: selected))
                        .font(.footnote)
                        .foregroundStyle(ClipboardPanelMetrics.detailText(highContrast: isHighContrast))
                        .monospacedDigit()
                        .lineLimit(1)
                        .layoutPriority(1)
                }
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
                    .modifier(ClipboardColorPreview(item: selected, monitor: monitor))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: selected.id) {
                        resolvedTextItemID = selected.id
                        resolvedText = nil
                        guard selected.isPayloadDeferred,
                              let text = await monitor.loadFullText(for: selected), !Task.isCancelled else { return }
                        resolvedText = text
                    }
                }
                actionButtons(selected)
            } else if !isSearching {
                ContentUnavailableView {
                    Label(
                        appState.t(monitor.items.isEmpty ? "clipboard.empty.title" : "clipboard.empty.no_results"),
                        systemImage: monitor.items.isEmpty ? "doc.on.clipboard" : "magnifyingglass"
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .modifier(ClipboardPane())
    }

    private func actionButtons(_ item: ClipboardItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if appState.prefs.clipboardHistoryEnabled && appState.prefs.clipboardAutoPaste && !willAutoPaste {
                Button {
                    appState.onRequestAccessibilityPermission?()
                } label: {
                    Label(appState.t("clipboard.autopaste.needs_ax"), systemImage: "accessibility")
                }
                .buttonStyle(.link)
                .padding(SaumSpace.xs)
                .clipboardFocus()
                .help(appState.t("settings.clipboard.auto_paste.needs_ax"))
            }
            ClipboardPreviewActionsView(item: item, monitor: monitor, language: appState.language) {
                Button { selectSearchResult(item, plain: false) } label: {
                    HStack(spacing: SaumSpace.sm) {
                        Text(appState.t(willAutoPaste ? "clipboard.action.paste" : "clipboard.action.copy"))
                            .font(.callout.weight(.semibold))
                        Image(systemName: "return")
                            .font(.footnote.weight(.semibold))
                            .opacity(isHighContrast ? 1 : 0.9)
                            .accessibilityHidden(true)
                    }
                    .frame(minWidth: 64)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canActivateSearchResult)
            } leadingActions: {
                if willAutoPaste {
                    Button { copySearchResult(item) } label: {
                        Label(appState.t("clipboard.action.copy_only"), systemImage: "doc.on.doc")
                    }
                }
                if item.hasRichFormatting {
                    Button { selectSearchResult(item, plain: true) } label: {
                        Label(
                            appState.t(willAutoPaste ? "clipboard.action.paste_plain" : "clipboard.action.copy_plain"),
                            systemImage: "doc.plaintext"
                        )
                    }
                }
            } trailingActions: {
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
            .id(item.id)
        }
    }

    private var disabledView: some View {
        VStack(spacing: SaumSpace.section) {
            Image(systemName: "doc.on.clipboard")
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: SaumSpace.xs) {
                Text(appState.t("clipboard.disabled.title"))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Text(appState.t("clipboard.disabled.subtitle"))
                    .font(.callout)
                    .foregroundStyle(Color.readableSecondary)
            }
            Button(appState.t("clipboard.disabled.enable_now"), action: onEnable)
                .saumGlassButton(prominent: true)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .clipboardFocus(in: Capsule(), prominent: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func previewBody(for item: ClipboardItem) -> String {
        if let text = item.textContent, !text.isEmpty { return text }
        if !item.filePaths.isEmpty { return item.filePaths.joined(separator: "\n") }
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

    private func runSearch() async {
        searchGeneration &+= 1
        let generation = searchGeneration
        let request = searchRequestKey
        let currentQuery = query
        let currentCategory = category
        let queryChanged = currentQuery != lastSearchedQuery
        lastSearchedQuery = currentQuery
        failedSearchKey = nil
        completedSearchKey = nil

        if ClipboardSearchEngine.searchWords(from: currentQuery).isEmpty {
            applySearchResults(
                ClipboardSearchEngine.filter(monitor.items, query: "", category: currentCategory),
                generation: generation,
                searching: false,
                completedKey: request
            )
            return
        }

        applySearchResults(
            ClipboardSearchEngine.filter(monitor.items, query: currentQuery, category: currentCategory),
            generation: generation,
            searching: true
        )

        if queryChanged {
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled, generation == searchGeneration, request == searchRequestKey else { return }
        }

        do {
            let results = try await monitor.searchSummaries(query: currentQuery, category: currentCategory)
            guard !Task.isCancelled, generation == searchGeneration, request == searchRequestKey else { return }
            applySearchResults(results, generation: generation, searching: false, completedKey: request)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == searchGeneration, request == searchRequestKey else { return }
            applySearchResults([], generation: generation, searching: false, failedKey: request)
        }
    }

    private func applySearchResults(_ rows: [ClipboardItem], generation: UInt64, searching: Bool,
                                    completedKey: SearchRequestKey? = nil, failedKey: SearchRequestKey? = nil) {
        guard generation == searchGeneration else { return }
        resultSnapshot = ClipboardResultSnapshot(generation: generation, rows: rows)
        isSearching = searching
        if let completedKey { self.completedSearchKey = completedKey }
        if let failedKey { self.failedSearchKey = failedKey }
        guard !searching || !rows.isEmpty else { return }
        let nextID = selectedID.flatMap { resultSnapshot.indexByID[$0] == nil ? nil : $0 } ?? rows.first?.id
        guard selectedID != nextID else { return }
        selectedID = nextID
    }

    private func performUndoDelete() {
        guard monitor.canUndoDelete else { return }
        Task {
            if let restoredID = await monitor.undoLastDelete() {
                selectedID = restoredID
            }
        }
    }

    private func moveSelection(_ offset: Int) -> KeyPress.Result {
        guard !resultSnapshot.rows.isEmpty else { return .handled }
        listNavigated = true
        let index = selectedID.flatMap { resultSnapshot.indexByID[$0] } ?? 0
        let next = min(max(index + offset, 0), resultSnapshot.rows.count - 1)
        guard next != index else { return .handled }
        selectedID = resultSnapshot.rows[next].id
        return .handled
    }

    private static var hasNativeTextSelection: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange().length ?? 0 > 0
    }

    private func selectSearchResult(_ item: ClipboardItem, plain: Bool) {
        guard canActivateSearchResult else { return }
        onSelect(item, plain && item.kind.supportsPlainText)
    }

    private func copySearchResult(_ item: ClipboardItem) {
        guard canActivateSearchResult else { return }
        onCopyOnly(item)
    }

    private func activateSelection(option: Bool, shift: Bool) {
        guard let selected else { return }
        if option { copySearchResult(selected) } else { selectSearchResult(selected, plain: shift) }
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
        let next = categories[(index + offset + categories.count) % categories.count]
        guard next != category else { return }
        let generation = UUID()
        categoryAnimationReset = generation
        withTransaction(Transaction(animation: nil)) { category = next }
        DispatchQueue.main.async {
            if generation == categoryAnimationReset { categoryAnimationReset = nil }
        }
    }

    private func selectByIndex(_ index: Int) {
        guard canActivateSearchResult, resultSnapshot.rows.indices.contains(index) else { return }
        let item = resultSnapshot.rows[index]
        selectedID = item.id
        onSelect(item, false)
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
        case .copyItem: if let selected { copySearchResult(selected) }
        case .deleteItem: if let selected { monitor.delete(id: selected.id) }
        case .undoDelete: performUndoDelete()
        case .togglePin: if let selected { monitor.togglePin(id: selected.id) }
        case let .switchCategory(offset): switchCategory(offset)
        case let .selectIndex(index): selectByIndex(index)
        }
    }
}
