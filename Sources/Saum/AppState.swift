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
        case overview, processes, battery, fans, startup, ports
        public var id: String { rawValue }
    }
    public enum ProcessSortMode: String, CaseIterable, Identifiable {
        case cpu, ram
        public var id: String { rawValue }
    }
    public enum ProcessViewMode: String, CaseIterable, Identifiable {
        case tree, flat
        public var id: String { rawValue }
    }

    static let languageDefaultsKey = "Saum.language"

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
    public var cpuHistory: [TrendSample] = []
    public var memoryHistory: [TrendSample] = []
    public var topProcesses: [ProcessEntry] = []
    public var processTreeRoots: [ProcessNode] = []
    public internal(set) var derivedProcessDisplay: DerivedProcessDisplay = .empty { didSet { recordProcessHoverRows() } }
    @ObservationIgnored var processHoverOrder: ProcessHoverOrder?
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
    public internal(set) var suppressedAnomalies: [Anomaly] = []
    public var healthLevel: HealthLevel = .healthy
    public internal(set) var criticalAnomalyCount = 0
    public internal(set) var warningAnomalyCount = 0
    public internal(set) var startupWarningCount = 0
    public internal(set) var portsLogsWarningCount = 0
    public internal(set) var processesAlertLevel: HealthLevel?
    public internal(set) var startupAlertLevel: HealthLevel?
    public internal(set) var portsLogsAlertLevel: HealthLevel?

    public var isPopoverOpen = false
    var isDisplaySleeping = false
    @ObservationIgnored var sleepWakeObservers: [NSObjectProtocol] = []
    public var lastUpdated: Date?
    public var lastAuditAt: Date?
    public internal(set) var lastStartupAuditAt: Date?
    public internal(set) var lastPortsAuditAt: Date?
    public internal(set) var lastLogsAuditAt: Date?
    public internal(set) var lastCacheAuditAt: Date?
    public internal(set) var startupAuditIncomplete = false
    public internal(set) var portsAuditIncomplete = false
    public internal(set) var logsAuditIncomplete = false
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
    var temporarilyRevealedTabs: Set<Tab> = []
    public var processSortMode: ProcessSortMode = .cpu {
        didSet {
            guard processSortMode != oldValue else { return }
            clearProcessHoverOrder()
            rebuildProcessTree()
        }
    }
    public var processViewMode: ProcessViewMode = .tree {
        didSet {
            guard processViewMode != oldValue else { return }
            clearProcessHoverOrder()
            commitGuard.noteDisplayInputChanged()
            scheduleProcessDisplayDerivation(debounceMs: 0)
        }
    }
    public var processSearchQuery = "" {
        didSet {
            guard processSearchQuery != oldValue else { return }
            clearProcessHoverOrder()
            commitGuard.noteDisplayInputChanged()
            let isCleared = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            scheduleProcessDisplayDerivation(debounceMs: isCleared ? 0 : 60)
        }
    }
    public var focusedProcessPID: Int32?
    public var recentlyLocatedProcessPID: Int32?
    @ObservationIgnored var processSpotlightTask: Task<Void, Never>?
    @ObservationIgnored public internal(set) var expandedProcessPIDs: Set<Int32> = []
    @ObservationIgnored public internal(set) var inspectedProcessPID: Int32?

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
    enum SettingsSection: String { case general, monitoring, menuBar, appearance, notch, clipboard }
    var selectedSettingsSection: SettingsSection = UserDefaults.standard.string(forKey: "settings.selectedSection").flatMap(SettingsSection.init(rawValue:)) ?? .general {
        didSet {
            guard selectedSettingsSection != oldValue else { return }
            if !suppressPreferencesPersistence { UserDefaults.standard.set(selectedSettingsSection.rawValue, forKey: "settings.selectedSection") }
            onSettingsSectionChanged?(selectedSettingsSection)
        }
    }
    public var memoryReclaim = MemoryReclaimUIState()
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
    func openSettings(section: SettingsSection? = nil) {
        if let section { selectedSettingsSection = section }
        let wasOpen = showSettings
        showSettings = true
        if wasOpen { onSettingsVisibilityChanged?(true) }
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
    public internal(set) var hasManualFans = false
    public internal(set) var hasActiveBatteryOverride = false
    public var isAlDenteRunning = false
    public var batteryActionMessage: String?
    public var batteryActionIsError = false
    public var isApplyingBattery = false

    public var actionFeedback: String?
    public var actionFeedbackIsError = false
    public internal(set) var isRequestingNotificationAuthorization = false
    public internal(set) var notificationAuthorizationMessage: String?
    public internal(set) var launchAtLoginMessage: String?

    public var launchAtLogin = false
    public var showQuitFanGuard = false

    // Software Updates (GitHub Releases — Stable / Beta)
    public let installedReleaseInfo = InstalledReleaseInfo.fromBundle()
    public var updateCheckState: AppUpdateCheckState = .idle
    @ObservationIgnored var updateCheckTask: Task<Void, Never>?
    @ObservationIgnored var autoUpdateStartupTask: Task<Void, Never>?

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
    @ObservationIgnored var onBatteryTelemetrySampled: ((BatteryTelemetry?) -> Void)?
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
    @ObservationIgnored var lastNotchAlertAt: [String: Date] = [:]
    let vitalsSampler = VitalsSampler()
    let processMonitor = ProcessMonitor(cpuThresholdPercent: 85.0)
    let smcClient = SMCClient()
    @ObservationIgnored var vitalsTask: Task<Void, Never>?
    @ObservationIgnored var processTask: Task<Void, Never>?
    @ObservationIgnored var auditTask: Task<Void, Never>?
    @ObservationIgnored var inFlightFullProcessTask: Task<Void, Never>?
    @ObservationIgnored var inFlightFullProcessRequestID: UInt64 = 0
    @ObservationIgnored var inFlightTreeRebuildTask: Task<Void, Never>?
    @ObservationIgnored var inFlightProcessDeriveTask: Task<Void, Never>?
    @ObservationIgnored var pendingTabRefreshTask: Task<Void, Never>?
    @ObservationIgnored var pendingVitalsRefreshTask: Task<Void, Never>?
    public internal(set) var terminatingPIDs: Set<Int32> = []
    public internal(set) var forceKillEligibleTargetsByPID: [Int32: SystemActions.ProcessTerminationTarget] = [:]
    @ObservationIgnored var terminationMonitorTasks: [Int32: Task<Void, Never>] = [:]
    @ObservationIgnored let processExitWatcher = ProcessExitWatcher()
    public internal(set) var watchedExitProcessesByPID: [Int32: WatchedProcessInfo] = [:]
    public internal(set) var keepAwakeState: KeepAwakeState?
    @ObservationIgnored var keepAwakeAssertionsEnabled = true
    @ObservationIgnored let keepAwakeAssertionManager = KeepAwakeAssertionManager()
    @ObservationIgnored var keepAwakeExpiryTask: Task<Void, Never>?
    @ObservationIgnored var keepAwakeProcessWatchToken: UUID?
    @ObservationIgnored public var suppressPreferencesPersistence = false
    @ObservationIgnored var motionBindings: MotionBindings?
    @ObservationIgnored var hardwareControlEnabled = true
    @ObservationIgnored var keepOverridesOnTermination = false
    @ObservationIgnored var pendingPrefsSaveTask: Task<Void, Never>?
    @ObservationIgnored var cacheScanTask: Task<Void, Never>?
    @ObservationIgnored var cacheScanCancelFlag: OSAllocatedUnfairLock<Bool>?
    @ObservationIgnored var cacheScanID: UUID?
    @ObservationIgnored var commitGuard = ProcessSnapshotCommitGuard()
    @ObservationIgnored var backgroundUserProcesses: [ProcessEntry] = []
    @ObservationIgnored var backgroundProcessSnapshot: BackgroundProcessSnapshotState = .unsampled
    @ObservationIgnored var cachedAuditAnomalies: [Anomaly] = []
    @ObservationIgnored var cachedTelemetryAnomalies: [Anomaly] = []
    @ObservationIgnored var internalCPUHistory: [TrendSample] = []
    @ObservationIgnored var internalMemoryHistory: [TrendSample] = []
    @ObservationIgnored var latestSampledVitals: SystemVitals?
    @ObservationIgnored var latestSampledBattery: BatteryTelemetry?
    @ObservationIgnored var latestSampledFans: [FanInfo] = []
    @ObservationIgnored var batteryPresenceTracker = BatteryPresenceTracker()
    var batteryPresence: BatteryPresence { batteryPresenceTracker.presence }
    @ObservationIgnored var lastVitalsSampleAt: Date?
    @ObservationIgnored var lastCompletedVitalsProbePlan: HardwareProbePlan?
    @ObservationIgnored var lastHardwareSMCSampleAt: Date?
    @ObservationIgnored var lastBatteryPowerSampleAt: Date?
    @ObservationIgnored var lastFansHardwareSampleAt: Date?
    @ObservationIgnored var lastFullProcessSampleAt: Date?
    @ObservationIgnored var lastHelperCheckAt: Date?
    @ObservationIgnored var isSamplingVitals = false
    @ObservationIgnored var pendingVitalsRefresh = false
    @ObservationIgnored var isSamplingProcesses = false
    @ObservationIgnored var isSamplingAudits = false
    @ObservationIgnored var isCheckingHelper = false
    @ObservationIgnored var pendingHelperRecheck = false
    @ObservationIgnored var lastBatteryEnforceAt: Date?
    @ObservationIgnored var lastFanCurveCheckAt: Date?
    var lastCurveAppliedPercent: Double?
    var isFanCurveDrivingFans: Bool {
        prefs.fanAutoCurveEnabled && hasManualFans && lastCurveAppliedPercent != nil
    }

    struct RunningAppsSnapshot {
        let regularPIDs: Set<Int32>
        let regularBundleNames: Set<String>
        let localizedByPID: [Int32: String]
        let isAlDenteRunning: Bool
    }
    @ObservationIgnored var cachedRunningApps: RunningAppsSnapshot?
    @ObservationIgnored var workspaceLaunchObserver: NSObjectProtocol?
    @ObservationIgnored var workspaceTermObserver: NSObjectProtocol?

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
        let configured: [Tab?] = [.overview, prefs.showProcessesTab ? .processes : nil, prefs.showBatteryTab ? .battery : nil,
            prefs.showFansTab ? .fans : nil, prefs.showStartupTab ? .startup : nil, prefs.showPortsTab ? .ports : nil]
        return SessionTabVisibility.tabs(ordered: Tab.allCases, configured: configured.compactMap { $0 }, temporarilyRevealed: temporarilyRevealedTabs)
    }

    public var helperIsReady: Bool {
        isSMCHelperInstalled && hasCheckedHelperVersion && !SMCHelperProtocol.needsUpgrade(installedVersion: helperVersion)
    }

    public var helperNeedsUpgrade: Bool {
        isSMCHelperInstalled && hasCheckedHelperVersion && !helperIsReady
    }

    var hasActiveFullProcessConsumer: Bool {
        guard isPopoverOpen && !showSettings else { return false }
        if memoryReclaim.isPresented { return true }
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
        return processTreeRoots.compactMap { ProcessDisplayDeriver.filterNode($0, query: query) }
    }

    public var sortedFlatProcesses: [ProcessEntry] {
        let query = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = query.isEmpty ? topProcesses : topProcesses.filter { ProcessDisplayDeriver.matchesQuery($0, query: query) }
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
        if !open { clearTransientActionFeedback() }
        if open {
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
            if selectedTab == .battery, !processTreeRoots.isEmpty {
                recomputeHighEnergyApps()
            }
            rescheduleProcessLoop()
            let now = Date()
            let helperStale = lastHelperCheckAt.map { now.timeIntervalSince($0) > 60 } ?? true
            if helperStale {
                refreshHelperStatusAsync()
            }

            triggerForegroundVitalsRefreshIfNeeded(delayMs: 180)
        } else {
            memoryReclaim.resetForPopoverClose()
            cancelPendingForegroundRefreshTasks()
            rescheduleProcessLoop()
            _ = preservingSettings
            showQuitFanGuard = false
        }
    }
    private func cancelPendingForegroundRefreshTasks() {
        pendingTabRefreshTask?.cancel()
        pendingTabRefreshTask = nil
        pendingVitalsRefreshTask?.cancel()
        pendingVitalsRefreshTask = nil
        inFlightFullProcessTask?.cancel()
        inFlightFullProcessTask = nil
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
        memoryReclaim.releaseClosedCaches()
        temporarilyRevealedTabs.removeAll()
        if !visibleTabs.contains(selectedTab) { selectedTab = visibleTabs.first ?? .overview }
        cancelPendingForegroundRefreshTasks()
        inFlightTreeRebuildTask?.cancel()
        inFlightTreeRebuildTask = nil
        inFlightProcessDeriveTask?.cancel()
        inFlightProcessDeriveTask = nil
        commitGuard.invalidateOnReclaim()
        topProcesses.removeAll(keepingCapacity: false)
        let retained = backgroundUserProcesses.filter { $0.cpuPercent >= 20.0 || $0.sustainedHighCPUSeconds > 0 }
        backgroundUserProcesses = retained
        if case .sampled(_, let ts) = backgroundProcessSnapshot { backgroundProcessSnapshot = .sampled(retained, ts) }
        Task { [processMonitor] in await processMonitor.trimIdleCaches() }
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

    func schedulePreferencesSave() {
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
            temporarilyRevealedTabs.insert(.ports)
            selectedPortsSection = .logs
            selectedTab = .ports
        case .none:
            switch anomaly.category {
            case .cpu:
                temporarilyRevealedTabs.insert(.processes)
                selectedTab = .processes
                processSortMode = .cpu
            case .memory:
                inspectMemoryConsumers()
            case .disk:
                inspectDiskCaches()
            case .startup:
                temporarilyRevealedTabs.insert(.startup)
                selectedTab = .startup
                showOnlyStartupIssues = true
            case .network:
                temporarilyRevealedTabs.insert(.ports)
                selectedPortsSection = .ports
                selectedTab = .ports
            case .logs:
                temporarilyRevealedTabs.insert(.ports)
                selectedPortsSection = .logs
                selectedTab = .ports
            case .fans:
                temporarilyRevealedTabs.insert(.fans)
                selectedTab = .fans
            case .battery:
                temporarilyRevealedTabs.insert(.battery)
                selectedTab = .battery
            }
        }
    }

    public func jumpToAlertsOverview() {
        showSettings = false
        selectedTab = .overview
    }

    public func inspectMemoryConsumers() {
        temporarilyRevealedTabs.insert(.processes)
        processSortMode = .ram
        selectedTab = .processes
    }

    public func inspectDiskCaches() {
        temporarilyRevealedTabs.insert(.ports)
        prefs.showCacheScannerInPorts = true
        selectedPortsSection = .caches
        selectedTab = .ports
        if !isScanningCaches && !hasScannedCaches {
            scanDevCachesNow()
        }
    }

    public func inspectStartupItem(id: String) {
        temporarilyRevealedTabs.insert(.startup)
        if let item = startupItems.first(where: { $0.id == id }) {
            showOnlyStartupIssues = item.issue.hasProblem
        }
        focusedStartupItemID = id
        selectedTab = .startup
    }

    public func inspectListeningPort(id: String) {
        temporarilyRevealedTabs.insert(.ports)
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

    func clearSnoozeRules(for muteKey: String, in targetPrefs: inout UserPreferences) {
        targetPrefs.snoozedAnomalyUntil.removeValue(forKey: muteKey)
        targetPrefs.snoozedAnomalyUntilReboot.removeValue(forKey: muteKey)
        targetPrefs.snoozedAnomalyUntilAC.removeAll { $0 == muteKey }
    }

    public func disableStartupItemByID(_ id: String) {
        guard let item = startupItems.first(where: { $0.id == id }), item.enablement == .enabled else { return }
        toggleStartupItem(item)
    }

    public func inspectProcessTree(pid: Int32) {
        temporarilyRevealedTabs.insert(.processes)
        focusedProcessPID = pid
        processViewMode = .tree
        selectedTab = .processes
    }

}
