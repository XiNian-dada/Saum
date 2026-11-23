import SwiftUI
import SysPulseCore

struct ProcessesTabView: View {
    @Bindable var state: AppState
    @State private var expandedPIDs: Set<Int32> = []
    @State private var inspectedPID: Int32?
    @State private var processPendingTermination: ProcessEntry?

    var body: some View {
        VStack(spacing: 12) {
            controlsCard

            if state.processViewMode == .tree {
                treeList
                    .transition(.opacity)
            } else {
                flatList
                    .transition(.opacity)
            }
        }
        .animation(SysPulseMotion.snappy, value: state.processViewMode)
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

    private var controlsCard: some View {
        SurfaceCard(padding: 12) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(state.t("processes.search_placeholder"), text: $state.processSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !state.processSearchQuery.isEmpty {
                        Button {
                            withAnimation(SysPulseMotion.snappy) {
                                state.processSearchQuery = ""
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .liquidGlassCapsule(interactive: false)
                .animation(SysPulseMotion.snappy, value: state.processSearchQuery.isEmpty)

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

                    Text(state.f("processes.count_summary_fmt", state.filteredProcessTreeRoots.count, state.topProcesses.count))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .numericRoll(value: state.topProcesses.count)
                }
            }
        }
    }

    @ViewBuilder
    private var treeList: some View {
        let roots = Array(state.filteredProcessTreeRoots.prefix(50))
        if roots.isEmpty {
            emptyStateCard
        } else {
            SurfaceCard(padding: 10) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(roots.enumerated()), id: \.element.id) { index, node in
                        ProcessTreeNodeView(
                            node: node,
                            depth: 0,
                            state: state,
                            expandedPIDs: $expandedPIDs,
                            inspectedPID: $inspectedPID,
                            processPendingTermination: $processPendingTermination,
                            forceExpandMatches: !state.processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                        if index < roots.count - 1 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.05))
                                .frame(height: 0.7)
                                .padding(.leading, 36)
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
            SurfaceCard(padding: 10) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, proc in
                        let chain = state.ancestorChainByPID[proc.pid] ?? [proc]
                        let parentLineage = chain.dropLast().filter { $0.pid > 1 }.map(\.name).joined(separator: " › ")
                        processLineItem(
                            entry: proc,
                            displayTitle: proc.name,
                            subtitle: buildSubtitle(context: proc.contextDetail, lineage: parentLineage, pid: proc.pid, isUser: proc.isOwnedByCurrentUser),
                            cpuPercent: proc.cpuPercent,
                            rssBytes: proc.rssBytes,
                            childCount: 1,
                            hasChildren: false,
                            isExpanded: false,
                            onToggleExpand: {}
                        )
                        if index < rows.count - 1 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.05))
                                .frame(height: 0.7)
                                .padding(.leading, 36)
                        }
                    }
                }
            }
        }
    }

    private var emptyStateCard: some View {
        SurfaceCard(padding: 14) {
            Text(state.t("processes.empty"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }

    private func buildSubtitle(context: String?, lineage: String, pid: Int32, isUser: Bool) -> String {
        var parts: [String] = []
        if !lineage.isEmpty {
            parts.append(lineage)
        }
        if let context, !context.isEmpty {
            parts.append(context)
        }
        parts.append("PID \(pid)")
        if !isUser {
            parts.append(state.t("processes.root_sys"))
        }
        return parts.joined(separator: " · ")
    }

    private func processLineItem(
        entry: ProcessEntry,
        displayTitle: String,
        subtitle: String,
        cpuPercent: Double,
        rssBytes: UInt64,
        childCount: Int,
        hasChildren: Bool,
        isExpanded: Bool,
        onToggleExpand: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if hasChildren {
                    Button(action: onToggleExpand) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 14, height: 16)
                    }
                    .buttonStyle(.borderless)
                } else {
                    Color.clear.frame(width: 14, height: 16)
                }

                Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: entry.executablePath))
                    .resizable()
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(displayTitle)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if childCount > 1 {
                            StatusBadge(text: state.f("processes.children_fmt", childCount - 1), color: .secondary)
                        }
                        if entry.sustainedHighCPUSeconds >= state.prefs.runawayThresholdSeconds {
                            StatusBadge(
                                text: state.f("processes.hot_fmt", SysPulseFormat.duration(entry.sustainedHighCPUSeconds, language: state.language)),
                                color: .orange
                            )
                        }
                    }
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text(String(format: "%.1f%%", cpuPercent))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(cpuPercent >= 85 ? .orange : .primary)
                    .frame(width: 48, alignment: .trailing)
                    .numericRoll(value: cpuPercent)

                Text(SysPulseFormat.bytes(rssBytes))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 58, alignment: .trailing)
                    .numericRoll(value: rssBytes)

                Button {
                    withAnimation(SysPulseMotion.snappy) {
                        inspectedPID = (inspectedPID == entry.pid) ? nil : entry.pid
                    }
                } label: {
                    Image(systemName: inspectedPID == entry.pid ? "info.circle.fill" : "info.circle")
                        .font(.caption)
                        .foregroundStyle(inspectedPID == entry.pid ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(state.t("processes.inspect_tree"))
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .interactiveRow(cornerRadius: 10)

            if inspectedPID == entry.pid {
                ProcessInspectorDrawer(
                    entry: entry,
                    chain: state.ancestorChainByPID[entry.pid] ?? [entry],
                    state: state,
                    processPendingTermination: $processPendingTermination
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func expandFocusedIfNeeded() {
        guard let focused = state.focusedProcessPID else { return }
        withAnimation(SysPulseMotion.snappy) {
            if let chain = state.ancestorChainByPID[focused] {
                for ancestor in chain {
                    expandedPIDs.insert(ancestor.pid)
                }
            }
            expandedPIDs.insert(focused)
            inspectedPID = focused
        }
        state.focusedProcessPID = nil
    }
}

private struct ProcessTreeNodeView: View {
    let node: ProcessNode
    let depth: Int
    @Bindable var state: AppState
    @Binding var expandedPIDs: Set<Int32>
    @Binding var inspectedPID: Int32?
    @Binding var processPendingTermination: ProcessEntry?
    let forceExpandMatches: Bool

    private var isExpanded: Bool {
        forceExpandMatches || expandedPIDs.contains(node.entry.pid)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            rowView
                .padding(.leading, CGFloat(min(depth, 5) * 14))

            if inspectedPID == node.entry.pid {
                ProcessInspectorDrawer(
                    entry: node.entry,
                    chain: state.ancestorChainByPID[node.entry.pid] ?? [node.entry],
                    state: state,
                    processPendingTermination: $processPendingTermination
                )
                .padding(.leading, CGFloat(min(depth, 5) * 14 + 18))
                .padding(.vertical, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if isExpanded && !node.children.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(node.children) { child in
                        ProcessTreeNodeView(
                            node: child,
                            depth: depth + 1,
                            state: state,
                            expandedPIDs: $expandedPIDs,
                            inspectedPID: $inspectedPID,
                            processPendingTermination: $processPendingTermination,
                            forceExpandMatches: forceExpandMatches
                        )
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(SysPulseMotion.snappy, value: isExpanded)
        .animation(SysPulseMotion.snappy, value: inspectedPID == node.entry.pid)
    }

    private var rowView: some View {
        let entry = node.entry
        let title = (depth == 0 ? (entry.appGroupName ?? entry.name) : entry.name)
        let displayCPU = isExpanded ? entry.cpuPercent : node.totalCPUPercent
        let displayRSS = isExpanded ? entry.rssBytes : node.totalRSSBytes

        let subtitle: String = {
            var parts: [String] = []
            if let ctx = entry.contextDetail, !ctx.isEmpty {
                parts.append(ctx)
            } else if depth == 0, let childCtx = node.children.first?.entry.contextDetail {
                parts.append(childCtx)
            }
            parts.append("PID \(entry.pid)")
            if !entry.isOwnedByCurrentUser {
                parts.append(state.t("processes.root_sys"))
            }
            return parts.joined(separator: " · ")
        }()

        return HStack(spacing: 6) {
            if !node.children.isEmpty {
                Button {
                    withAnimation(SysPulseMotion.snappy) {
                        if expandedPIDs.contains(entry.pid) {
                            expandedPIDs.remove(entry.pid)
                        } else {
                            expandedPIDs.insert(entry.pid)
                        }
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 14, height: 16)
                }
                .buttonStyle(.borderless)
            } else {
                Color.clear.frame(width: 14, height: 16)
            }

            Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: entry.executablePath))
                .resizable()
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.caption.weight(depth == 0 ? .semibold : .regular))
                        .lineLimit(1)
                    if node.totalProcessCount > 1 && !isExpanded {
                        StatusBadge(
                            text: state.f("processes.children_fmt", node.totalProcessCount - 1),
                            color: .secondary
                        )
                    }
                    if entry.sustainedHighCPUSeconds >= state.prefs.runawayThresholdSeconds {
                        StatusBadge(
                            text: state.f("processes.hot_fmt", SysPulseFormat.duration(entry.sustainedHighCPUSeconds, language: state.language)),
                            color: .orange
                        )
                    }
                }
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(String(format: "%.1f%%", displayCPU))
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(displayCPU >= 85 ? .orange : .primary)
                .frame(width: 48, alignment: .trailing)
                .numericRoll(value: displayCPU)

            Text(SysPulseFormat.bytes(displayRSS))
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
                .numericRoll(value: displayRSS)

            Button {
                withAnimation(SysPulseMotion.snappy) {
                    inspectedPID = (inspectedPID == entry.pid) ? nil : entry.pid
                }
            } label: {
                Image(systemName: inspectedPID == entry.pid ? "info.circle.fill" : "info.circle")
                    .font(.caption)
                    .foregroundStyle(inspectedPID == entry.pid ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(state.t("processes.inspect_tree"))
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .interactiveRow(cornerRadius: 10)
    }
}

private struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    let chain: [ProcessEntry]
    @Bindable var state: AppState
    @Binding var processPendingTermination: ProcessEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let lineagePrefix = (chain.first?.ppid == 1) ? "launchd (1) › " : ""
            let lineageText = lineagePrefix + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " › ")

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.lineage"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(lineageText)
                    .font(.caption2)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.command"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(entry.commandLine)
                    .font(.system(size: 10, design: .monospaced))
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            HStack(spacing: 6) {
                Text(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                LiquidGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            SystemActions.copyToClipboard(entry.commandLine)
                            state.actionFeedback = state.t("feedback.cmd_copied")
                            state.actionFeedbackIsError = false
                        } label: {
                            Text(state.t("processes.copy_cmd"))
                        }
                        .sysPulseGlassButton()
                        .controlSize(.mini)

                        if !entry.executablePath.isEmpty && entry.executablePath.hasPrefix("/") {
                            Button {
                                SystemActions.revealInFinder(path: entry.executablePath)
                            } label: {
                                Text(state.t("processes.reveal_finder"))
                            }
                            .sysPulseGlassButton()
                            .controlSize(.mini)
                        }

                        if entry.isOwnedByCurrentUser {
                            Button(role: .destructive) {
                                processPendingTermination = entry
                            } label: {
                                Text(state.t("processes.terminate"))
                                    .foregroundStyle(.red)
                            }
                            .sysPulseGlassButton()
                            .tint(.red)
                            .controlSize(.mini)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 0.6)
        )
    }
}
