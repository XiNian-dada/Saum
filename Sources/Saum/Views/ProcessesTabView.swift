import SwiftUI
import SaumCore

struct ProcessesTabView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var processPendingTermination: SystemActions.ProcessTerminationTarget?

    var body: some View {
        let display = state.derivedProcessDisplay

        VStack(spacing: 12) {
            controlsCard(display: display)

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

    private func controlsCard(display: DerivedProcessDisplay) -> some View {
        SurfaceCard(padding: 12) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.body)
                        .foregroundStyle(Color.readableSecondary)
                    TextField(state.t("processes.search_placeholder"), text: $state.processSearchQuery)
                        .focused($searchFocused)
                        .textFieldStyle(.plain)
                        .font(.body)
                    if !state.processSearchQuery.isEmpty {
                        Button {
                            state.processSearchQuery = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(Color.readableSecondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(state.t("processes.clear_search"))
                        .accessibilityLabel(state.t("processes.clear_search"))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
                .animation(reduceMotion ? nil : SaumMotion.snappy, value: state.processSearchQuery.isEmpty)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.35 : 0.72))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.11), lineWidth: 0.7)
                )

                HStack(spacing: 8) {
                    Picker(state.t("processes.mode.a11y"), selection: $state.processViewMode) {
                        Text(state.t("processes.mode.tree")).tag(AppState.ProcessViewMode.tree)
                        Text(state.t("processes.mode.flat")).tag(AppState.ProcessViewMode.flat)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 118)

                    Spacer(minLength: 6)

                    Text(state.processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? state.f("processes.visible_summary_fmt", display.rows.count, display.totalProcessCount)
                         : state.f("processes.count_summary_fmt", display.matchedCount, display.totalProcessCount))
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
        }
    }

    private func rowsList(display: DerivedProcessDisplay) -> some View {
        let inspectTooltip = state.t("processes.inspect_tree")
        let isTreeMode = (state.processViewMode == .tree)

        return SurfaceCard(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                // Activity Monitor-style sortable column header: sole sort control for CPU / RAM.
                HStack(spacing: 6) {
                    Text(state.t("processes.col.name"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .padding(.leading, 28)

                    Spacer()

                    Button {
                        withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                            state.processSortMode = .cpu
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(state.t("processes.sort.cpu"))
                            if state.processSortMode == .cpu {
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                            }
                        }
                        .font(.caption.weight(state.processSortMode == .cpu ? .semibold : .medium))
                        .foregroundStyle(state.processSortMode == .cpu ? .primary : Color.readableSecondary)
                        .frame(width: 54, alignment: .trailing)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(state.f("processes.a11y.sort_by_fmt", state.t("processes.sort.cpu")))
                    .accessibilityAddTraits(state.processSortMode == .cpu ? .isSelected : [])

                    Button {
                        withAnimation(reduceMotion ? nil : SaumMotion.snappy) {
                            state.processSortMode = .ram
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(state.t("processes.sort.ram"))
                            if state.processSortMode == .ram {
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                            }
                        }
                        .font(.caption.weight(state.processSortMode == .ram ? .semibold : .medium))
                        .foregroundStyle(state.processSortMode == .ram ? .primary : Color.readableSecondary)
                        .frame(width: 64, alignment: .trailing)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(state.f("processes.a11y.sort_by_fmt", state.t("processes.sort.ram")))
                    .accessibilityAddTraits(state.processSortMode == .ram ? .isSelected : [])
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 2)

                SaumHairlineDivider(prominent: true)

                LazyVStack(alignment: .leading, spacing: 2) {
                    let expandedLabel = state.t("common.expanded")
                    let collapsedLabel = state.t("common.collapsed")
                    let expandChildrenFormat = state.t("processes.a11y.expand_children_fmt")
                    let inspectDetailFormat = state.t("processes.a11y.inspect_detail_fmt")
                    ForEach(display.rows) { row in
                        ProcessRowCell(
                            row: row,
                            isSpotlighted: state.recentlyLocatedProcessPID == row.id,
                            inspectTooltip: inspectTooltip,
                            expandedLabel: expandedLabel,
                            collapsedLabel: collapsedLabel,
                            expandChildrenFormat: expandChildrenFormat,
                            inspectDetailFormat: inspectDetailFormat,
                            onToggleExpand: isTreeMode ? { state.toggleProcessExpanded(pid: row.id) } : {},
                            onToggleInspect: { state.toggleProcessInspected(pid: row.id) }
                        )
                        .equatable()
                        .contextMenu {
                            if !row.executablePath.isEmpty && row.executablePath.hasPrefix("/") {
                                Button(state.t("processes.reveal_finder")) {
                                    SystemActions.revealInFinder(path: row.executablePath)
                                }
                            }
                            if let entry = state.ancestorChainByPID[row.id]?.last {
                                Button(state.t("processes.copy_cmd")) {
                                    SystemActions.copyToClipboard(entry.commandLine)
                                    state.actionFeedback = state.t("feedback.cmd_copied")
                                    state.actionFeedbackIsError = false
                                }
                                if entry.isOwnedByCurrentUser {
                                    Divider()
                                    Button(state.t("processes.terminate"), role: .destructive) {
                                        processPendingTermination = state.prepareProcessTermination(pid: entry.pid, name: entry.name)
                                    }
                                }
                            }
                        }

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
                            SaumHairlineDivider(leadingInset: 40)
                        }
                    }
                }
            }
        }
    }

    private var emptyStateCard: some View {
        SurfaceCard(padding: 14) {
            ContentUnavailableView(
                state.t("processes.empty"),
                systemImage: "magnifyingglass"
            )
            .frame(maxWidth: .infinity)
        }
    }
}

