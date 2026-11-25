import SwiftUI
import SysPulseCore

struct StartupTabView: View {
    @Bindable var state: AppState
    @State private var itemPendingToggle: StartupItem?
    @State private var expandedItemIDs: Set<String> = []

    var body: some View {
        let items = state.filteredStartupItems

        VStack(spacing: 14) {
            SurfaceCard(padding: 12) {
                HStack {
                    Toggle(state.t("startup.issues_only"), isOn: $state.showOnlyStartupIssues)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12.5))
                    Spacer()
                    Text(state.f("startup.count_summary_fmt", items.count, state.startupWarningCount))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                }
            }

            if items.isEmpty {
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
            } else {
                SurfaceCard(padding: 10) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            startupRow(item)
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

    private func startupRow(_ item: StartupItem) -> some View {
        let isExpanded = expandedItemIDs.contains(item.id)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    if isExpanded {
                        expandedItemIDs.remove(item.id)
                    } else {
                        expandedItemIDs.insert(item.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: isExpanded)
                            .frame(width: 22, height: 22)

                        Text(item.label)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                StatusBadge(text: item.scope.localizedDisplayName(language: state.language), color: .secondary)
                statusBadge(for: item)

                if item.canToggleInUserDomain {
                    if item.isDisabled {
                        Button(state.t("startup.enable")) {
                            itemPendingToggle = item
                        }
                        .compactPillButton(.positive)
                    } else {
                        Button(state.t("startup.disable"), role: .destructive) {
                            itemPendingToggle = item
                        }
                        .compactPillButton(.destructive)
                    }
                }
            }

            if case .brokenPlist(let reason) = item.issue {
                Text(reason)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .padding(.leading, 28)
            } else if case .missingExecutable(let path) = item.issue {
                Text(state.f("startup.missing_binary_fmt", path))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .padding(.leading, 28)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let exec = item.executablePath {
                        Text(exec)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 8) {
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

                        Button(state.t("startup.reveal_plist")) {
                            SystemActions.revealInFinder(path: item.plistPath)
                        }
                        .compactPillButton(.neutral)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.leading, 28)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        .interactiveRow(cornerRadius: 10)
    }

    @ViewBuilder
    private func statusBadge(for item: StartupItem) -> some View {
        switch item.issue {
        case .crashLoop(let runs, let exitCode):
            StatusBadge(text: state.f("startup.badge.crash_loop_fmt", runs, exitCode), color: .red)
        case .brokenPlist:
            StatusBadge(text: state.t("startup.badge.broken"), color: .orange)
        case .missingExecutable:
            StatusBadge(text: state.t("startup.badge.missing"), color: .orange)
        case .nonZeroExit(let code):
            StatusBadge(text: state.f("startup.badge.exit_fmt", code), color: code == -9 ? .secondary : .orange)
        case .none:
            if item.isDisabled {
                StatusBadge(text: state.t("startup.badge.disabled"), color: .red)
            } else if item.isRunning {
                StatusBadge(text: state.t("startup.badge.running"), color: .green)
            } else if item.isLoaded {
                StatusBadge(text: state.t("startup.badge.loaded"), color: .blue)
            } else {
                StatusBadge(text: state.t("startup.badge.idle"), color: .secondary)
            }
        }
    }

    private func consumeFocusedItemIfNeeded() {
        guard let focused = state.focusedStartupItemID else { return }
        expandedItemIDs.insert(focused)
        state.focusedStartupItemID = nil
    }
}
