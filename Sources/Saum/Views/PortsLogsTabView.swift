import Darwin
import SwiftUI
import SaumCore

private struct PortsSearchSnapshot {
    private var rawPorts: [ListeningPort]
    private var rawLogs: [LargeLogEntry]
    private var rawCaches: [CacheEntry]
    private var foldedPortTexts: [String]?
    private var foldedLogTexts: [String]?
    private var foldedCacheTexts: [String]?
    private var language: AppLanguage
    private var hideExpectedSystemPorts: Bool

    private(set) var ports: [ListeningPort] = []
    private(set) var logs: [LargeLogEntry] = []
    private(set) var caches: [CacheEntry] = []

    init(
        ports: [ListeningPort], logs: [LargeLogEntry], caches: [CacheEntry],
        language: AppLanguage, hideExpectedSystemPorts: Bool, query: String
    ) {
        self.rawPorts = ports
        self.rawLogs = logs
        self.rawCaches = caches
        self.language = language
        self.hideExpectedSystemPorts = hideExpectedSystemPorts
        applySearch(query)
    }

    mutating func applySearch(_ query: String) {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            ports = hideExpectedSystemPorts ? rawPorts.filter { !$0.isExpectedSystemService } : rawPorts
            logs = rawLogs
            caches = rawCaches
            return
        }
        ensureFoldedIndex()
        let normalizedQuery = Self.normalize(trimmedQuery)
        let portTexts = foldedPortTexts ?? []
        let logTexts = foldedLogTexts ?? []
        let cacheTexts = foldedCacheTexts ?? []
        ports = zip(rawPorts, portTexts).compactMap { port, text in
            (!hideExpectedSystemPorts || !port.isExpectedSystemService) && text.contains(normalizedQuery) ? port : nil
        }
        logs = zip(rawLogs, logTexts).compactMap { log, text in text.contains(normalizedQuery) ? log : nil }
        caches = zip(rawCaches, cacheTexts).compactMap { cache, text in text.contains(normalizedQuery) ? cache : nil }
    }

    mutating func rebuild(
        ports: [ListeningPort], logs: [LargeLogEntry], caches: [CacheEntry],
        language: AppLanguage, hideExpectedSystemPorts: Bool, query: String
    ) {
        rawPorts = ports
        rawLogs = logs
        rawCaches = caches
        foldedPortTexts = nil
        foldedLogTexts = nil
        foldedCacheTexts = nil
        self.language = language
        self.hideExpectedSystemPorts = hideExpectedSystemPorts
        applySearch(query)
    }

    private mutating func ensureFoldedIndex() {
        if foldedPortTexts == nil {
            let lang = language
            foldedPortTexts = rawPorts.map { port in
                let endpoint = SaumFormat.endpoint(address: port.address, port: port.port)
                return Self.normalize("\(port.pid) \(port.displayName(language: lang)) \(endpoint) \(port.protocolVersion) \(port.address) \(port.port)")
            }
        }
        if foldedLogTexts == nil {
            foldedLogTexts = rawLogs.map { Self.normalize("\($0.name) \($0.path)") }
        }
        if foldedCacheTexts == nil {
            foldedCacheTexts = rawCaches.map { Self.normalize("\($0.name) \($0.path)") }
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive], locale: .current)
    }
}

