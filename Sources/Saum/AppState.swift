import AppKit
import Foundation
import Observation
import os
import ServiceManagement
import SaumCore

public enum AppUpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(Date)
    case available(AppUpdateCandidate)
    case failed(String)

    func isAvailable(forTag tag: String) -> Bool {
        guard case .available(let candidate) = self else { return false }
        return candidate.tagName == tag
    }
}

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

    private static let languageDefaultsKey = "Saum.language"

    public var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            if !suppressPreferencesPersistence {
                UserDefaults.standard.set(language.rawValue, forKey: Self.languageDefaultsKey)
            }
            recomputeAuditAnomalies()
            recomputeTelemetryAnomalies()
            commitGuard.noteDisplayInputChanged()
            scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }

    public var prefs: UserPreferences {
        didSet {
            guard prefs != oldValue else { return }
            schedulePreferencesSave()
            if prefs.menuBarOverflowIdleSeconds != oldValue.menuBarOverflowIdleSeconds { onOverflowIdleDelayChanged?() }

            let tabsChanged = prefs.showProcessesTab != oldValue.showProcessesTab
                || prefs.showBatteryTab != oldValue.showBatteryTab
                || prefs.showFansTab != oldValue.showFansTab
                || prefs.showStartupTab != oldValue.showStartupTab
                || prefs.showPortsTab != oldValue.showPortsTab
            if tabsChanged {
                ensureSelectedTabVisible()
            }

            if prefs.highEnergyThreshold != oldValue.highEnergyThreshold
                || prefs.includeSystemInHighEnergy != oldValue.includeSystemInHighEnergy {
                recomputeHighEnergyApps()
            }

            if prefs.runawayThresholdSeconds != oldValue.runawayThresholdSeconds
                || prefs.highDiskWriteAlertMBPerSec != oldValue.highDiskWriteAlertMBPerSec {
                recomputeTelemetryAnomalies()
            }
            if prefs.mutedAnomalyKeys != oldValue.mutedAnomalyKeys
                || prefs.snoozedAnomalyUntil != oldValue.snoozedAnomalyUntil
                || prefs.snoozedAnomalyUntilReboot != oldValue.snoozedAnomalyUntilReboot
                || prefs.snoozedAnomalyUntilAC != oldValue.snoozedAnomalyUntilAC {
                publishMergedAnomalies()
            }
            if prefs.runawayThresholdSeconds != oldValue.runawayThresholdSeconds {
                commitGuard.noteDisplayInputChanged()
                scheduleProcessDisplayDerivation(debounceMs: 0)
            }
        }
    }

    public var vitals: SystemVitals?
    public var battery: BatteryTelemetry?
    public var cpuHistory: [Double] = []
    public var memoryHistory: [Double] = []

    public var topProcesses: [ProcessEntry] = []
    public var processTreeRoots: [ProcessNode] = []
    public private(set) var derivedProcessDisplay: DerivedProcessDisplay = .empty
    public var highEnergyApps: [HighEnergyAppItem] = []
    public var ancestorChainByPID: [Int32: [ProcessEntry]] = [:]
    public var startupItems: [StartupItem] = []
    public var listeningPorts: [ListeningPort] = []
    public var largeLogs: [LargeLogEntry] = []
    public var devCaches: [CacheEntry] = []
    public var isScanningCaches = false
    public var hasScannedCaches = false
    public var cacheScanProgress: String?
    public var fans: [FanInfo] = [] {
        didSet {
            let manual = fans.contains { $0.mode == .manual }
            if hasManualFans != manual {
                hasManualFans = manual
            }
        }
    }
    public var anomalies: [Anomaly] = []
    public private(set) var suppressedAnomalies: [Anomaly] = []
    public var healthLevel: HealthLevel = .healthy
    public private(set) var criticalAnomalyCount = 0
    public private(set) var warningAnomalyCount = 0
    public private(set) var startupWarningCount = 0
    public private(set) var portsLogsWarningCount = 0
    public private(set) var processesAlertLevel: HealthLevel?
    public private(set) var startupAlertLevel: HealthLevel?
    public private(set) var portsLogsAlertLevel: HealthLevel?

    public var isPopoverOpen = false
    public var lastUpdated: Date?
    public var lastAuditAt: Date?
    public private(set) var lastStartupAuditAt: Date?
    public private(set) var lastPortsAuditAt: Date?
    public private(set) var lastLogsAuditAt: Date?
    public private(set) var lastCacheAuditAt: Date?
    public private(set) var startupAuditIncomplete = false
    public private(set) var portsAuditIncomplete = false
    public private(set) var logsAuditIncomplete = false
    public var selectedTab: Tab = .overview {
        didSet {
            guard isPopoverOpen, selectedTab != oldValue else { return }
            let target = selectedTab
            if hasActiveFullProcessConsumer {
                scheduleFullProcessRefreshIfStale(delayMs: target == .battery ? 80 : 180)
            }
            triggerForegroundVitalsRefreshIfNeeded(delayMs: 80)
            if (target == .startup && lastStartupAuditAt == nil) || (target == .ports && (lastPortsAuditAt == nil || lastLogsAuditAt == nil)) {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(220))
                    await self?.refreshAuditsOnce()
                }
            }
        }
    }
    public var processSortMode: ProcessSortMode = .cpu {
        didSet {
            guard processSortMode != oldValue else { return }
            rebuildProcessTree()
        }
    }
    public var processViewMode: ProcessViewMode = .tree {
        didSet {
            guard processViewMode != oldValue else { return }
            commitGuard.noteDisplayInputChanged()
            scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }
    public var processSearchQuery = "" {
        didSet {
            guard processSearchQuery != oldValue else { return }
            commitGuard.noteDisplayInputChanged()
            let isCleared = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            scheduleProcessDisplayDerivation(debounceMs: isCleared ? 0 : 60)
        }
    }
    public var focusedProcessPID: Int32?
    public var recentlyLocatedProcessPID: Int32?
    @ObservationIgnored private var processSpotlightTask: Task<Void, Never>?
    @ObservationIgnored public private(set) var expandedProcessPIDs: Set<Int32> = []
    @ObservationIgnored public private(set) var inspectedProcessPID: Int32?

    public enum PortsSubSection: String, Sendable {
        case ports
        case logs
        case caches
    }

    public var showOnlyStartupIssues = false
    public var focusedStartupItemID: String?
    public var focusedPortID: String?
    public var selectedPortsSection: PortsSubSection = .ports
    public var hideExpectedSystemPorts = true
    enum SettingsSection { case general, monitoring, menuBar, appearance, notch }
    var selectedSettingsSection: SettingsSection = .general {
        didSet {
            guard selectedSettingsSection != oldValue else { return }
            onSettingsSectionChanged?(selectedSettingsSection)
        }
    }
    public var showSettings = false {
        didSet {
            guard showSettings != oldValue else { return }
            onSettingsVisibilityChanged?(showSettings)
            guard isPopoverOpen, !showSettings else { return }
            if hasActiveFullProcessConsumer {
                scheduleFullProcessRefreshIfStale(delayMs: 80)
            }
            triggerForegroundVitalsRefreshIfNeeded(delayMs: 80)
        }
    }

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
    public private(set) var isRequestingNotificationAuthorization = false
    public private(set) var notificationAuthorizationMessage: String?
    public private(set) var launchAtLoginMessage: String?

    public var launchAtLogin = false
    public var showQuitFanGuard = false

    // Software Updates (GitHub Releases — Stable / Beta)
    public let installedReleaseInfo = InstalledReleaseInfo.fromBundle()
    public var updateCheckState: AppUpdateCheckState = .idle
    @ObservationIgnored private var updateCheckTask: Task<Void, Never>?
    @ObservationIgnored private var autoUpdateStartupTask: Task<Void, Never>?

    public var hasAvailableUnignoredUpdate: Bool {
        guard case .available(let candidate) = updateCheckState else { return false }
        return candidate.tagName != prefs.skippedUpdateTag
    }

    public var availableUnignoredUpdate: AppUpdateCandidate? {
        guard case .available(let candidate) = updateCheckState,
              candidate.tagName != prefs.skippedUpdateTag else {
            return nil
        }
        return candidate
    }

    // Menu Bar Shelf & Overflow live state
    public var isYieldingMenuBarSpace = false
    public var hideBarrierPlacedSafely = false
    public var hasScreenRecordingPermission = false
    public var hasAccessibilityPermission = false
    public var detectedRightSafeZonePt: Double?

    // Minimalist Notch Island live state
    public var isAtollRunning = false
    public var hasHardwareNotchScreen = true
    public var calendarAccessStatus: CalendarAccessStatus = .notDetermined
    public var weatherLocationAccessStatus: WeatherLocationAccessStatus = .notDetermined
    public var weatherDetectedCityName: String?
    public var hasDetailedFocusAccess = false
    public var hasNotchNotificationDBAccess = false
    public var hasNotchNotificationAXSubscription = false

    @ObservationIgnored public var onToggleYieldSpace: (() -> Void)?
    @ObservationIgnored var onOverflowIdleDelayChanged: (() -> Void)?
    @ObservationIgnored public var onPreviewOverflowBar: (() -> Void)?
    @ObservationIgnored public var onRefreshOverflowPermissions: (() -> Void)?
    @ObservationIgnored public var onRequestScreenRecordingPermission: (() -> Void)?
    @ObservationIgnored public var onRequestAccessibilityPermission: (() -> Void)?
    @ObservationIgnored public var onAutoFitRightZone: (() -> Void)?
    @ObservationIgnored public var onRealignCleanMenuBar: (() -> Void)?
    @ObservationIgnored var onSettingsVisibilityChanged: ((Bool) -> Void)?
    @ObservationIgnored var onSettingsSectionChanged: ((SettingsSection) -> Void)?
    @ObservationIgnored var onPreviewNotchEffect: ((NotchPreviewEffect) -> Void)?
    @ObservationIgnored public var onNotchAlertNotification: ((Anomaly) -> Void)?
    @ObservationIgnored public var onProcessExitCompleted: ((ProcessExitNotice) -> Void)?
    @ObservationIgnored public var onKeepAwakeStateChanged: ((KeepAwakeState?) -> Void)?
    @ObservationIgnored public var onKeepAwakeReleased: ((KeepAwakeReleaseNotice) -> Void)?
    @ObservationIgnored public var onRequestCalendarAccess: (() -> Void)?
    @ObservationIgnored public var onRequestWeatherLocationAccess: (() -> Void)?
    @ObservationIgnored public var onRefreshWeatherGreetingNow: (() -> Void)?
    @ObservationIgnored public var onSearchWeatherCities: ((String) async -> [SavedWeatherCity])?
    @ObservationIgnored var onMusicSamplingTick: (() -> Void)?
    @ObservationIgnored public var onRefreshNotchStatus: (() -> Void)?
    @ObservationIgnored public var onShowOnboarding: (() -> Void)?
    @ObservationIgnored private var lastNotchAlertAt: [String: Date] = [:]

    private let vitalsSampler = VitalsSampler()
    private let processMonitor = ProcessMonitor(cpuThresholdPercent: 85.0)
    private let smcClient = SMCClient()

    @ObservationIgnored private var vitalsTask: Task<Void, Never>?
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var auditTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightFullProcessTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightFullProcessRequestID: UInt64 = 0
    @ObservationIgnored private var inFlightTreeRebuildTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightProcessDeriveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTabRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var pendingVitalsRefreshTask: Task<Void, Never>?
    public private(set) var terminatingPIDs: Set<Int32> = []
    public private(set) var forceKillEligibleTargetsByPID: [Int32: SystemActions.ProcessTerminationTarget] = [:]
    @ObservationIgnored private var terminationMonitorTasks: [Int32: Task<Void, Never>] = [:]
    @ObservationIgnored let processExitWatcher = ProcessExitWatcher()
    public private(set) var watchedExitProcessesByPID: [Int32: WatchedProcessInfo] = [:]
    public private(set) var keepAwakeState: KeepAwakeState?
    @ObservationIgnored var keepAwakeAssertionsEnabled = true
    @ObservationIgnored private let keepAwakeAssertionManager = KeepAwakeAssertionManager()
    @ObservationIgnored private var keepAwakeExpiryTask: Task<Void, Never>?
    @ObservationIgnored private var keepAwakeProcessWatchToken: UUID?
    @ObservationIgnored public var suppressPreferencesPersistence = false
    @ObservationIgnored var hardwareControlEnabled = true
    @ObservationIgnored private var pendingPrefsSaveTask: Task<Void, Never>?
    @ObservationIgnored private var cacheScanTask: Task<Void, Never>?
    @ObservationIgnored private var cacheScanCancelFlag: OSAllocatedUnfairLock<Bool>?
    @ObservationIgnored private var cacheScanID: UUID?
    @ObservationIgnored private var commitGuard = ProcessSnapshotCommitGuard()
    @ObservationIgnored private var backgroundUserProcesses: [ProcessEntry] = []
    @ObservationIgnored private var cachedAuditAnomalies: [Anomaly] = []
    @ObservationIgnored private var cachedTelemetryAnomalies: [Anomaly] = []
    @ObservationIgnored private var internalCPUHistory: [Double] = []
    @ObservationIgnored private var internalMemoryHistory: [Double] = []
    @ObservationIgnored private var latestSampledVitals: SystemVitals?
    @ObservationIgnored private var latestSampledBattery: BatteryTelemetry?
    @ObservationIgnored private var latestSampledFans: [FanInfo] = []
    @ObservationIgnored private var batteryPresenceTracker = BatteryPresenceTracker()
    private var batteryPresence: BatteryPresence { batteryPresenceTracker.presence }
    @ObservationIgnored private var lastVitalsSampleAt: Date?
    @ObservationIgnored private var lastHardwareSMCSampleAt: Date?
    @ObservationIgnored private var lastBatteryHardwareSampleAt: Date?
    @ObservationIgnored private var lastBatteryPowerSampleAt: Date?
    @ObservationIgnored private var lastFansHardwareSampleAt: Date?
    @ObservationIgnored private var lastFullProcessSampleAt: Date?
    @ObservationIgnored private var lastHelperCheckAt: Date?
    @ObservationIgnored private var isSamplingVitals = false
    @ObservationIgnored private var pendingVitalsRefresh = false
    @ObservationIgnored private var isSamplingProcesses = false
    @ObservationIgnored private var isSamplingAudits = false
    @ObservationIgnored private var isCheckingHelper = false
    @ObservationIgnored private var pendingHelperRecheck = false
    @ObservationIgnored private var lastBatteryEnforceAt: Date?
    @ObservationIgnored private var lastFanCurveCheckAt: Date?
    private var lastCurveAppliedPercent: Double?
    var isFanCurveDrivingFans: Bool {
        prefs.fanAutoCurveEnabled && hasManualFans && lastCurveAppliedPercent != nil
    }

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

    public var helperIsReady: Bool {
        isSMCHelperInstalled && hasCheckedHelperVersion && !SMCHelperProtocol.needsUpgrade(installedVersion: helperVersion)
    }

    public var helperNeedsUpgrade: Bool {
        isSMCHelperInstalled && hasCheckedHelperVersion && !helperIsReady
    }

    private var hasActiveFullProcessConsumer: Bool {
        guard isPopoverOpen && !showSettings else { return false }
        switch selectedTab {
        case .processes, .battery:
            return true
        case .overview:
            return prefs.showOverviewTopGroups
        case .fans, .startup, .ports:
            return false
        }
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

    public func setPopoverOpen(_ open: Bool, preservingSettings: Bool = false) {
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

            triggerForegroundVitalsRefreshIfNeeded(delayMs: 180)
        } else {
            pendingTabRefreshTask?.cancel()
            pendingTabRefreshTask = nil
            pendingVitalsRefreshTask?.cancel()
            pendingVitalsRefreshTask = nil
            inFlightFullProcessTask?.cancel()
            inFlightFullProcessTask = nil
            rescheduleProcessLoop()
            _ = preservingSettings
            showQuitFanGuard = false
        }
    }

    public func refreshAllNow() {
        batteryPresenceTracker.resetForManualRefresh()
        refreshHelperStatusAsync()
        Task {
            async let vitalsWork: Void = refreshVitalsOnce()
            async let processesWork: Void = requestFullProcessRefresh(force: true)
            async let auditsWork: Void = refreshAuditsOnce()
            _ = await (vitalsWork, processesWork, auditsWork)
        }
    }

    func refreshAllNowForBench() async {
        await requestFullProcessRefresh(force: true, bypassPopoverGuard: true)
    }

    var currentDisplayInputRevision: UInt64 {
        commitGuard.displayInputRevision
    }

    var committedDisplayInputRevision: UInt64 {
        commitGuard.committedDisplayInputRevision
    }

    func releaseClosedUICaches() {
        guard !isPopoverOpen else { return }
        pendingTabRefreshTask?.cancel()
        pendingTabRefreshTask = nil
        pendingVitalsRefreshTask?.cancel()
        pendingVitalsRefreshTask = nil
        inFlightFullProcessTask?.cancel()
        inFlightFullProcessTask = nil
        inFlightTreeRebuildTask?.cancel()
        inFlightTreeRebuildTask = nil
        inFlightProcessDeriveTask?.cancel()
        inFlightProcessDeriveTask = nil
        commitGuard.invalidateOnReclaim()
        topProcesses.removeAll(keepingCapacity: false)
        processTreeRoots.removeAll(keepingCapacity: false)
        highEnergyApps.removeAll(keepingCapacity: false)
        ancestorChainByPID.removeAll(keepingCapacity: false)
        expandedProcessPIDs.removeAll(keepingCapacity: false)
        inspectedProcessPID = nil
        processSpotlightTask?.cancel()
        processSpotlightTask = nil
        recentlyLocatedProcessPID = nil
        derivedProcessDisplay = .empty
        pruneExitedForceKillTargets()
        ProcessIconCache.shared.clearCache()
    }

    public func toggleProcessExpanded(pid: Int32) {
        if expandedProcessPIDs.contains(pid) {
            expandedProcessPIDs.remove(pid)
        } else {
            expandedProcessPIDs.insert(pid)
        }
        commitGuard.noteDisplayInputChanged()
        deriveProcessDisplaySynchronouslyIfFast()
    }

    public func toggleProcessInspected(pid: Int32) {
        inspectedProcessPID = (inspectedProcessPID == pid) ? nil : pid
        commitGuard.noteDisplayInputChanged()
        deriveProcessDisplaySynchronouslyIfFast()
    }

    public func consumeFocusedProcessPID() {
        guard let focused = focusedProcessPID else { return }
        if let chain = ancestorChainByPID[focused] {
            for ancestor in chain {
                expandedProcessPIDs.insert(ancestor.pid)
            }
        }
        expandedProcessPIDs.insert(focused)
        inspectedProcessPID = focused
        focusedProcessPID = nil
        processSearchQuery = "pid:\(focused)"
        recentlyLocatedProcessPID = focused
        processSpotlightTask?.cancel()
        processSpotlightTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self, self.recentlyLocatedProcessPID == focused else { return }
            self.recentlyLocatedProcessPID = nil
            self.processSpotlightTask = nil
        }
        commitGuard.noteDisplayInputChanged()
        deriveProcessDisplaySynchronouslyIfFast()
    }

    public func flushPendingPreferencesSave() {
        guard !suppressPreferencesPersistence else {
            pendingPrefsSaveTask?.cancel()
            pendingPrefsSaveTask = nil
            return
        }
        if pendingPrefsSaveTask != nil {
            pendingPrefsSaveTask?.cancel()
            pendingPrefsSaveTask = nil
            prefs.save()
        }
    }

    private func schedulePreferencesSave() {
        guard !suppressPreferencesPersistence else { return }
        pendingPrefsSaveTask?.cancel()
        let snapshot = prefs
        pendingPrefsSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            snapshot.save()
            self?.pendingPrefsSaveTask = nil
        }
    }

    public func routeToAnomaly(_ anomaly: Anomaly) {
        switch anomaly.target {
        case .process(let pid, _, _):
            inspectProcessTree(pid: pid)
        case .memory:
            inspectMemoryConsumers()
        case .diskSpace:
            inspectDiskCaches()
        case .diskWrite:
            setActionFeedback(t("alerts.disk_write.no_attribution"), isError: false)
        case .startupItem(let id, _, _, _):
            inspectStartupItem(id: id)
        case .listeningPort(let id, _, _, _, _, _):
            inspectListeningPort(id: id)
        case .largeLog:
            if prefs.showPortsTab {
                selectedPortsSection = .logs
                selectedTab = .ports
            }
        case .none:
            switch anomaly.category {
            case .cpu:
                if prefs.showProcessesTab {
                    selectedTab = .processes
                    processSortMode = .cpu
                }
            case .memory:
                inspectMemoryConsumers()
            case .disk:
                inspectDiskCaches()
            case .startup:
                if prefs.showStartupTab {
                    selectedTab = .startup
                    showOnlyStartupIssues = true
                }
            case .network:
                if prefs.showPortsTab {
                    selectedPortsSection = .ports
                    selectedTab = .ports
                }
            case .logs:
                if prefs.showPortsTab {
                    selectedPortsSection = .logs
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
    }

    public func jumpToAlertsOverview() {
        showSettings = false
        selectedTab = .overview
    }

    public func inspectMemoryConsumers() {
        prefs.showProcessesTab = true
        processSortMode = .ram
        selectedTab = .processes
    }

    public func inspectDiskCaches() {
        prefs.showPortsTab = true
        prefs.showCacheScannerInPorts = true
        selectedPortsSection = .caches
        selectedTab = .ports
        if !isScanningCaches && !hasScannedCaches {
            scanDevCachesNow()
        }
    }

    public func inspectStartupItem(id: String) {
        prefs.showStartupTab = true
        if let item = startupItems.first(where: { $0.id == id }) {
            showOnlyStartupIssues = item.issue.hasProblem
        }
        focusedStartupItemID = id
        selectedTab = .startup
    }

    public func inspectListeningPort(id: String) {
        prefs.showPortsTab = true
        if let port = listeningPorts.first(where: { $0.id == id }), port.isExpectedSystemService {
            hideExpectedSystemPorts = false
        }
        focusedPortID = id
        selectedPortsSection = .ports
        selectedTab = .ports
    }

    // MARK: - Alert Suppression (Mute / Snooze)

    public enum ActiveSnoozeStatus: Equatable, Sendable {
        case timed(remaining: TimeInterval)
        case untilReboot
        case untilPluggedIn
    }

    public func isMuteKeyPermanentlyMuted(_ muteKey: String) -> Bool {
        prefs.mutedAnomalyKeys.contains(muteKey)
    }

    public func isMuteKeySuppressed(_ muteKey: String, now: Date = Date()) -> Bool {
        if prefs.mutedAnomalyKeys.contains(muteKey) {
            return true
        }
        return activeSnoozeStatus(for: muteKey, now: now) != nil
    }

    public func activeSnoozeStatus(for muteKey: String, now: Date = Date()) -> ActiveSnoozeStatus? {
        if let remaining = snoozeRemaining(for: muteKey, now: now) {
            return .timed(remaining: remaining)
        }
        let bootID = AnomalyEngine.currentBootSessionID
        if !bootID.isEmpty && prefs.snoozedAnomalyUntilReboot[muteKey] == bootID {
            return .untilReboot
        }
        let isAC = (latestSampledBattery ?? battery)?.isExternalConnected == true
        if !isAC && prefs.snoozedAnomalyUntilAC.contains(muteKey) {
            return .untilPluggedIn
        }
        return nil
    }

    public func snoozeRemaining(for muteKey: String, now: Date = Date()) -> TimeInterval? {
        guard let until = prefs.snoozedAnomalyUntil[muteKey] else { return nil }
        let remaining = until.timeIntervalSince(now)
        return remaining > 0 ? remaining : nil
    }

    public var totalSavedSuppressionRulesCount: Int {
        let now = Date()
        let bootID = AnomalyEngine.currentBootSessionID
        let isAC = (latestSampledBattery ?? battery)?.isExternalConnected == true
        let activeTimed = prefs.snoozedAnomalyUntil.values.filter { $0 > now }.count
        let activeReboot = bootID.isEmpty ? 0 : prefs.snoozedAnomalyUntilReboot.values.filter { $0 == bootID }.count
        let activeAC = isAC ? 0 : prefs.snoozedAnomalyUntilAC.count
        return prefs.mutedAnomalyKeys.count + activeTimed + activeReboot + activeAC
    }

    public func muteAnomaly(_ anomaly: Anomaly) {
        muteAnomalyKey(anomaly.muteKey, displayName: anomaly.title)
    }

    public func muteAnomalyKey(_ muteKey: String, displayName: String) {
        var nextPrefs = prefs
        if !nextPrefs.mutedAnomalyKeys.contains(muteKey) {
            nextPrefs.mutedAnomalyKeys.append(muteKey)
            nextPrefs.mutedAnomalyKeys.sort()
        }
        clearSnoozeRules(for: muteKey, in: &nextPrefs)
        prefs = nextPrefs
        setActionFeedback(f("feedback.alert_muted_fmt", displayName), isError: false)
    }

    public func snoozeAnomaly(_ anomaly: Anomaly, duration: TimeInterval = 3600) {
        var nextPrefs = prefs
        clearSnoozeRules(for: anomaly.muteKey, in: &nextPrefs)
        nextPrefs.snoozedAnomalyUntil[anomaly.muteKey] = Date().addingTimeInterval(duration)
        prefs = nextPrefs
        let durText = SaumFormat.duration(duration, language: language)
        setActionFeedback(f("feedback.alert_snoozed_fmt", anomaly.title, durText), isError: false)
    }

    public func snoozeAnomaly(_ anomaly: Anomaly, preset: AnomalySnoozePreset) {
        let now = Date()
        var nextPrefs = prefs
        clearSnoozeRules(for: anomaly.muteKey, in: &nextPrefs)
        switch preset {
        case .oneHour:
            let deadline = AnomalyEngine.snoozeDeadline(for: .oneHour, now: now) ?? now.addingTimeInterval(3600)
            nextPrefs.snoozedAnomalyUntil[anomaly.muteKey] = deadline
            prefs = nextPrefs
            let durText = SaumFormat.duration(deadline.timeIntervalSince(now), language: language)
            setActionFeedback(f("feedback.alert_snoozed_fmt", anomaly.title, durText), isError: false)
        case .restOfToday:
            let deadline = AnomalyEngine.snoozeDeadline(for: .restOfToday, now: now) ?? now.addingTimeInterval(12 * 3600)
            nextPrefs.snoozedAnomalyUntil[anomaly.muteKey] = deadline
            prefs = nextPrefs
            setActionFeedback(f("feedback.alert_snoozed_today_fmt", anomaly.title), isError: false)
        case .untilReboot:
            nextPrefs.snoozedAnomalyUntilReboot[anomaly.muteKey] = AnomalyEngine.currentBootSessionID
            prefs = nextPrefs
            setActionFeedback(f("feedback.alert_snoozed_reboot_fmt", anomaly.title), isError: false)
        case .untilPluggedIn:
            if (latestSampledBattery ?? battery)?.isExternalConnected == true {
                prefs = nextPrefs
                return
            }
            nextPrefs.snoozedAnomalyUntilAC.append(anomaly.muteKey)
            nextPrefs.snoozedAnomalyUntilAC = Array(Set(nextPrefs.snoozedAnomalyUntilAC)).sorted()
            prefs = nextPrefs
            setActionFeedback(f("feedback.alert_snoozed_ac_fmt", anomaly.title), isError: false)
        }
    }

    public func unmuteAnomalyKey(_ muteKey: String) {
        var nextPrefs = prefs
        nextPrefs.mutedAnomalyKeys.removeAll { $0 == muteKey }
        clearSnoozeRules(for: muteKey, in: &nextPrefs)
        if nextPrefs != prefs {
            prefs = nextPrefs
            setActionFeedback(t("feedback.alert_restored"), isError: false)
        }
    }

    public func restoreAllSuppressedAnomalies() {
        guard !prefs.mutedAnomalyKeys.isEmpty
            || !prefs.snoozedAnomalyUntil.isEmpty
            || !prefs.snoozedAnomalyUntilReboot.isEmpty
            || !prefs.snoozedAnomalyUntilAC.isEmpty else { return }
        var nextPrefs = prefs
        nextPrefs.mutedAnomalyKeys = []
        nextPrefs.snoozedAnomalyUntil = [:]
        nextPrefs.snoozedAnomalyUntilReboot = [:]
        nextPrefs.snoozedAnomalyUntilAC = []
        prefs = nextPrefs
        setActionFeedback(t("feedback.alert_restored_all"), isError: false)
    }

    private func clearSnoozeRules(for muteKey: String, in targetPrefs: inout UserPreferences) {
        targetPrefs.snoozedAnomalyUntil.removeValue(forKey: muteKey)
        targetPrefs.snoozedAnomalyUntilReboot.removeValue(forKey: muteKey)
        targetPrefs.snoozedAnomalyUntilAC.removeAll { $0 == muteKey }
    }

    public func disableStartupItemByID(_ id: String) {
        guard let item = startupItems.first(where: { $0.id == id }), item.enablement == .enabled else { return }
        toggleStartupItem(item)
    }

    public func inspectProcessTree(pid: Int32) {
        prefs.showProcessesTab = true
        focusedProcessPID = pid
        processViewMode = .tree
        selectedTab = .processes
    }

    // MARK: - Actions

    public func prepareProcessTermination(pid: Int32, name: String) -> SystemActions.ProcessTerminationTarget? {
        guard let target = SystemActions.processTerminationTarget(pid: pid, name: name) else {
            setActionFeedback(t("error.process.identity_changed"), isError: true)
            return nil
        }
        return target
    }

    public func terminateProcess(_ process: SystemActions.ProcessTerminationTarget) {
        let result = SystemActions.requestGracefulTermination(process, language: language)
        switch result {
        case .success(let method):
            let key = (method == .gracefulAppQuit) ? "feedback.app_quit_fmt" : "feedback.sigterm_fmt"
            setActionFeedback(f(key, process.name, process.pid), isError: false)
            terminatingPIDs.insert(process.pid)
            forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
            terminationMonitorTasks[process.pid]?.cancel()
            terminationMonitorTasks[process.pid] = Task { [weak self] in
                guard let self else { return }
                defer { self.terminationMonitorTasks.removeValue(forKey: process.pid) }

                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await self.requestFullProcessRefresh(force: true)
                await self.refreshAuditsOnce()

                if !SystemActions.isProcessStillRunning(process) {
                    self.terminatingPIDs.remove(process.pid)
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
                    return
                }

                try? await Task.sleep(for: .milliseconds(2650))
                guard !Task.isCancelled else { return }
                self.terminatingPIDs.remove(process.pid)

                if SystemActions.isProcessStillRunning(process) {
                    self.forceKillEligibleTargetsByPID[process.pid] = process
                    await self.requestFullProcessRefresh(force: true)
                    await self.refreshAuditsOnce()
                    self.setActionFeedback(self.f("feedback.process_still_running_fmt", process.name, process.pid), isError: true)
                } else {
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)
                    await self.requestFullProcessRefresh(force: true)
                    await self.refreshAuditsOnce()
                }
            }
        case .failure(let error):
            setActionFeedback(error.localizedDescription, isError: true)
        }
    }

    public func forceTerminateProcess(_ process: SystemActions.ProcessTerminationTarget) {
        terminationMonitorTasks[process.pid]?.cancel()
        terminationMonitorTasks.removeValue(forKey: process.pid)
        terminatingPIDs.remove(process.pid)
        forceKillEligibleTargetsByPID.removeValue(forKey: process.pid)

        let result = SystemActions.forceTerminateUserProcess(process, language: language)
        switch result {
        case .success:
            setActionFeedback(f("feedback.sigkill_fmt", process.name, process.pid), isError: false)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                await self.requestFullProcessRefresh(force: true)
                await self.refreshAuditsOnce()
            }
        case .failure(let error):
            setActionFeedback(error.localizedDescription, isError: true)
        }
    }

    private func pruneExitedForceKillTargets(livePIDs: Set<Int32>? = nil) {
        guard !forceKillEligibleTargetsByPID.isEmpty else { return }
        for (pid, target) in forceKillEligibleTargetsByPID {
            if let livePIDs, !livePIDs.contains(pid) {
                forceKillEligibleTargetsByPID.removeValue(forKey: pid)
                continue
            }
            if !SystemActions.isProcessStillRunning(target) {
                forceKillEligibleTargetsByPID.removeValue(forKey: pid)
            }
        }
    }

    public func isWatchingProcessExit(pid: Int32) -> Bool {
        watchedExitProcessesByPID[pid] != nil
    }

    public func toggleWatchProcessExit(pid: Int32, name: String) {
        if watchedExitProcessesByPID[pid] != nil {
            cancelWatchProcessExit(pid: pid)
        } else {
            watchProcessExit(pid: pid, name: name)
        }
    }

    public func watchProcessExit(pid: Int32, name: String) {
        guard watchedExitProcessesByPID[pid] == nil else { return }
        let appInfo = resolveActivatableParentApp(for: pid)
        let watchToken = UUID()
        let result = processExitWatcher.watch(pid: pid, token: watchToken) { [weak self] exitedAt in
            Task { @MainActor [weak self] in
                self?.handleWatchedProcessExited(pid: pid, token: watchToken, exitedAt: exitedAt)
            }
        }
        switch result {
        case .watching(let token, let identity):
            let info = WatchedProcessInfo(
                id: token,
                pid: pid,
                name: name,
                appBundlePID: appInfo?.pid,
                appDisplayName: appInfo.flatMap { $0.name.isEmpty ? nil : $0.name },
                startedWatchingAt: Date(),
                processStartedAt: identity.startedAt
            )
            watchedExitProcessesByPID[pid] = info
            setActionFeedback(f("feedback.process_watch_started_fmt", name, pid), isError: false)
        case .alreadyExited:
            setActionFeedback(f("feedback.process_watch_already_exited_fmt", name, pid), isError: true)
        case .permissionDenied, .failed:
            setActionFeedback(f("feedback.process_watch_failed_fmt", name, pid), isError: true)
        }
    }

    public func cancelWatchProcessExit(pid: Int32) {
        guard let info = watchedExitProcessesByPID.removeValue(forKey: pid) else { return }
        processExitWatcher.cancel(token: info.id)
        setActionFeedback(f("feedback.process_watch_cancelled_fmt", info.name, pid), isError: false)
    }

    func resolveActivatableParentApp(for pid: Int32) -> (pid: Int32, name: String)? {
        if let chain = ancestorChainByPID[pid] {
            for ancestor in chain.reversed() {
                if let app = NSRunningApplication(processIdentifier: ancestor.pid),
                   app.activationPolicy == .regular {
                    return (app.processIdentifier, app.localizedName ?? ancestor.name)
                }
            }
        }
        if let app = NSRunningApplication(processIdentifier: pid),
           app.activationPolicy == .regular {
            return (app.processIdentifier, app.localizedName ?? "")
        }
        return nil
    }

    private func handleWatchedProcessExited(pid: Int32, token: UUID, exitedAt: Date) {
        guard let info = watchedExitProcessesByPID[pid], info.id == token else { return }
        watchedExitProcessesByPID.removeValue(forKey: pid)

        let elapsed = info.effectiveDuration(at: exitedAt)
        let notice = ProcessExitNotice(
            id: token,
            pid: pid,
            name: info.name,
            elapsedSeconds: elapsed,
            appToActivatePID: info.appBundlePID,
            appDisplayName: info.appDisplayName
        )
        let durText = SaumFormat.duration(elapsed, language: language)
        setActionFeedback(f("feedback.process_finished_fmt", info.name, durText), isError: false)

        if prefs.notchIslandEnabled && hasHardwareNotchScreen {
            onProcessExitCompleted?(notice)
        } else if prefs.notificationsEnabled {
            NotificationManager.shared.notifyProcessExited(notice, language: language)
        }
    }

    public func shutdownBackgroundResources() {
        updateCheckTask?.cancel()
        updateCheckTask = nil
        autoUpdateStartupTask?.cancel()
        autoUpdateStartupTask = nil
        for task in terminationMonitorTasks.values {
            task.cancel()
        }
        terminationMonitorTasks.removeAll(keepingCapacity: false)
        watchedExitProcessesByPID.removeAll(keepingCapacity: false)
        stopKeepAwake(reason: .manual, silent: true)
        processExitWatcher.cancelAll()
    }

    // MARK: - Software Updates (GitHub Releases)

    public func scheduleAutomaticUpdateCheckIfNeeded() {
        guard !suppressPreferencesPersistence else { return }
        autoUpdateStartupTask?.cancel()
        autoUpdateStartupTask = nil
        let lastChecked = prefs.lastUpdateCheckTimestamp > 0
            ? Date(timeIntervalSince1970: prefs.lastUpdateCheckTimestamp)
            : nil
        guard AppUpdateEvaluator.shouldPerformAutomaticCheck(
            enabled: prefs.autoCheckUpdates,
            lastCheckedAt: lastChecked
        ) else {
            return
        }
        autoUpdateStartupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, !self.suppressPreferencesPersistence, self.prefs.autoCheckUpdates else {
                return
            }
            self.checkForUpdates(userInitiated: false)
        }
    }

    public func openSettingsForUpdateCheck() {
        selectedSettingsSection = .general
        showSettings = true
        checkForUpdates(userInitiated: true)
    }

    public func checkForUpdates(userInitiated: Bool) {
        guard !suppressPreferencesPersistence else { return }
        updateCheckTask?.cancel()
        if userInitiated {
            updateCheckState = .checking
        }
        let channel = prefs.updateChannel
        let skippedTag = prefs.skippedUpdateTag
        let installed = installedReleaseInfo

        updateCheckTask = Task { @MainActor [weak self] in
            let result = await AppUpdateChecker.fetchReleases(userAgentVersion: installed.version.semanticVersion)
            guard !Task.isCancelled, let self else { return }

            switch result {
            case .success(let releases):
                let now = Date()
                self.prefs.lastUpdateCheckTimestamp = now.timeIntervalSince1970
                if let candidate = AppUpdateEvaluator.selectUpdate(
                    from: releases,
                    currentVersion: installed.version,
                    channel: channel,
                    skippedTag: skippedTag,
                    ignoreSkipped: userInitiated
                ) {
                    self.updateCheckState = .available(candidate)
                } else if userInitiated {
                    self.updateCheckState = .upToDate(now)
                } else if case .available = self.updateCheckState {
                    self.updateCheckState = .idle
                }
            case .failure(let error):
                guard userInitiated else { return }
                switch error {
                case .rateLimited:
                    self.updateCheckState = .failed(self.t("settings.updates.error.rate_limited"))
                case .invalidResponse, .responseTooLarge, .decodeFailed, .httpStatus:
                    self.updateCheckState = .failed(self.t("settings.updates.error.invalid"))
                case .networkFailed:
                    self.updateCheckState = .failed(self.t("settings.updates.error.network"))
                }
            }
        }
    }

    public func handleUpdateChannelChanged() {
        switch updateCheckState {
        case .upToDate, .available, .failed:
            updateCheckState = .idle
        case .idle, .checking:
            break
        }
    }

    public func skipUpdate(_ candidate: AppUpdateCandidate) {
        prefs.skippedUpdateTag = candidate.tagName
        if case .available(let current) = updateCheckState, current.tagName == candidate.tagName {
            updateCheckState = .idle
        }
    }

    public func clearSkippedUpdate() {
        prefs.skippedUpdateTag = nil
        if case .upToDate = updateCheckState {
            updateCheckState = .idle
        }
    }

    public func downloadUpdate(_ candidate: AppUpdateCandidate) {
        NSWorkspace.shared.open(candidate.dmgDownloadURL ?? candidate.releasePageURL)
    }

    public func openReleasePage(_ candidate: AppUpdateCandidate) {
        NSWorkspace.shared.open(candidate.releasePageURL)
    }

    public func openGitHubReleasesPage() {
        NSWorkspace.shared.open(AppUpdateEvaluator.releasesPageURL)
    }

    // MARK: - Keep Awake (IOPMAssertion + Optional Process Binding)

    public func isKeepingAwakeForProcess(pid: Int32) -> Bool {
        guard let active = keepAwakeState,
              case .untilProcessExits(let activePID, _, _, _, _, _) = active.mode else {
            return false
        }
        return activePID == pid
    }

    public func startKeepAwake(duration: TimeInterval) {
        let clamped = max(60, duration)
        guard !KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: latestSampledBattery ?? battery,
            isActive: true
        ) else {
            setActionFeedback(f("keep_awake.low_battery_blocked", KeepAwakePolicy.lowBatteryAutoReleasePercent), isError: true)
            return
        }

        let keepDisplay = prefs.keepAwakePreventDisplaySleep
        let kind: KeepAwakeAssertionKind = keepDisplay ? .preventDisplayAndSystemSleep : .preventSystemSleepOnly
        if keepAwakeAssertionsEnabled {
            let reason = "Saum Keep Awake (\(Int(round(clamped / 60)))m)"
            guard keepAwakeAssertionManager.activate(kind: kind, reason: reason) else {
                setActionFeedback(t("feedback.keep_awake_failed"), isError: true)
                return
            }
        }

        clearKeepAwakeTimersAndWatchers()
        let now = Date()
        let endDate = now.addingTimeInterval(clamped)
        let state = KeepAwakeState(
            mode: .timed(duration: clamped, startedAt: now, endDate: endDate),
            preventsDisplaySleep: keepDisplay
        )
        let sessionID = state.id
        keepAwakeState = state
        onKeepAwakeStateChanged?(state)

        keepAwakeExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(clamped))
            guard !Task.isCancelled, let self, self.keepAwakeState?.id == sessionID else { return }
            self.stopKeepAwake(reason: .timedCompleted(duration: clamped))
        }

        let durText = SaumFormat.duration(clamped, language: language)
        setActionFeedback(f("feedback.keep_awake_timed_fmt", durText), isError: false)
    }

    public func startKeepAwakeIndefinitely() {
        guard !KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: latestSampledBattery ?? battery,
            isActive: true
        ) else {
            setActionFeedback(f("keep_awake.low_battery_blocked", KeepAwakePolicy.lowBatteryAutoReleasePercent), isError: true)
            return
        }

        let keepDisplay = prefs.keepAwakePreventDisplaySleep
        let kind: KeepAwakeAssertionKind = keepDisplay ? .preventDisplayAndSystemSleep : .preventSystemSleepOnly
        if keepAwakeAssertionsEnabled {
            guard keepAwakeAssertionManager.activate(
                kind: kind,
                reason: "Saum Keep Awake (Indefinite)"
            ) else {
                setActionFeedback(t("feedback.keep_awake_failed"), isError: true)
                return
            }
        }

        clearKeepAwakeTimersAndWatchers()
        let state = KeepAwakeState(mode: .indefinite(startedAt: Date()), preventsDisplaySleep: keepDisplay)
        keepAwakeState = state
        onKeepAwakeStateChanged?(state)
        setActionFeedback(t("feedback.keep_awake_indefinite"), isError: false)
    }

    public func startKeepAwakeUntilProcessExits(pid: Int32, name: String) {
        guard !KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: latestSampledBattery ?? battery,
            isActive: true
        ) else {
            setActionFeedback(f("keep_awake.low_battery_blocked", KeepAwakePolicy.lowBatteryAutoReleasePercent), isError: true)
            return
        }

        let appInfo = resolveActivatableParentApp(for: pid)
        let watchToken = UUID()
        let result = processExitWatcher.watch(pid: pid, token: watchToken) { [weak self] exitedAt in
            Task { @MainActor [weak self] in
                self?.handleKeepAwakeProcessExited(pid: pid, token: watchToken, exitedAt: exitedAt)
            }
        }

        let identity: ProcessIdentity
        switch result {
        case .watching(_, let id):
            identity = id
        case .alreadyExited:
            setActionFeedback(f("feedback.process_watch_already_exited_fmt", name, pid), isError: true)
            return
        case .permissionDenied, .failed:
            setActionFeedback(f("feedback.process_watch_failed_fmt", name, pid), isError: true)
            return
        }

        if keepAwakeAssertionsEnabled {
            let reason = "Saum Keep Awake until \(name) (\(pid)) exits"
            guard keepAwakeAssertionManager.activate(kind: .preventSystemSleepOnly, reason: reason) else {
                processExitWatcher.cancel(token: watchToken)
                setActionFeedback(t("feedback.keep_awake_failed"), isError: true)
                return
            }
        }

        clearKeepAwakeTimersAndWatchers()
        keepAwakeProcessWatchToken = watchToken
        let state = KeepAwakeState(
            id: watchToken,
            mode: .untilProcessExits(
                pid: pid,
                name: name,
                startedAt: Date(),
                processStartedAt: identity.startedAt,
                appBundlePID: appInfo?.pid,
                appDisplayName: appInfo.flatMap { $0.name.isEmpty ? nil : $0.name }
            )
        )
        keepAwakeState = state
        onKeepAwakeStateChanged?(state)
        setActionFeedback(f("feedback.keep_awake_process_fmt", name, pid), isError: false)
    }

    public func setKeepAwakePreventDisplaySleep(_ preventDisplaySleep: Bool) {
        let previous = prefs.keepAwakePreventDisplaySleep
        prefs.keepAwakePreventDisplaySleep = preventDisplaySleep
        guard let active = keepAwakeState else { return }
        switch active.mode {
        case .timed, .indefinite:
            let kind: KeepAwakeAssertionKind = preventDisplaySleep
                ? .preventDisplayAndSystemSleep
                : .preventSystemSleepOnly
            if keepAwakeAssertionsEnabled {
                guard keepAwakeAssertionManager.activate(kind: kind, reason: "Saum Keep Awake") else {
                    prefs.keepAwakePreventDisplaySleep = previous
                    setActionFeedback(t("feedback.keep_awake_failed"), isError: true)
                    return
                }
            }
            let updated = KeepAwakeState(
                id: active.id,
                mode: active.mode,
                preventsDisplaySleep: preventDisplaySleep
            )
            keepAwakeState = updated
            onKeepAwakeStateChanged?(updated)
        case .untilProcessExits:
            break
        }
    }

    public func stopKeepAwake(reason: KeepAwakeReleaseReason = .manual, silent: Bool = false) {
        let wasActive = (keepAwakeState != nil)
        clearKeepAwakeTimersAndWatchers()
        keepAwakeAssertionManager.deactivate()
        if wasActive {
            keepAwakeState = nil
            onKeepAwakeStateChanged?(nil)
        }
        guard wasActive && !silent else { return }

        switch reason {
        case .manual:
            setActionFeedback(t("feedback.keep_awake_stopped"), isError: false)
        case .timedCompleted:
            setActionFeedback(t("feedback.keep_awake_completed"), isError: false)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        case .lowBattery(let percent):
            setActionFeedback(f("feedback.keep_awake_low_battery_fmt", percent), isError: true)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        case .processExited(let name, let elapsed, _, _):
            let durText = SaumFormat.duration(elapsed, language: language)
            setActionFeedback(f("feedback.keep_awake_process_done_fmt", name, durText), isError: false)
            emitKeepAwakeReleaseNotice(KeepAwakeReleaseNotice(reason: reason))
        }
    }

    private func handleKeepAwakeProcessExited(pid: Int32, token: UUID, exitedAt: Date) {
        guard let active = keepAwakeState,
              active.id == token,
              case .untilProcessExits(_, let name, let startedAt, let procStartedAt, let appPID, let appName) = active.mode else {
            return
        }
        keepAwakeProcessWatchToken = nil
        if let separateWatch = watchedExitProcessesByPID.removeValue(forKey: pid) {
            processExitWatcher.cancel(token: separateWatch.id)
        }
        let elapsed = max(0, exitedAt.timeIntervalSince(procStartedAt ?? startedAt))
        stopKeepAwake(reason: .processExited(
            name: name,
            elapsedSeconds: elapsed,
            appToActivatePID: appPID,
            appDisplayName: appName
        ))
    }

    private func emitKeepAwakeReleaseNotice(_ notice: KeepAwakeReleaseNotice) {
        if prefs.notchIslandEnabled && hasHardwareNotchScreen {
            onKeepAwakeReleased?(notice)
        } else if prefs.notificationsEnabled,
                  case .processExited(let name, let elapsed, let appPID, let appName) = notice.reason {
            let exitNotice = ProcessExitNotice(
                id: notice.id,
                pid: 0,
                name: name,
                elapsedSeconds: elapsed,
                appToActivatePID: appPID,
                appDisplayName: appName
            )
            NotificationManager.shared.notifyProcessExited(exitNotice, language: language)
        }
    }

    private func clearKeepAwakeTimersAndWatchers() {
        keepAwakeExpiryTask?.cancel()
        keepAwakeExpiryTask = nil
        if let token = keepAwakeProcessWatchToken {
            keepAwakeProcessWatchToken = nil
            processExitWatcher.cancel(token: token)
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
            case .failure(let error):
                setActionFeedback(error.localizedDescription, isError: true)
            }
            await refreshAuditsOnce()
        }
    }

    public func applyFanRequest(_ request: FanControlRequest) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper else { return }
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanControl(request: request, language: language)
            self.isApplyingFan = false
            switch result {
            case .success:
                self.prefs.fanAutoCurveEnabled = false
                self.lastCurveAppliedPercent = nil
                switch request {
                case .restoreAuto:
                    self.fanActionMessage = self.t("fans.msg.restored")
                case .setTargetRPM(_, let rpm):
                    self.fanActionMessage = self.f("fans.msg.applied_rpm_fmt", Int(rpm.rounded()))
                }
                self.fanActionIsError = false
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
            self.refreshFansOnly()
        }
    }

    public func applyFanTargets(_ targets: [(fanIndex: Int, rpm: Double)]) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper, !targets.isEmpty else { return }
        isApplyingFan = true
        fanActionMessage = nil
        fanActionIsError = false

        Task {
            let result = await SystemActions.applyFanBatch(targets, language: language)
            self.isApplyingFan = false
            switch result {
            case .success:
                self.prefs.fanAutoCurveEnabled = false
                self.lastCurveAppliedPercent = nil
                let summary = targets.map { "#\($0.fanIndex)=\(Int($0.rpm.rounded()))" }.joined(separator: ", ")
                self.fanActionMessage = self.f("fans.msg.applied_batch_fmt", summary)
                self.fanActionIsError = false
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
            }
            self.refreshFansOnly()
        }
    }

    public var activeSystemProfile: SystemProfile? {
        SystemProfilePlanner.detect(from: prefs)
    }

    public func applySystemProfile(_ profile: SystemProfile) {
        let spec = SystemProfilePlanner.spec(for: profile)
        let canToggleHardware = hardwareControlEnabled && helperIsReady
        SystemProfilePlanner.apply(profile, to: &prefs, includeHardwareToggles: !canToggleHardware)
        if canToggleHardware {
            if prefs.chargeLimitEnabled != spec.chargeLimitEnabled {
                setChargeLimitEnabled(spec.chargeLimitEnabled)
            }
            if prefs.fanAutoCurveEnabled != spec.fanAutoCurveEnabled {
                setFanCurveEnabled(spec.fanAutoCurveEnabled)
            } else if spec.fanAutoCurveEnabled {
                lastFanCurveCheckAt = nil
                lastCurveAppliedPercent = nil
            }
        }
    }

    public func setFanCurveEnabled(_ enabled: Bool) {
        guard hardwareControlEnabled, !isApplyingFan, !isManagingHelper,
              prefs.fanAutoCurveEnabled != enabled else { return }
        if enabled {
            guard helperIsReady else { return }
            lastFanCurveCheckAt = nil
            lastCurveAppliedPercent = nil
            fanActionMessage = nil
            fanActionIsError = false
            prefs.fanAutoCurveEnabled = true
        } else {
            applyFanRequest(.restoreAuto(fanIndex: nil))
        }
    }

    // MARK: - Battery Control Actions

    public func setChargeLimitEnabled(_ enabled: Bool) {
        guard hardwareControlEnabled, !isApplyingBattery, !isManagingHelper,
              prefs.chargeLimitEnabled != enabled else { return }
        refreshAlDenteStatus()
        if isAlDenteRunning {
            if !enabled { prefs.chargeLimitEnabled = false }
            setBatteryError(t("battery.aldente_conflict"))
            return
        }
        guard helperIsReady else {
            setBatteryError(t("battery.msg.limit_requires_helper"))
            return
        }
        guard let bat = latestSampledBattery ?? battery else {
            setBatteryError(t("battery.not_present"))
            return
        }

        isApplyingBattery = true
        batteryActionMessage = nil
        Task {
            defer { isApplyingBattery = false }
            let applied: Bool
            if !enabled && !isTopUpActive && !isDischargeActive && !bat.isAdapterInhibitedSMC {
                applied = batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                    true, allowInteractiveFallback: false, language: language
                ))
            } else {
                applied = await applyBatteryDecision(batteryDecision(for: bat, limitEnabled: enabled), limitEnabled: enabled)
            }
            if applied {
                prefs.chargeLimitEnabled = enabled
                lastBatteryEnforceAt = nil
            }
            await refreshBatteryOnlyAsync()
        }
    }

    public func toggleTopUp() {
        guard canStartBatteryAction(), let bat = latestSampledBattery ?? battery else { return }
        let starting = !isTopUpActive
        guard !starting || bat.isExternalConnected else {
            setBatteryError(t("battery.msg.topup_requires_adapter"))
            return
        }
        isApplyingBattery = true
        batteryActionMessage = nil

        Task {
            defer { isApplyingBattery = false }
            if starting {
                if bat.supportsDischargeControl && (isDischargeActive || bat.isAdapterInhibitedSMC) {
                    guard batteryCommandSucceeded(await SystemActions.applyBatteryDischarge(false, language: language)) else {
                        await refreshBatteryOnlyAsync()
                        return
                    }
                    isDischargeActive = false
                }
                if batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(true, language: language)) {
                    isTopUpActive = true
                    batteryActionMessage = t("battery.msg.topup_started")
                    batteryActionIsError = false
                }
            } else {
                let action = batteryDecision(for: bat, limitEnabled: prefs.chargeLimitEnabled, topUp: false)
                if await applyBatteryDecision(action, limitEnabled: prefs.chargeLimitEnabled) {
                    isTopUpActive = false
                }
            }
            await refreshBatteryOnlyAsync()
        }
    }

    public func toggleDischargeMode() {
        guard canStartBatteryAction(), let bat = latestSampledBattery ?? battery else { return }
        let starting = !isDischargeActive && !bat.isAdapterInhibitedSMC
        let limit = prefs.chargeLimitPercent
        let limitEnabled = prefs.chargeLimitEnabled
        guard !starting || (bat.isExternalConnected && bat.chargePercent > max(15, limit)) else {
            setBatteryError(f("battery.msg.discharge_requires_level_fmt", max(15, limit)))
            return
        }

        isApplyingBattery = true
        batteryActionMessage = nil
        Task {
            defer { isApplyingBattery = false }
            let applied: Bool
            if starting {
                applied = batteryCommandSucceeded(await SystemActions.applyBatteryDischarge(true, language: language))
                if applied {
                    isDischargeActive = true
                    isTopUpActive = false
                }
            } else {
                applied = await applyBatteryDecision(
                    .disableDischarge(allowCharging: isTopUpActive || !limitEnabled || bat.chargePercent < limit),
                    limitEnabled: limitEnabled,
                    interactive: true
                )
            }
            if applied {
                batteryActionMessage = t(starting ? "battery.msg.discharge_on" : "battery.msg.discharge_off")
                batteryActionIsError = false
            }
            await refreshBatteryOnlyAsync()
        }
    }

    private func canStartBatteryAction() -> Bool {
        guard hardwareControlEnabled, !isApplyingBattery, !isManagingHelper else { return false }
        refreshAlDenteStatus()
        guard !isAlDenteRunning else {
            setBatteryError(t("battery.aldente_conflict"))
            return false
        }
        return true
    }

    private func setBatteryError(_ message: String) {
        batteryActionMessage = message
        batteryActionIsError = true
    }

    private func batteryCommandSucceeded(_ result: Result<String, ActionError>) -> Bool {
        if case .failure(let error) = result {
            setBatteryError(error.localizedDescription)
            return false
        }
        return true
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
        guard !isManagingHelper, !isApplyingFan, !isApplyingBattery else { return }
        isManagingHelper = true
        fanActionMessage = nil
        batteryActionMessage = nil
        fanActionIsError = false
        batteryActionIsError = false

        Task {
            let smc = self.smcClient
            let initial: (fans: [FanInfo], battery: SMCBatteryControlState)
            do {
                initial = try await Task.detached(priority: .userInitiated) {
                    (try smc.readFans(), try smc.readBatteryControlStateStrict())
                }.value
            } catch {
                self.abortSMCHelperUninstall(error.localizedDescription)
                return
            }

            if initial.fans.contains(where: { $0.mode == .manual }) {
                let result = await SystemActions.applyFanControl(
                    request: .restoreAuto(fanIndex: nil), allowInteractiveFallback: false, language: language
                )
                if case .failure(let error) = result {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
                do {
                    let restoredFans = try await Task.detached(priority: .userInitiated) { try smc.readFans() }.value
                    guard restoredFans.allSatisfy({ $0.mode == .auto }) else {
                        self.abortSMCHelperUninstall(self.t("fans.msg.helper_uninstall_restore_failed"))
                        return
                    }
                    self.applySampledFans(restoredFans, forcePublish: self.isPopoverOpen)
                } catch {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
            }

            if initial.battery.dischargeActive {
                let result = await SystemActions.applyBatteryDischarge(
                    false, allowInteractiveFallback: false, language: language
                )
                if case .failure(let error) = result {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
            }
            if initial.battery.chargingInhibited {
                let result = await SystemActions.applyBatteryChargeAllowed(
                    true, allowInteractiveFallback: false, language: language
                )
                if case .failure(let error) = result {
                    self.abortSMCHelperUninstall(error.localizedDescription)
                    return
                }
            }
            do {
                let restored = try await Task.detached(priority: .userInitiated) {
                    try smc.readBatteryControlStateStrict()
                }.value
                guard !restored.dischargeActive, !restored.chargingInhibited else {
                    self.abortSMCHelperUninstall(self.t("fans.msg.helper_uninstall_restore_failed"))
                    return
                }
            } catch {
                self.abortSMCHelperUninstall(error.localizedDescription)
                return
            }

            let result = await SystemActions.uninstallSMCHelper(language: language)
            self.isManagingHelper = false
            self.refreshHelperStatus()
            switch result {
            case .success:
                self.prefs.chargeLimitEnabled = false
                self.prefs.fanAutoCurveEnabled = false
                self.isTopUpActive = false
                self.isDischargeActive = false
                self.lastCurveAppliedPercent = nil
                self.fanActionMessage = self.t("fans.msg.helper_uninstalled")
                self.fanActionIsError = false
                self.batteryActionMessage = self.t("fans.msg.helper_uninstalled")
                self.batteryActionIsError = false
            case .failure(let error):
                self.fanActionMessage = error.localizedDescription
                self.fanActionIsError = true
                self.batteryActionMessage = error.localizedDescription
                self.batteryActionIsError = true
            }
            await self.refreshAuditsOnce()
        }
    }

    private func abortSMCHelperUninstall(_ message: String) {
        isManagingHelper = false
        fanActionMessage = message
        fanActionIsError = true
        batteryActionMessage = message
        batteryActionIsError = true
    }

    public func scanDevCachesNow() {
        guard !isScanningCaches else { return }
        isScanningCaches = true
        cacheScanProgress = nil
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)
        cacheScanCancelFlag = cancelFlag
        let scanID = UUID()
        cacheScanID = scanID

        let onProgress: @Sendable (Int, Int, String) -> Void = { [weak self] current, total, _ in
            Task { @MainActor [weak self] in
                guard let self, self.cacheScanID == scanID else { return }
                self.cacheScanProgress = "\(current)/\(total)"
            }
        }

        cacheScanTask = Task { [weak self] in
            let entries = await Task.detached(priority: .utility) {
                NetworkLogAuditor.scanDevCaches(
                    minSizeBytes: 50 * 1024 * 1024,
                    isCancelled: { cancelFlag.withLock { $0 } || Task.isCancelled },
                    onProgress: onProgress
                )
            }.value

            guard let self, self.cacheScanID == scanID else { return }
            let wasCancelled = cancelFlag.withLock { $0 } || Task.isCancelled
            self.cacheScanID = nil
            self.cacheScanTask = nil
            self.cacheScanCancelFlag = nil
            self.cacheScanProgress = nil
            self.isScanningCaches = false
            if !wasCancelled {
                self.devCaches = entries
                self.hasScannedCaches = true
                self.lastCacheAuditAt = Date()
            }
        }
    }

    public func cancelDevCacheScan() {
        cacheScanID = nil
        cacheScanCancelFlag?.withLock { $0 = true }
        cacheScanTask?.cancel()
        cacheScanTask = nil
        cacheScanCancelFlag = nil
        cacheScanProgress = nil
        isScanningCaches = false
    }

    func verifyDevCacheScanRestart() async -> Bool {
        guard !isScanningCaches else { return false }
        let previous = lastCacheAuditAt
        scanDevCachesNow()
        let cancelled = cacheScanTask
        cancelDevCacheScan()
        guard !isScanningCaches, lastCacheAuditAt == previous else { return false }
        scanDevCachesNow()
        guard let replacement = cacheScanTask, isScanningCaches, cancelled != nil else { return false }
        await cancelled?.value
        await replacement.value
        return hasScannedCaches && !isScanningCaches && cacheScanProgress == nil && lastCacheAuditAt != previous
    }

    public func setNotificationsEnabled(_ enabled: Bool) {
        guard !isRequestingNotificationAuthorization, !suppressPreferencesPersistence else { return }
        notificationAuthorizationMessage = nil
        guard enabled else {
            prefs.notificationsEnabled = false
            return
        }
        isRequestingNotificationAuthorization = true
        Task {
            defer { isRequestingNotificationAuthorization = false }
            do {
                prefs.notificationsEnabled = try await NotificationManager.shared.requestAuthorizationIfNeeded()
                if !prefs.notificationsEnabled {
                    notificationAuthorizationMessage = t("settings.notification_permission_required")
                }
            } catch {
                prefs.notificationsEnabled = false
                notificationAuthorizationMessage = error.localizedDescription
            }
        }
    }

    public func refreshNotificationAuthorization() async {
        guard prefs.notificationsEnabled, !isRequestingNotificationAuthorization,
              !suppressPreferencesPersistence else { return }
        let authorized = await NotificationManager.shared.isAuthorized()
        if !authorized, !isRequestingNotificationAuthorization, prefs.notificationsEnabled {
            prefs.notificationsEnabled = false
            notificationAuthorizationMessage = t("settings.notification_permission_required")
        }
    }

    public func diagnosticReport(redacted: Bool) -> String {
        SystemActions.buildDiagnosticReport(
            vitals: vitals,
            healthLevel: healthLevel,
            anomalies: anomalies,
            topProcesses: topProcesses,
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            fans: fans,
            battery: battery,
            language: language,
            redacted: redacted
        )
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginMessage = nil
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            launchAtLogin = false
            launchAtLoginMessage = t("feedback.login_only_app")
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = Self.readLaunchAtLoginStatus()
            if enabled && !launchAtLogin {
                launchAtLoginMessage = t("settings.login_requires_approval")
            }
        } catch {
            launchAtLogin = Self.readLaunchAtLoginStatus()
            launchAtLoginMessage = f("feedback.login_failed_fmt", error.localizedDescription)
        }
    }

    public func refreshConflictAppsStatus() {
        let running = NSWorkspace.shared.runningApplications
        let atollActive = running.contains { app in
            if let bid = app.bundleIdentifier, bid.localizedCaseInsensitiveContains("atoll") {
                return true
            }
            if let name = app.localizedName, name.caseInsensitiveCompare("Atoll") == .orderedSame {
                return true
            }
            return false
        }
        if isAtollRunning != atollActive {
            isAtollRunning = atollActive
        }
        updateAlDenteStatus(running)
    }

    private func refreshAlDenteStatus() {
        updateAlDenteStatus(NSWorkspace.shared.runningApplications)
    }

    private func updateAlDenteStatus(_ running: [NSRunningApplication]) {
        let active = Self.containsAlDente(running)
        if isAlDenteRunning != active { isAlDenteRunning = active }
    }

    private static func containsAlDente(_ running: [NSRunningApplication]) -> Bool {
        running.contains { app in
            app.bundleIdentifier?.localizedCaseInsensitiveContains("aldente") == true ||
                app.localizedName?.localizedCaseInsensitiveContains("aldente") == true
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
        guard hardwareControlEnabled, !isApplyingFan, !isApplyingBattery else { return }
        isApplyingFan = true
        isApplyingBattery = true
        Task {
            defer {
                isApplyingFan = false
                isApplyingBattery = false
            }
            if hasManualFans {
                let res = await SystemActions.applyFanControl(request: .restoreAuto(fanIndex: nil), language: language)
                if case .failure(let err) = res {
                    self.showQuitFanGuard = false
                    self.selectedTab = .fans
                    self.fanActionMessage = err.localizedDescription
                    self.fanActionIsError = true
                    self.refreshFansOnly()
                    return
                }
                prefs.fanAutoCurveEnabled = false
                lastCurveAppliedPercent = nil
                refreshFansOnly()
            }
            if hasActiveBatteryOverride {
                refreshAlDenteStatus()
                if isAlDenteRunning {
                    setBatteryError(t("battery.aldente_conflict"))
                } else if await applyBatteryDecision(.disableDischarge(allowCharging: true), limitEnabled: false, interactive: true) {
                    NSApp.terminate(nil)
                    return
                }
                showQuitFanGuard = false
                selectedTab = .battery
                await refreshBatteryOnlyAsync()
                return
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
                    if self.hasActiveFullProcessConsumer {
                        await self.requestFullProcessRefresh(force: false)
                    }
                    let interval: Duration = (self.selectedTab == .processes) ? .seconds(4) : .seconds(6)
                    try? await Task.sleep(for: interval)
                }
            } else {
                // Background closed state: lightweight zero-fork `proc_pid_rusage` check
                // every 8s so runaway CPU tracking and Mach-timebase rusage baselines stay fresh on open.
                while !Task.isCancelled && !self.isPopoverOpen {
                    try? await Task.sleep(for: .seconds(8))
                    guard !Task.isCancelled && !self.isPopoverOpen else { break }
                    await self.refreshLightweightProcessesOnce()
                }
            }
        }
    }

    private func refreshBatteryOnlyAsync() async {
        guard batteryPresence != .absent else { return }
        let smc = self.smcClient
        let previousVitals = latestSampledVitals
        let previousBattery = latestSampledBattery
        let options: SMCSampleOptions = [.batteryTempAndPower, .batteryControl]
        let readBat = await Task.detached(priority: .userInitiated) {
            let selective = smc.readSelectiveSnapshot(options: options)
            let mergedThermal = BatteryMonitor.mergeSelectiveThermalPower(
                sampled: selective.thermalPower,
                options: options,
                previousVitals: previousVitals,
                previousBattery: previousBattery
            )
            return BatteryMonitor.readTelemetryResult(
                smcClient: smc,
                preloadedThermalPower: mergedThermal,
                preloadedControlState: selective.batteryControl
            )
        }.value
        let now = Date()
        lastBatteryHardwareSampleAt = now
        lastBatteryPowerSampleAt = now
        _ = applySampledBattery(readBat, forcePublish: isPopoverOpen)
    }

    private func triggerForegroundVitalsRefreshIfNeeded(delayMs: Int) {
        guard isPopoverOpen, !showSettings else { return }
        let now = Date()
        let vitalsStale = lastVitalsSampleAt.map { now.timeIntervalSince($0) > 2.0 } ?? true
        let needsBatteryPower = (selectedTab == .battery || (selectedTab == .overview && prefs.showOverviewBattery))
            && batteryPresence != .absent
            && (lastBatteryPowerSampleAt.map { now.timeIntervalSince($0) > 2.2 } ?? true)
        let needsFans = (selectedTab == .fans || (selectedTab == .overview && prefs.showOverviewNetFans))
            && (lastFansHardwareSampleAt.map { now.timeIntervalSince($0) > 2.2 } ?? true)
        let needsSocTemp = (selectedTab == .fans || (selectedTab == .overview && prefs.showOverviewCPU))
            && (lastHardwareSMCSampleAt.map { now.timeIntervalSince($0) > 2.5 } ?? true)
        guard vitalsStale || needsBatteryPower || needsFans || needsSocTemp else { return }

        pendingVitalsRefreshTask?.cancel()
        pendingVitalsRefreshTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.isPopoverOpen, !self.showSettings else { return }
            await self.refreshVitalsOnce()
        }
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
        guard !isSamplingVitals else {
            if isPopoverOpen {
                pendingVitalsRefresh = true
            }
            return
        }
        isSamplingVitals = true
        defer { isSamplingVitals = false }

        repeat {
            pendingVitalsRefresh = false
            onMusicSamplingTick?()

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
            let closedLightweight = plan.useLightweightClosedVitals
            var batteryFreshlySampled = false

            if plan.requiresAnyHardwareProbe {
                let smc = self.smcClient
                let smcOptions = plan.smcOptions
                let shouldReadBattery = plan.readSmartBattery
                let previousVitals = latestSampledVitals
                let previousBattery = latestSampledBattery
                let hw = await Task.detached(priority: closedLightweight ? .utility : .userInitiated) {
                    let selective = smc.readSelectiveSnapshot(options: smcOptions)
                    let mergedThermal = BatteryMonitor.mergeSelectiveThermalPower(
                        sampled: selective.thermalPower,
                        options: smcOptions,
                        previousVitals: previousVitals,
                        previousBattery: previousBattery
                    )
                    let bat: BatteryReadResult?
                    if shouldReadBattery {
                        bat = BatteryMonitor.readTelemetryResult(
                            smcClient: smc,
                            preloadedThermalPower: mergedThermal,
                            preloadedControlState: selective.batteryControl
                        )
                    } else {
                        bat = nil
                    }
                    return (selective, mergedThermal, bat)
                }.value

                sampled = await vitalsSampler.sample(
                    preloadedThermalPower: hw.1,
                    includeThermalPower: true,
                    lightweightClosedMode: closedLightweight,
                    includeGPU: prefs.showMenuBarGPU && !prefs.menuBarDotOnly,
                    includeNetwork: prefs.showMenuBarNetwork && !prefs.menuBarDotOnly
                )
                lastHardwareSMCSampleAt = now
                if smcOptions.contains(.batteryTempAndPower) {
                    lastBatteryPowerSampleAt = now
                }

                if let batResult = hw.2 {
                    lastBatteryHardwareSampleAt = now
                    batteryFreshlySampled = applySampledBattery(batResult, forcePublish: isPopoverOpen)
                }
                if let readFans = hw.0.fans {
                    lastFansHardwareSampleAt = now
                    applySampledFans(readFans, forcePublish: isPopoverOpen)
                }
            } else {
                // No SMC or SmartBattery probe needed on this tick.
                // Only use closed-lightweight vitals when the popover is actually closed; when open on non-hardware tabs
                // (or desktop Overview without SMC cards), keep full load/swap/disk/network vitals and preserve last known thermal metrics.
                let preservedThermal: SMCThermalPowerSnapshot? = closedLightweight ? nil : SMCThermalPowerSnapshot(
                    socPeakTempC: latestSampledVitals?.socPeakTempC,
                    batteryTempC: latestSampledBattery?.batteryTempC,
                    systemPowerW: latestSampledVitals?.systemPowerW,
                    adapterPowerW: latestSampledBattery?.adapterPowerW,
                    batteryPowerW: latestSampledBattery?.batteryPowerW
                )
                sampled = await vitalsSampler.sample(
                    preloadedThermalPower: preservedThermal,
                    includeThermalPower: false,
                    lightweightClosedMode: closedLightweight,
                    includeGPU: prefs.showMenuBarGPU && !prefs.menuBarDotOnly,
                    includeNetwork: prefs.showMenuBarNetwork && !prefs.menuBarDotOnly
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

            if batteryFreshlySampled {
                await enforceBatteryPolicyIfNeeded(telemetry: latestSampledBattery)
            }
            if plan.smcOptions.contains(.socTemp) && plan.smcOptions.contains(.fans) {
                await enforceFanCurveIfNeeded(sampledTempC: sampled.socPeakTempC, currentFans: latestSampledFans, at: now)
            }
            recomputeTelemetryAnomalies()
        } while pendingVitalsRefresh && isPopoverOpen && !Task.isCancelled
    }

    @discardableResult
    private func applySampledBattery(_ result: BatteryReadResult, forcePublish: Bool) -> Bool {
        let resolution = batteryPresenceTracker.record(result, previousTelemetry: latestSampledBattery)
        latestSampledBattery = resolution.telemetry
        updateActiveBatteryOverrideFlag()
        if resolution.shouldPublish,
           forcePublish || shouldPublishClosedBattery(from: self.battery, to: resolution.telemetry) {
            if self.battery != resolution.telemetry {
                self.battery = resolution.telemetry
            }
        }
        if resolution.telemetry?.isExternalConnected == true && !prefs.snoozedAnomalyUntilAC.isEmpty {
            prefs.snoozedAnomalyUntilAC = []
        }
        if KeepAwakePolicy.shouldAutoReleaseForLowBattery(
            telemetry: resolution.telemetry,
            isActive: keepAwakeState != nil
        ) {
            stopKeepAwake(reason: .lowBattery(percent: resolution.telemetry?.chargePercent ?? KeepAwakePolicy.lowBatteryAutoReleasePercent))
        }
        return resolution.isFreshPresent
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

    private func batteryDecision(
        for battery: BatteryTelemetry, limitEnabled: Bool, topUp: Bool? = nil
    ) -> BatteryChargeController.Action {
        BatteryChargeController.decide(
            telemetry: battery,
            limitEnabled: limitEnabled,
            limitPercent: prefs.chargeLimitPercent,
            hysteresis: prefs.chargeHysteresisPercent,
            isTopUpActive: topUp ?? isTopUpActive,
            isDischargeActive: isDischargeActive
        )
    }

    private func enforceBatteryPolicyIfNeeded(telemetry: BatteryTelemetry? = nil) async {
        guard hardwareControlEnabled, helperIsReady, !isApplyingBattery,
              !isManagingHelper,
              let bat = telemetry ?? latestSampledBattery ?? battery else { return }
        guard prefs.chargeLimitEnabled || isTopUpActive || isDischargeActive || bat.isAdapterInhibitedSMC else { return }

        let now = Date()
        if let last = lastBatteryEnforceAt, now.timeIntervalSince(last) < 10 { return }
        lastBatteryEnforceAt = now

        let limitEnabled = prefs.chargeLimitEnabled
        let action = batteryDecision(for: bat, limitEnabled: limitEnabled)
        guard action != .none else { return }
        refreshAlDenteStatus()
        guard !isAlDenteRunning else { return }
        isApplyingBattery = true
        defer { isApplyingBattery = false }
        if await applyBatteryDecision(action, limitEnabled: limitEnabled) {
            if batteryActionIsError { batteryActionMessage = nil }
            batteryActionIsError = false
        }
        await refreshBatteryOnlyAsync()
    }

    private func applyBatteryDecision(
        _ action: BatteryChargeController.Action, limitEnabled: Bool, interactive: Bool = false
    ) async -> Bool {
        switch action {
        case .none:
            return true
        case .allowCharging, .pauseCharging:
            return batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                action == .allowCharging, allowInteractiveFallback: interactive, language: language
            ))
        case .enableDischarge:
            return batteryCommandSucceeded(await SystemActions.applyBatteryDischarge(
                true, allowInteractiveFallback: interactive, language: language
            ))
        case .disableDischarge(let allow), .completeDischarge(let allow):
            guard batteryCommandSucceeded(await SystemActions.applyBatteryDischarge(
                false, allowInteractiveFallback: interactive, language: language
            )) else { return false }
            isDischargeActive = false
            return batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                allow, allowInteractiveFallback: interactive, language: language
            ))
        case .completeTopUp:
            if limitEnabled {
                guard batteryCommandSucceeded(await SystemActions.applyBatteryChargeAllowed(
                    false, allowInteractiveFallback: interactive, language: language
                )) else { return false }
            }
            isTopUpActive = false
            return true
        }
    }

    private func enforceFanCurveIfNeeded(
        sampledTempC: Double? = nil,
        currentFans: [FanInfo]? = nil,
        at now: Date = Date()
    ) async {
        // Always consume the freshest raw sampled temperature & fans rather than debounced closed-UI `vitals`.
        // Use only this tick's temperature. `vitals` can intentionally retain a previously published value.
        let resolvedTempC = sampledTempC
        let resolvedFans = currentFans ?? (latestSampledFans.isEmpty ? fans : latestSampledFans)
        guard hardwareControlEnabled, prefs.fanAutoCurveEnabled, !isApplyingFan, !isManagingHelper,
              helperIsReady, !resolvedFans.isEmpty else {
            return
        }

        if let last = lastFanCurveCheckAt, now.timeIntervalSince(last) < 6 {
            return
        }
        lastFanCurveCheckAt = now

        guard let tempC = resolvedTempC else {
            let isCurrentlyManual = resolvedFans.contains { $0.mode == .manual }
            guard FanCurveController.shouldRestoreAfterTemperatureFailure(
                fanAutoCurveEnabled: prefs.fanAutoCurveEnabled,
                isCurrentlyManual: isCurrentlyManual
            ) else { return }

            isApplyingFan = true
            let result = await SystemActions.applyFanControl(
                request: .restoreAuto(fanIndex: nil), allowInteractiveFallback: false, language: language
            )
            isApplyingFan = false
            switch result {
            case .success:
                lastCurveAppliedPercent = nil
                fanActionMessage = t("fans.msg.restored")
                fanActionIsError = false
                refreshFansOnly()
            case .failure(let error):
                fanActionMessage = error.localizedDescription
                fanActionIsError = true
            }
            return
        }

        let decision = FanCurveController.evaluate(
            tempC: tempC,
            startTempC: prefs.fanCurveStartTempC,
            highTempC: prefs.fanCurveHighTempC,
            highPercent: prefs.fanCurveHighPercent,
            isCurrentlyManual: hasManualFans,
            lastAppliedPercent: lastCurveAppliedPercent
        )

        guard decision != .keepCurrent else { return }
        isApplyingFan = true
        defer { isApplyingFan = false }
        let result: Result<String, ActionError>
        let appliedPercent: Double?
        switch decision {
        case .keepCurrent:
            return
        case .restoreAuto:
            result = await SystemActions.applyFanControl(
                request: .restoreAuto(fanIndex: nil), allowInteractiveFallback: false, language: language
            )
            appliedPercent = nil
        case .setPercent(let pct):
            let targets = FanCurveController.targets(for: resolvedFans, percent: pct)
            result = await SystemActions.applyFanBatch(targets, allowInteractiveFallback: false, language: language)
            appliedPercent = pct
        }
        switch result {
        case .success:
            lastCurveAppliedPercent = appliedPercent
            if fanActionIsError { fanActionMessage = nil }
            fanActionIsError = false
        case .failure(let error):
            fanActionMessage = error.localizedDescription
            fanActionIsError = true
        }
        let smc = self.smcClient
        if let readFans = await Task.detached(priority: .userInitiated, operation: { try? smc.readFans() }).value {
            applySampledFans(readFans, forcePublish: isPopoverOpen)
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

    private func refreshHelperStatusAsync(force: Bool = false) {
        if isCheckingHelper {
            if force {
                pendingHelperRecheck = true
            }
            return
        }
        isCheckingHelper = true
        pendingHelperRecheck = false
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
            if self.pendingHelperRecheck {
                self.pendingHelperRecheck = false
                self.refreshHelperStatusAsync(force: false)
            }
        }
    }

    private func refreshHelperStatus() {
        refreshHelperStatusAsync(force: true)
    }

    private func scheduleFullProcessRefreshIfStale(delayMs: Int) {
        let stale = processTreeRoots.isEmpty
            || (lastFullProcessSampleAt.map { Date().timeIntervalSince($0) > 5.5 } ?? true)
        guard stale else { return }

        pendingTabRefreshTask?.cancel()
        pendingTabRefreshTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.hasActiveFullProcessConsumer else { return }
            let stillStale = self.processTreeRoots.isEmpty
                || (self.lastFullProcessSampleAt.map { Date().timeIntervalSince($0) > 5.0 } ?? true)
            if stillStale {
                await self.requestFullProcessRefresh(force: false)
            }
        }
    }

    private func requestFullProcessRefresh(force: Bool, bypassPopoverGuard: Bool = false) async {
        if !bypassPopoverGuard && !isPopoverOpen {
            return
        }
        if !force, let inFlight = inFlightFullProcessTask {
            await inFlight.value
            return
        }
        if force {
            inFlightFullProcessTask?.cancel()
        }

        let token = commitGuard.beginFullSample()
        inFlightFullProcessRequestID = token.requestID
        let task = Task { [weak self] in
            guard let self else { return }
            self.isSamplingProcesses = true
            defer {
                if self.inFlightFullProcessRequestID == token.requestID {
                    self.isSamplingProcesses = false
                    self.inFlightFullProcessTask = nil
                }
            }

            let outcome = await self.processMonitor.sampleFullProcessesOutcome()
            guard !Task.isCancelled else { return }

            switch outcome {
            case .complete(let full):
                var computed: ((roots: [ProcessNode], ancestorChainByPID: [Int32: [ProcessEntry]]), DerivedProcessDisplay)?
                var builtSortRevision: UInt64 = 0
                var builtDisplayInputRevision: UInt64 = 0

                // Build tree + display off-main-thread; if sort mode flips mid-build, retry against the newest sort revision.
                for _ in 0..<3 {
                    let sortRev = self.commitGuard.sortRevision
                    let displayRev = self.commitGuard.displayInputRevision
                    let sortByCPU = (self.processSortMode == .cpu)
                    let isTree = (self.processViewMode == .tree)
                    let query = self.processSearchQuery
                    let expanded = self.expandedProcessPIDs
                    let inspected = self.inspectedProcessPID
                    let runaway = self.prefs.runawayThresholdSeconds
                    let lang = self.language

                    let built = await Task.detached(priority: .userInitiated) {
                        let tree = ProcessTreeBuilder.buildTree(from: full, sortByCPU: sortByCPU)
                        let derived = ProcessDisplayDeriver.derive(
                            isTreeMode: isTree,
                            sortByCPU: sortByCPU,
                            query: query,
                            roots: tree.roots,
                            flatEntries: full,
                            ancestorChainByPID: tree.ancestorChainByPID,
                            expandedPIDs: expanded,
                            inspectedPID: inspected,
                            runawayThresholdSeconds: runaway,
                            language: lang
                        )
                        return (tree, derived)
                    }.value
                    guard !Task.isCancelled else { return }

                    computed = built
                    builtSortRevision = sortRev
                    builtDisplayInputRevision = displayRev
                    if self.commitGuard.sortRevision == sortRev {
                        break
                    }
                }

                guard let finalComputed = computed else { return }
                let sortStillCurrent = (self.commitGuard.sortRevision == builtSortRevision)

                guard self.commitGuard.commitFullSample(
                    token: token,
                    isPopoverOpen: bypassPopoverGuard || self.isPopoverOpen,
                    builtSortRevision: builtSortRevision
                ) else {
                    return
                }

                // Cancel any older sort-only rebuild targeting a superseded snapshot.
                self.inFlightTreeRebuildTask?.cancel()
                self.inFlightTreeRebuildTask = nil

                self.topProcesses = full
                self.backgroundUserProcesses = full
                self.processTreeRoots = finalComputed.0.roots
                self.ancestorChainByPID = finalComputed.0.ancestorChainByPID
                self.lastFullProcessSampleAt = Date()
                self.pruneExitedForceKillTargets(livePIDs: Set(full.map(\.pid)))

                if !sortStillCurrent {
                    // Sort mode kept flipping during retries: schedule a clean rebuild against the committed snapshot.
                    self.rebuildProcessTree()
                } else if self.commitGuard.canCommitBundledDisplay(displayInputRevision: builtDisplayInputRevision) {
                    self.inFlightProcessDeriveTask?.cancel()
                    self.inFlightProcessDeriveTask = nil
                    self.commitGuard.markBundledDisplayCommitted(displayInputRevision: builtDisplayInputRevision)
                    if self.derivedProcessDisplay != finalComputed.1 {
                        self.derivedProcessDisplay = finalComputed.1
                    }
                } else {
                    self.scheduleProcessDisplayDerivation(debounceMs: 0)
                }

                self.recomputeHighEnergyApps()
                self.recomputeTelemetryAnomalies()

            case .degradedLightweight(let light):
                // Preserve the previous full process tree & timestamp when `/bin/ps` fails or times out.
                self.backgroundUserProcesses = light
                self.recomputeTelemetryAnomalies()
            }
        }
        inFlightFullProcessTask = task
        await task.value
    }

    private func refreshLightweightProcessesOnce() async {
        guard !isSamplingProcesses else { return }
        isSamplingProcesses = true
        defer { isSamplingProcesses = false }

        let light = await processMonitor.sampleLightweightUserProcesses()
        self.backgroundUserProcesses = light
        recomputeTelemetryAnomalies()
    }

    private func rebuildProcessTree() {
        inFlightTreeRebuildTask?.cancel()
        let entries = topProcesses
        guard !entries.isEmpty else {
            let token = commitGuard.beginSortRebuild()
            _ = commitGuard.commitSortRebuild(token: token)
            commitGuard.markBundledDisplayCommitted(displayInputRevision: token.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        let sortByCPU = (processSortMode == .cpu)
        let isTree = (processViewMode == .tree)
        let query = processSearchQuery
        let expanded = expandedProcessPIDs
        let inspected = inspectedProcessPID
        let runaway = prefs.runawayThresholdSeconds
        let lang = language
        let token = commitGuard.beginSortRebuild()

        inFlightTreeRebuildTask = Task { [weak self] in
            let computed = await Task.detached(priority: .userInitiated) {
                let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: sortByCPU)
                let derived = ProcessDisplayDeriver.derive(
                    isTreeMode: isTree,
                    sortByCPU: sortByCPU,
                    query: query,
                    roots: tree.roots,
                    flatEntries: entries,
                    ancestorChainByPID: tree.ancestorChainByPID,
                    expandedPIDs: expanded,
                    inspectedPID: inspected,
                    runawayThresholdSeconds: runaway,
                    language: lang
                )
                return (tree, derived)
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.commitGuard.commitSortRebuild(token: token) else {
                return
            }
            self.inFlightTreeRebuildTask = nil
            self.processTreeRoots = computed.0.roots
            self.ancestorChainByPID = computed.0.ancestorChainByPID
            if self.commitGuard.canCommitBundledDisplay(displayInputRevision: token.displayInputRevision) {
                self.inFlightProcessDeriveTask?.cancel()
                self.inFlightProcessDeriveTask = nil
                self.commitGuard.markBundledDisplayCommitted(displayInputRevision: token.displayInputRevision)
                if self.derivedProcessDisplay != computed.1 {
                    self.derivedProcessDisplay = computed.1
                }
            } else {
                // Search query, view mode, expand/inspect, language, or runaway threshold changed mid-sort:
                // re-derive against the freshly sorted tree instead of committing stale pre-change rows.
                self.scheduleProcessDisplayDerivation(debounceMs: 0)
            }
            self.recomputeHighEnergyApps()
        }
    }

    private func deriveProcessDisplaySynchronouslyIfFast() {
        guard !topProcesses.isEmpty || !processTreeRoots.isEmpty else {
            commitGuard.markBundledDisplayCommitted(displayInputRevision: commitGuard.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        // If a sort rebuild is in flight, defer to it so we never derive rows against an about-to-be-replaced sort order.
        guard inFlightTreeRebuildTask == nil else {
            return
        }
        let isTree = (processViewMode == .tree)
        let trimmed = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if isTree && trimmed.isEmpty {
            // Fast path: flattening top 50 tree roots with no search takes <0.1ms and avoids flicker on chevron click.
            inFlightProcessDeriveTask?.cancel()
            inFlightProcessDeriveTask = nil
            let currentRev = commitGuard.displayInputRevision
            let next = ProcessDisplayDeriver.derive(
                isTreeMode: true,
                sortByCPU: processSortMode == .cpu,
                query: "",
                roots: processTreeRoots,
                flatEntries: topProcesses,
                ancestorChainByPID: ancestorChainByPID,
                expandedPIDs: expandedProcessPIDs,
                inspectedPID: inspectedProcessPID,
                runawayThresholdSeconds: prefs.runawayThresholdSeconds,
                language: language
            )
            commitGuard.markBundledDisplayCommitted(displayInputRevision: currentRev)
            if derivedProcessDisplay != next {
                derivedProcessDisplay = next
            }
        } else {
            scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }

    private func scheduleProcessDisplayDerivation(debounceMs: Int) {
        inFlightProcessDeriveTask?.cancel()
        guard !processTreeRoots.isEmpty || !topProcesses.isEmpty else {
            commitGuard.markBundledDisplayCommitted(displayInputRevision: commitGuard.displayInputRevision)
            derivedProcessDisplay = .empty
            return
        }
        // If a sort rebuild is currently running, it will detect the bumped displayInputRevision upon commit
        // and immediately re-derive against the newly sorted roots.
        guard inFlightTreeRebuildTask == nil else {
            inFlightProcessDeriveTask = nil
            return
        }

        let token = commitGuard.beginDisplayDerivation()
        let isTree = (processViewMode == .tree)
        let sortByCPU = (processSortMode == .cpu)
        let query = processSearchQuery
        let roots = processTreeRoots
        let flat = topProcesses
        let chains = ancestorChainByPID
        let expanded = expandedProcessPIDs
        let inspected = inspectedProcessPID
        let runaway = prefs.runawayThresholdSeconds
        let lang = language

        inFlightProcessDeriveTask = Task { [weak self] in
            if debounceMs > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMs))
                guard !Task.isCancelled else { return }
            }
            let derived = await Task.detached(priority: .userInitiated) {
                ProcessDisplayDeriver.derive(
                    isTreeMode: isTree,
                    sortByCPU: sortByCPU,
                    query: query,
                    roots: roots,
                    flatEntries: flat,
                    ancestorChainByPID: chains,
                    expandedPIDs: expanded,
                    inspectedPID: inspected,
                    runawayThresholdSeconds: runaway,
                    language: lang
                )
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.commitGuard.commitDisplayDerivation(token: token) else {
                return
            }
            self.inFlightProcessDeriveTask = nil
            if self.derivedProcessDisplay != derived {
                self.derivedProcessDisplay = derived
            }
        }
    }

    private func shouldPublishClosedVitals(from prev: SystemVitals?, to next: SystemVitals) -> Bool {
        guard let prev else { return true }
        if prefs.menuBarDotOnly { return false }
        if prefs.showMenuBarCPU && Int(prev.cpuTotalPercent.rounded()) != Int(next.cpuTotalPercent.rounded()) {
            return true
        }
        if prefs.showMenuBarGPU, prev.gpuUtilizationPercent?.rounded() != next.gpuUtilizationPercent?.rounded() { return true }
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
        if prefs.showMenuBarNetwork {
            if SaumFormat.compactMenuBarRate(prev.netRxBytesPerSec) != SaumFormat.compactMenuBarRate(next.netRxBytesPerSec)
                || SaumFormat.compactMenuBarRate(prev.netTxBytesPerSec) != SaumFormat.compactMenuBarRate(next.netTxBytesPerSec) {
                return true
            }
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
            for app in running {
                let pid = app.processIdentifier
                if let name = app.localizedName, !name.isEmpty {
                    localizedByPID[pid] = name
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
                isAlDenteRunning: Self.containsAlDente(running)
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

        // Publish each audit branch independently as soon as it finishes so slow `launchctl print` calls
        // never delay listening ports or large-log updates.
        let startupTask = Task { [weak self] in
            let result = await LaunchdAuditor.auditSnapshot(printBudgetSeconds: 3.5)
            guard !Task.isCancelled, let self else { return }
            self.applyStartupAudit(result)
        }

        let portsTask = Task { [weak self] in
            let result = await NetworkLogAuditor.auditListeningPortsSnapshot()
            guard !Task.isCancelled, let self else { return }
            self.portsAuditIncomplete = !result.isComplete
            if (result.isComplete || self.listeningPorts.isEmpty) && self.listeningPorts != result.entries {
                self.listeningPorts = result.entries
                self.refreshPortsLogsWarningCount()
                self.recomputeAuditAnomalies()
            }
            let now = Date()
            self.lastPortsAuditAt = now
            self.lastAuditAt = now
        }

        let logsTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                NetworkLogAuditor.scanUserLargeLogsSnapshot(minSizeBytes: 50 * 1024 * 1024)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.logsAuditIncomplete = !result.isComplete
            if (result.isComplete || self.largeLogs.isEmpty) && self.largeLogs != result.entries {
                self.largeLogs = result.entries
                self.refreshPortsLogsWarningCount()
                self.recomputeAuditAnomalies()
            }
            let now = Date()
            self.lastLogsAuditAt = now
            self.lastAuditAt = now
        }

        await startupTask.value
        await portsTask.value
        await logsTask.value
    }

    func applyStartupAudit(_ result: AuditSnapshot<StartupItem>) {
        startupAuditIncomplete = !result.isComplete
        if startupItems != result.entries {
            startupItems = result.entries
            startupWarningCount = result.entries.filter { $0.issue.hasProblem }.count
            recomputeAuditAnomalies()
        }
        let now = Date()
        lastStartupAuditAt = now
        lastAuditAt = now
    }

    private func refreshPortsLogsWarningCount() {
        let exposed = listeningPorts.filter(\.needsNetworkWarning).count
        let bloated = largeLogs.filter { $0.sizeBytes >= 100 * 1024 * 1024 }.count
        let next = exposed + bloated
        if portsLogsWarningCount != next {
            portsLogsWarningCount = next
        }
    }

    private func recomputeAuditAnomalies() {
        cachedAuditAnomalies = AnomalyEngine.evaluateAuditAnomalies(
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            language: language
        )
        publishMergedAnomalies()
    }

    private func recomputeTelemetryAnomalies() {
        let procsForEval = backgroundUserProcesses.isEmpty ? topProcesses : backgroundUserProcesses
        cachedTelemetryAnomalies = AnomalyEngine.evaluateTelemetryAnomalies(
            vitals: latestSampledVitals ?? vitals,
            processes: procsForEval,
            runawayThresholdSeconds: prefs.runawayThresholdSeconds,
            highDiskWriteAlertMBPerSec: prefs.highDiskWriteAlertMBPerSec,
            language: language
        )
        publishMergedAnomalies()
    }

    private func publishMergedAnomalies() {
        let now = Date()
        let isAC = (latestSampledBattery ?? battery)?.isExternalConnected == true
        let bootID = AnomalyEngine.currentBootSessionID

        var nextPrefs = prefs
        if nextPrefs.snoozedAnomalyUntil.values.contains(where: { $0 <= now }) {
            nextPrefs.snoozedAnomalyUntil = nextPrefs.snoozedAnomalyUntil.filter { $0.value > now }
        }
        if nextPrefs.snoozedAnomalyUntilReboot.values.contains(where: { $0 != bootID }) {
            nextPrefs.snoozedAnomalyUntilReboot = nextPrefs.snoozedAnomalyUntilReboot.filter { $0.value == bootID }
        }
        if isAC && !nextPrefs.snoozedAnomalyUntilAC.isEmpty {
            nextPrefs.snoozedAnomalyUntilAC = []
        }
        if nextPrefs != prefs {
            prefs = nextPrefs
            return
        }

        let evaluation = AnomalyEngine.merge(
            telemetry: cachedTelemetryAnomalies,
            audit: cachedAuditAnomalies
        )
        let filtered = AnomalyEngine.filter(
            anomalies: evaluation.anomalies,
            mutedKeys: Set(prefs.mutedAnomalyKeys),
            snoozedUntil: prefs.snoozedAnomalyUntil,
            snoozedUntilReboot: prefs.snoozedAnomalyUntilReboot,
            currentBootSessionID: bootID,
            snoozedUntilAC: Set(prefs.snoozedAnomalyUntilAC),
            isExternalPowerConnected: isAC,
            now: now
        )

        if self.healthLevel != filtered.level {
            self.healthLevel = filtered.level
        }
        if self.criticalAnomalyCount != filtered.criticalCount {
            self.criticalAnomalyCount = filtered.criticalCount
        }
        if self.warningAnomalyCount != filtered.warningCount {
            self.warningAnomalyCount = filtered.warningCount
        }
        if self.anomalies != filtered.active {
            self.anomalies = filtered.active
        }
        if self.suppressedAnomalies != filtered.suppressed {
            self.suppressedAnomalies = filtered.suppressed
        }

        let nextProcessesLevel = filtered.active
            .filter { $0.category == .cpu }
            .map(\.severity)
            .max()
        let nextStartupLevel = filtered.active
            .filter { $0.category == .startup }
            .map(\.severity)
            .max()
        let nextPortsLogsLevel = filtered.active
            .filter { $0.category == .network || $0.category == .logs }
            .map(\.severity)
            .max()

        if self.processesAlertLevel != nextProcessesLevel {
            self.processesAlertLevel = nextProcessesLevel
        }
        if self.startupAlertLevel != nextStartupLevel {
            self.startupAlertLevel = nextStartupLevel
        }
        if self.portsLogsAlertLevel != nextPortsLogsLevel {
            self.portsLogsAlertLevel = nextPortsLogsLevel
        }

        if prefs.notificationsEnabled {
            NotificationManager.shared.notifyIfNeeded(anomalies: filtered.active)
        }
        if prefs.notchIslandEnabled && prefs.notchNotificationMode != .off {
            forwardNotchAlertsIfNeeded(anomalies: filtered.active)
        }
    }

    private func forwardNotchAlertsIfNeeded(anomalies: [Anomaly], cooldownSeconds: TimeInterval = 600, now: Date = Date()) {
        lastNotchAlertAt = lastNotchAlertAt.filter { now.timeIntervalSince($0.value) < max(cooldownSeconds, 60) }
        for anomaly in anomalies where anomaly.severity >= .warning {
            if let prev = lastNotchAlertAt[anomaly.id], now.timeIntervalSince(prev) < cooldownSeconds {
                continue
            }
            lastNotchAlertAt[anomaly.id] = now
            onNotchAlertNotification?(anomaly)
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
                totalEnergyImpact: node.totalEnergyImpact,
                totalRSSBytes: node.totalRSSBytes,
                totalProcessCount: node.totalProcessCount,
                ancestorNames: node.ancestorNames
            )
        }
        return nil
    }

    private func matchesQuery(_ entry: ProcessEntry, query: String) -> Bool {
        ProcessDisplayDeriver.matchesQuery(entry, query: query)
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
