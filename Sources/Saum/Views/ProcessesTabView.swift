import AppKit
import SwiftUI
import SaumCore

private enum ProcessScrollAnchor: Hashable {
    case search
}

/// Architecture: Renders the filtered process tree and delegates row actions to ProcessRowCell.
/// Performance: Split controls, rows, and activity bridge prevent search double-invalidation and off-tab re-renders.
/// Troubleshooting: Check the derived display, search focus, and stable PID identity when selection drifts.
struct ProcessesTabView: View {
    let state: AppState
    let scrollProxy: ScrollViewProxy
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
        VStack(spacing: 12) {
            ProcessControlsCard(
                state: state,
                searchFocused: $searchFocused,
                onNavigateDown: navigate
            )

            ProcessRowsListCard(
                state: state,
                keyboardPID: $keyboardPID,
                listFocused: $listFocused,
                listHovered: $listHovered,
                processPendingTermination: $processPendingTermination,
                onNavigate: navigate,
                onUpdateHoverFreeze: { state.setProcessListHovered(shouldFreezeOrder) },
                onKeyboardPIDMissing: focusSearch
            )
        }
        .background {
            ProcessTabActivityBridge(
                state: state,
                isMenuTracking: $isMenuTracking,
                pendingSearchFocus: $pendingSearchFocus,
                onFocusSearch: focusSearch,
                onConsumePendingFocus: consumePendingSearchFocusIfNeeded,
                onEndNavigation: endNavigation,
                onUpdateHoverFreeze: { state.setProcessListHovered(shouldFreezeOrder) }
            )
        }
        .onAppear {
            state.consumeFocusedProcessPID()
            consumePendingSearchFocusIfNeeded()
        }
        .onDisappear { endNavigation() }
        .onChange(of: listFocused) { _, focused in
            if !focused { keyboardPID = nil }
            state.setProcessListHovered(shouldFreezeOrder)
        }
        .onChange(of: processPendingTermination != nil) { _, _ in
            state.setProcessListHovered(shouldFreezeOrder)
        }
        .processTerminationDialog($processPendingTermination, state: state)
        .onExitCommand {
            guard isActive, processPendingTermination == nil else { return }
            if let pid = state.inspectedProcessPID,
               state.derivedProcessDisplay.rows.contains(where: { $0.id == pid }) {
                state.toggleProcessInspected(pid: pid)
            } else if !state.processSearchQuery.isEmpty {
                state.processSearchQuery = ""
                focusSearch()
            } else {
                AppDelegate.sharedDelegate.popover?.performClose(nil)
            }
        }
    }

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
        scrollProxy.scrollTo(ProcessScrollAnchor.search)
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
}

private struct ProcessTabActivityBridge: View {
    let state: AppState
    @Binding var isMenuTracking: Bool
    @Binding var pendingSearchFocus: Bool
    let onFocusSearch: () -> Void
    let onConsumePendingFocus: () -> Void
    let onEndNavigation: () -> Void
    let onUpdateHoverFreeze: () -> Void

    private var isActive: Bool { state.isPopoverOpen && state.selectedTab == .processes }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay {
                if isActive {
                    Button(state.t("processes.search_placeholder"), action: onFocusSearch)
                        .keyboardShortcut("f", modifiers: .command)
                        .hidden()
                }
            }
            .onChange(of: state.focusedProcessPID) { _, _ in state.consumeFocusedProcessPID() }
            .onChange(of: isActive) { _, active in
                if active { onConsumePendingFocus() } else { onEndNavigation() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .saumFocusProcessSearch)) { note in
                guard (note.object as? AppState).map({ $0 === state }) ?? true else { return }
                pendingSearchFocus = true
                onConsumePendingFocus()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
                guard isActive else { return }
                isMenuTracking = true
                onUpdateHoverFreeze()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                guard isMenuTracking else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(40))
                    isMenuTracking = false
                    onUpdateHoverFreeze()
                }
            }
    }
}

private struct ProcessControlsCard: View {
    @Bindable var state: AppState
    var searchFocused: FocusState<Bool>.Binding
    let onNavigateDown: (KeyPress) -> KeyPress.Result

