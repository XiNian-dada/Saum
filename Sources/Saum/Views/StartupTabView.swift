import SwiftUI
import SaumCore

struct StartupTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var itemPendingToggle: StartupItem?
    @State private var expandedItemIDs: Set<String> = []
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let items = state.filteredStartupItems.filter {
            search.isEmpty || "\($0.label) \($0.plistPath) \($0.executablePath ?? "")".localizedCaseInsensitiveContains(search)
        }
        let issueCount = items.filter(\.issue.hasProblem).count
        let identities = StartupItem.resolvedDisplayIdentities(for: items)

        VStack(spacing: 14) {
            TextField(state.t("common.filter"), text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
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
                        systemImage: "checkmark.seal.fill"
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
            } else if !items.isEmpty {
                SurfaceCard(padding: 10) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { item in
                            startupRow(item, identity: identities[item.id])
                            if item.id != items.last?.id {
                                SaumHairlineDivider(leadingInset: 28)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            consumeFocusedItemIfNeeded()
        }
        .onChange(of: state.focusedStartupItemID) { _, _ in
            consumeFocusedItemIfNeeded()
        }
        .background {
            Button(state.t("common.filter")) { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command).hidden()
        }
        .onExitCommand {
            if !search.isEmpty { search = "" } else { AppDelegate.sharedDelegate.popover?.performClose(nil) }
        }
        .confirmationDialog(
            itemPendingToggle?.isDisabled == true ? state.t("startup.confirm.enable_title") : state.t("startup.confirm.disable_title"),
            isPresented: Binding(
                get: { itemPendingToggle != nil },
                set: { if !$0 { itemPendingToggle = nil } }
            ),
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
            Button(state.t("common.cancel"), role: .cancel) {
                itemPendingToggle = nil
            }
        } message: { item in
            if item.isDisabled {
                Text(state.f("startup.confirm.enable_msg", item.label))
            } else {
                Text(state.f("startup.confirm.disable_msg", item.label))
            }
        }
    }

    private func startupRow(_ item: StartupItem, identity: StartupItem.DisplayIdentity?) -> some View {
        let isExpanded = expandedItemIDs.contains(item.id)
        let titleInfo = identity ?? {
            let base = item.baseDisplayIdentity
            return StartupItem.DisplayIdentity(title: base.title, identifier: base.identifier, disambiguator: nil)
        }()
        let scopeText = item.scope.localizedDisplayName(language: state.language)
        let subtitleParts = [
            scopeText,
            item.runtimeState.localizedLabel(language: state.language),
            item.enablement.localizedLabel(language: state.language),
            titleInfo.disambiguator
        ].compactMap { $0 }
        let subtitle = subtitleParts.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    withAnimation(SaumMotion.adaptive(SaumMotion.snappy, reduceMotion: reduceMotion)) {
                        if isExpanded {
                            expandedItemIDs.remove(item.id)
                        } else {
                            expandedItemIDs.insert(item.id)
                        }
                    }
                } label: {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: isExpanded)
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
                            Button(state.t("startup.enable")) {
                                itemPendingToggle = item
                            }
                        } else {
                            Button("\(state.t("startup.disable"))…", role: .destructive) {
                                itemPendingToggle = item
                            }
                        }
                        Divider()
                    }
                    Button(state.t("startup.reveal_plist")) {
                        SystemActions.revealInFinder(path: item.plistPath)
                    }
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
                        Button(state.t("startup.reveal_plist")) {
                            SystemActions.revealInFinder(path: item.plistPath)
                        }
                        .compactPillButton(.neutral)

                        if item.issue.hasProblem {
                            let muteKey = AnomalyEngine.startupMuteKey(label: item.label)
                            if state.isMuteKeySuppressed(muteKey) {
                                Button(state.t("alerts.restore")) {
                                    state.unmuteAnomalyKey(muteKey)
                                }
                                .compactPillButton(.neutral)
                            } else {
                                Button(state.t("alerts.action.ignore")) {
                                    state.muteAnomalyKey(muteKey, displayName: item.label)
                                }
                                .compactPillButton(.neutral)
                            }
                        }

                        Spacer()

                        if item.canToggleInUserDomain {
                            if item.isDisabled {
                                Button(state.t("startup.enable")) {
                                    itemPendingToggle = item
                                }
                                .compactPillButton(.neutral)
                            } else {
                                Button("\(state.t("startup.disable"))…", role: .destructive) {
                                    itemPendingToggle = item
                                }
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
        .interactiveRow(cornerRadius: SaumRadius.row)
        .contextMenu {
            Button(state.t("common.copy_path")) { SystemActions.copyToClipboard(item.plistPath) }
            Button(state.t("startup.reveal_plist")) {
                SystemActions.revealInFinder(path: item.plistPath)
            }
            if item.canToggleInUserDomain {
                Divider()
                if item.isDisabled {
                    Button(state.t("startup.enable")) {
                        itemPendingToggle = item
                    }
                } else {
                    Button("\(state.t("startup.disable"))…", role: .destructive) {
                        itemPendingToggle = item
                    }
                }
            }
        }
    }

    private func problemBadge(for item: StartupItem) -> (text: String, color: Color)? {
        switch item.issue {
        case .crashLoop(let runs, let exitCode):
            return (state.f("startup.badge.crash_loop_fmt", runs, exitCode), .red)
        case .brokenPlist:
            return (state.t("startup.badge.broken"), .orange)
        case .missingExecutable:
            return (state.t("startup.badge.missing"), .orange)
        case .nonZeroExit(let code):
            return code == -9 ? nil : (state.f("startup.badge.exit_fmt", code), .orange)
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
