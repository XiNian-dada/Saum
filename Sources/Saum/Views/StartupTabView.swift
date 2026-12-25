import SwiftUI
import SaumCore

extension AppKitTabDeckNSView {
    // Specialize the deck's generic wrapper so the reader owns the tab's only scroll view.
    static func scrollable(_ startup: StartupTabView) -> AnyView {
        AnyView(ScrollViewReader { proxy in
            let scroll = ScrollView {
                startup.withScrollProxy(proxy)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                scroll.scrollEdgeEffectStyle(.soft, for: .bottom)
            } else {
                scroll
            }
            #else
            scroll
            #endif
        })
    }
}

/// An indexed startup entry caches localized identity and defers normalized search text until needed.
private struct StartupSearchEntry: Identifiable {
    let item: StartupItem
    var normalizedSearchText: String?
    let identity: StartupItem.DisplayIdentity
    let scopeText: String
    let runtimeText: String
    let enablementText: String?

    var id: String { item.id }
}

/// Architecture: Builds a localized search index and renders expandable startup audit rows.
/// Performance: Search text is normalized lazily and only visible results are filtered on query changes.
/// Troubleshooting: Distinguish an incomplete audit from an empty result before diagnosing missing launch items.
struct StartupTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var itemPendingToggle: StartupItem?
    @State private var expandedItemIDs: Set<String> = []
    @State private var search = ""
    @State private var indexedItems: [StartupSearchEntry]
    @State private var visibleItems: [StartupSearchEntry]
    @State private var issueCount: Int
    @FocusState private var searchFocused: Bool
    private var scrollProxy: ScrollViewProxy?

    private var isActive: Bool { state.isPopoverOpen && state.selectedTab == .startup }

    fileprivate func withScrollProxy(_ proxy: ScrollViewProxy) -> Self {
        var content = self
        content.scrollProxy = proxy
        return content
    }

    init(state: AppState) {
        self.state = state
        let snapshot = Self.makeSearchEntries(from: state.filteredStartupItems, language: state.language, includeNormalizedSearch: false)
        _indexedItems = State(initialValue: snapshot.entries)
        _visibleItems = State(initialValue: snapshot.entries)
        _issueCount = State(initialValue: snapshot.issueCount)
    }

    var body: some View {
        let items = visibleItems
        let target = focusedItem
        let scrollID = target.flatMap { item in
            expandedItemIDs.contains(item.id) && items.contains(where: { $0.item == item }) ? item.id : nil
        }

        VStack(spacing: SaumSpace.section) {
            PopoverSearchField(
                text: $search,
                placeholder: state.t("common.filter"),
                clearLabel: state.t("processes.clear_search"),
                focused: $searchFocused
            )
            SurfaceCard(padding: 12) {
                HStack {
                    Toggle(state.t("startup.issues_only"), isOn: $state.showOnlyStartupIssues)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.callout)
                    Spacer()
                    Text(state.f("startup.count_summary_fmt", items.count, issueCount))
                        .readableSecondaryNumericText()
                }
            }

            if state.lastStartupAuditAt == nil || state.startupAuditIncomplete {
                Text(state.t(state.lastStartupAuditAt == nil ? "audit.pending" : "audit.incomplete"))
                    .font(.callout)
                    .foregroundStyle(state.startupAuditIncomplete ? SaumPalette.warning : Color.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }

            if items.isEmpty, state.lastStartupAuditAt != nil, !state.startupAuditIncomplete {
                SurfaceCard(padding: 16) {
                    ContentUnavailableView(
                        !search.isEmpty ? state.t("common.no_results") : state.t(state.showOnlyStartupIssues ? "startup.empty_issues" : "startup.empty_all"),
                        systemImage: !search.isEmpty ? "magnifyingglass" : "checkmark.seal.fill"
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
            } else if !items.isEmpty {
                let lastItemID = items.last?.id
                SurfaceCard(padding: SaumSpace.list) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                startupRow(item)
                                if item.id != lastItemID {
                                    Divider().padding(.leading, 28)
                                }
                            }
                            .id(item.id)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous))
            }
        }
        .onAppear { state.motionBindings?.startup = (toggleStartupExpansion, $expandedItemIDs) }
        .onDisappear { state.motionBindings?.startup = nil }
        .onChange(of: target, initial: true) { _, item in
            if let item { revealFocusedItem(item) }
        }
        .task(id: scrollID) {
            guard let scrollID else { return }
            // Let the filtered lazy stack register the expanded row before scrolling.
            await Task.yield()
            guard !Task.isCancelled, isActive, state.focusedStartupItemID == scrollID else { return }
            withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                scrollProxy?.scrollTo(scrollID, anchor: .top)
            }
            state.focusedStartupItemID = nil
        }
        .onChange(of: search) { _, query in updateVisibleItems(query: query) }
        .onChange(of: state.startupItems) { _, _ in refreshSearchIndex() }
        .onChange(of: state.showOnlyStartupIssues) { _, _ in refreshSearchIndex() }
        .onChange(of: state.language) { _, _ in refreshSearchIndex() }
        .background {
            if isActive {
                Button(state.t("common.filter")) { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command).hidden()
            }
        }
        .onExitCommand {
            guard isActive, itemPendingToggle == nil else { return }
            if !search.isEmpty {
                search = ""
                searchFocused = true
            } else {
                AppDelegate.sharedDelegate.popover?.performClose(nil)
            }
        }
        .confirmationDialog(
            itemPendingToggle?.isDisabled == true ? state.t("startup.confirm.enable_title") : state.t("startup.confirm.disable_title"),
            isPresented: Binding(get: { itemPendingToggle != nil }, set: { if !$0 { itemPendingToggle = nil } }),
            presenting: itemPendingToggle
        ) { item in
            let enabling = item.isDisabled
            Button(
                enabling ? state.f("startup.confirm.enable_action", item.label) : state.f("startup.confirm.disable_action", item.label),
                role: enabling ? nil : .destructive
            ) {
                state.toggleStartupItem(item)
                itemPendingToggle = nil
            }
            Button(state.t("common.cancel"), role: .cancel) { itemPendingToggle = nil }
        } message: { item in
            Text(state.f(item.isDisabled ? "startup.confirm.enable_msg" : "startup.confirm.disable_msg", item.label))
        }
    }

    private func startupRow(_ entry: StartupSearchEntry) -> some View {
        let item = entry.item
        let isExpanded = expandedItemIDs.contains(item.id)
        let titleInfo = entry.identity
        let subtitleParts = [
            entry.scopeText,
            entry.runtimeText,
            entry.enablementText,
            titleInfo.disambiguator
        ].compactMap { $0 }
        let subtitle = subtitleParts.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    toggleStartupExpansion(item.id)
                } label: {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "chevron.right")
                            .readableSecondaryText(font: .caption.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : SaumMotion.panel, value: isExpanded)
                            .frame(width: 20, height: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(titleInfo.title)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(item.isDisabled ? Color.readableSecondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Text(subtitle)
                                .readableSecondaryText(font: .caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(subtitle)
                .accessibilityValue(state.t(isExpanded ? "common.expanded" : "common.collapsed"))

                if let issueBadge = problemBadge(for: item) {
                    StatusBadge(text: issueBadge.text, color: issueBadge.color)
                }

                Menu {
                    if item.canToggleInUserDomain {
                        startupToggleButton(item, disableLabel: state.t("startup.disable_with_ellipsis"))
                        Divider()
                    }
                    Button(state.t("startup.reveal_plist")) { SystemActions.revealInFinder(path: item.plistPath) }
                } label: {
                    Image(systemName: "ellipsis")
                        .readableSecondaryText(font: .callout.weight(.medium))
                        .frame(width: 24, height: 24)
                        .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.control, hoverAlpha: 0.08))
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(state.t("footer.more"))
            }

            if case .brokenPlist(let reason) = item.issue {
                startupIssueDetail(reason, lineLimit: isExpanded ? nil : 2)
            } else if case .missingExecutable(let path) = item.issue {
                startupIssueDetail(state.f("startup.missing_binary_fmt", path), lineLimit: isExpanded ? nil : 1)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let fullIdentifier = titleInfo.identifier {
                        Text(fullIdentifier)
                            .readableSecondaryText(font: .caption.monospaced())
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    if let exec = item.executablePath {
                        Text(exec)
                            .readableSecondaryText()
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    if item.pid != nil || item.runs != nil {
                        HStack(spacing: 10) {
                            if let pid = item.pid {
                                Text(state.f("startup.pid_fmt", pid))
                                    .readableSecondaryNumericText()
                            }
                            if let runs = item.runs {
                                Text(state.f("startup.runs_fmt", runs))
                                    .readableSecondaryNumericText()
                            }
                            Spacer()
                        }
                    }

                    HStack(spacing: 8) {
                        Button(state.t("startup.reveal_plist")) { SystemActions.revealInFinder(path: item.plistPath) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        if item.issue.hasProblem {
                            let muteKey = AnomalyEngine.startupMuteKey(label: item.label)
                            let isMuted = state.isMuteKeySuppressed(muteKey)
                            Button(state.t(isMuted ? "alerts.restore" : "alerts.action.ignore")) {
                                if isMuted { state.unmuteAnomalyKey(muteKey) }
                                else { state.muteAnomalyKey(muteKey, displayName: item.label) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Spacer()

                        if item.canToggleInUserDomain {
                            startupToggleButton(item, disableLabel: state.t("startup.disable_with_ellipsis"))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous).fill(.quinary))
                .overlay(
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: SaumStroke.hairline)
                )
                .padding(.leading, 26)
                .transition(reduceMotion ? .opacity : .appleReveal)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .clipped()
        .interactiveRow(cornerRadius: SaumRadius.row)
        .contextMenu {
            Button(state.t("common.copy_path")) {
                SystemActions.copyToClipboard(item.plistPath)
                let copiedName = URL(fileURLWithPath: item.plistPath).lastPathComponent
                state.setActionFeedback(state.f("ports.copied_fmt", copiedName.isEmpty ? item.plistPath : copiedName), isError: false)
            }
            Button(state.t("startup.reveal_plist")) { SystemActions.revealInFinder(path: item.plistPath) }
            if item.canToggleInUserDomain {
                Divider()
                startupToggleButton(item, disableLabel: state.t("startup.disable_with_ellipsis"))
            }
        }
    }

    private func startupToggleButton(_ item: StartupItem, disableLabel: String) -> some View {
        Button(item.isDisabled ? state.t("startup.enable") : disableLabel, role: item.isDisabled ? nil : .destructive) {
            itemPendingToggle = item
        }
    }

    private func startupIssueDetail(_ text: String, lineLimit: Int?) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(SaumPalette.warning)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.leading, 26)
    }

    private func toggleStartupExpansion(_ id: String) {
        withAnimation(SaumMotion.adaptive(SaumMotion.panel, reduceMotion: reduceMotion)) {
            if expandedItemIDs.contains(id) { expandedItemIDs.remove(id) } else { expandedItemIDs.insert(id) }
        }
    }

    private func refreshSearchIndex() {
        let trimmedQuery = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let snapshot = Self.makeSearchEntries(from: state.filteredStartupItems, language: state.language, includeNormalizedSearch: !trimmedQuery.isEmpty)
        indexedItems = snapshot.entries
        let result = trimmedQuery.isEmpty
            ? (items: snapshot.entries, issueCount: snapshot.issueCount)
            : Self.filter(snapshot.entries, trimmedQuery: trimmedQuery)
        visibleItems = result.items
        issueCount = result.issueCount
    }

    private func updateVisibleItems(query: String) {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            visibleItems = indexedItems
            issueCount = indexedItems.reduce(0) { $0 + ($1.item.issue.hasProblem ? 1 : 0) }
            return
        }
        if indexedItems.contains(where: { $0.normalizedSearchText == nil }) {
            var populated = indexedItems
            Self.populateNormalizedSearchText(&populated)
            indexedItems = populated
        }
        let result = Self.filter(indexedItems, trimmedQuery: trimmedQuery)
        visibleItems = result.items
        issueCount = result.issueCount
    }

    private static func makeSearchEntries(
        from items: [StartupItem], language: AppLanguage, includeNormalizedSearch: Bool
    ) -> (entries: [StartupSearchEntry], issueCount: Int) {
        let identities = StartupItem.resolvedDisplayIdentities(for: items, language: language)
        var entries: [StartupSearchEntry] = []
        entries.reserveCapacity(items.count)
        var issues = 0
        for item in items {
            if item.issue.hasProblem { issues += 1 }
            let identity = identities[item.id] ?? StartupItem.DisplayIdentity(
                title: item.baseDisplayIdentity.title, identifier: item.baseDisplayIdentity.identifier, disambiguator: nil
            )
            let folded = includeNormalizedSearch ? searchText(for: item, title: identity.title) : nil
            entries.append(StartupSearchEntry(
                item: item, normalizedSearchText: folded, identity: identity,
                scopeText: item.scope.localizedDisplayName(language: language),
                runtimeText: item.runtimeState.localizedLabel(language: language),
                enablementText: item.enablement.localizedLabel(language: language)
            ))
        }
        return (entries, issues)
    }

    private static func populateNormalizedSearchText(_ entries: inout [StartupSearchEntry]) {
        for idx in entries.indices where entries[idx].normalizedSearchText == nil {
            let item = entries[idx].item
            entries[idx].normalizedSearchText = searchText(for: item, title: entries[idx].identity.title)
        }
    }

    private static func searchText(for item: StartupItem, title: String) -> String {
        normalize("\(title) \(item.label) \(item.plistPath) \(item.executablePath ?? "")")
    }

    private static func filter(_ entries: [StartupSearchEntry], trimmedQuery: String) -> (items: [StartupSearchEntry], issueCount: Int) {
        let normalizedQuery = normalize(trimmedQuery)
        var visible: [StartupSearchEntry] = []
        visible.reserveCapacity(entries.count)
        var issues = 0
        for entry in entries where (entry.normalizedSearchText ?? "").contains(normalizedQuery) {
            visible.append(entry)
            if entry.item.issue.hasProblem { issues += 1 }
        }
        return (visible, issues)
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive], locale: .current)
    }

    private func problemBadge(for item: StartupItem) -> (text: String, color: Color)? {
        switch item.issue {
        case .crashLoop(_, let exitCode):
            return (state.f("startup.badge.crash_loop_fmt", StartupIssue.exitDescription(exitCode, language: state.language)), SaumPalette.critical)
        case .brokenPlist:
            return (state.t("startup.badge.broken"), SaumPalette.warning)
        case .missingExecutable:
            return (state.t("startup.badge.missing"), SaumPalette.warning)
        case .nonZeroExit(let code):
            return item.issue.hasProblem ? (StartupIssue.exitDescription(code, language: state.language), SaumPalette.warning) : nil
        case .none:
            return nil
        }
    }

    private var focusedItem: StartupItem? {
        guard isActive, let id = state.focusedStartupItemID else { return nil }
        return state.startupItems.first { $0.id == id }
    }

    private func revealFocusedItem(_ item: StartupItem) {
        if state.showOnlyStartupIssues && !item.issue.hasProblem {
            state.showOnlyStartupIssues = false
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let target = Self.makeSearchEntries(from: [item], language: state.language, includeNormalizedSearch: true)
            if Self.filter(target.entries, trimmedQuery: query).items.isEmpty {
                search = ""
            }
        }
        expandedItemIDs.insert(item.id)
    }
}
