import SwiftUI
import SaumCore

private struct StartupSearchEntry: Identifiable {
    let item: StartupItem
    var normalizedSearchText: String?
    let identity: StartupItem.DisplayIdentity
    let scopeText: String
    let runtimeText: String
    let enablementText: String?

    var id: String { item.id }
}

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

    private var isActive: Bool { state.isPopoverOpen && state.selectedTab == .startup }

    init(state: AppState) {
        self.state = state
        let snapshot = Self.makeSearchEntries(from: state.filteredStartupItems, language: state.language, includeNormalizedSearch: false)
        _indexedItems = State(initialValue: snapshot.entries)
        _visibleItems = State(initialValue: snapshot.entries)
        _issueCount = State(initialValue: snapshot.issueCount)
    }

    var body: some View {
        let items = visibleItems

        VStack(spacing: 14) {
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
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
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
                SurfaceCard(padding: 10) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { item in
                            startupRow(item)
                            if item.id != lastItemID {
                                SaumHairlineDivider(leadingInset: 28)
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous))
            }
        }
        .onAppear {
            consumeFocusedItemIfNeeded()
            state.motionBindings?.startup = (toggleStartupExpansion, $expandedItemIDs)
        }
        .onDisappear { state.motionBindings?.startup = nil }
        .onChange(of: state.focusedStartupItemID) { _, _ in consumeFocusedItemIfNeeded() }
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
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : SaumMotion.snappy, value: isExpanded)
                            .frame(width: 20, height: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(titleInfo.title)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(item.isDisabled ? Color.readableSecondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(Color.readableSecondary)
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
                        if item.isDisabled {
                            Button(state.t("startup.enable")) { itemPendingToggle = item }
                        } else {
                            Button(state.t("startup.disable_with_ellipsis"), role: .destructive) { itemPendingToggle = item }
                        }
                        Divider()
                    }
                    Button(state.t("startup.reveal_plist")) { SystemActions.revealInFinder(path: item.plistPath) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.readableSecondary)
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
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(SaumPalette.warning)
                    .lineLimit(2)
                    .padding(.leading, 26)
            } else if case .missingExecutable(let path) = item.issue {
                Text(state.f("startup.missing_binary_fmt", path))
                    .font(.subheadline)
                    .foregroundStyle(SaumPalette.warning)
                    .lineLimit(1)
                    .padding(.leading, 26)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let fullIdentifier = titleInfo.identifier {
                        Text(fullIdentifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    if let exec = item.executablePath {
                        Text(exec)
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    if item.pid != nil || item.runs != nil {
                        HStack(spacing: 10) {
                            if let pid = item.pid {
                                Text(state.f("startup.pid_fmt", pid))
                                    .font(.subheadline)
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }
                            if let runs = item.runs {
                                Text(state.f("startup.runs_fmt", runs))
                                    .font(.subheadline)
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }
                            Spacer()
                        }
                    }

                    HStack(spacing: 8) {
                        Button(state.t("startup.reveal_plist")) { SystemActions.revealInFinder(path: item.plistPath) }
                            .compactPillButton(.neutral)

                        if item.issue.hasProblem {
                            let muteKey = AnomalyEngine.startupMuteKey(label: item.label)
                            if state.isMuteKeySuppressed(muteKey) {
                                Button(state.t("alerts.restore")) { state.unmuteAnomalyKey(muteKey) }
                                    .compactPillButton(.neutral)
                            } else {
                                Button(state.t("alerts.action.ignore")) { state.muteAnomalyKey(muteKey, displayName: item.label) }
                                    .compactPillButton(.neutral)
                            }
                        }

                        Spacer()

                        if item.canToggleInUserDomain {
                            if item.isDisabled {
                                Button(state.t("startup.enable")) { itemPendingToggle = item }
                                    .compactPillButton(.neutral)
                            } else {
                                Button("\(state.t("startup.disable"))…", role: .destructive) { itemPendingToggle = item }
                                    .compactPillButton(.destructive)
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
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
                if item.isDisabled {
                    Button(state.t("startup.enable")) { itemPendingToggle = item }
                } else {
                    Button("\(state.t("startup.disable"))…", role: .destructive) { itemPendingToggle = item }
                }
            }
        }
    }

    private func toggleStartupExpansion(_ id: String) {
        withAnimation(SaumMotion.adaptive(SaumMotion.snappy, reduceMotion: reduceMotion)) {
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
        let identities = StartupItem.resolvedDisplayIdentities(for: items)
        var entries: [StartupSearchEntry] = []
        entries.reserveCapacity(items.count)
        var issues = 0
        for item in items {
            if item.issue.hasProblem { issues += 1 }
            let identity = identities[item.id] ?? StartupItem.DisplayIdentity(
                title: item.baseDisplayIdentity.title, identifier: item.baseDisplayIdentity.identifier, disambiguator: nil
            )
            let folded = includeNormalizedSearch ? normalize("\(item.label) \(item.plistPath) \(item.executablePath ?? "")") : nil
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
            entries[idx].normalizedSearchText = normalize("\(item.label) \(item.plistPath) \(item.executablePath ?? "")")
        }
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
        case .crashLoop(let runs, let exitCode):
            return (state.f("startup.badge.crash_loop_fmt", runs, exitCode), SaumPalette.critical)
        case .brokenPlist:
            return (state.t("startup.badge.broken"), SaumPalette.warning)
        case .missingExecutable:
            return (state.t("startup.badge.missing"), SaumPalette.warning)
        case .nonZeroExit(let code):
            return code == -9 ? nil : (state.f("startup.badge.exit_fmt", code), SaumPalette.warning)
        case .none:
            return nil
        }
    }

    private func consumeFocusedItemIfNeeded() {
        guard let focused = state.focusedStartupItemID else { return }
        expandedItemIDs.insert(focused)
        state.focusedStartupItemID = nil
    }
}