    var body: some View {
        let display = state.derivedProcessDisplay
        SurfaceCard(padding: 12) {
            VStack(spacing: 10) {
                PopoverSearchField(
                    text: $state.processSearchQuery,
                    placeholder: state.t("processes.search_placeholder"),
                    clearLabel: state.t("processes.clear_search"),
                    focused: searchFocused
                )
                .id(ProcessScrollAnchor.search)
                .onKeyPress(keys: [.downArrow], action: onNavigateDown)

                HStack(spacing: 8) {
                    Picker(state.t("processes.mode.a11y"), selection: $state.processViewMode) {
                        Text(state.t("processes.mode.tree")).tag(AppState.ProcessViewMode.tree)
                        Text(state.t("processes.mode.flat")).tag(AppState.ProcessViewMode.flat)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 118)

                    Spacer(minLength: 6)

                    Text(display.isFiltered
                         ? state.f("processes.count_summary_fmt", display.matchedCount, display.totalProcessCount)
                         : state.f("processes.visible_summary_fmt", display.rows.count, display.totalProcessCount))
                        .font(.subheadline)
                        .readableSecondaryNumericText()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
        }
    }
}

private struct ProcessRowsListCard: View {
    let state: AppState
    @Binding var keyboardPID: Int32?
    var listFocused: FocusState<Bool>.Binding
    @Binding var listHovered: Bool
    @Binding var processPendingTermination: PendingProcessTermination?
    let onNavigate: (KeyPress) -> KeyPress.Result
    let onUpdateHoverFreeze: () -> Void
    let onKeyboardPIDMissing: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let display = state.derivedProcessDisplay
        Group {
            if display.rows.isEmpty {
                SurfaceCard(padding: 14) {
                    ContentUnavailableView(state.t("processes.empty"), systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
            } else {
                rowsCard(display: display)
                    .focusable()
                    .focused(listFocused)
                    .focusEffectDisabled()
                    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .space, .return], action: onNavigate)
            }
        }
        .onChange(of: keyboardPID.map { pid in display.rows.contains { $0.id == pid } }) { _, present in
            if present == false { onKeyboardPIDMissing() }
        }
    }

    private func rowsCard(display: DerivedProcessDisplay) -> some View {
        let isTreeMode = (state.processViewMode == .tree)
        let labels = ProcessRowLabels(state: state)

        return SurfaceCard(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                // Activity Monitor-style sortable column header: sole sort control for CPU / RAM.
                HStack(spacing: 6) {
                    Label(state.t("processes.col.name"), systemImage: isTreeMode ? "list.bullet.indent" : "list.bullet")
                        .readableSecondaryText(font: .caption.weight(.semibold))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isTreeMode)
                        .padding(.leading, 8)

                    Spacer()

                    sortButton(.cpu, titleKey: "processes.sort.cpu", width: 54)
                    sortButton(.ram, titleKey: "processes.sort.ram", width: 64)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 2)

                SaumHairlineDivider(prominent: true)

                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(display.rows) { row in
                        let forceTarget = state.forceKillEligibleTargetsByPID[row.id]
                        let isWatchingExit = state.isWatchingProcessExit(pid: row.id)
                        let isKeepingAwake = state.isKeepingAwakeForProcess(pid: row.id)
                        let inspectedEntry = (row.isInspected && display.inspectedEntry?.pid == row.id) ? display.inspectedEntry : nil
                        ProcessRowCell(
                            row: row,
                            isTreeMode: isTreeMode,
                            inspectedEntry: inspectedEntry,
                            isSelected: keyboardPID == row.id,
                            isSpotlighted: state.recentlyLocatedProcessPID == row.id,
                            isTerminating: state.terminatingPIDs.contains(row.id),
                            canForceKill: forceTarget != nil,
                            isWatchingExit: isWatchingExit,
                            isKeepingAwake: isKeepingAwake,
                            labels: labels,
                            state: state,
                            processPendingTermination: $processPendingTermination,
                            onToggleExpand: isTreeMode ? { state.toggleProcessExpanded(pid: row.id) } : {},
                            onToggleInspect: {
                                if listFocused.wrappedValue { keyboardPID = row.id }
                                state.toggleProcessInspected(pid: row.id)
                            },
                            onRequestForceKill: {
                                if let target = state.forceKillEligibleTargetsByPID[row.id] {
                                    processPendingTermination = .forceKill(target)
                                }
                            }
                        )
                        .equatable()
                    }
                }
                .contentShape(Rectangle())
                .onHover { hovering in
                    guard state.isPopoverOpen && state.selectedTab == .processes else { return }
                    listHovered = hovering
                    onUpdateHoverFreeze()
                }
            }
        }
    }

    private func sortButton(_ mode: AppState.ProcessSortMode, titleKey: String, width: CGFloat) -> some View {
        let selected = state.processSortMode == mode
        return Button {
            withAnimation(reduceMotion ? nil : SaumMotion.snappy) { state.processSortMode = mode }
        } label: {
            HStack(spacing: 2) {
                Text(state.t(titleKey))
                if selected {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .font(.caption.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? .primary : Color.readableSecondary)
            .frame(width: width, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.f("processes.a11y.sort_by_fmt", state.t(titleKey)))
        .accessibilityAddTraits(selected ? .isSelected : [])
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
