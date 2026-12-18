import Darwin
import SwiftUI
import SaumCore

private struct IndexedListeningPort {
    let value: ListeningPort
    let normalizedSearchText: String
}

private struct IndexedLogEntry {
    let value: LargeLogEntry
    let normalizedSearchText: String
}

private struct IndexedCacheEntry {
    let value: CacheEntry
    let normalizedSearchText: String
}

private struct PortsSearchSnapshot {
    private var indexedPorts: [IndexedListeningPort] = []
    private var indexedLogs: [IndexedLogEntry] = []
    private var indexedCaches: [IndexedCacheEntry] = []
    private var hideExpectedSystemPorts = false
    private var normalizedQuery = ""

    private(set) var ports: [ListeningPort] = []
    private(set) var logs: [LargeLogEntry] = []
    private(set) var caches: [CacheEntry] = []
    private(set) var portCount = 0
    private(set) var logCount = 0

    init(
        ports: [ListeningPort],
        logs: [LargeLogEntry],
        caches: [CacheEntry],
        language: AppLanguage,
        hideExpectedSystemPorts: Bool,
        query: String
    ) {
        rebuild(
            ports: ports,
            logs: logs,
            caches: caches,
            language: language,
            hideExpectedSystemPorts: hideExpectedSystemPorts,
            query: query
        )
    }

    mutating func applySearch(_ query: String) {
        normalizedQuery = Self.normalize(query)
        applyFilters()
    }

    mutating func rebuild(
        ports: [ListeningPort],
        logs: [LargeLogEntry],
        caches: [CacheEntry],
        language: AppLanguage,
        hideExpectedSystemPorts: Bool,
        query: String
    ) {
        indexedPorts = ports.map { port in
            let text = "\(port.pid) \(port.displayName(language: language)) \(port.address) \(port.port)"
            return IndexedListeningPort(value: port, normalizedSearchText: Self.normalize(text))
        }
        indexedLogs = logs.map {
            IndexedLogEntry(value: $0, normalizedSearchText: Self.normalize($0.path))
        }
        indexedCaches = caches.map {
            IndexedCacheEntry(value: $0, normalizedSearchText: Self.normalize($0.path))
        }
        self.hideExpectedSystemPorts = hideExpectedSystemPorts
        normalizedQuery = Self.normalize(query)
        portCount = indexedPorts.reduce(into: 0) { count, entry in
            if !hideExpectedSystemPorts || !entry.value.isExpectedSystemService {
                count += 1
            }
        }
        logCount = indexedLogs.count
        applyFilters()
    }

    private mutating func applyFilters() {
        ports = indexedPorts.compactMap { entry in
            guard !hideExpectedSystemPorts || !entry.value.isExpectedSystemService,
                  normalizedQuery.isEmpty || entry.normalizedSearchText.contains(normalizedQuery) else {
                return nil
            }
            return entry.value
        }
        logs = indexedLogs.compactMap { entry in
            guard normalizedQuery.isEmpty || entry.normalizedSearchText.contains(normalizedQuery) else {
                return nil
            }
            return entry.value
        }
        caches = indexedCaches.compactMap { entry in
            guard normalizedQuery.isEmpty || entry.normalizedSearchText.contains(normalizedQuery) else {
                return nil
            }
            return entry.value
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive], locale: .current)
    }
}

