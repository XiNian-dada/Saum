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
        case battery
        case fans
        case startup
        case ports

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

    private static let languageDefaultsKey = "SysPulse.language"

    public var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.languageDefaultsKey)
            recomputeAnomalies()
        }
    }

    public var prefs: UserPreferences {
        didSet {
            prefs.save()
            ensureSelectedTabVisible()
            recomputeHighEnergyApps()
            recomputeAnomalies()
        }
    }

    public var vitals: SystemVitals?
    public var battery: BatteryTelemetry?
    public var cpuHistory: [Double] = []
    public var memoryHistory: [Double] = []

    public var topProcesses: [ProcessEntry] = []
    public var processTreeRoots: [ProcessNode] = []
    public var highEnergyApps: [HighEnergyAppItem] = []
    public var ancestorChainByPID: [Int32: [ProcessEntry]] = [:]
    public var startupItems: [StartupItem] = []
    public var listeningPorts: [ListeningPort] = []
    public var largeLogs: [LargeLogEntry] = []
    public var devCaches: [CacheEntry] = []
    public var isScanningCaches = false
    public var hasScannedCaches = false
    public var fans: [FanInfo] = []
    public var anomalies: [Anomaly] = []
    public var healthLevel: HealthLevel = .healthy

    public var isPopoverOpen = false
    public var lastUpdated: Date?
    public var lastAuditAt: Date?
    public var selectedTab: Tab = .overview {
        didSet {
            guard isPopoverOpen, selectedTab != oldValue else { return }
            let target = selectedTab
            if target == .processes || target == .battery || target == .overview {
                let stale = lastFullProcessSampleAt.map { Date().timeIntervalSince($0) > 6.0 } ?? true
                if stale {
                    Task { [weak self] in
                        // Let the 0.14s tab transition complete before spawning /bin/ps.
                        try? await Task.sleep(for: .milliseconds(260))
                        guard let self, self.isPopoverOpen else { return }
                        let stillStale = self.lastFullProcessSampleAt.map { Date().timeIntervalSince($0) > 5.5 } ?? true
                        if stillStale {
                            await self.refreshProcessesOnce(forceFull: true)
                        }
                    }
                }
            } else if target == .fans || target == .battery {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(160))
                    guard let self, self.isPopoverOpen, self.selectedTab == target else { return }
                    await self.refreshVitalsOnce()
                }
            } else if (target == .startup || target == .ports) && lastAuditAt == nil {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(220))
                    await self?.refreshAuditsOnce()
                }
            }
        }
    }
    public var processSortMode: ProcessSortMode = .cpu {
        didSet { rebuildProcessTree() }
    }
    public var processViewMode: ProcessViewMode = .tree
    public var processSearchQuery = ""
    public var focusedProcessPID: Int32?

    public var showOnlyStartupIssues = false
    public var hideExpectedSystemPorts = true
    public var showSettings = false

    public var isSMCHelperInstalled = false
    public var helperVersion: String?
    public var hasCheckedHelperVersion = false
    public var isManagingHelper = false
    public var fanActionMessage: String?
    public var fanActionIsError = false
    public var isApplyingFan = false

    public var isTopUpActive = false
    public var isDischargeActive = false {
        didSet { updateActiveBatteryOverrideFlag() }
    }
    public private(set) var hasManualFans = false
    public private(set) var hasActiveBatteryOverride = false
    public var isAlDenteRunning = false
    public var batteryActionMessage: String?
    public var batteryActionIsError = false
    public var isApplyingBattery = false

    public var actionFeedback: String?
    public var actionFeedbackIsError = false

    public var launchAtLogin = false
    public var showQuitFanGuard = false

    private let vitalsSampler = VitalsSampler()
    private let processMonitor = ProcessMonitor(cpuThresholdPercent: 85.0)
    private let smcClient = SMCClient()

    @ObservationIgnored private var vitalsTask: Task<Void, Never>?
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var auditTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundUserProcesses: [ProcessEntry] = []
    @ObservationIgnored private var internalCPUHistory: [Double] = []
    @ObservationIgnored private var internalMemoryHistory: [Double] = []
    @ObservationIgnored private var latestSampledVitals: SystemVitals?
    @ObservationIgnored private var latestSampledBattery: BatteryTelemetry?
    @ObservationIgnored private var latestSampledFans: [FanInfo] = []
    @ObservationIgnored private var batteryPresence: BatteryPresence = .unknown
    @ObservationIgnored private var lastVitalsSampleAt: Date?
    @ObservationIgnored private var lastHardwareSMCSampleAt: Date?
    @ObservationIgnored private var lastFullProcessSampleAt: Date?
    @ObservationIgnored private var lastHelperCheckAt: Date?
    @ObservationIgnored private var isSamplingVitals = false
    @ObservationIgnored private var isSamplingProcesses = false
    @ObservationIgnored private var isSamplingAudits = false
    @ObservationIgnored private var isCheckingHelper = false
    @ObservationIgnored private var lastBatteryEnforceAt: Date?
    @ObservationIgnored private var lastFanCurveCheckAt: Date?
    @ObservationIgnored private var lastCurveAppliedPercent: Double?

    private struct RunningAppsSnapshot {
        let regularPIDs: Set<Int32>
        let regularBundleNames: Set<String>
        let localizedByPID: [Int32: String]
        let isAlDenteRunning: Bool
    }
    @ObservationIgnored private var cachedRunningApps: RunningAppsSnapshot?
    @ObservationIgnored private var workspaceLaunchObserver: NSObjectProtocol?
    @ObservationIgnored private var workspaceTermObserver: NSObjectProtocol?

    public init() {
        if let saved = UserDefaults.standard.string(forKey: Self.languageDefaultsKey),
           let parsed = AppLanguage(rawValue: saved) {
            self.language = parsed
        } else {
            self.language = .system
        }
        self.prefs = UserPreferences.load()
        self.launchAtLogin = Self.readLaunchAtLoginStatus()
        self.isSMCHelperInstalled = SystemActions.isSMCHelperInstalled()
        if self.isSMCHelperInstalled {
            refreshHelperStatusAsync()
        }
        let wsNC = NSWorkspace.shared.notificationCenter
        workspaceLaunchObserver = wsNC.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cachedRunningApps = nil }
        }
        workspaceTermObserver = wsNC.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cachedRunningApps = nil }
        }
        startLoops()
    }

    // MARK: - Localization Helpers

    public func t(_ key: String) -> String {
        L10n.string(key, language: language)
    }

    public func f(_ key: String, _ args: CVarArg...) -> String {
        let template = L10n.string(key, language: language)
        return String(format: template, locale: L10n.posixLocale, arguments: args)
    }

    // MARK: - Computed Properties

    public var visibleTabs: [Tab] {
        var list: [Tab] = [.overview]
        if prefs.showProcessesTab { list.append(.processes) }
        if prefs.showBatteryTab { list.append(.battery) }
        if prefs.showFansTab { list.append(.fans) }
        if prefs.showStartupTab { list.append(.startup) }
        if prefs.showPortsTab { list.append(.ports) }
        return list
    }

    public var helperNeedsUpgrade: Bool {
        hasCheckedHelperVersion && isSMCHelperInstalled && helperVersion != "PONG v2"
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
            // Flush latest buffered vitals, battery, fans & sparklines accumulated while popover was closed.
            if let latestSampledVitals, self.vitals != latestSampledVitals {
                self.vitals = latestSampledVitals
            }
            if self.battery != latestSampledBattery {
                self.battery = latestSampledBattery
            }
            if !latestSampledFans.isEmpty && self.fans != latestSampledFans {
                self.fans = latestSampledFans
            }
            if self.cpuHistory != internalCPUHistory {
                self.cpuHistory = internalCPUHistory
            }
            if self.memoryHistory != internalMemoryHistory {
                self.memoryHistory = internalMemoryHistory
            }
            if let lastVitalsSampleAt, self.lastUpdated != lastVitalsSampleAt {
                self.lastUpdated = lastVitalsSampleAt
            }

            rescheduleProcessLoop()

            let now = Date()
            let helperStale = lastHelperCheckAt.map { now.timeIntervalSince($0) > 60 } ?? true
            if helperStale {
                refreshHelperStatusAsync()
            }

            let vitalsStale = (lastVitalsSampleAt.map { now.timeIntervalSince($0) > 2.0 } ?? true)
                || (lastHardwareSMCSampleAt.map { now.timeIntervalSince($0) > 3.0 } ?? true)
            if vitalsStale {
                Task { [weak self] in
                    // Allow the 0.20s popover open animation to finish uncontended before sampling SMC/vitals.
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let self, self.isPopoverOpen else { return }
                    await self.refreshVitalsOnce()
                }
            }
        } else {
            rescheduleProcessLoop()
            showSettings = false
            showQuitFanGuard = false
        }
    }

    public func refreshAllNow() {
        refreshHelperStatusAsync()
        Task {
            async let vitalsWork: Void = refreshVitalsOnce()
            async let processesWork: Void = refreshProcessesOnce(forceFull: true)
            async let auditsWork: Void = refreshAuditsOnce()
            _ = await (vitalsWork, processesWork, auditsWork)
        }
    }

    func refreshAllNowForBench() async {
        await refreshProcessesOnce(forceFull: true)
    }

    func releaseClosedUICaches() {
        guard !isPopoverOpen else { return }
        topProcesses.removeAll(keepingCapacity: false)
        processTreeRoots.removeAll(keepingCapacity: false)
        ancestorChainByPID.removeAll(keepingCapacity: false)
        ProcessIconCache.shared.clearCache()
    }

    public func routeToAnomaly(_ anomaly: Anomaly) {
        switch anomaly.category {
        case .cpu:
            if prefs.showProcessesTab {
                selectedTab = .processes
                processSortMode = .cpu
            }
        case .memory, .disk:
            selectedTab = .overview
        case .startup:
            if prefs.showStartupTab {
                selectedTab = .startup
                showOnlyStartupIssues = true
            }
        case .network, .logs:
            if prefs.showPortsTab {
                selectedTab = .ports
            }
        case .fans:
            if prefs.showFansTab {
                selectedTab = .fans
            }
        case .battery:
            if prefs.showBatteryTab {
                selectedTab = .battery
            }
        }
    }

    public func inspectProcessTree(pid: Int32) {
        prefs.showProcessesTab = true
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
                    self.lastCurveAppliedPercent = nil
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

    // MARK: - Battery Control Actions

    public func setChargeLimitEnabled(_ enabled: Bool) {
        if enabled && !isSMCHelperInstalled {
            prefs.chargeLimitEnabled = false
            batteryActionMessage = t("battery.msg.limit_requires_helper")
            batteryActionIsError = true
            return
        }
        prefs.chargeLimitEnabled = enabled
        lastBatteryEnforceAt = nil
        if !enabled && !isTopUpActive && !isDischargeActive {
            Task {
                _ = await SystemActions.applyBatteryChargeAllowed(true, allowInteractiveFallback: isSMCHelperInstalled, language: language)
                await self.refreshBatteryOnlyAsync()
            }
        } else {
            Task { await enforceBatteryPolicyIfNeeded(force: true) }
        }
    }

    public func toggleTopUp() {
        guard !isApplyingBattery else { return }
        let nextTopUp = !isTopUpActive
        isTopUpActive = nextTopUp
        if nextTopUp {
            isDischargeActive = false
        }
        isApplyingBattery = true
        batteryActionMessage = nil

        Task {
            if nextTopUp {
                _ = await SystemActions.applyBatteryDischarge(false, allowInteractiveFallback: true, language: language)
                let res = await SystemActions.applyBatteryChargeAllowed(true, allowInteractiveFallback: true, language: language)
                self.isApplyingBattery = false
                switch res {
                case .success:
                    self.batteryActionMessage = self.t("battery.msg.topup_started")
                    self.batteryActionIsError = false
                case .failure(let err):
                    self.isTopUpActive = false
                    self.batteryActionMessage = err.localizedDescription
                    self.batteryActionIsError = true
                }
            } else {
                self.isApplyingBattery = false
                await enforceBatteryPolicyIfNeeded(force: true)
            }
            await self.refreshBatteryOnlyAsync()
        }
    }

    public func toggleDischargeMode() {
        guard !isApplyingBattery else { return }
        let nextDischarge = !isDischargeActive
        isApplyingBattery = true
        batteryActionMessage = nil

        Task {
            let res = await SystemActions.applyBatteryDischarge(nextDischarge, allowInteractiveFallback: true, language: language)
            self.isApplyingBattery = false
            switch res {
            case .success:
                self.isDischargeActive = nextDischarge
                if nextDischarge { self.isTopUpActive = false }
                self.batteryActionMessage = self.t(nextDischarge ? "battery.msg.discharge_on" : "battery.msg.discharge_off")
                self.batteryActionIsError = false
            case .failure(let err):
                self.batteryActionMessage = err.localizedDescription
                self.batteryActionIsError = true
            }
            await self.refreshBatteryOnlyAsync()
        }
    }

    // MARK: - Helper & Cache & Notifications

    public func installSMCHelper() {
        guard !isManagingHelper else { return }
        isManagingHelper = true
        fanActionMessage = nil
        batteryActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.installSMCHelper(language: language)
            self.isManagingHelper = false
            self.refreshHelperStatus()
            switch result {
            case .success:
                self.fanActionMessage = self.t("fans.msg.helper_installed")
                self.fanActionIsError = false
                self.batteryActionMessage = self.t("fans.msg.helper_installed")
                self.batteryActionIsError = false
                await self.refreshAuditsOnce()
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
                self.batteryActionMessage = error.localizedDescription
                self.batteryActionIsError = true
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
            self.refreshHelperStatus()
            switch result {
            case .success:
                self.prefs.chargeLimitEnabled = false
                self.prefs.fanAutoCurveEnabled = false
                self.fanActionMessage = self.t("fans.msg.helper_uninstalled")
                self.fanActionIsError = false
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
            await self.refreshAuditsOnce()
        }
    }

    public func scanDevCachesNow() {
        guard !isScanningCaches else { return }
        isScanningCaches = true
        Task {
            let entries = await Task.detached(priority: .utility) {
                NetworkLogAuditor.scanDevCaches(minSizeBytes: 50 * 1024 * 1024)
            }.value
            self.devCaches = entries
            self.hasScannedCaches = true
            self.isScanningCaches = false
        }
    }

    public func setNotificationsEnabled(_ enabled: Bool) {
        prefs.notificationsEnabled = enabled
        if enabled {
            NotificationManager.shared.requestAuthorizationIfNeeded()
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
            battery: battery,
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
        if hasManualFans || hasActiveBatteryOverride {
            showQuitFanGuard = true
        } else {
            NSApp.terminate(nil)
        }
    }

    public func restoreSafeOverridesAndQuit() {
        guard !isApplyingFan && !isApplyingBattery else { return }
        isApplyingFan = true
        isApplyingBattery = true
        Task {
            if hasManualFans {
                let res = await SystemActions.applyFanControl(request: .restoreAuto(fanIndex: nil), language: language)
                if case .failure(let err) = res {
                    self.isApplyingFan = false
                    self.isApplyingBattery = false
                    self.showQuitFanGuard = false
                    self.selectedTab = .fans
                    self.fanActionMessage = err.localizedDescription
                    self.fanActionIsError = true
                    return
                }
            }
            if hasActiveBatteryOverride {
                _ = await SystemActions.applyBatteryDischarge(false, allowInteractiveFallback: true, language: language)
                _ = await SystemActions.applyBatteryChargeAllowed(true, allowInteractiveFallback: true, language: language)
            }
            NSApp.terminate(nil)
        }
    }

    public func quitKeepingOverrides() {
        NSApp.terminate(nil)
    }

    // MARK: - Private Polling & Enforcement

    private func startLoops() {
        vitalsTask = Task { [weak self] in
            guard let self else { return }
            // Zero-SMC CPU tick baseline warmup.
            _ = await self.vitalsSampler.sample(includeThermalPower: false, lightweightClosedMode: true)
            try? await Task.sleep(for: .milliseconds(250))

            while !Task.isCancelled {
                await self.refreshVitalsOnce()
                let interval: Duration = self.isPopoverOpen ? .milliseconds(2500) : .seconds(4)
                try? await Task.sleep(for: interval)
            }
        }

        rescheduleProcessLoop()

        auditTask = Task { [weak self] in
            // Stagger initial audit 1.5s after launch so startup never stacks vitals + processes + audits simultaneously.
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self else { return }
            while !Task.isCancelled {
                await self.refreshAuditsOnce()
                try? await Task.sleep(for: .seconds(180))
            }
        }
    }

    private func rescheduleProcessLoop() {
        processTask?.cancel()
        processTask = Task { [weak self] in
            guard let self else { return }
            if self.isPopoverOpen {
                // Always let the 0.20s popover entrance animation settle, and respect a 5s freshness cooldown
                // (unless the UI process list was reclaimed while idle-closed).
                if !self.processTreeRoots.isEmpty, let last = self.lastFullProcessSampleAt {
                    let age = Date().timeIntervalSince(last)
                    let waitMs = age < 5.0 ? max(360, Int((5.0 - age) * 1000)) : 360
                    try? await Task.sleep(for: .milliseconds(waitMs))
                } else {
                    try? await Task.sleep(for: .milliseconds(220))
                }
                while !Task.isCancelled && self.isPopoverOpen {
                    let tabNeedsProcesses = (self.selectedTab == .processes || self.selectedTab == .overview || self.selectedTab == .battery)
                    if tabNeedsProcesses {
                        await self.refreshProcessesOnce(forceFull: true)
                    }
                    let interval: Duration = (self.selectedTab == .processes) ? .seconds(4) : .seconds(6)
                    try? await Task.sleep(for: interval)
                }
            } else {
                // Background closed state: lightweight zero-fork `proc_pid_rusage` check (~0.3ms = 0.004% CPU)
                // every 8s so runaway CPU tracking and Mach-timebase rusage baselines stay fresh on open.
                while !Task.isCancelled && !self.isPopoverOpen {
                    try? await Task.sleep(for: .seconds(8))
                    guard !Task.isCancelled && !self.isPopoverOpen else { break }
                    await self.refreshProcessesOnce(forceFull: false)
                }
            }
        }
    }

    private func refreshBatteryOnlyAsync() async {
        guard batteryPresence != .absent else { return }
        let smc = self.smcClient
        let readBat = await Task.detached(priority: .userInitiated) {
            let selective = smc.readSelectiveSnapshot(options: [.batteryTempAndPower, .batteryControl])
            return BatteryMonitor.readTelemetry(
                smcClient: smc,
                preloadedThermalPower: selective.thermalPower,
                preloadedControlState: selective.batteryControl
            )
        }.value
        applySampledBattery(readBat, forcePublish: isPopoverOpen)
    }

    private var hardwareConsumerTab: HardwareConsumerTab {
        switch selectedTab {
        case .overview: return .overview
        case .processes: return .processes
        case .battery: return .battery
        case .fans: return .fans
        case .startup: return .startup
        case .ports: return .ports
        }
    }

    private func refreshVitalsOnce() async {
        guard !isSamplingVitals else { return }
        isSamplingVitals = true
        defer { isSamplingVitals = false }

        let plan = HardwareProbePlanner.plan(
            isPopoverOpen: isPopoverOpen,
            showSettings: showSettings,
            selectedTab: hardwareConsumerTab,
            prefs: prefs,
            batteryPresence: batteryPresence,
            isTopUpActive: isTopUpActive,
            isDischargeActive: isDischargeActive,
            hasManualFans: hasManualFans,
            hasActiveBatteryOverride: hasActiveBatteryOverride
        )

        let sampled: SystemVitals
        let now = Date()
        let closedLightweight = !isPopoverOpen

        if plan.requiresAnyHardwareProbe {
            let smc = self.smcClient
            let smcOptions = plan.smcOptions
            let shouldReadBattery = plan.readSmartBattery
            let hw = await Task.detached(priority: closedLightweight ? .utility : .userInitiated) {
                let selective = smc.readSelectiveSnapshot(options: smcOptions)
                let bat: BatteryTelemetry?
                if shouldReadBattery {
                    bat = BatteryMonitor.readTelemetry(
                        smcClient: smc,
                        preloadedThermalPower: selective.thermalPower,
                        preloadedControlState: selective.batteryControl
                    )
                } else {
                    bat = nil
                }
                return (selective, bat)
            }.value

            // Preserve last known thermal/power metrics for unrequested domains while updating freshly sampled ones.
            let mergedThermal = SMCThermalPowerSnapshot(
                socPeakTempC: smcOptions.contains(.socTemp) ? hw.0.thermalPower.socPeakTempC : latestSampledVitals?.socPeakTempC,
                batteryTempC: smcOptions.contains(.batteryTempAndPower) ? hw.0.thermalPower.batteryTempC : latestSampledBattery?.batteryTempC,
                systemPowerW: (smcOptions.contains(.systemPower) || smcOptions.contains(.batteryTempAndPower))
                    ? hw.0.thermalPower.systemPowerW
                    : latestSampledVitals?.systemPowerW,
                adapterPowerW: smcOptions.contains(.batteryTempAndPower) ? hw.0.thermalPower.adapterPowerW : latestSampledBattery?.adapterPowerW,
                batteryPowerW: smcOptions.contains(.batteryTempAndPower) ? hw.0.thermalPower.batteryPowerW : latestSampledBattery?.batteryPowerW
            )

            sampled = await vitalsSampler.sample(
                preloadedThermalPower: mergedThermal,
                includeThermalPower: true,
                lightweightClosedMode: closedLightweight
            )
            lastHardwareSMCSampleAt = now

            if shouldReadBattery {
                applySampledBattery(hw.1, forcePublish: isPopoverOpen)
            }
            if let readFans = hw.0.fans {
                applySampledFans(readFans, forcePublish: isPopoverOpen)
            }
        } else {
            // Closed popover with CPU/RAM-only menu bar and no active battery/fan automation:
            // pure Mach CPU/RAM sampling (< 0.15 ms), zero AppleSMC / AppleSmartBattery / getifaddrs calls.
            sampled = await vitalsSampler.sample(
                preloadedThermalPower: nil,
                includeThermalPower: false,
                lightweightClosedMode: true
            )
        }

        lastVitalsSampleAt = now
        latestSampledVitals = sampled
        if isPopoverOpen || shouldPublishClosedVitals(from: self.vitals, to: sampled) {
            self.vitals = sampled
        }

        internalCPUHistory.append(sampled.cpuTotalPercent)
        if internalCPUHistory.count > 30 { internalCPUHistory.removeFirst(internalCPUHistory.count - 30) }
        internalMemoryHistory.append(sampled.memoryUsedPercent)
        if internalMemoryHistory.count > 30 { internalMemoryHistory.removeFirst(internalMemoryHistory.count - 30) }

        // Only push UI-only observed fields (`lastUpdated`, sparklines) while popover is visible
        // so the 12s warm-mounted popover never runs hidden layout passes when closed.
        if isPopoverOpen {
            self.lastUpdated = now
            self.cpuHistory = internalCPUHistory
            self.memoryHistory = internalMemoryHistory
        }

        if plan.readSmartBattery {
            await enforceBatteryPolicyIfNeeded(force: false, telemetry: latestSampledBattery)
        }
        if plan.smcOptions.contains(.socTemp) && plan.smcOptions.contains(.fans) {
            await enforceFanCurveIfNeeded(sampledTempC: sampled.socPeakTempC, currentFans: latestSampledFans, at: now)
        }
        recomputeAnomalies()
    }

    private func applySampledBattery(_ sampled: BatteryTelemetry?, forcePublish: Bool) {
        if let sampled {
            batteryPresence = .present
            latestSampledBattery = sampled
        } else {
            batteryPresence = .absent
            latestSampledBattery = nil
        }
        updateActiveBatteryOverrideFlag()
        if forcePublish || shouldPublishClosedBattery(from: self.battery, to: sampled) {
            if self.battery != sampled {
                self.battery = sampled
            }
        }
    }

    private func applySampledFans(_ sampled: [FanInfo], forcePublish: Bool) {
        latestSampledFans = sampled
        let manual = sampled.contains { $0.mode == .manual }
        if self.hasManualFans != manual {
            self.hasManualFans = manual
        }
        if forcePublish || shouldPublishClosedFans(from: self.fans, to: sampled) {
            if self.fans != sampled {
                self.fans = sampled
            }
        }
    }

    private func updateActiveBatteryOverrideFlag() {
        let active = isDischargeActive || (latestSampledBattery?.isAdapterInhibitedSMC == true)
        if hasActiveBatteryOverride != active {
            hasActiveBatteryOverride = active
        }
    }

    private func shouldPublishClosedBattery(from prev: BatteryTelemetry?, to next: BatteryTelemetry?) -> Bool {
        guard !prefs.menuBarDotOnly && prefs.showMenuBarBattery else { return false }
        guard let prev, let next else { return prev != next }
        return prev.chargePercent != next.chargePercent
            || prev.isCharging != next.isCharging
            || prev.isExternalConnected != next.isExternalConnected
            || prev.isChargingInhibitedSMC != next.isChargingInhibitedSMC
            || prev.isAdapterInhibitedSMC != next.isAdapterInhibitedSMC
    }

    private func shouldPublishClosedFans(from prev: [FanInfo], to next: [FanInfo]) -> Bool {
        guard !prefs.menuBarDotOnly && prefs.showMenuBarFanRPM else { return false }
        guard let p0 = prev.first, let n0 = next.first else { return prev.isEmpty != next.isEmpty }
        return Int(p0.actualRPM.rounded()) != Int(n0.actualRPM.rounded()) || p0.mode != n0.mode
    }

    private func enforceBatteryPolicyIfNeeded(force: Bool, telemetry: BatteryTelemetry? = nil) async {
        guard isSMCHelperInstalled else { return }
        let bat = telemetry ?? latestSampledBattery ?? battery
        guard prefs.chargeLimitEnabled || isTopUpActive || isDischargeActive || (bat?.isAdapterInhibitedSMC == true) else { return }
        guard let bat else { return }

        let now = Date()
        if !force, let last = lastBatteryEnforceAt, now.timeIntervalSince(last) < 10 {
            return
        }
        lastBatteryEnforceAt = now

        let action = BatteryChargeController.decide(
            telemetry: bat,
            limitEnabled: prefs.chargeLimitEnabled,
            limitPercent: prefs.chargeLimitPercent,
            hysteresis: prefs.chargeHysteresisPercent,
            isTopUpActive: isTopUpActive,
            isDischargeActive: isDischargeActive
        )

        switch action {
        case .none:
            break
        case .allowCharging:
            _ = await SystemActions.applyBatteryChargeAllowed(true, allowInteractiveFallback: false, language: language)
            await refreshBatteryOnlyAsync()
        case .pauseCharging:
            _ = await SystemActions.applyBatteryChargeAllowed(false, allowInteractiveFallback: false, language: language)
            await refreshBatteryOnlyAsync()
        case .enableDischarge:
            _ = await SystemActions.applyBatteryDischarge(true, allowInteractiveFallback: false, language: language)
            await refreshBatteryOnlyAsync()
        case .disableDischarge(let allow):
            _ = await SystemActions.applyBatteryDischarge(false, allowInteractiveFallback: false, language: language)
            _ = await SystemActions.applyBatteryChargeAllowed(allow, allowInteractiveFallback: false, language: language)
            await refreshBatteryOnlyAsync()
        case .completeTopUp:
            isTopUpActive = false
            if prefs.chargeLimitEnabled {
                _ = await SystemActions.applyBatteryChargeAllowed(false, allowInteractiveFallback: false, language: language)
            }
            await refreshBatteryOnlyAsync()
        case .completeDischarge(let allow):
            isDischargeActive = false
            _ = await SystemActions.applyBatteryDischarge(false, allowInteractiveFallback: false, language: language)
            _ = await SystemActions.applyBatteryChargeAllowed(allow, allowInteractiveFallback: false, language: language)
            await refreshBatteryOnlyAsync()
        }
    }

    private func enforceFanCurveIfNeeded(
        sampledTempC: Double? = nil,
        currentFans: [FanInfo]? = nil,
        at now: Date = Date()
    ) async {
        // Always consume the freshest raw sampled temperature & fans rather than debounced closed-UI `vitals`.
        let resolvedTempC = sampledTempC ?? latestSampledVitals?.socPeakTempC ?? vitals?.socPeakTempC
        let resolvedFans = currentFans ?? (latestSampledFans.isEmpty ? fans : latestSampledFans)
        guard prefs.fanAutoCurveEnabled,
              isSMCHelperInstalled,
              let tempC = resolvedTempC,
              let refFan = resolvedFans.first else {
            return
        }

        if let last = lastFanCurveCheckAt, now.timeIntervalSince(last) < 6 {
            return
        }
        lastFanCurveCheckAt = now

        let decision = FanCurveController.evaluate(
            tempC: tempC,
            startTempC: prefs.fanCurveStartTempC,
            highTempC: prefs.fanCurveHighTempC,
            highPercent: prefs.fanCurveHighPercent,
            isCurrentlyManual: hasManualFans,
            lastAppliedPercent: lastCurveAppliedPercent
        )

        let smc = self.smcClient
        switch decision {
        case .keepCurrent:
            break
        case .restoreAuto:
            _ = await SystemActions.applyFanControl(request: .restoreAuto(fanIndex: nil), language: language)
            lastCurveAppliedPercent = nil
            if let readFans = await Task.detached(priority: .userInitiated, operation: { try? smc.readFans() }).value {
                self.applySampledFans(readFans, forcePublish: self.isPopoverOpen)
            }
        case .setPercent(let pct):
            let clampedPct = min(100, max(0, pct)) / 100.0
            let rpm = SMCClient.clampRPM(
                refFan.minRPM + (refFan.maxRPM - refFan.minRPM) * clampedPct,
                min: refFan.minRPM,
                max: refFan.maxRPM
            )
            _ = await SystemActions.applyFanControl(request: .setTargetRPM(fanIndex: nil, rpm: rpm), language: language)
            lastCurveAppliedPercent = pct
            if let readFans = await Task.detached(priority: .userInitiated, operation: { try? smc.readFans() }).value {
                self.applySampledFans(readFans, forcePublish: self.isPopoverOpen)
            }
        }
    }

    private func refreshFansOnly() {
        let smc = self.smcClient
        Task { [weak self] in
            let readFans = await Task.detached(priority: .userInitiated) {
                try? smc.readFans()
            }.value
            if let self, let readFans {
                self.applySampledFans(readFans, forcePublish: self.isPopoverOpen)
            }
        }
    }

    private func refreshHelperStatusAsync() {
        guard !isCheckingHelper else { return }
        isCheckingHelper = true
        lastHelperCheckAt = Date()
        Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                let installed = SystemActions.isSMCHelperInstalled()
                let version = installed ? SystemActions.checkHelperVersion() : nil
                return (installed, version)
            }.value
            guard let self else { return }
            self.isCheckingHelper = false
            if self.isSMCHelperInstalled != status.0 {
                self.isSMCHelperInstalled = status.0
            }
            if self.helperVersion != status.1 {
                self.helperVersion = status.1
            }
            if !self.hasCheckedHelperVersion {
                self.hasCheckedHelperVersion = true
            }
        }
    }

    private func refreshHelperStatus() {
        refreshHelperStatusAsync()
    }

    private func refreshProcessesOnce(forceFull: Bool) async {
        guard !isSamplingProcesses else { return }
        isSamplingProcesses = true
        defer { isSamplingProcesses = false }

        if forceFull {
            let outcome = await processMonitor.sampleFullProcessesOutcome()
            switch outcome {
            case .complete(let full):
                let sortByCPU = (processSortMode == .cpu)
                let treeResult = await Task.detached(priority: .userInitiated) {
                    ProcessTreeBuilder.buildTree(from: full, sortByCPU: sortByCPU)
                }.value
                self.topProcesses = full
                self.backgroundUserProcesses = full
                self.processTreeRoots = treeResult.roots
                self.ancestorChainByPID = treeResult.ancestorChainByPID
                self.lastFullProcessSampleAt = Date()
                recomputeHighEnergyApps()
            case .degradedLightweight(let light):
                // Preserve the previous full process tree & timestamp when `/bin/ps` fails or times out.
                self.backgroundUserProcesses = light
            }
        } else {
            let light = await processMonitor.sampleLightweightUserProcesses()
            self.backgroundUserProcesses = light
        }
        recomputeAnomalies()
    }

    private func rebuildProcessTree() {
        let entries = topProcesses
        let sortByCPU = (processSortMode == .cpu)
        Task { [weak self] in
            let treeResult = await Task.detached(priority: .userInitiated) {
                ProcessTreeBuilder.buildTree(from: entries, sortByCPU: sortByCPU)
            }.value
            guard let self, (self.processSortMode == .cpu) == sortByCPU else { return }
            self.processTreeRoots = treeResult.roots
            self.ancestorChainByPID = treeResult.ancestorChainByPID
            self.recomputeHighEnergyApps()
        }
    }

    private func shouldPublishClosedVitals(from prev: SystemVitals?, to next: SystemVitals) -> Bool {
        guard let prev else { return true }
        if prefs.menuBarDotOnly { return false }
        if prefs.showMenuBarCPU && Int(prev.cpuTotalPercent.rounded()) != Int(next.cpuTotalPercent.rounded()) {
            return true
        }
        if prefs.showMenuBarMemory {
            if Int(prev.memoryUsedPercent.rounded()) != Int(next.memoryUsedPercent.rounded()) {
                return true
            }
            if prev.memoryPressure != next.memoryPressure {
                return true
            }
        }
        if prefs.showMenuBarPowerWatts {
            let p0 = prev.systemPowerW.map { Int($0.rounded()) }
            let p1 = next.systemPowerW.map { Int($0.rounded()) }
            if p0 != p1 { return true }
        }
        if prefs.showMenuBarTemp {
            let t0 = prev.socPeakTempC.map { Int($0.rounded()) }
            let t1 = next.socPeakTempC.map { Int($0.rounded()) }
            if t0 != t1 { return true }
        }
        return false
    }

    private func recomputeHighEnergyApps() {
        let snap: RunningAppsSnapshot
        if let cached = cachedRunningApps {
            snap = cached
        } else {
            let running = NSWorkspace.shared.runningApplications
            var regularPIDs = Set<Int32>()
            var regularBundleNames = Set<String>()
            var localizedByPID: [Int32: String] = [:]
            var foundAlDente = false

            for app in running {
                let pid = app.processIdentifier
                if let bid = app.bundleIdentifier, bid.localizedCaseInsensitiveContains("aldente") {
                    foundAlDente = true
                }
                if let name = app.localizedName, !name.isEmpty {
                    localizedByPID[pid] = name
                    if !foundAlDente && name.localizedCaseInsensitiveContains("aldente") {
                        foundAlDente = true
                    }
                }
                if app.activationPolicy == .regular {
                    regularPIDs.insert(pid)
                    if let bundleFile = app.bundleURL?.deletingPathExtension().lastPathComponent, !bundleFile.isEmpty {
                        regularBundleNames.insert(bundleFile)
                    }
                    if let name = app.localizedName, !name.isEmpty {
                        regularBundleNames.insert(name)
                    }
                }
            }
            let built = RunningAppsSnapshot(
                regularPIDs: regularPIDs,
                regularBundleNames: regularBundleNames,
                localizedByPID: localizedByPID,
                isAlDenteRunning: foundAlDente
            )
            cachedRunningApps = built
            snap = built
        }

        if self.isAlDenteRunning != snap.isAlDenteRunning {
            self.isAlDenteRunning = snap.isAlDenteRunning
        }

        let evaluated = HighEnergyAppEvaluator.evaluate(
            roots: processTreeRoots,
            regularAppPIDs: snap.regularPIDs,
            regularAppBundleNames: snap.regularBundleNames,
            localizedNameByPID: snap.localizedByPID,
            threshold: prefs.highEnergyThreshold.impactThreshold,
            includeSystemServices: prefs.includeSystemInHighEnergy,
            limit: 5
        )
        if self.highEnergyApps != evaluated {
            self.highEnergyApps = evaluated
        }
    }

    private func refreshAuditsOnce() async {
        guard !isSamplingAudits else { return }
        isSamplingAudits = true
        defer { isSamplingAudits = false }

        async let startupTask = LaunchdAuditor.audit()
        async let portsTask = NetworkLogAuditor.auditListeningPorts()
        async let logsTask = Task.detached(priority: .utility) {
            NetworkLogAuditor.scanUserLargeLogs(minSizeBytes: 50 * 1024 * 1024)
        }.value

        let newStartup = await startupTask
        let newPorts = await portsTask
        let newLogs = await logsTask
        if self.startupItems != newStartup {
            self.startupItems = newStartup
        }
        if self.listeningPorts != newPorts {
            self.listeningPorts = newPorts
        }
        if self.largeLogs != newLogs {
            self.largeLogs = newLogs
        }
        self.lastAuditAt = Date()
        recomputeAnomalies()
    }

    private func recomputeAnomalies() {
        let procsForEval = backgroundUserProcesses.isEmpty ? topProcesses : backgroundUserProcesses
        let evaluation = AnomalyEngine.evaluate(
            vitals: latestSampledVitals ?? vitals,
            processes: procsForEval,
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            runawayThresholdSeconds: prefs.runawayThresholdSeconds,
            highDiskWriteAlertMBPerSec: prefs.highDiskWriteAlertMBPerSec,
            language: language
        )
        if self.healthLevel != evaluation.level {
            self.healthLevel = evaluation.level
        }
        if self.anomalies != evaluation.anomalies {
            self.anomalies = evaluation.anomalies
        }

        if prefs.notificationsEnabled {
            NotificationManager.shared.notifyIfNeeded(anomalies: evaluation.anomalies)
        }
    }

    private func ensureSelectedTabVisible() {
        if !visibleTabs.contains(selectedTab) {
            selectedTab = .overview
        }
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
