import AppKit
import SwiftUI
import SaumCore

struct ProcessesTabView: View {
    @Bindable var state: AppState
    let scrollProxy: ScrollViewProxy
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var keyboardPID: Int32?
    @State private var listHovered = false
    @State private var isMenuTracking = false
    @State private var pendingSearchFocus = false
    @State private var processPendingTermination: PendingProcessTermination?

    private var isActive: Bool { state.isPopoverOpen && state.selectedTab == .processes }
    private var shouldFreezeOrder: Bool {
        isActive && (listHovered || keyboardPID != nil || processPendingTermination != nil || isMenuTracking)
    }

    var body: some View {
        let display = state.derivedProcessDisplay

        VStack(spacing: 12) {
            controlsCard(display: display)

            if display.rows.isEmpty {
                emptyStateCard
            } else {
                rowsList(display: display)
                    .focusable()
                    .focused($listFocused)
                    .focusEffectDisabled()
                    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .space, .return], action: navigate)
            }
        }
        .onAppear {
            state.consumeFocusedProcessPID()
            consumePendingSearchFocusIfNeeded()
        }
        .onChange(of: state.focusedProcessPID) { _, _ in state.consumeFocusedProcessPID() }
        .onChange(of: isActive) { _, active in
            if active { consumePendingSearchFocusIfNeeded() } else { endNavigation() }
        }
        .onDisappear { endNavigation() }
        .onChange(of: listFocused) { _, focused in
            if !focused { keyboardPID = nil }
            state.setProcessListHovered(shouldFreezeOrder)
        }
        .onChange(of: processPendingTermination != nil) { _, _ in
            state.setProcessListHovered(shouldFreezeOrder)
        }
        .onChange(of: keyboardPID.map { pid in display.rows.contains { $0.id == pid } }) { _, present in
            if present == false { focusSearch() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .saumFocusProcessSearch)) { note in
            guard (note.object as? AppState).map({ $0 === state }) ?? true else { return }
            pendingSearchFocus = true
            consumePendingSearchFocusIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            guard isActive else { return }
            isMenuTracking = true
            state.setProcessListHovered(shouldFreezeOrder)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard isMenuTracking else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                isMenuTracking = false
                state.setProcessListHovered(shouldFreezeOrder)
            }
        }
        .processTerminationDialog($processPendingTermination, state: state)
        .background {
            if isActive {
                Button(state.t("processes.search_placeholder"), action: focusSearch)
                    .keyboardShortcut("f", modifiers: .command).hidden()
            }
        }
        .onExitCommand {
            guard isActive, processPendingTermination == nil else { return }
            if let pid = state.inspectedProcessPID, display.rows.contains(where: { $0.id == pid }) {
                state.toggleProcessInspected(pid: pid)
            } else if !state.processSearchQuery.isEmpty {
                state.processSearchQuery = ""
                focusSearch()
            } else {
                AppDelegate.sharedDelegate.popover?.performClose(nil)
            }
        }
    }

    private enum Anchor: Hashable { case search }

    private func endNavigation() {
        searchFocused = false
        listFocused = false
        listHovered = false
        isMenuTracking = false
        pendingSearchFocus = false
        keyboardPID = nil
        if ProcessSearchFocusRequest.pendingForState == ObjectIdentifier(state) {
            ProcessSearchFocusRequest.pendingForState = nil
        }
        state.clearProcessHoverOrder()
        state.setProcessListHovered(false)
    }

    private func consumePendingSearchFocusIfNeeded() {
        if ProcessSearchFocusRequest.pendingForState == ObjectIdentifier(state) {
            ProcessSearchFocusRequest.pendingForState = nil
            pendingSearchFocus = true
        }
        guard pendingSearchFocus, isActive else { return }
        focusSearch()
        Task { @MainActor in
            guard pendingSearchFocus, isActive else { return }
            pendingSearchFocus = false
            focusSearch()
        }
    }

    private func focusSearch() {
        guard isActive else { return }
        scrollProxy.scrollTo(Anchor.search)
        searchFocused = true
    }

    private func select(_ pid: Int32) {
        keyboardPID = pid
        listFocused = true
        state.setProcessListHovered(true)
        scrollProxy.scrollTo(pid)
    }

    private func navigate(_ press: KeyPress) -> KeyPress.Result {
        guard isActive, processPendingTermination == nil,
              press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
        let rows = state.derivedProcessDisplay.rows
        guard let first = rows.first else { return .ignored }
        if searchFocused {
            guard press.key == .downArrow, (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .ignored }
            select(first.id)
            return .handled
        }
        guard listFocused else { return .ignored }
        guard let index = rows.firstIndex(where: { $0.id == keyboardPID }) else {
            select(first.id)
            return .handled
        }
        let row = rows[index]
        switch press.key {
        case .upArrow:
            if index == 0 { focusSearch() } else { select(rows[index - 1].id) }
        case .downArrow:
            if index + 1 < rows.count { select(rows[index + 1].id) }
        case .space, .return:
            guard press.phase == .down else { return .handled }
            state.toggleProcessInspected(pid: row.id)
            if !row.isInspected { scrollProxy.scrollTo(row.id, anchor: .top) }
        case .leftArrow, .rightArrow:
            guard state.processViewMode == .tree else { return .ignored }
            let expand = press.key == .rightArrow
            // Search forces matching branches open. Move through that path without changing saved expansion.
            if row.hasChildren, state.processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               row.isExpanded != expand {
                if state.expandedProcessPIDs.contains(row.id) != expand { state.toggleProcessExpanded(pid: row.id) }
            } else if expand, index + 1 < rows.count, rows[index + 1].depth > row.depth {
                select(rows[index + 1].id)
            } else if !expand, let parent = rows[..<index].last(where: { $0.depth < row.depth }) {
                select(parent.id)
            }
        default: return .ignored
        }
        return .handled
    }

    private func controlsCard(display: DerivedProcessDisplay) -> some View {
        SurfaceCard(padding: 12) {
            VStack(spacing: 10) {
                PopoverSearchField(
                    text: $state.processSearchQuery,
                    placeholder: state.t("processes.search_placeholder"),
                    clearLabel: state.t("processes.clear_search"),
                    focused: $searchFocused
                )
                .id(Anchor.search)
                .onKeyPress(keys: [.downArrow], action: navigate)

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
                    Label(state.t("processes.col.name"), systemImage: isTreeMode ? "list.bullet.indent" : "list.bullet")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isTreeMode)
                        .padding(.leading, 8)

                    Spacer()

                    Button {
                        withAnimation(reduceMotion ? nil : SaumMotion.snappy) { state.processSortMode = .cpu }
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
                        withAnimation(reduceMotion ? nil : SaumMotion.snappy) { state.processSortMode = .ram }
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
                    let quittingLabel = state.t("processes.quitting")
                    let forceKillShortLabel = state.t("processes.force_quit_short")
                    let watchingBadgeTooltip = state.t("processes.watching_badge")
                    let keepAwakeBadgeTooltip = state.t("keep_awake.badge")
                    ForEach(display.rows) { row in
                        let forceTarget = state.forceKillEligibleTargetsByPID[row.id]
                        let isWatchingExit = state.isWatchingProcessExit(pid: row.id)
                        let isKeepingAwake = state.isKeepingAwakeForProcess(pid: row.id)
                        ProcessRowCell(
                            row: row,
                            isSelected: keyboardPID == row.id,
                            isSpotlighted: state.recentlyLocatedProcessPID == row.id,
                            isTerminating: state.terminatingPIDs.contains(row.id),
                            canForceKill: forceTarget != nil,
                            isWatchingExit: isWatchingExit,
                            isKeepingAwake: isKeepingAwake,
                            inspectTooltip: inspectTooltip,
                            expandedLabel: expandedLabel,
                            collapsedLabel: collapsedLabel,
                            expandChildrenFormat: expandChildrenFormat,
                            inspectDetailFormat: inspectDetailFormat,
                            quittingLabel: quittingLabel,
                            forceKillShortLabel: forceKillShortLabel,
                            watchingBadgeTooltip: watchingBadgeTooltip,
                            keepAwakeBadgeTooltip: keepAwakeBadgeTooltip,
                            onToggleExpand: isTreeMode ? { state.toggleProcessExpanded(pid: row.id) } : {},
                            onToggleInspect: {
                                if listFocused { keyboardPID = row.id }
                                state.toggleProcessInspected(pid: row.id)
                            },
                            onRequestForceKill: {
                                if let target = state.forceKillEligibleTargetsByPID[row.id] {
                                    processPendingTermination = .forceKill(target)
                                }
                            }
                        )
                        .equatable()
                        .id(row.id)
                        .contextMenu {
                            Button(state.t("processes.copy_pid")) {
                                SystemActions.copyToClipboard(String(row.id))
                                state.setActionFeedback(state.f("ports.copied_fmt", "PID \(row.id)"), isError: false)
                            }
                            if !row.executablePath.isEmpty && row.executablePath.hasPrefix("/") {
                                Button(state.t("processes.reveal_finder")) { SystemActions.revealInFinder(path: row.executablePath) }
                            }
                            if let entry = state.ancestorChainByPID[row.id]?.last {
                                Button(state.t("processes.copy_cmd")) {
                                    SystemActions.copyToClipboard(entry.commandLine)
                                    state.setActionFeedback(state.t("feedback.cmd_copied"), isError: false)
                                }
                                if entry.isOwnedByCurrentUser {
                                    Divider()
                                    Button {
                                        state.toggleWatchProcessExit(pid: entry.pid, name: entry.name)
                                    } label: {
                                        Label(
                                            state.t(isWatchingExit ? "processes.unwatch_exit" : "processes.watch_exit"),
                                            systemImage: isWatchingExit ? "bell.slash" : "bell"
                                        )
                                    }
                                    Button {
                                        if isKeepingAwake { state.stopKeepAwake(reason: .manual) }
                                        else { state.startKeepAwakeUntilProcessExits(pid: entry.pid, name: entry.name) }
                                    } label: {
                                        Label(
                                            state.t(isKeepingAwake ? "keep_awake.stop_for_process" : "keep_awake.until_process_exits"),
                                            systemImage: isKeepingAwake ? "cup.and.saucer" : "cup.and.saucer.fill"
                                        )
                                    }
                                    Divider()
                                    if let forceTarget {
                                        Button(state.t("processes.force_quit"), role: .destructive) { processPendingTermination = .forceKill(forceTarget) }
                                    } else {
                                        Button(state.t("processes.terminate"), role: .destructive) {
                                            if let target = state.prepareProcessTermination(pid: entry.pid, name: entry.name) {
                                                processPendingTermination = .graceful(target)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            if row.isInspected, let entry = display.inspectedEntry, entry.pid == row.id {
                                ProcessInspectorDrawer(
                                    entry: entry,
                                    chain: state.ancestorChainByPID[entry.pid] ?? [entry],
                                    state: state,
                                    processPendingTermination: $processPendingTermination
                                )
                                .padding(.leading, isTreeMode ? CGFloat(min(row.depth, 5) * 14 + 26) : 0)
                                .padding(.vertical, 2)
                                .transition(reduceMotion ? .opacity : .appleReveal)
                            }

                            if row.showDividerAfter {
                                SaumHairlineDivider(leadingInset: 40)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .clipped()
                        .animation(reduceMotion ? nil : SaumMotion.disclosure, value: row.isInspected)
                    }
                }
                .contentShape(Rectangle())
                .onHover { hovering in
                    guard isActive else { return }
                    listHovered = hovering
                    state.setProcessListHovered(shouldFreezeOrder)
                }
            }
        }
    }

    private var emptyStateCard: some View {
        SurfaceCard(padding: 14) {
            ContentUnavailableView(state.t("processes.empty"), systemImage: "magnifyingglass")
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ProcessRowCell: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let row: DerivedProcessRow
    let isSelected: Bool
    let isSpotlighted: Bool
    let isTerminating: Bool
    let canForceKill: Bool
    let isWatchingExit: Bool
    let isKeepingAwake: Bool
    let inspectTooltip: String
    let expandedLabel: String
    let collapsedLabel: String
    let expandChildrenFormat: String
    let inspectDetailFormat: String
    let quittingLabel: String
    let forceKillShortLabel: String
    let watchingBadgeTooltip: String
    let keepAwakeBadgeTooltip: String
    let onToggleExpand: () -> Void
    let onToggleInspect: () -> Void
    let onRequestForceKill: () -> Void

    nonisolated static func == (lhs: ProcessRowCell, rhs: ProcessRowCell) -> Bool {
        lhs.row == rhs.row && lhs.isSelected == rhs.isSelected && lhs.isSpotlighted == rhs.isSpotlighted
            && lhs.isTerminating == rhs.isTerminating && lhs.canForceKill == rhs.canForceKill
            && lhs.isWatchingExit == rhs.isWatchingExit && lhs.isKeepingAwake == rhs.isKeepingAwake
            && lhs.inspectTooltip == rhs.inspectTooltip && lhs.expandedLabel == rhs.expandedLabel
            && lhs.collapsedLabel == rhs.collapsedLabel && lhs.expandChildrenFormat == rhs.expandChildrenFormat
            && lhs.inspectDetailFormat == rhs.inspectDetailFormat && lhs.quittingLabel == rhs.quittingLabel
            && lhs.forceKillShortLabel == rhs.forceKillShortLabel && lhs.watchingBadgeTooltip == rhs.watchingBadgeTooltip
            && lhs.keepAwakeBadgeTooltip == rhs.keepAwakeBadgeTooltip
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
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: expandChildrenFormat, row.title))
                .accessibilityValue(row.isExpanded ? expandedLabel : collapsedLabel)
            } else {
                Color.clear.frame(width: 24, height: 24)
            }

            Button(action: onToggleInspect) {
                HStack(spacing: 6) {
                    ProcessIconView(executablePath: row.executablePath, size: 18)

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
                                    .monospacedDigit()
                                    .foregroundStyle(SaumPalette.warning)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            if isWatchingExit {
                                Image(systemName: "bell.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                                    .help(watchingBadgeTooltip)
                            }
                            if isKeepingAwake {
                                Image(systemName: "cup.and.saucer.fill")
                                    .font(.caption2)
                                    .foregroundStyle(SaumPalette.info)
                                    .help(keepAwakeBadgeTooltip)
                            }
                            if isTerminating {
                                Text(quittingLabel)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.readableSecondary)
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

                    if !canForceKill {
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
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(inspectTooltip)
            .accessibilityLabel(String(format: inspectDetailFormat, row.title))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(inspectTooltip)
            .accessibilityValue("\(row.isInspected ? expandedLabel : collapsedLabel), \(row.cpuText), \(row.rssText)")

            if canForceKill {
                Button(forceKillShortLabel, role: .destructive, action: onRequestForceKill)
                    .compactPillButton(.destructive)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .padding(.leading, CGFloat(min(row.depth, 5) * 14))
        .background(
            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                .fill(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.22 : (row.isInspected ? 0.09 : 0.0)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(isSpotlighted || isSelected ? 0.62 : 0.0), lineWidth: 1.2)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isSpotlighted)
        )
        .interactiveRow(cornerRadius: SaumRadius.row)
    }
}

private struct ProcessInspectorDrawer: View {
    let entry: ProcessEntry
    let chain: [ProcessEntry]
    @Bindable var state: AppState
    @Binding var processPendingTermination: PendingProcessTermination?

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

            VStack(alignment: .leading, spacing: 6) {
                Text(state.f("processes.inspector.uptime_owner", entry.elapsedText.isEmpty ? "—" : entry.elapsedText, entry.uid))
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
                    .monospacedDigit()
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Button(state.t("processes.copy_cmd")) {
                        SystemActions.copyToClipboard(entry.commandLine)
                        state.setActionFeedback(state.t("feedback.cmd_copied"), isError: false)
                    }
                    .compactPillButton(.neutral)

                    if !entry.executablePath.isEmpty && entry.executablePath.hasPrefix("/") {
                        Button(state.t("processes.reveal_finder")) { SystemActions.revealInFinder(path: entry.executablePath) }
                            .compactPillButton(.neutral)
                    }

                    Spacer(minLength: 0)
                }

                if entry.isOwnedByCurrentUser {
                    HStack(spacing: 6) {
                        let isWatching = state.isWatchingProcessExit(pid: entry.pid)
                        Toggle(isOn: Binding(
                            get: { isWatching },
                            set: { enabled in
                                if enabled != isWatching { state.toggleWatchProcessExit(pid: entry.pid, name: entry.name) }
                            }
                        )) {
                            Image(systemName: isWatching ? "bell.fill" : "bell")
                        }
                        .labelsHidden()
                        .toggleStyle(.button)
                        .tint(isWatching ? Color.accentColor : Color.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                        .help(state.t(isWatching ? "processes.unwatch_exit" : "processes.watch_exit"))
                        .accessibilityLabel(state.t(isWatching ? "processes.unwatch_exit" : "processes.watch_exit"))

                        let isAwake = state.isKeepingAwakeForProcess(pid: entry.pid)
                        Toggle(isOn: Binding(
                            get: { isAwake },
                            set: { enabled in
                                if enabled && !isAwake { state.startKeepAwakeUntilProcessExits(pid: entry.pid, name: entry.name) }
                                else if !enabled && isAwake { state.stopKeepAwake() }
                            }
                        )) {
                            Image(systemName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        }
                        .labelsHidden()
                        .toggleStyle(.button)
                        .tint(isAwake ? Color.accentColor : Color.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                        .help(state.t(isAwake ? "keep_awake.stop_for_process" : "keep_awake.until_process_exits"))
                        .accessibilityLabel(state.t(isAwake ? "keep_awake.stop_for_process" : "keep_awake.until_process_exits"))

                        Spacer(minLength: 0)

                        if let forceTarget = state.forceKillEligibleTargetsByPID[entry.pid] {
                            Button(state.t("processes.force_quit"), role: .destructive) { processPendingTermination = .forceKill(forceTarget) }
                                .compactPillButton(.destructive)
                        } else {
                            Button(state.t("processes.terminate"), role: .destructive) {
                                if let target = state.prepareProcessTermination(pid: entry.pid, name: entry.name) {
                                    processPendingTermination = .graceful(target)
                                }
                            }
                            .compactPillButton(.destructive)
                        }
                    }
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

enum PendingProcessTermination: Identifiable {
    case graceful(SystemActions.ProcessTerminationTarget)
    case forceKill(SystemActions.ProcessTerminationTarget)

    var id: String {
        switch self {
        case .graceful(let t): return "graceful-\(t.pid)"
        case .forceKill(let t): return "force-\(t.pid)"
        }
    }

    @MainActor
    func title(state: AppState) -> String {
        switch self {
        case .graceful(let target): return state.t(target.isGUIApplication ? "processes.confirm_quit_app.title" : "processes.confirm_term.title")
        case .forceKill: return state.t("processes.confirm_sigkill.title")
        }
    }

    @MainActor
    func actionLabel(state: AppState) -> String {
        switch self {
        case .graceful(let target):
            return state.f(target.isGUIApplication ? "processes.confirm_quit_app.action" : "processes.confirm_term.action", target.name, target.pid)
        case .forceKill(let target):
            return state.f("processes.confirm_sigkill.action", target.name, target.pid)
        }
    }

    @MainActor
    func message(state: AppState) -> String {
        switch self {
        case .graceful(let target):
            return state.f(target.isGUIApplication ? "processes.confirm_quit_app.message" : "processes.confirm_term.message", target.name, target.pid)
        case .forceKill(let target):
            return state.f("processes.confirm_sigkill.message", target.name, target.pid)
        }
    }
}

extension View {
    func processTerminationDialog(_ pending: Binding<PendingProcessTermination?>, state: AppState) -> some View {
        confirmationDialog(
            pending.wrappedValue?.title(state: state) ?? state.t("processes.confirm_term.title"),
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
            presenting: pending.wrappedValue
        ) { item in
            Button(item.actionLabel(state: state), role: .destructive) {
                switch item {
                case .graceful(let target): state.terminateProcess(target)
                case .forceKill(let target): state.forceTerminateProcess(target)
                }
                pending.wrappedValue = nil
            }
            Button(state.t("common.cancel"), role: .cancel) { pending.wrappedValue = nil }
        } message: { item in
            Text(item.message(state: state))
        }
    }
}
