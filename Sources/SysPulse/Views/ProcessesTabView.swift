import SwiftUI
import SysPulseCore

struct ProcessesTabView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var processPendingTermination: ProcessEntry?

    var body: some View {
        let display = state.derivedProcessDisplay

        VStack(spacing: 12) {
            controlsCard(matchedCount: display.matchedCount, totalProcessCount: display.totalProcessCount)

            if display.rows.isEmpty {
                emptyStateCard
            } else {
                rowsList(display: display)
            }
        }
        .onAppear {
            state.consumeFocusedProcessPID()
        }
        .onChange(of: state.focusedProcessPID) { _, _ in
            state.consumeFocusedProcessPID()
        }
        .confirmationDialog(
            state.t("processes.confirm_term.title"),
            isPresented: Binding(
                get: { processPendingTermination != nil },
                set: { if !$0 { processPendingTermination = nil } }
            ),
            presenting: processPendingTermination
        ) { proc in
            Button(state.f("processes.confirm_term.action", proc.name, proc.pid), role: .destructive) {
                state.terminateProcess(proc)
                processPendingTermination = nil
            }
            Button(state.t("common.cancel"), role: .cancel) {
                processPendingTermination = nil
            }
        } message: { proc in
            Text(state.f("processes.confirm_term.message", proc.name, proc.pid))
        }
    }

    private func controlsCard(matchedCount: Int, totalProcessCount: Int) -> some View {
        SurfaceCard(padding: 12) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.readableSecondary)
                    TextField(state.t("processes.search_placeholder"), text: $state.processSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    if !state.processSearchQuery.isEmpty {
                        Button {
                            state.processSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.readableSecondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.35 : 0.65))
                )
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.60), lineWidth: 0.75)
                )

                HStack(spacing: 8) {
                    Picker("", selection: $state.processViewMode) {
                        Text(state.t("processes.mode.tree")).tag(AppState.ProcessViewMode.tree)
                        Text(state.t("processes.mode.flat")).tag(AppState.ProcessViewMode.flat)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 112)

                    Picker("", selection: $state.processSortMode) {
                        Text(state.t("processes.sort.cpu")).tag(AppState.ProcessSortMode.cpu)
                        Text(state.t("processes.sort.ram")).tag(AppState.ProcessSortMode.ram)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 112)

                    Spacer()

                    Text(state.f("processes.count_summary_fmt", matchedCount, totalProcessCount))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func rowsList(display: DerivedProcessDisplay) -> some View {
        let inspectTooltip = state.t("processes.inspect_tree")
        let isTreeMode = (state.processViewMode == .tree)

        return SurfaceCard(padding: 10) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(display.rows) { row in
                    ProcessRowCell(
                        row: row,
                        inspectTooltip: inspectTooltip,
                        onToggleExpand: isTreeMode ? { state.toggleProcessExpanded(pid: row.id) } : {},
                        onToggleInspect: { state.toggleProcessInspected(pid: row.id) }
                    )
                    .equatable()

                    if row.isInspected, let entry = display.inspectedEntry, entry.pid == row.id {
                        ProcessInspectorDrawer(
                            entry: entry,
                            chain: state.ancestorChainByPID[entry.pid] ?? [entry],
                            state: state,
                            processPendingTermination: $processPendingTermination
                        )
                        .padding(.leading, isTreeMode ? CGFloat(min(row.depth, 5) * 14 + 26) : 0)
                        .padding(.vertical, 2)
                    }

                    if row.showDividerAfter {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 0.7)
                            .padding(.leading, 40)
                    }
                }
            }
        }
    }

    private var emptyStateCard: some View {
        SurfaceCard(padding: 14) {
            Text(state.t("processes.empty"))
                .font(.system(size: 12))
                .foregroundStyle(Color.readableSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }
}

private struct ProcessRowCell: View, Equatable {
    let row: DerivedProcessRow
    let inspectTooltip: String
    let onToggleExpand: () -> Void
    let onToggleInspect: () -> Void

    nonisolated static func == (lhs: ProcessRowCell, rhs: ProcessRowCell) -> Bool {
        lhs.row == rhs.row && lhs.inspectTooltip == rhs.inspectTooltip
    }

    var body: some View {
        HStack(spacing: 6) {
            if row.hasChildren {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .animation(.spring(response: 0.22, dampingFraction: 0.82), value: row.isExpanded)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 22, height: 22)
            }

            Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: row.executablePath))
                .resizable()
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(row.title)
                        .font(.system(size: 12.5, weight: row.depth == 0 ? .semibold : .regular))
                        .lineLimit(1)
                    if let childBadge = row.childBadge {
                        StatusBadge(text: childBadge, color: .secondary)
                    }
                    if let hotBadge = row.hotBadge {
                        StatusBadge(text: hotBadge, color: .orange)
                    }
                }
                Text(row.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(row.cpuText)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(row.isHighCPU ? .orange : .primary)
                .frame(width: 48, alignment: .trailing)

            Text(row.rssText)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.readableSecondary)
                .frame(width: 58, alignment: .trailing)

            Button(action: onToggleInspect) {
                Image(systemName: row.isInspected ? "info.circle.fill" : "info.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(row.isInspected ? Color.accentColor : Color.readableSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(inspectTooltip)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .padding(.leading, CGFloat(min(row.depth, 5) * 14))
        .interactiveRow(cornerRadius: 10)
    }
}

private struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    let chain: [ProcessEntry]
    @Bindable var state: AppState
    @Binding var processPendingTermination: ProcessEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let lineagePrefix = (chain.first?.ppid == 1) ? "launchd (1) › " : ""
            let lineageText = lineagePrefix + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " › ")

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.lineage"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
                Text(lineageText)
                    .font(.system(size: 11.5))
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.command"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
                Text(entry.commandLine)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                Text(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.readableSecondary)
                    .monospacedDigit()

                Spacer()

                Button(state.t("processes.copy_cmd")) {
                    SystemActions.copyToClipboard(entry.commandLine)
                    state.actionFeedback = state.t("feedback.cmd_copied")
                    state.actionFeedbackIsError = false
                }
                .compactPillButton(.neutral)

                if !entry.executablePath.isEmpty && entry.executablePath.hasPrefix("/") {
                    Button(state.t("processes.reveal_finder")) {
                        SystemActions.revealInFinder(path: entry.executablePath)
                    }
                    .compactPillButton(.neutral)
                }

                if entry.isOwnedByCurrentUser {
                    Button(state.t("processes.terminate"), role: .destructive) {
                        processPendingTermination = entry
                    }
                    .compactPillButton(.destructive)
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
    }
}