struct PortsLogsTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var portPendingTermination: PendingProcessTermination?
    @State private var search = ""
    @State private var searchSnapshot: PortsSearchSnapshot
    @FocusState private var searchFocused: Bool

    private var isActive: Bool { state.isPopoverOpen && state.selectedTab == .ports }

    init(state: AppState) {
        self.state = state
        _searchSnapshot = State(initialValue: PortsSearchSnapshot(
            ports: state.listeningPorts,
            logs: state.largeLogs,
            caches: state.devCaches,
            language: state.language,
            hideExpectedSystemPorts: state.hideExpectedSystemPorts,
            query: ""
        ))
    }

    var body: some View {
        let activeSection: AppState.PortsSubSection = (!state.prefs.showCacheScannerInPorts && state.selectedPortsSection == .caches)
            ? .ports
            : state.selectedPortsSection

        VStack(spacing: 12) {
            PopoverSearchField(
                text: $search,
                placeholder: state.t("common.filter"),
                clearLabel: state.t("processes.clear_search"),
                focused: $searchFocused
            )
            Picker(state.t("tab.ports"), selection: Binding(
                get: { activeSection },
                set: { state.selectedPortsSection = $0 }
            )) {
                Text(verbatim: "\(state.t("ports.segment.ports")) (\(searchSnapshot.portCount))")
                    .monospacedDigit()
                    .tag(AppState.PortsSubSection.ports)
                Text(verbatim: "\(state.t("ports.segment.logs")) (\(searchSnapshot.logCount))")
                    .monospacedDigit()
                    .tag(AppState.PortsSubSection.logs)
                if state.prefs.showCacheScannerInPorts {
                    Text(state.t("ports.segment.caches"))
                        .tag(AppState.PortsSubSection.caches)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(spacing: 0) {
                switch activeSection {
                case .ports:
                    portsSection
                case .logs:
                    logsSection
                case .caches:
                    if state.prefs.showCacheScannerInPorts {
                        cachesSection
                    } else {
                        portsSection
                    }
                }
            }
            .modifier(SectionEntrance(selection: activeSection, reduceMotion: reduceMotion))
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.hideExpectedSystemPorts)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.devCaches.count)
        .processTerminationDialog($portPendingTermination, state: state)
        .onChange(of: search) { _, query in
            searchSnapshot.applySearch(query)
        }
        .onChange(of: state.listeningPorts) { _, _ in
            refreshSearchSnapshot()
        }
        .onChange(of: state.largeLogs) { _, _ in
            refreshSearchSnapshot()
        }
        .onChange(of: state.devCaches) { _, _ in
            refreshSearchSnapshot()
        }
        .onChange(of: state.hideExpectedSystemPorts) { _, _ in
            refreshSearchSnapshot()
        }
        .onChange(of: state.language) { _, _ in
            refreshSearchSnapshot()
        }
        .background {
            if isActive {
                Button(state.t("common.filter")) { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command).hidden()
            }
        }
        .onExitCommand {
            guard isActive, portPendingTermination == nil else { return }
            if !search.isEmpty {
                search = ""
                searchFocused = true
            } else {
                AppDelegate.sharedDelegate.popover?.performClose(nil)
            }
        }
    }


    private func refreshSearchSnapshot() {
        searchSnapshot.rebuild(
            ports: state.listeningPorts,
            logs: state.largeLogs,
            caches: state.devCaches,
            language: state.language,
            hideExpectedSystemPorts: state.hideExpectedSystemPorts,
            query: search
        )
    }

    private func auditBanner(incomplete: Bool) -> some View {
        Text(state.t(incomplete ? "audit.incomplete" : "audit.pending"))
            .font(.callout)
            .foregroundStyle(incomplete ? SaumPalette.warning : Color.readableSecondary)
    }

    private var portsSection: some View {
        let ports = searchSnapshot.ports
        let currentUser = NSUserName()

        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("ports.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Toggle(
                        state.t("ports.hide_system"),
                        isOn: reduceMotion
                            ? $state.hideExpectedSystemPorts
                            : $state.hideExpectedSystemPorts.animation(SaumMotion.smooth)
                    )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.callout)
                }

                if state.lastPortsAuditAt == nil || state.portsAuditIncomplete {
                    auditBanner(incomplete: state.portsAuditIncomplete)
                }
                if ports.isEmpty, state.lastPortsAuditAt != nil, !state.portsAuditIncomplete {
                    ContentUnavailableView(state.t("ports.empty"), systemImage: "network.slash")
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(.vertical, 4)
                } else if !ports.isEmpty {
                    LazyVStack(spacing: 2) {
                        ForEach(ports) { port in
                            let displayName = port.displayName(language: state.language)
                            let portMuteKey = AnomalyEngine.portMuteKey(command: port.muteIdentifier, port: port.port)
                            let appMuteKey = AnomalyEngine.portAppMuteKey(command: port.muteIdentifier)
                            let isTrustedPort = port.needsNetworkWarning && state.isMuteKeySuppressed(portMuteKey)
                            let isTrustedApp = port.needsNetworkWarning && state.isMuteKeySuppressed(appMuteKey)
                            let isTrustedExposed = isTrustedPort || isTrustedApp
                            let binding = port.bindingScope.localizedLabel(language: state.language)
                            let isFocused = state.focusedPortID == port.id
                            let endpoint = SaumFormat.endpoint(address: port.address, port: port.port)

                            HStack(spacing: 8) {
                                Button {
                                    if isFocused {
                                        state.focusedPortID = nil
                                    } else {
                                        state.inspectProcessTree(pid: port.pid)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 4) {
                                                Text(displayName)
                                                    .font(.callout.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Text(verbatim: "(\(SaumFormat.pid(port.pid)))")
                                                    .font(.subheadline)
                                                    .foregroundStyle(Color.readableSecondary)
                                                    .monospacedDigit()
                                                    .fixedSize()
                                            }
                                            Text(verbatim: "\(endpoint) · \(port.protocolVersion)")
                                                .font(.subheadline)
                                                .foregroundStyle(Color.readableSecondary)
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 4)

                                        if port.needsNetworkWarning && !isTrustedExposed {
                                            StatusBadge(text: binding, color: SaumPalette.warning)
                                                .fixedSize()
                                        } else {
                                            let status = isTrustedExposed ? state.t("ports.badge.trusted")
                                                : (port.isExpectedSystemService ? state.t("ports.badge.system") : nil)
                                            Text([binding, status].compactMap { $0 }.joined(separator: " · "))
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(Color.readableSecondary)
                                                .fixedSize()
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(state.t("ports.inspect_process"))

                                Menu {
                                    Button(state.t("ports.copy_tooltip")) {
                                        SystemActions.copyToClipboard(endpoint)
                                        state.setActionFeedback(state.f("ports.copied_fmt", endpoint), isError: false)
                                    }
                                    Button(state.t("ports.inspect_process")) {
                                        state.inspectProcessTree(pid: port.pid)
                                    }
                                    if port.needsNetworkWarning {
                                        Divider()
                                        Button(state.t(isTrustedPort ? "ports.untrust_tooltip" : "ports.trust_tooltip")) {
                                            if isTrustedPort {
                                                state.unmuteAnomalyKey(portMuteKey)
                                            } else {
                                                state.muteAnomalyKey(portMuteKey, displayName: "\(displayName) (:\(port.port))")
                                            }
                                        }
                                        Button(state.t(isTrustedApp ? "ports.untrust_app_tooltip" : "ports.trust_app_tooltip")) {
                                            if isTrustedApp {
                                                state.unmuteAnomalyKey(appMuteKey)
                                            } else {
                                                state.muteAnomalyKey(appMuteKey, displayName: displayName)
                                            }
                                        }
                                    }
                                    if !port.isExpectedSystemService && port.user == currentUser {
                                        Divider()
                                        if let forceTarget = state.forceKillEligibleTargetsByPID[port.pid] {
                                            Button(state.t("processes.force_quit"), role: .destructive) {
                                                portPendingTermination = .forceKill(forceTarget)
                                            }
                                        } else {
                                            Button("\(state.t("ports.terminate_process"))…", role: .destructive) {
                                                if let target = state.prepareProcessTermination(pid: port.pid, name: displayName) {
                                                    portPendingTermination = .graceful(target)
                                                }
                                            }
                                        }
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
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .background(
                                isFocused
                                    ? RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.10))
                                    : nil
                            )
                            .overlay(
                                isFocused
                                    ? RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.7)
                                    : nil
                            )
                            .interactiveRow(cornerRadius: SaumRadius.row)
                            .contextMenu {
                                Button(state.t("ports.copy_tooltip")) {
                                    SystemActions.copyToClipboard(endpoint)
                                    state.setActionFeedback(state.f("ports.copied_fmt", endpoint), isError: false)
                                }
                                Button(state.t("ports.inspect_process")) {
                                    state.inspectProcessTree(pid: port.pid)
                                }
                                if port.needsNetworkWarning {
                                    Divider()
                                    Button(state.t(isTrustedPort ? "ports.untrust_tooltip" : "ports.trust_tooltip")) {
                                        if isTrustedPort {
                                            state.unmuteAnomalyKey(portMuteKey)
                                        } else {
                                            state.muteAnomalyKey(portMuteKey, displayName: "\(displayName) (:\(port.port))")
                                        }
                                    }
                                    Button(state.t(isTrustedApp ? "ports.untrust_app_tooltip" : "ports.trust_app_tooltip")) {
                                        if isTrustedApp {
                                            state.unmuteAnomalyKey(appMuteKey)
                                        } else {
                                            state.muteAnomalyKey(appMuteKey, displayName: displayName)
                                        }
                                    }
                                }
                                if !port.isExpectedSystemService && port.user == currentUser {
                                    Divider()
                                    if let forceTarget = state.forceKillEligibleTargetsByPID[port.pid] {
                                        Button(state.t("processes.force_quit"), role: .destructive) {
                                            portPendingTermination = .forceKill(forceTarget)
                                        }
                                    } else {
                                        Button("\(state.t("ports.terminate_process"))…", role: .destructive) {
                                            if let target = state.prepareProcessTermination(pid: port.pid, name: displayName) {
                                                portPendingTermination = .graceful(target)
                                            }
                                        }
                                    }
                                }
                            }

                            if port.id != ports.last?.id {
                                SaumHairlineDivider(horizontalInset: 6)
                            }
                        }
                    }
                }
            }
        }
    }

    private var logsSection: some View {
        let logs = searchSnapshot.logs
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("logs.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Text(verbatim: "\(logs.count)")
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                }

                if state.lastLogsAuditAt == nil || state.logsAuditIncomplete {
                    auditBanner(incomplete: state.logsAuditIncomplete)
                }
                if logs.isEmpty, state.lastLogsAuditAt != nil, !state.logsAuditIncomplete {
                    ContentUnavailableView(
                        state.t(search.isEmpty ? "logs.empty" : "common.no_results"),
                        systemImage: search.isEmpty ? "doc.text.magnifyingglass" : "magnifyingglass"
                    )
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(.vertical, 4)
                } else if !logs.isEmpty {
                    LazyVStack(spacing: 2) {
                        ForEach(logs) { log in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(log.name)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text(log.path)
                                        .font(.subheadline)
                                        .foregroundStyle(Color.readableSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                StatusBadge(
                                    text: SaumFormat.bytes(log.sizeBytes),
                                    color: Color.readableSecondary
                                )

                                Button(state.t("logs.reveal")) {
                                    SystemActions.revealInFinder(path: log.path)
                                }
                                .compactPillButton(.neutral)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .interactiveRow(cornerRadius: SaumRadius.row)
                            .contextMenu {
                                Button(state.t("common.copy_path")) {
                                    SystemActions.copyToClipboard(log.path)
                                    state.setActionFeedback(state.f("ports.copied_fmt", log.name), isError: false)
                                }
                                Button(state.t("logs.reveal")) {
                                    SystemActions.revealInFinder(path: log.path)
                                }
                            }

                            if log.id != logs.last?.id {
                                SaumHairlineDivider(horizontalInset: 6)
                            }
                        }
                    }
                }
            }
        }
    }

    private var cachesSection: some View {
        let caches = searchSnapshot.caches
        return SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.t("caches.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    HStack(spacing: 6) {
                        if state.isScanningCaches {
                            if let progress = state.cacheScanProgress {
                                Text(progress)
                                    .font(.caption)
                                    .foregroundStyle(Color.readableSecondary)
                                    .monospacedDigit()
                            }
                            Button(state.t("common.cancel")) {
                                state.cancelDevCacheScan()
                            }
                            .compactPillButton(.neutral)
                        } else {
                            Button(state.t("caches.scan")) {
                                state.scanDevCachesNow()
                            }
                            .compactPillButton(.neutral)
                        }
                    }
                }

                if !state.hasScannedCaches {
                    Text(state.t("caches.hint"))
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                } else if caches.isEmpty {
                    ContentUnavailableView(
                        state.t(search.isEmpty ? "caches.empty" : "common.no_results"),
                        systemImage: search.isEmpty ? "internaldrive.fill" : "magnifyingglass"
                    )
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(.vertical, 4)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(caches) { item in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text(item.path)
                                        .font(.subheadline)
                                        .foregroundStyle(Color.readableSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                StatusBadge(
                                    text: SaumFormat.bytes(item.sizeBytes),
                                    color: item.sizeBytes >= 1024 * 1024 * 1024 ? SaumPalette.warning : .secondary
                                )
                                Button(state.t("caches.reveal")) {
                                    SystemActions.revealInFinder(path: item.path)
                                }
                                .compactPillButton(.neutral)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                            .interactiveRow(cornerRadius: SaumRadius.row)
                            .contextMenu {
                                Button(state.t("common.copy_path")) {
                                    SystemActions.copyToClipboard(item.path)
                                    state.setActionFeedback(state.f("ports.copied_fmt", item.name), isError: false)
                                }
                                Button(state.t("caches.reveal")) {
                                    SystemActions.revealInFinder(path: item.path)
                                }
                            }

                            if item.id != caches.last?.id {
                                SaumHairlineDivider(horizontalInset: 6)
                            }
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
    }
}
