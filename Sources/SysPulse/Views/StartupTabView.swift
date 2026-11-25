import SwiftUI
import SysPulseCore

struct StartupTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var itemPendingToggle: StartupItem?
    @State private var expandedItemIDs: Set<String> = []

    var body: some View {
        let items = state.filteredStartupItems
        let issueCount = items.filter(\.issue.hasProblem).count
        let identities = StartupItem.resolvedDisplayIdentities(for: items)

        VStack(spacing: 14) {
            SurfaceCard(padding: 12) {
                HStack {
                    Toggle(state.t("startup.issues_only"), isOn: $state.showOnlyStartupIssues)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12.5))
                    Spacer()
                    Text(state.f("startup.count_summary_fmt", items.count, issueCount))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                }
            }

            if state.lastStartupAuditAt == nil || state.startupAuditIncomplete {
                Text(state.t(state.lastStartupAuditAt == nil ? "audit.pending" : "audit.incomplete"))
                    .font(.system(size: 12))
                    .foregroundStyle(state.startupAuditIncomplete ? Color.orange : Color.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if items.isEmpty, state.lastStartupAuditAt != nil, !state.startupAuditIncomplete {
                SurfaceCard(padding: 16) {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(.green)
                        Text(state.showOnlyStartupIssues ? state.t("startup.empty_issues") : state.t("startup.empty_all"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            } else if !items.isEmpty {
                SurfaceCard(padding: 10) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            startupRow(item, identity: identities[item.id])
                            if index < items.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.7)
                                    .padding(.leading, 28)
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
        let normalStatus = normalStatusLabel(for: item)
        let subtitleParts = [scopeText, normalStatus, titleInfo.disambiguator].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    if isExpanded {
                        expandedItemIDs.remove(item.id)
                    } else {
                        expandedItemIDs.insert(item.id)
                    }
                } label: {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: isExpanded)
                            .frame(width: 20, height: 20)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(titleInfo.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(item.isDisabled ? Color.readableSecondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Text(subtitleParts.joined(separator: " · "))
                                .font(.system(size: 11))
                                .foregroundStyle(Color.readableSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.readableSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(state.t("footer.more"))
            }

            if case .brokenPlist(let reason) = item.issue {
                Text(reason)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .padding(.leading, 26)
            } else if case .missingExecutable(let path) = item.issue {
                Text(state.f("startup.missing_binary_fmt", path))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .padding(.leading, 26)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let fullIdentifier = titleInfo.identifier {
                        Text(fullIdentifier)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    if let exec = item.executablePath {
                        Text(exec)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    if item.pid != nil || item.runs != nil {
                        HStack(spacing: 10) {
                            if let pid = item.pid {
                                Text(state.f("startup.pid_fmt", pid))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }
                            if let runs = item.runs {
                                Text(state.f("startup.runs_fmt", runs))
                                    .font(.system(size: 11.5))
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
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.leading, 26)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .interactiveRow(cornerRadius: 10)
    }

    private func normalStatusLabel(for item: StartupItem) -> String {
        if item.isDisabled {
            return state.t("startup.badge.disabled")
        }
        if item.isRunning {
            return state.t("startup.badge.running")
        }
        if item.isLoaded {
            return state.t("startup.badge.loaded")
        }
        return state.t("startup.badge.idle")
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
