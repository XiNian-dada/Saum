import SwiftUI
import SysPulseCore

struct StartupTabView: View {
    @Bindable var state: AppState
    @State private var itemPendingToggle: StartupItem?
    @State private var expandedItemIDs: Set<String> = []

    var body: some View {
        VStack(spacing: 14) {
            SurfaceCard(padding: 12) {
                HStack {
                    Toggle(state.t("startup.issues_only"), isOn: $state.showOnlyStartupIssues.animation(SysPulseMotion.snappy))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption)
                    Spacer()
                    Text(state.f("startup.count_summary_fmt", state.filteredStartupItems.count, state.startupWarningCount))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .numericRoll(value: state.filteredStartupItems.count)
                }
            }

            if state.filteredStartupItems.isEmpty {
                SurfaceCard(padding: 16) {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(.green)
                        Text(state.showOnlyStartupIssues ? state.t("startup.empty_issues") : state.t("startup.empty_all"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            } else {
                let items = state.filteredStartupItems
                SurfaceCard(padding: 10) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            startupRow(item)
                            if index < items.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.7)
                                    .padding(.leading, 24)
                            }
                        }
                    }
                }
            }
        }
        .animation(SysPulseMotion.snappy, value: state.showOnlyStartupIssues)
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
            HStack(alignment: .center, spacing: 6) {
                Button {
                    withAnimation(SysPulseMotion.snappy) {
                        if isExpanded {
                            expandedItemIDs.remove(item.id)
                        } else {
                            expandedItemIDs.insert(item.id)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 12, height: 14)

                        Text(item.label)
                            .font(.system(size: 12.5, weight: .medium))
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
                        Button {
                            itemPendingToggle = item
                        } label: {
                            Text(state.t("startup.enable"))
                                .foregroundStyle(.green)
                        }
                        .sysPulseGlassButton()
                        .tint(.green)
                        .controlSize(.mini)
                    } else {
                        Button(role: .destructive) {
                            itemPendingToggle = item
                        } label: {
                            Text(state.t("startup.disable"))
                                .foregroundStyle(.red)
                        }
                        .sysPulseGlassButton()
                        .tint(.red)
                        .controlSize(.mini)
                    }
                }
            }

            if case .brokenPlist(let reason) = item.issue {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .padding(.leading, 18)
            } else if case .missingExecutable(let path) = item.issue {
                Text(state.f("startup.missing_binary_fmt", path))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .padding(.leading, 18)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let exec = item.executablePath {
                        Text(exec)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 8) {
                        if let pid = item.pid {
                            Text(state.f("startup.pid_fmt", pid))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        if let runs = item.runs {
                            Text(state.f("startup.runs_fmt", runs))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        Spacer()

                        Button(state.t("startup.reveal_plist")) {
                            SystemActions.revealInFinder(path: item.plistPath)
                        }
                        .sysPulseGlassButton()
                        .controlSize(.mini)
                    }
                }
                .padding(8)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.leading, 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        .interactiveRow(cornerRadius: 10)
        .animation(SysPulseMotion.snappy, value: isExpanded)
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
}