private struct ProcessRowCell: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let row: DerivedProcessRow
    let isSpotlighted: Bool
    let inspectTooltip: String
    let expandedLabel: String
    let collapsedLabel: String
    let expandChildrenFormat: String
    let inspectDetailFormat: String
    let onToggleExpand: () -> Void
    let onToggleInspect: () -> Void

    nonisolated static func == (lhs: ProcessRowCell, rhs: ProcessRowCell) -> Bool {
        lhs.row == rhs.row
            && lhs.isSpotlighted == rhs.isSpotlighted
            && lhs.inspectTooltip == rhs.inspectTooltip
            && lhs.expandedLabel == rhs.expandedLabel
            && lhs.collapsedLabel == rhs.collapsedLabel
            && lhs.expandChildrenFormat == rhs.expandChildrenFormat
            && lhs.inspectDetailFormat == rhs.inspectDetailFormat
    }

    var body: some View {
        HStack(spacing: 6) {
            if row.hasChildren {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: row.isExpanded)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: expandChildrenFormat, row.title))
                .accessibilityValue(row.isExpanded ? expandedLabel : collapsedLabel)
            } else {
                Color.clear.frame(width: 22, height: 22)
            }

            Button(action: onToggleInspect) {
                HStack(spacing: 6) {
                    Image(nsImage: ProcessIconCache.shared.icon(forExecutablePath: row.executablePath))
                        .resizable()
                        .frame(width: 18, height: 18)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(row.title)
                                .font(.callout.weight(row.depth == 0 ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let childBadge = row.childBadge {
                                Text("· \(childBadge)")
                                    .font(.caption)
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            if let hotBadge = row.hotBadge {
                                Text(hotBadge)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(SaumPalette.warning)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        Text(row.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    Text(row.cpuText)
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(row.isHighCPU ? SaumPalette.warning : .primary)
                        .frame(width: 54, alignment: .trailing)

                    Text(row.rssText)
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.readableSecondary)
                        .frame(width: 64, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(inspectTooltip)
            .accessibilityLabel(String(format: inspectDetailFormat, row.title))
            .accessibilityHint(inspectTooltip)
            .accessibilityValue("\(row.isInspected ? expandedLabel : collapsedLabel), \(row.cpuText), \(row.rssText)")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .padding(.leading, CGFloat(min(row.depth, 5) * 14))
        .background(
            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                .fill(Color.accentColor.opacity(isSpotlighted ? 0.22 : (row.isInspected ? 0.09 : 0.0)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(isSpotlighted ? 0.62 : 0.0), lineWidth: 1.2)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
        )
        .interactiveRow(cornerRadius: SaumRadius.row)
    }
}

private struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    let chain: [ProcessEntry]
    @Bindable var state: AppState
    @Binding var processPendingTermination: SystemActions.ProcessTerminationTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let lineagePrefix = (chain.first?.ppid == 1) ? "launchd (1) › " : ""
            let lineageText = lineagePrefix + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " › ")

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.lineage"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                Text(lineageText)
                    .font(.subheadline)
                    .monospacedDigit()
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.t("processes.inspector.command"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                Text(entry.commandLine)
                    .font(.caption.monospaced())
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                Text(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid))
                    .font(.subheadline)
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
                        processPendingTermination = state.prepareProcessTermination(pid: entry.pid, name: entry.name)
                    }
                    .compactPillButton(.destructive)
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
    }
}
