import AppKit
import Foundation
import Observation
import ServiceManagement
import SysPulseCore

@MainActor
@Observable
public final class AppState {
    public enum Tab: String, CaseIterable, Identifiable {
        case overview
        case processes
        case startup
        case ports
        case fans

        public var id: String { rawValue }
    }

    public enum ProcessSortMode: String, CaseIterable, Identifiable {
        case cpu
        case ram

        public var id: String { rawValue }
    }

    public enum ProcessViewMode: String, CaseIterable, Identifiable {
        case tree
        case flat

        public var id: String { rawValue }
    }

    public enum MenuBarDisplayMode: String, CaseIterable, Identifiable {
        case compactVitals
        case minimalDot

        public var id: String { rawValue }
    }

    private static let languageDefaultsKey = "SysPulse.language"

    public var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.languageDefaultsKey)
            recomputeAnomalies()
        }
    }

    public var vitals: SystemVitals?
    public var topProcesses: [ProcessEntry] = []
    public var processTreeRoots: [ProcessNode] = []
    public var ancestorChainByPID: [Int32: [ProcessEntry]] = [:]
    public var startupItems: [StartupItem] = []
    public var listeningPorts: [ListeningPort] = []
    public var largeLogs: [LargeLogEntry] = []
    public var fans: [FanInfo] = []
    public var anomalies: [Anomaly] = []
    public var healthLevel: HealthLevel = .healthy

    public var isPopoverOpen = false
    public var lastUpdated: Date?
    public var lastAuditAt: Date?
    public var selectedTab: Tab = .overview
    public var processSortMode: ProcessSortMode = .cpu {
        didSet { rebuildProcessTree() }
    }
    public var processViewMode: ProcessViewMode = .tree
    public var processSearchQuery = ""
    public var focusedProcessPID: Int32?

    public var showOnlyStartupIssues = false
    public var hideExpectedSystemPorts = true
    public var showSettings = false
    public var menuBarDisplayMode: MenuBarDisplayMode = .compactVitals

    public var isSMCHelperInstalled = false
    public var isManagingHelper = false
    public var fanActionMessage: String?
    public var fanActionIsError = false
    public var isApplyingFan = false

    public var actionFeedback: String?
    public var actionFeedbackIsError = false

    public var runawayThresholdSeconds: TimeInterval = 180 {
        didSet { recomputeAnomalies() }
    }
    public var launchAtLogin = false
    public var showQuitFanGuard = false

    private let vitalsSampler = VitalsSampler()
    private let processMonitor = ProcessMonitor(cpuThresholdPercent: 85.0)
    private let smcClient = SMCClient()

    private var vitalsTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?
    private var auditTask: Task<Void, Never>?
    private var backgroundUserProcesses: [ProcessEntry] = []

    public init() {
        if let saved = UserDefaults.standard.string(forKey: Self.languageDefaultsKey),
           let parsed = AppLanguage(rawValue: saved) {
            self.language = parsed
        } else {
            self.language = .system
        }
        self.launchAtLogin = Self.readLaunchAtLoginStatus()
        self.isSMCHelperInstalled = SystemActions.isSMCHelperInstalled()
        startLoops()
    }

    // MARK: - Localization Helpers

    public func t(_ key: String) -> String {
        L10n.string(key, language: language)
    }

    public func f(_ key: String, _ args: CVarArg...) -> String {
        let template = L10n.string(key, language: language)
        return String(format: template, locale: Locale(identifier: "en_US_POSIX"), arguments: args)
    }

    // MARK: - Computed Properties

    public var hasManualFans: Bool {
        fans.contains { $0.mode == .manual }
    }

    public var startupWarningCount: Int {
        startupItems.filter { $0.issue.hasProblem }.count
    }

    public var portsLogsWarningCount: Int {
        let exposed = listeningPorts.filter { $0.isExposedToNetwork && !$0.isExpectedSystemService }.count
        let bloated = largeLogs.filter { $0.sizeBytes >= 100 * 1024 * 1024 }.count
        return exposed + bloated
    }

    public var filteredStartupItems: [StartupItem] {
        showOnlyStartupIssues ? startupItems.filter { $0.issue.hasProblem } : startupItems
    }

    public var filteredListeningPorts: [ListeningPort] {
        hideExpectedSystemPorts ? listeningPorts.filter { !$0.isExpectedSystemService } : listeningPorts
    }

    public var filteredProcessTreeRoots: [ProcessNode] {
        let query = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return processTreeRoots }
        return processTreeRoots.compactMap { filterNode($0, query: query) }
    }

    public var sortedFlatProcesses: [ProcessEntry] {
        let query = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = query.isEmpty ? topProcesses : topProcesses.filter { matchesQuery($0, query: query) }
        return base.sorted { lhs, rhs in
            if processSortMode == .cpu {
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.rssBytes > rhs.rssBytes
            } else {
                if lhs.rssBytes != rhs.rssBytes { return lhs.rssBytes > rhs.rssBytes }
                return lhs.cpuPercent > rhs.cpuPercent
            }
        }
    }

    // MARK: - Lifecycle & Navigation

    public func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        if open {
            isSMCHelperInstalled = SystemActions.isSMCHelperInstalled()
            Task {
                await refreshVitalsOnce()
                await refreshProcessesOnce(forceFull: true)
                let stale = lastAuditAt.map { Date().timeIntervalSince($0) > 15 } ?? true
                if stale {
                    await refreshAuditsOnce()
                }
            }
        } else {
            showSettings = false
            showQuitFanGuard = false
        }
    }

    public func refreshAllNow() {
        isSMCHelperInstalled = SystemActions.isSMCHelperInstalled()
        Task {
            await refreshVitalsOnce()
            await refreshProcessesOnce(forceFull: true)
            await refreshAuditsOnce()
        }
    }

    public func routeToAnomaly(_ anomaly: Anomaly) {
        switch anomaly.category {
        case .cpu:
            selectedTab = .processes
            processSortMode = .cpu
        case .memory, .disk:
            selectedTab = .overview
        case .startup:
            selectedTab = .startup
            showOnlyStartupIssues = true
        case .network, .logs:
            selectedTab = .ports
        case .fans:
            selectedTab = .fans
        }
    }

    public func inspectProcessTree(pid: Int32) {
        focusedProcessPID = pid
        processViewMode = .tree
        selectedTab = .processes
    }

    // MARK: - Actions

    public func terminateProcess(_ process: ProcessEntry) {
        let result = SystemActions.terminateUserProcess(pid: process.pid, uid: process.uid, language: language)
        switch result {
        case .success:
            setActionFeedback(f("feedback.sigterm_fmt", process.name, process.pid), isError: false)
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                await refreshProcessesOnce(forceFull: true)
            }
        case .failure(let error):
            setActionFeedback(error.localizedDescription, isError: true)
        }
    }

    public func toggleStartupItem(_ item: StartupItem) {
        let targetEnabled = item.isDisabled
        Task {
            let result = await SystemActions.setUserLaunchAgentEnabled(item: item, enabled: targetEnabled, language: language)
            switch result {
            case .success:
                let key = targetEnabled ? "feedback.enabled_fmt" : "feedback.disabled_fmt"
                setActionFeedback(f(key, item.label), isError: false)
                await refreshAuditsOnce()
            case .failure(let error):
                setActionFeedback(error.localizedDescription, isError: true)
            }
        }
    }

    public func applyFanRequest(_ request: FanControlRequest) {
        guard !isApplyingFan else { return }
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanControl(request: request, language: language)
            self.isApplyingFan = false
            switch result {
            case .success:
                switch request {
                case .restoreAuto:
                    self.fanActionMessage = self.t("fans.msg.restored")
                case .setTargetRPM(_, let rpm):
                    self.fanActionMessage = self.f("fans.msg.applied_rpm_fmt", Int(rpm.rounded()))
                }
                self.fanActionIsError = false
                self.refreshFansOnly()
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
        }
    }

    public func applyFanTargets(_ targets: [(fanIndex: Int, rpm: Double)]) {
        guard !isApplyingFan else { return }
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanBatch(targets, language: language)
            self.isApplyingFan = false
            switch result {
            case .success:
                let summary = targets.map { "#\($0.fanIndex)=\(Int($0.rpm.rounded()))" }.joined(separator: ", ")
                self.fanActionMessage = self.f("fans.msg.applied_batch_fmt", summary)
                self.fanActionIsError = false
                self.refreshFansOnly()
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
        }
    }

    public func installSMCHelper() {
        guard !isManagingHelper else { return }
        isManagingHelper = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.installSMCHelper(language: language)
            self.isManagingHelper = false
            self.isSMCHelperInstalled = SystemActions.isSMCHelperInstalled()
            switch result {
            case .success:
                self.fanActionMessage = self.t("fans.msg.helper_installed")
                self.fanActionIsError = false
                await self.refreshAuditsOnce()
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
        }
    }

    public func uninstallSMCHelper() {
        guard !isManagingHelper else { return }
        isManagingHelper = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.uninstallSMCHelper(language: language)
            self.isManagingHelper = false
            self.isSMCHelperInstalled = SystemActions.isSMCHelperInstalled()
            switch result {
            case .success:
                self.fanActionMessage = self.t("fans.msg.helper_uninstalled")
                self.fanActionIsError = false
                await self.refreshAuditsOnce()
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
        }
    }

    public func copyDiagnosticReport() {
        let report = SystemActions.buildDiagnosticReport(
            vitals: vitals,
            healthLevel: healthLevel,
            anomalies: anomalies,
            topProcesses: topProcesses,
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            fans: fans,
            language: language
        )
        SystemActions.copyToClipboard(report)
        setActionFeedback(t("feedback.report_copied"), isError: false)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            launchAtLogin = false
            setActionFeedback(t("feedback.login_only_app"), isError: true)
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = Self.readLaunchAtLoginStatus()
        } catch {
            launchAtLogin = Self.readLaunchAtLoginStatus()
            setActionFeedback(f("feedback.login_failed_fmt", error.localizedDescription), isError: true)
        }
    }

    public func requestQuit() {
        if hasManualFans {
            showQuitFanGuard = true
        } else {
            NSApp.terminate(nil)
        }
    }

    public func restoreAutoAndQuit() {
        guard !isApplyingFan else { return }
        isApplyingFan = true
        Task {
            let res = await SystemActions.applyFanControl(request: .restoreAuto(fanIndex: nil), language: language)
            self.isApplyingFan = false
            switch res {
            case .success:
                NSApp.terminate(nil)
            case .failure(let err):
                self.showQuitFanGuard = false
                self.selectedTab = .fans
                self.fanActionMessage = err.localizedDescription
                self.fanActionIsError = true
            }
        }
    }

    public func quitKeepingFans() {
        NSApp.terminate(nil)
    }

    // MARK: - Private Polling & Tree Builders

    private func startLoops() {
        vitalsTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.vitalsSampler.sample()
            try? await Task.sleep(for: .milliseconds(250))

            while !Task.isCancelled {
                await self.refreshVitalsOnce()
                let interval: Duration = self.isPopoverOpen ? .seconds(2) : .seconds(3)
                try? await Task.sleep(for: interval)
            }
        }

        processTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.refreshProcessesOnce(forceFull: self.isPopoverOpen)
                let interval: Duration = self.isPopoverOpen ? .seconds(2) : .seconds(15)
                try? await Task.sleep(for: interval)
            }
        }

        auditTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.refreshAuditsOnce()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func refreshVitalsOnce() async {
        let sampled = await vitalsSampler.sample()
        self.vitals = sampled
        refreshFansOnly()
        self.lastUpdated = Date()
        recomputeAnomalies()
    }

    private func refreshFansOnly() {
        if let readFans = try? smcClient.readFans() {
            self.fans = readFans
        }
    }

    private func refreshProcessesOnce(forceFull: Bool) async {
        if forceFull || isPopoverOpen {
            let full = await processMonitor.sampleFullProcesses()
            self.topProcesses = full
            self.backgroundUserProcesses = full
            rebuildProcessTree()
        } else {
            let light = await processMonitor.sampleLightweightUserProcesses()
            self.backgroundUserProcesses = light
        }
        recomputeAnomalies()
    }

    private func rebuildProcessTree() {
        let result = ProcessTreeBuilder.buildTree(
            from: topProcesses,
            sortByCPU: processSortMode == .cpu
        )
        self.processTreeRoots = result.roots
        self.ancestorChainByPID = result.ancestorChainByPID
    }

    private func refreshAuditsOnce() async {
        async let startupTask = LaunchdAuditor.audit()
        async let portsTask = NetworkLogAuditor.auditListeningPorts()
        let logs = NetworkLogAuditor.scanUserLargeLogs(minSizeBytes: 50 * 1024 * 1024)

        self.startupItems = await startupTask
        self.listeningPorts = await portsTask
        self.largeLogs = logs
        self.lastAuditAt = Date()
        recomputeAnomalies()
    }

    private func recomputeAnomalies() {
        let procsForEval = isPopoverOpen ? topProcesses : backgroundUserProcesses
        let evaluation = AnomalyEngine.evaluate(
            vitals: vitals,
            processes: procsForEval,
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            runawayThresholdSeconds: runawayThresholdSeconds,
            language: language
        )
        self.healthLevel = evaluation.level
        self.anomalies = evaluation.anomalies
    }

    private func filterNode(_ node: ProcessNode, query: String) -> ProcessNode? {
        let filteredChildren = node.children.compactMap { filterNode($0, query: query) }
        if matchesQuery(node.entry, query: query) || !filteredChildren.isEmpty {
            return ProcessNode(
                entry: node.entry,
                children: filteredChildren,
                totalCPUPercent: node.totalCPUPercent,
                totalRSSBytes: node.totalRSSBytes,
                totalProcessCount: node.totalProcessCount,
                ancestorNames: node.ancestorNames
            )
        }
        return nil
    }

    private func matchesQuery(_ entry: ProcessEntry, query: String) -> Bool {
        if entry.name.localizedCaseInsensitiveContains(query) { return true }
        if let app = entry.appGroupName, app.localizedCaseInsensitiveContains(query) { return true }
        if let ctx = entry.contextDetail, ctx.localizedCaseInsensitiveContains(query) { return true }
        if entry.commandLine.localizedCaseInsensitiveContains(query) { return true }
        if String(entry.pid).contains(query) { return true }
        return false
    }

    private func setActionFeedback(_ message: String, isError: Bool) {
        actionFeedback = message
        actionFeedbackIsError = isError
    }

    private static func readLaunchAtLoginStatus() -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        return SMAppService.mainApp.status == .enabled
    }
}