struct PortsLogsTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var portPendingTermination: PendingProcessTermination?
    @State private var search = ""
    @State private var searchSnapshot: PortsSearchSnapshot
    @FocusState private var searchFocused: Bool

    private var isActive: Bool { state.isPopoverOpen && state.selectedTab == .ports }

    private var hasQuery: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
        let activeSection = state.activePortsSection

        VStack(spacing: SaumSpace.section) {
            PopoverSearchField(
                text: $search,
                placeholder: state.t("common.filter"),
                clearLabel: state.t("processes.clear_search"),
                focused: $searchFocused
            )
            .background {
                if reduceTransparency {
                    Capsule().fill(Color(nsColor: .windowBackgroundColor))
                }
            }
            ViewThatFits(in: .horizontal) {
                sectionPicker(showCounts: true)
                sectionPicker(showCounts: false)
            }

            VStack(spacing: 0) {
                switch activeSection {
                case .ports:
                    portsSection
                case .logs:
                    logsSection
                case .caches:
                    cachesSection
                }
            }
            .modifier(SectionEntrance(selection: activeSection, reduceMotion: reduceMotion))
        }
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.hideExpectedSystemPorts)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: state.devCaches.count)
        .processTerminationDialog($portPendingTermination, state: state)
        .onChange(of: search) { _, query in searchSnapshot.applySearch(query) }
        .onChange(of: state.listeningPorts) { _, _ in refreshSearchSnapshot() }
        .onChange(of: state.largeLogs) { _, _ in refreshSearchSnapshot() }
        .onChange(of: state.devCaches) { _, _ in refreshSearchSnapshot() }
        .onChange(of: state.hideExpectedSystemPorts) { _, _ in refreshSearchSnapshot() }
        .onChange(of: state.language) { _, _ in refreshSearchSnapshot() }
        .background {
            if isActive && portPendingTermination == nil {
                Button(state.t("common.filter")) { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command).hidden()
            }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                searchFocused = false
                portPendingTermination = nil
            }
        }
        .onChange(of: state.focusedPortID) { _, id in
            if let id, hasQuery, !searchSnapshot.ports.contains(where: { $0.id == id }) {
                search = ""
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

    private func sectionPicker(showCounts: Bool) -> some View {
        let ports = state.t("ports.segment.ports")
        let logs = state.t("ports.segment.logs")
        let portCount = "\(ports) (\(searchSnapshot.ports.count))"
        let logCount = "\(logs) (\(searchSnapshot.logs.count))"
        return Picker(state.t("tab.ports"), selection: Binding(
            get: { state.activePortsSection },
            set: { state.selectedPortsSection = $0 }
        )) {
            Text(verbatim: showCounts ? portCount : ports)
                .monospacedDigit()
                .accessibilityLabel(portCount)
                .tag(AppState.PortsSubSection.ports)
            Text(verbatim: showCounts ? logCount : logs)
                .monospacedDigit()
                .accessibilityLabel(logCount)
                .tag(AppState.PortsSubSection.logs)
            if state.prefs.showCacheScannerInPorts {
                Text(state.t("ports.segment.caches"))
                    .tag(AppState.PortsSubSection.caches)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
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
        HStack(spacing: SaumSpace.md) {
            if incomplete {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(contrast == .increased ? Color.primary : SaumPalette.warning)
                    .accessibilityHidden(true)
            }
            Text(state.t(incomplete ? "audit.incomplete" : "audit.pending"))
                .font(.callout)
                .foregroundStyle(incomplete ? Color.primary : Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if incomplete {
                Spacer(minLength: 0)
                Button { state.refreshCurrentPage() } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.t("header.refresh.help"))
                .help(state.t("header.refresh.help"))
            }
        }
        .padding(.horizontal, SaumSpace.sm)
    }

    private var portsSection: some View {
        let ports = searchSnapshot.ports
        let currentUser = NSUserName()
        let suppression = portSuppression(for: ports)
        let lastPortID = ports.last?.id

        return SurfaceCard(padding: SaumSpace.list) {
            VStack(alignment: .leading, spacing: SaumSpace.md) {
                HStack {
                    Text(state.t("ports.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer(minLength: SaumSpace.xs)
                    Toggle(
                        state.t("ports.hide_system"),
                        isOn: $state.hideExpectedSystemPorts
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout)
                    .fixedSize()
                }
                .padding(.horizontal, SaumSpace.sm)
                .padding(.top, SaumSpace.xs)

                if state.lastPortsAuditAt == nil || state.portsAuditIncomplete {
                    auditBanner(incomplete: state.portsAuditIncomplete)
                }
                if ports.isEmpty, state.lastPortsAuditAt != nil, !state.portsAuditIncomplete {
                    ContentUnavailableView(
                        state.t(hasQuery ? "common.no_results" : "ports.empty"),
                        systemImage: hasQuery ? "magnifyingglass" : "network.slash"
                    )
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(.vertical, 4)
                } else if !ports.isEmpty {
                    LazyVStack(spacing: SaumSpace.xxs) {
                        ForEach(ports) { port in
                            portRow(
                                port,
                                currentUser: currentUser,
                                suppression: suppression
                            )
                            if port.id != lastPortID {
                                Divider().padding(.horizontal, SaumSpace.sm)
                            }
                        }
                    }
                }
            }
        }
    }

    private struct PortSuppression {
        var trusted = Set<String>()
        var snoozed: [String: String] = [:]
    }

    private func portSuppression(for ports: [ListeningPort]) -> PortSuppression {
        var result = PortSuppression()
        var checked = Set<String>()
        let now = Date()
        for port in ports where port.needsNetworkWarning {
            let portKey = AnomalyEngine.portMuteKey(command: port.muteIdentifier, port: port.port)
            let appKey = AnomalyEngine.portAppMuteKey(command: port.muteIdentifier)
            for key in [portKey, appKey] where checked.insert(key).inserted {
                if state.isMuteKeyPermanentlyMuted(key) {
                    result.trusted.insert(key)
                    continue
                }
                switch state.activeSnoozeStatus(for: key, now: now) {
                case .timed(let remaining):
                    result.snoozed[key] = state.f("alerts.snoozed_remaining_fmt", SaumFormat.duration(remaining, language: state.language))
                case .untilReboot: result.snoozed[key] = state.t("alerts.snoozed_until_reboot")
                case .untilPluggedIn: result.snoozed[key] = state.t("alerts.snoozed_until_ac")
                case nil: break
                }
            }
        }
        return result
    }

    private func portRow(
        _ port: ListeningPort,
        currentUser: String,
        suppression: PortSuppression
    ) -> some View {
        let displayName = port.displayName(language: state.language)
        let portKey = AnomalyEngine.portMuteKey(command: port.muteIdentifier, port: port.port)
        let appKey = AnomalyEngine.portAppMuteKey(command: port.muteIdentifier)
        let trusted = port.needsNetworkWarning && (suppression.trusted.contains(portKey) || suppression.trusted.contains(appKey))
        let snooze = port.needsNetworkWarning ? (suppression.snoozed[portKey] ?? suppression.snoozed[appKey]) : nil
        let status = trusted ? state.t("ports.badge.trusted") : (port.isExpectedSystemService ? state.t("ports.badge.system") : nil)
        let binding = port.bindingScope.localizedLabel(language: state.language)
        let isFocused = state.focusedPortID == port.id
        let endpoint = SaumFormat.endpoint(address: port.address, port: port.port)

        let hasName = port.hasReliableName && !port.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let identity = hasName ? displayName + ", " + state.f("processes.pid_label_fmt", SaumFormat.pid(port.pid)) : displayName
        let details: [String?] = [endpoint, port.protocolVersion, binding, status, snooze]
        let detail = details.compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: SaumSpace.sm) {
            Button {
                state.focusedPortID = nil
                state.inspectProcessTree(pid: port.pid)
            } label: {
                HStack(spacing: SaumSpace.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(displayName)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if hasName {
                                Text(verbatim: "(\(SaumFormat.pid(port.pid)))")
                                    .readableSecondaryNumericText()
                                    .fixedSize()
                            }
                        }
                        Text(verbatim: "\(endpoint) · \(port.protocolVersion)")
                            .readableSecondaryNumericText()
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if port.needsNetworkWarning && !trusted && snooze == nil {
                        StatusBadge(text: binding, color: contrast == .increased ? .primary : SaumPalette.warning)
                    } else {
                        VStack(alignment: .trailing, spacing: SaumSpace.xxs) {
                            Text(binding)
                            if let status {
                                Text(status)
                            } else if snooze != nil {
                                Image(systemName: "bell.slash")
                            }
                        }
                        .readableSecondaryText(font: .caption.weight(.medium))
                        .fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(identity)
            .accessibilityValue(detail)
            .accessibilityHint(state.t("ports.inspect_process"))
            .accessibilityAddTraits(isFocused ? .isSelected : [])
            .help("\(state.t("ports.inspect_process"))\n\(displayName)\n\(detail)")

            Menu {
                portActionItems(
                    port: port,
                    displayName: displayName,
                    endpoint: endpoint,
                    currentUser: currentUser,
                    suppression: suppression
                )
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
            .accessibilityValue("\(displayName), \(endpoint)")
            .help(state.t("footer.more"))
        }
        .padding(.vertical, 5)
        .padding(.horizontal, SaumSpace.sm)
        .background(
            isFocused
                ? RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.accentColor.opacity(0.12))
                : nil
        )
        .overlay(
            isFocused
                ? RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                    .strokeBorder(contrast == .increased ? Color.primary : Color.accentColor.opacity(0.62), lineWidth: SaumStroke.regular)
                    .allowsHitTesting(false)
                : nil
        )
        .interactiveRow(cornerRadius: SaumRadius.row)
        .contextMenu {
            portActionItems(
                port: port,
                displayName: displayName,
                endpoint: endpoint,
                currentUser: currentUser,
                suppression: suppression
            )
        }
    }

    @ViewBuilder
    private func portActionItems(
        port: ListeningPort,
        displayName: String,
        endpoint: String,
        currentUser: String,
        suppression: PortSuppression
    ) -> some View {
        Button(state.t("ports.copy_tooltip")) {
            SystemActions.copyToClipboard(endpoint)
            state.setActionFeedback(state.f("ports.copied_fmt", endpoint), isError: false)
        }
        Button(state.t("ports.inspect_process")) {
            state.focusedPortID = nil
            state.inspectProcessTree(pid: port.pid)
        }
        if port.needsNetworkWarning {
            let portKey = AnomalyEngine.portMuteKey(command: port.muteIdentifier, port: port.port)
            let appKey = AnomalyEngine.portAppMuteKey(command: port.muteIdentifier)
            let isTrustedPort = suppression.trusted.contains(portKey)
            let isTrustedApp = suppression.trusted.contains(appKey)
            Divider()
            if let snooze = suppression.snoozed[portKey] {
                Button(state.t("alerts.restore") + " · " + snooze) { state.unmuteAnomalyKey(portKey) }
            }
            if let snooze = suppression.snoozed[appKey] {
                Button(state.t("alerts.restore") + " · " + displayName + " · " + snooze) { state.unmuteAnomalyKey(appKey) }
            }
            Button(state.t(isTrustedPort ? "ports.untrust_tooltip" : "ports.trust_tooltip")) {
                if isTrustedPort {
                    state.unmuteAnomalyKey(portKey)
                } else {
                    state.muteAnomalyKey(portKey, displayName: "\(displayName) (:\(port.port))")
                }
            }
            Button(state.t(isTrustedApp ? "ports.untrust_app_tooltip" : "ports.trust_app_tooltip")) {
                if isTrustedApp {
                    state.unmuteAnomalyKey(appKey)
                } else {
                    state.muteAnomalyKey(appKey, displayName: displayName)
                }
            }
        }
        if !port.isExpectedSystemService && port.user == currentUser && port.pid > 1 && port.pid != getpid() {
            Divider()
            if state.terminatingPIDs.contains(port.pid) {
                Button(state.t("processes.quitting")) {}
                    .disabled(true)
            } else if let forceTarget = state.forceKillEligibleTargetsByPID[port.pid] {
                Button(state.t("processes.force_quit"), role: .destructive) {
                    guard canRequestTermination(of: port), state.forceKillEligibleTargetsByPID[port.pid] == forceTarget else { return }
                    portPendingTermination = .forceKill(forceTarget)
                }
            } else {
                Button(state.t("ports.terminate_process_with_ellipsis"), role: .destructive) {
                    guard canRequestTermination(of: port) else { return }
                    if let target = state.prepareProcessTermination(pid: port.pid, name: displayName) {
                        portPendingTermination = .graceful(target)
                    }
                }
            }
        }
    }

    private func canRequestTermination(of port: ListeningPort) -> Bool {
        guard !state.terminatingPIDs.contains(port.pid), portPendingTermination == nil else { return false }
        guard state.listeningPorts.contains(port) else {
            state.setActionFeedback(state.t("error.process.identity_changed"), isError: true)
            return false
        }
        return true
    }

    private func fileRow(name: String, path: String, size: UInt64, reveal: String) -> some View {
        HStack(spacing: SaumSpace.md) {
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                Text(name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(path)
                    .readableSecondaryText()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .help(path)

            Text(SaumFormat.bytes(size))
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
                .monospacedDigit()
                .fixedSize()

            Button(reveal) { SystemActions.revealInFinder(path: path) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .accessibilityValue(name)
                .help(path)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, SaumSpace.sm)
        .interactiveRow(cornerRadius: SaumRadius.row)
        .contextMenu {
            Button(state.t("common.copy_path")) {
                SystemActions.copyToClipboard(path)
                state.setActionFeedback(state.f("ports.copied_fmt", name), isError: false)
            }
            Button(reveal) { SystemActions.revealInFinder(path: path) }
        }
    }

    private var logsSection: some View {
        let logs = searchSnapshot.logs
        return SurfaceCard(padding: SaumSpace.list) {
            VStack(alignment: .leading, spacing: SaumSpace.md) {
                HStack {
                    Text(state.t("logs.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    Spacer()
                    Text(verbatim: "\(logs.count)")
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .monospacedDigit()
                        .fixedSize()
                }
                .padding(.horizontal, SaumSpace.sm)
                .padding(.top, SaumSpace.xs)

                if state.lastLogsAuditAt == nil || state.logsAuditIncomplete {
                    auditBanner(incomplete: state.logsAuditIncomplete)
                }
                if logs.isEmpty, state.lastLogsAuditAt != nil, !state.logsAuditIncomplete {
                    ContentUnavailableView(
                        state.t(hasQuery ? "common.no_results" : "logs.empty"),
                        systemImage: hasQuery ? "magnifyingglass" : "doc.text.magnifyingglass"
                    )
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(.vertical, 4)
                } else if !logs.isEmpty {
                    let lastLogID = logs.last?.id
                    LazyVStack(spacing: SaumSpace.xxs) {
                        ForEach(logs) { log in
                            fileRow(name: log.name, path: log.path, size: log.sizeBytes, reveal: state.t("logs.reveal"))
                            if log.id != lastLogID {
                                Divider().padding(.horizontal, SaumSpace.sm)
                            }
                        }
                    }
                }
            }
        }
    }

    private var cachesSection: some View {
        let caches = searchSnapshot.caches
        return SurfaceCard(padding: SaumSpace.list) {
            VStack(alignment: .leading, spacing: SaumSpace.md) {
                if state.hasScannedCaches || state.isScanningCaches {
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
                        .fixedSize()
                    }
                    .padding(.horizontal, SaumSpace.sm)
                    .padding(.top, SaumSpace.xs)
                }

                if !state.hasScannedCaches || (state.isScanningCaches && caches.isEmpty) {
                    ContentUnavailableView {
                        Label(state.t(state.isScanningCaches ? "caches.scanning" : "caches.title"), systemImage: "internaldrive")
                    } description: {
                        Text(state.t("caches.hint"))
                    } actions: {
                        if state.isScanningCaches {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                        } else {
                            Button(state.t("caches.scan")) {
                                state.scanDevCachesNow()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 240)
                    .padding(.vertical, 4)
                } else if caches.isEmpty {
                    ContentUnavailableView(
                        state.t(hasQuery ? "common.no_results" : "caches.empty"),
                        systemImage: hasQuery ? "magnifyingglass" : "internaldrive.fill"
                    )
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(.vertical, 4)
                        .transition(reduceMotion ? .opacity : .appleReveal)
                } else {
                    let lastCacheID = caches.last?.id
                    LazyVStack(spacing: SaumSpace.xxs) {
                        ForEach(caches) { item in
                            fileRow(name: item.name, path: item.path, size: item.sizeBytes, reveal: state.t("caches.reveal"))
                            if item.id != lastCacheID {
                                Divider().padding(.horizontal, SaumSpace.sm)
                            }
                        }
                    }
                    .transition(reduceMotion ? .opacity : .appleReveal)
                }
            }
        }
    }
}
