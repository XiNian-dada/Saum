import SwiftUI
import SysPulseCore

struct ProcessesTabView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedPIDs: Set<Int32> = []
    @State private var inspectedPID: Int32?
    @State private var processPendingTermination: ProcessEntry?

    var body: some View {
        let filteredRoots = state.filteredProcessTreeRoots

        VStack(spacing: 12) {
            controlsCard(filteredRootCount: filteredRoots.count)

            if state.processViewMode == .tree {
                treeList(filteredRoots: filteredRoots)
            } else {
                flatList
            }
        }
        .onAppear {
            expandFocusedIfNeeded()
        }
        .onChange(of: state.focusedProcessPID) { _, _ in
            expandFocusedIfNeeded()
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

    private func controlsCard(filteredRootCount: Int) -> some View {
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

                    Text(state.f("processes.count_summary_fmt", filteredRootCount, state.topProcesses.count))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                }
            }
        }
    }

    @ViewBuilder
    private func treeList(filteredRoots: [ProcessNode]) -> some View {
        let roots = Array(filteredRoots.prefix(50))
        if roots.isEmpty {
            emptyStateCard
        } else {
            let forceExpand = !state.processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let visibleRows = flattenVisibleTree(roots: roots, forceExpand: forceExpand)
            let inspectTooltip = state.t("processes.inspect_tree")

            SurfaceCard(padding: 10) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(visibleRows) { row in
                        ProcessRowCell(
                            row: row,
                            inspectTooltip: inspectTooltip,
                            onToggleExpand: { toggleExpand(pid: row.id) },
                            onToggleInspect: { toggleInspect(pid: row.id) }
                        )
                        .equatable()

                        if row.isInspected {
                            ProcessInspectorDrawer(
                                entry: row.entry,
                                chain: state.ancestorChainByPID[row.entry.pid] ?? [row.entry],
                                state: state,
                                processPendingTermination: $processPendingTermination
                            )
                            .padding(.leading, CGFloat(min(row.depth, 5) * 14 + 26))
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
    }

    @ViewBuilder
    private var flatList: some View {
        let rows = Array(state.sortedFlatProcesses.prefix(60))
        if rows.isEmpty {
            emptyStateCard
        } else {
            let inspectTooltip = state.t("processes.inspect_tree")
            let rootSysLabel = state.t("processes.root_sys")
            let runawayThreshold = state.prefs.runawayThresholdSeconds
            let lang = state.language

            let visibleRows: [VisibleProcessRow] = rows.enumerated().map { index, proc in
                let chain = state.ancestorChainByPID[proc.pid] ?? [proc]
                let parentLineage = chain.dropLast().filter { $0.pid > 1 }.map(\.name).joined(separator: " › ")
                let hotBadge: String? = (proc.sustainedHighCPUSeconds >= runawayThreshold)
                    ? state.f("processes.hot_fmt", SysPulseFormat.duration(proc.sustainedHighCPUSeconds, language: lang))
                    : nil

                return VisibleProcessRow(
                    id: proc.pid,
                    entry: proc,
                    depth: 0,
                    title: proc.name,
                    subtitle: buildSubtitle(context: proc.contextDetail, lineage: parentLineage, pid: proc.pid, isUser: proc.isOwnedByCurrentUser, rootSysLabel: rootSysLabel),
                    displayCPU: proc.cpuPercent,
                    displayRSS: proc.rssBytes,
                    hasChildren: false,
                    childBadge: nil,
                    hotBadge: hotBadge,
                    isExpanded: false,
                    isInspected: inspectedPID == proc.pid,
                    showDividerAfter: index < rows.count - 1
                )
            }

            SurfaceCard(padding: 10) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(visibleRows) { row in
                        ProcessRowCell(
                            row: row,
                            inspectTooltip: inspectTooltip,
                            onToggleExpand: {},
                            onToggleInspect: { toggleInspect(pid: row.id) }
                        )
                        .equatable()

                        if row.isInspected {
                            ProcessInspectorDrawer(
                                entry: row.entry,
                                chain: state.ancestorChainByPID[row.entry.pid] ?? [row.entry],
                                state: state,
                                processPendingTermination: $processPendingTermination
                            )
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

    private func toggleExpand(pid: Int32) {
        if expandedPIDs.contains(pid) {
            expandedPIDs.remove(pid)
        } else {
            expandedPIDs.insert(pid)
        }
    }

    private func toggleInspect(pid: Int32) {
        inspectedPID = (inspectedPID == pid) ? nil : pid
    }

    private func flattenVisibleTree(roots: [ProcessNode], forceExpand: Bool) -> [VisibleProcessRow] {
        var result: [VisibleProcessRow] = []
        result.reserveCapacity(roots.count + 24)

        let rootSysLabel = state.t("processes.root_sys")
        let runawayThreshold = state.prefs.runawayThresholdSeconds
        let lang = state.language

        func appendNode(_ node: ProcessNode, depth: Int, isLastRootGroup: Bool) {
            let entry = node.entry
            let isExpanded = forceExpand || expandedPIDs.contains(entry.pid)
            let hasChildren = !node.children.isEmpty
            let title = (depth == 0 ? (entry.appGroupName ?? entry.name) : entry.name)
            let displayCPU = isExpanded ? entry.cpuPercent : node.totalCPUPercent
            let displayRSS = isExpanded ? entry.rssBytes : node.totalRSSBytes

            var parts: [String] = []
            if let ctx = entry.contextDetail, !ctx.isEmpty {
                parts.append(ctx)
            } else if depth == 0, let childCtx = node.children.first?.entry.contextDetail {
                parts.append(childCtx)
            }
            parts.append("PID \(entry.pid)")
            if !entry.isOwnedByCurrentUser {
                parts.append(rootSysLabel)
            }

            let childBadge: String? = (node.totalProcessCount > 1 && !isExpanded)
                ? state.f("processes.children_fmt", node.totalProcessCount - 1)
                : nil
            let hotBadge: String? = (entry.sustainedHighCPUSeconds >= runawayThreshold)
                ? state.f("processes.hot_fmt", SysPulseFormat.duration(entry.sustainedHighCPUSeconds, language: lang))
                : nil

            let showDividerOnSelf = (depth == 0 && !isLastRootGroup && !(isExpanded && hasChildren))
            result.append(
                VisibleProcessRow(
                    id: entry.pid,
                    entry: entry,
                    depth: depth,
                    title: title,
                    subtitle: parts.joined(separator: " · "),
                    displayCPU: displayCPU,
                    displayRSS: displayRSS,
                    hasChildren: hasChildren,
                    childBadge: childBadge,
                    hotBadge: hotBadge,
                    isExpanded: isExpanded,
                    isInspected: inspectedPID == entry.pid,
                    showDividerAfter: showDividerOnSelf
                )
            )

            if isExpanded && hasChildren {
                for (childIdx, child) in node.children.enumerated() {
                    appendNode(child, depth: depth + 1, isLastRootGroup: true)
                    if depth == 0 && !isLastRootGroup && childIdx == node.children.count - 1 {
                        if let lastIdx = result.indices.last {
                            result[lastIdx].showDividerAfter = true
                        }
                    }
                }
            }
        }

        for (index, root) in roots.enumerated() {
            appendNode(root, depth: 0, isLastRootGroup: index == roots.count - 1)
        }
        return result
    }

    private func buildSubtitle(
        context: String?,
        lineage: String,
        pid: Int32,
        isUser: Bool,
        rootSysLabel: String
    ) -> String {
        var parts: [String] = []
        if !lineage.isEmpty {
            parts.append(lineage)
        }
        if let context, !context.isEmpty {
            parts.append(context)
        }
        parts.append("PID \(pid)")
        if !isUser {
            parts.append(rootSysLabel)
        }
        return parts.joined(separator: " · ")
    }

    private func expandFocusedIfNeeded() {
        guard let focused = state.focusedProcessPID else { return }
        if let chain = state.ancestorChainByPID[focused] {
            for ancestor in chain {
                expandedPIDs.insert(ancestor.pid)
            }
        }
        expandedPIDs.insert(focused)
        inspectedPID = focused
        state.focusedProcessPID = nil
    }
}

private struct VisibleProcessRow: Identifiable, Equatable {
    let id: Int32
    let entry: ProcessEntry
    let depth: Int
    let title: String
    let subtitle: String
    let displayCPU: Double
    let displayRSS: UInt64
    let hasChildren: Bool
    let childBadge: String?
    let hotBadge: String?
    let isExpanded: Bool
    let isInspected: Bool
    var showDividerAfter: Bool
}

private struct ProcessRowCell: View, Equatable {
    let row: VisibleProcessRow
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

            Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: row.entry.executablePath))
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

            Text(String(format: "%.1f%%", row.displayCPU))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(row.displayCPU >= 85 ? .orange : .primary)
                .frame(width: 48, alignment: .trailing)

            Text(SysPulseFormat.bytes(row.displayRSS))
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
