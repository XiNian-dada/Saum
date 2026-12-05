import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Automated in-process UI stress & CPU/memory profiler invoked ONLY when launched with `--ui-bench`
/// (or `--ui-bench=<scenario>`). Separates monotonic wall time, `RUSAGE_SELF` CPU, `RUSAGE_CHILDREN` CPU,
/// peak physical footprint, delivered event rate, and natural vs forced idle memory reclaim.
@MainActor
final class UIBenchmarkRunner {
    private struct PhaseMetric: Encodable {
        let name: String
        let wallSeconds: Double
        let selfUserMs: Double
        let selfSysMs: Double
        let selfCPUPercent: Double
        let childUserMs: Double
        let childSysMs: Double
        let childCPUPercent: Double
        let fpBeforeMB: Double
        let fpAfterMB: Double
        let fpPeakMB: Double
        let note: String
    }

    private struct NaturalReclaimSample: Encodable {
        let elapsedSeconds: Int
        let footprintMB: Double
        let processTreeRoots: Int
        let popoverAlive: Bool
    }

    private struct NaturalReclaimReport: Encodable {
        let preCloseMB: Double
        let preCloseRoots: Int
        let samples: [NaturalReclaimSample]
        let rootsClearedAt13s: Bool
        let popoverReleasedAt13s: Bool
        let reclaimVerified: Bool
    }

    private struct RUsageSnapshot {
        let selfUser: Double
        let selfSys: Double
        let childUser: Double
        let childSys: Double
    }

    @MainActor
    struct FeatureHooks {
        let statusBarButton: () -> NSStatusBarButton?
        func statusBarWidthProvider() -> CGFloat { statusBarButton()?.image?.size.width ?? 0 }
        let setYieldSpace: (Bool) -> Void
        let toggleOverflowBar: () -> Void
        let overflowPanelViewProvider: () -> NSView?
        let shelfScanFinished: () -> Bool
        let setShelfBenchPointer: (NSPoint?) -> Void
        let verifyUnavailableOverflowTarget: () async -> Bool
        let syncNotchState: () -> Void
        let isNotchPanelAlive: () -> Bool
        let isNotchIgnoringMouseEvents: () -> Bool
        let notchPanelViewProvider: () -> NSView?
        let notchController: () -> NotchIslandController?
        let settingsPreviewPhase: () -> NotchIslandPhase?
        let settingsPreviewController: () -> NotchIslandController?
        let endSettingsPreview: () -> Void
        let expandNotch: () -> Void
        let collapseNotch: () -> Void
        let previewNotchHoverPeek: () -> Void
        let previewNotchFocusHUD: () -> Void
        let previewNotchSchedulePeek: () -> Void
        let injectNotchSample: (Bool, [CalendarEventSummary]) -> Void
        let previewNotchNotificationStack: (Int) -> Void
        let notchMenuBarClearanceProvider: () -> (islandMinX: CGFloat, islandMaxX: CGFloat, statusMinX: CGFloat, statusMaxX: CGFloat)?
        let openOnboarding: (OnboardingStep) -> Void
        let selectOnboardingStep: (OnboardingStep) -> Void
        let closeOnboarding: () -> Void
        let onboardingWindowProvider: () -> NSWindow?
        let isOnboardingAlive: () -> Bool
        let settingsWindowProvider: () -> NSWindow?
        let isSettingsWindowAlive: () -> Bool
    }

    private let appState: AppState
    private let popoverProvider: () -> NSPopover?
    private let openAction: () -> Void
    private let closeAction: () -> Void
    private let reclaimAction: () async -> Void
    private let beforeExit: () async -> Void
    private let featureHooks: FeatureHooks?
    private let captureDirectory: URL?
    private var recordedMetrics: [PhaseMetric] = []

    init(
        appState: AppState,
        popoverProvider: @escaping () -> NSPopover?,
        openAction: @escaping () -> Void,
        closeAction: @escaping () -> Void,
        reclaimAction: @escaping () async -> Void,
        beforeExit: @escaping () async -> Void = {},
        featureHooks: FeatureHooks? = nil,
        captureDirectory: URL? = nil
    ) {
        self.appState = appState
        self.popoverProvider = popoverProvider
        self.openAction = openAction
        self.closeAction = closeAction
        self.reclaimAction = reclaimAction
        self.beforeExit = beforeExit
        self.featureHooks = featureHooks
        self.captureDirectory = captureDirectory
    }

    func run(filter: String?) async {
        let pid = getpid()
        var exitStatus: Int32 = 0
        log("UI_BENCH_START pid=\(pid) filter=\(filter ?? "all")")

        // Open popover and let real async AppState samplers (vitals, 950+ processes, battery, fans) populate.
        try? await Task.sleep(for: .milliseconds(200))
        openAction()
        await waitUntilDataReady(timeout: 5.0)
        try? await Task.sleep(for: .milliseconds(400))

        let rootCount = appState.processTreeRoots.count
        let procCount = appState.processTreeRoots.reduce(0) { $0 + $1.totalProcessCount }
        let maxChildren = appState.processTreeRoots.map(\.children.count).max() ?? 0
        let batW = appState.battery?.systemPowerW.map { String(format: "%.1fW", $0) } ?? "nil"
        log("DATA_READY roots=\(rootCount) procs=\(procCount) maxChildren=\(maxChildren) battery=\(appState.battery != nil)(\(batW)) fans=\(appState.fans.count) startup=\(appState.startupItems.count) ports=\(appState.listeningPorts.count)")

        func shouldRun(_ name: String) -> Bool {
            guard let filter, !filter.isEmpty, filter != "all" else { return true }
            return filter == name
        }

        // 1. Open Popover Idle (Overview tab open, live 2.5s vitals + 6s process sampling running, no input)
        if shouldRun("open_idle") || filter == "overview_steady" {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(400))
            await measure("1_open_overview_idle") {
                try? await Task.sleep(for: .seconds(4))
                return "live_sampling_no_input"
            }
        }

        if filter == "overview_steady" {
            for interval in 1...6 {
                await measure("overview_steady_\(interval)") {
                    try? await Task.sleep(for: .seconds(10))
                    return "no_input"
                }
            }
        }

        // 2a. Realistic cursor sweep over Overview (mouseMoved + real hit-tested HoverBackdropNSView enter/exit)
        if shouldRun("hover_overview") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(300))
            await measure("2a_overview_cursor_sweep") {
                guard let pop = popoverProvider(),
                      let popWin = pop.contentViewController?.view.window,
                      let contentView = pop.contentViewController?.view else { return "no_window" }
                let hoverViews = collectHoverViews(in: contentView)
                let bounds = contentView.bounds
                var currentHover: HoverBackdropNSView?
                var hoverTransitions = 0
                let ticks = 360
                let sweepStart = monotonicSeconds()
                for i in 0..<ticks {
                    let t = Double(i) / Double(ticks)
                    let x = 24.0 + (bounds.width - 48.0) * (0.5 + 0.48 * sin(t * 24.0))
                    let y = 24.0 + (bounds.height - 48.0) * (0.5 + 0.48 * cos(t * 17.0))
                    let pt = NSPoint(x: x, y: y)
                    if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: pt) {
                        popWin.sendEvent(ev)
                        let hit = hitHoverView(atWindowPoint: pt, in: hoverViews)
                        if hit !== currentHover {
                            currentHover?.mouseExited(with: ev)
                            hit?.mouseEntered(with: ev)
                            currentHover = hit
                            hoverTransitions += 1
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(8))
                }
                let actualHz = Double(ticks) / max(0.001, monotonicSeconds() - sweepStart)
                if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: .zero) {
                    currentHover?.mouseExited(with: ev)
                }
                return String(format: "hoverViews=%d transitions=%d ticks=%d actualHz=%.1f", hoverViews.count, hoverTransitions, ticks, actualHz)
            }
        }

        // 2b. Stress ALL HoverBackdropNSView enter/exit directly (worst-case rapid zig-zag over rows)
        if shouldRun("hover_calayer") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(300))
            await measure("2b_hover_calayer_zigzag") {
                guard let contentView = popoverProvider()?.contentViewController?.view else { return "no_content_view" }
                let hoverViews = collectHoverViews(in: contentView)
                guard !hoverViews.isEmpty else { return "hoverViews=0" }
                let dummyEvent = makeMouseEvent(window: contentView.window, type: .mouseMoved, point: .zero)
                let ticks = 360
                let sweepStart = monotonicSeconds()
                for i in 0..<ticks {
                    let prev = hoverViews[(i + hoverViews.count - 1) % hoverViews.count]
                    let curr = hoverViews[i % hoverViews.count]
                    if let ev = dummyEvent {
                        prev.mouseExited(with: ev)
                        curr.mouseEntered(with: ev)
                    }
                    try? await Task.sleep(for: .milliseconds(8))
                }
                let actualHz = Double(ticks) / max(0.001, monotonicSeconds() - sweepStart)
                if let ev = dummyEvent {
                    hoverViews.forEach { $0.mouseExited(with: ev) }
                }
                return String(format: "hoverViews=%d ticks=%d actualHz=%.1f", hoverViews.count, ticks, actualHz)
            }
        }

        // 2c. mouseMoved sweep ONLY over top Liquid Glass chrome (header glass buttons + interactive glass TabBar)
        if shouldRun("hover_glass_chrome") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(300))
            await measure("2c_mouseMoved_top_glass") {
                guard let popWin = popoverProvider()?.contentViewController?.view.window else { return "no_window" }
                let bounds = popWin.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 480, height: 610)
                let ticks = 360
                let sweepStart = monotonicSeconds()
                for i in 0..<ticks {
                    let t = Double(i) / Double(ticks)
                    let x = 20.0 + (bounds.width - 40.0) * (0.5 + 0.48 * sin(t * 30.0))
                    let y = bounds.height - 16.0 - 85.0 * (0.5 + 0.48 * cos(t * 19.0))
                    if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: NSPoint(x: x, y: y)) {
                        popWin.sendEvent(ev)
                    }
                    try? await Task.sleep(for: .milliseconds(8))
                }
                let actualHz = Double(ticks) / max(0.001, monotonicSeconds() - sweepStart)
                return String(format: "ticks=%d actualHz=%.1f", ticks, actualHz)
            }
        }

        // 3a. Sequential sweep across all 6 tabs (verifies bounded 2-Tab LRU memory footprint)
        if shouldRun("tab_switch") {
            let tabs = appState.visibleTabs
            await measure("3a_tab_sweep_all6_tabs") {
                var switches = 0
                var maxCachedTabs = 0
                var deckObservations = 0
                for tab in tabs {
                    appState.selectedTab = tab
                    switches += 1
                    try? await Task.sleep(for: .milliseconds(220))
                    if let root = popoverProvider()?.contentViewController?.view,
                       let deck = tabDeck(in: root) {
                        deckObservations += 1
                        maxCachedTabs = max(maxCachedTabs, deck.subviews.count)
                    }
                }
                let lruVerified = deckObservations == tabs.count && maxCachedTabs == 2
                if !lruVerified { exitStatus = 2 }
                return "tabs=\(tabs.count) switches=\(switches) maxCachedTabs=\(maxCachedTabs) lruVerified=\(lruVerified)"
            }

            // 3b. Rapid real-world bounce between Overview <-> Processes (12 switches hitting 2-Tab LRU)
            await measure("3b_tab_bounce_overview_procs_12x") {
                var switches = 0
                let pair: [AppState.Tab] = [.overview, .processes]
                for i in 0..<12 {
                    appState.selectedTab = pair[i % 2]
                    switches += 1
                    try? await Task.sleep(for: .milliseconds(220))
                }
                return "switches=\(switches)"
            }
        }

        // 4. Battery Tab Open with live GPU PowerFlowView + real battery telemetry + cursor sweep
        if shouldRun("battery_flow") {
            appState.selectedTab = .battery
            try? await Task.sleep(for: .milliseconds(400))
            await measure("4_battery_powerflow_plus_hover") {
                guard let pop = popoverProvider(),
                      let popWin = pop.contentViewController?.view.window,
                      let contentView = pop.contentViewController?.view else { return "no_window" }
                let hoverViews = collectHoverViews(in: contentView)
                let bounds = contentView.bounds
                var currentHover: HoverBackdropNSView?
                let ticks = 360
                let sweepStart = monotonicSeconds()
                for i in 0..<ticks {
                    let t = Double(i) / Double(ticks)
                    let x = 30.0 + (bounds.width - 60.0) * (0.5 + 0.45 * sin(t * 16.0))
                    let y = 120.0 + 360.0 * (0.5 + 0.45 * cos(t * 13.0))
                    let pt = NSPoint(x: x, y: y)
                    if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: pt) {
                        popWin.sendEvent(ev)
                        let hit = hitHoverView(atWindowPoint: pt, in: hoverViews)
                        if hit !== currentHover {
                            currentHover?.mouseExited(with: ev)
                            hit?.mouseEntered(with: ev)
                            currentHover = hit
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(8))
                }
                let actualHz = Double(ticks) / max(0.001, monotonicSeconds() - sweepStart)
                if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: .zero) {
                    currentHover?.mouseExited(with: ev)
                }
                return String(format: "hoverViews=%d battery=%d%% ticks=%d actualHz=%.1f", hoverViews.count, appState.battery?.chargePercent ?? -1, ticks, actualHz)
            }
        }

        // 5a. Processes Tab: REAL 950+ processes, verified expand/collapse state flips + hover sweep
        if shouldRun("processes_stress") {
            appState.selectedTab = .processes
            appState.processViewMode = .tree
            try? await Task.sleep(for: .milliseconds(500))
            await measure("5a_processes_expand_collapse_hover") {
                guard let pop = popoverProvider(),
                      let popWin = pop.contentViewController?.view.window,
                      let contentView = pop.contentViewController?.view else { return "no_window" }
                let roots = appState.processTreeRoots
                let multiRoot = roots.prefix(8).first(where: { !$0.children.isEmpty })
                let targetPID = multiRoot?.entry.pid ?? 0
                let multiName = multiRoot?.entry.name ?? "none"
                let multiChildren = multiRoot?.children.count ?? 0

                var flips = 0
                var minRows = Int.max
                var maxRows = 0
                for _ in 0..<20 {
                    if targetPID > 0 {
                        let beforeExpanded = appState.expandedProcessPIDs.contains(targetPID)
                        appState.toggleProcessExpanded(pid: targetPID)
                        let afterExpanded = appState.expandedProcessPIDs.contains(targetPID)
                        if beforeExpanded != afterExpanded {
                            flips += 1
                        }
                    }
                    let rowCount = appState.derivedProcessDisplay.rows.count
                    minRows = min(minRows, rowCount)
                    maxRows = max(maxRows, rowCount)

                    let hoverViews = collectHoverViews(in: contentView).filter { !$0.trackingAreas.isEmpty }
                    var cur: HoverBackdropNSView?
                    for j in 0..<10 {
                        let y = 90.0 + 320.0 * Double(j) / 10.0
                        let mpt = NSPoint(x: 220, y: y)
                        if let mv = makeMouseEvent(window: popWin, type: .mouseMoved, point: mpt) {
                            popWin.sendEvent(mv)
                            let hit = hitHoverView(atWindowPoint: mpt, in: hoverViews)
                            if hit !== cur {
                                cur?.mouseExited(with: mv)
                                hit?.mouseEntered(with: mv)
                                cur = hit
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(8))
                    }
                    if let mv = makeMouseEvent(window: popWin, type: .mouseMoved, point: .zero) {
                        cur?.mouseExited(with: mv)
                    }
                }
                return "verifiedFlips=\(flips)/20 target=\(multiName)(\(multiChildren)ch) rows=\(minRows)..\(maxRows) roots=\(roots.count)"
            }

            // 5b. Processes search input & mode switch off-main-thread latency (revision-verified commit + presentation)
            await measure("5b_processes_search_and_flat_mode") {
                let queries = ["a", "ap", "app", "helper", "sys", ""]
                var debouncedModelMs: [Double] = []
                var debouncedFrameMs: [Double] = []
                var clearModelMs: [Double] = []
                var clearFrameMs: [Double] = []
                var timeouts = 0

                for mode in [AppState.ProcessViewMode.tree, .flat] {
                    appState.processViewMode = mode
                    let modeTarget = appState.currentDisplayInputRevision
                    let modeDeadline = monotonicSeconds() + 0.5
                    while monotonicSeconds() < modeDeadline && appState.committedDisplayInputRevision < modeTarget {
                        try? await Task.sleep(for: .milliseconds(2))
                    }
                    for q in queries {
                        let t0 = monotonicSeconds()
                        appState.processSearchQuery = q
                        let targetRev = appState.currentDisplayInputRevision
                        let deadline = t0 + 0.5
                        var committed = false
                        while monotonicSeconds() < deadline {
                            if appState.committedDisplayInputRevision >= targetRev {
                                committed = true
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(2))
                        }
                        let modelMs = (monotonicSeconds() - t0) * 1000.0
                        if !committed {
                            timeouts += 1
                        }
                        // Force AppKit/CoreAnimation layout + commit pass to capture presentation work separately.
                        if let popWin = popoverProvider()?.contentViewController?.view.window {
                            popWin.layoutIfNeeded()
                            popWin.displayIfNeeded()
                        }
                        CATransaction.flush()
                        let frameMs = (monotonicSeconds() - t0) * 1000.0

                        if q.isEmpty {
                            clearModelMs.append(modelMs)
                            clearFrameMs.append(frameMs)
                        } else {
                            debouncedModelMs.append(modelMs)
                            debouncedFrameMs.append(frameMs)
                        }
                    }
                }
                appState.processSearchQuery = ""
                appState.processViewMode = .tree
                let debModelSorted = debouncedModelMs.sorted()
                let debFrameSorted = debouncedFrameMs.sorted()
                let clrModelSorted = clearModelMs.sorted()
                let p50Model = debModelSorted[debModelSorted.count / 2]
                let p95Model = debModelSorted[min(debModelSorted.count - 1, Int(Double(debModelSorted.count - 1) * 0.95))]
                let maxModel = debModelSorted.last ?? 0
                let p50Frame = debFrameSorted[debFrameSorted.count / 2]
                let p95Frame = debFrameSorted[min(debFrameSorted.count - 1, Int(Double(debFrameSorted.count - 1) * 0.95))]
                let clearMax = clrModelSorted.last ?? 0
                return String(
                    format: "debounced=%d model(p50=%.1f p95=%.1f max=%.1fms) frame(p50=%.1f p95=%.1fms) clear(n=%d max=%.1fms) timeouts=%d",
                    debouncedModelMs.count, p50Model, p95Model, maxModel, p50Frame, p95Frame, clearModelMs.count, clearMax, timeouts
                )
            }

            await measure("5c_locate_process_from_stale_search") {
                let revision = appState.currentDisplayInputRevision
                let clearDeadline = monotonicSeconds() + 1
                while appState.committedDisplayInputRevision < revision && monotonicSeconds() < clearDeadline {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                let visiblePIDs = Set(appState.derivedProcessDisplay.rows.map(\.id))
                guard let target = appState.processTreeRoots.reversed()
                    .first(where: { !visiblePIDs.contains($0.entry.pid) })?.entry.pid else {
                    exitStatus = 2
                    return "verified=false reason=no_hidden_process"
                }
                appState.processSearchQuery = "saum-bench-no-match"
                let staleRevision = appState.currentDisplayInputRevision
                let staleDeadline = monotonicSeconds() + 1
                while appState.committedDisplayInputRevision < staleRevision && monotonicSeconds() < staleDeadline {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                let staleSearchCommitted = appState.committedDisplayInputRevision >= staleRevision &&
                    appState.derivedProcessDisplay.rows.isEmpty
                appState.inspectProcessTree(pid: target)
                let deadline = monotonicSeconds() + 2
                var verified = false
                while monotonicSeconds() < deadline {
                    let display = appState.derivedProcessDisplay
                    verified = appState.processSearchQuery == "pid:\(target)" &&
                        display.inspectedEntry?.pid == target &&
                        display.rows.contains { $0.id == target && $0.isInspected }
                    if verified { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                if !verified || !staleSearchCommitted { exitStatus = 2 }
                await capturePopoverSnapshot(filename: "03_process_location.png")
                appState.processSearchQuery = ""
                return "verified=\(verified) staleSearchCommitted=\(staleSearchCommitted) target=\(target)"
            }
        }

        // 6. Rapid Popover Open/Close Cycle (10 cycles with 0.20s entrance animation)
        if shouldRun("popover_open_close") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(250))
            await measure("6_popover_open_close_10x") {
                let cycles = 10
                for _ in 0..<cycles {
                    closeAction()
                    try? await Task.sleep(for: .milliseconds(220))
                    openAction()
                    try? await Task.sleep(for: .milliseconds(280))
                }
                return "cycles=\(cycles)"
            }
        }

        // 7. Realistic warm menu-bar user check: separately records wall time, self CPU, and child CPU
        if shouldRun("self_tree_check") {
            closeAction()
            try? await Task.sleep(for: .seconds(4))
            await appState.refreshAllNowForBench()
            try? await Task.sleep(for: .seconds(2))

            let ru0 = currentRUsage()
            let t0 = monotonicSeconds()
            openAction()
            try? await Task.sleep(for: .milliseconds(300))
            let ruOpen = currentRUsage()

            appState.selectedTab = .processes
            try? await Task.sleep(for: .milliseconds(500))
            let ruSwitch = currentRUsage()

            let tRefresh0 = monotonicSeconds()
            await appState.refreshAllNowForBench()
            let refreshWallMs = (monotonicSeconds() - tRefresh0) * 1000.0
            let ruRefresh = currentRUsage()
            let totalWall = max(0.001, monotonicSeconds() - t0)

            let openSelfMs = ((ruOpen.selfUser - ru0.selfUser) + (ruOpen.selfSys - ru0.selfSys)) * 1000.0
            let switchSelfMs = ((ruSwitch.selfUser - ruOpen.selfUser) + (ruSwitch.selfSys - ruOpen.selfSys)) * 1000.0
            let refreshSelfMs = ((ruRefresh.selfUser - ruSwitch.selfUser) + (ruRefresh.selfSys - ruSwitch.selfSys)) * 1000.0
            let refreshChildMs = ((ruRefresh.childUser - ruSwitch.childUser) + (ruRefresh.childSys - ruSwitch.childSys)) * 1000.0
            log(String(
                format: "SELF_BREAKDOWN openSelf=%.1fms switchSelf=%.1fms refreshWall=%.1fms refreshSelfCPU=%.1fms refreshChildCPU=%.1fms",
                openSelfMs, switchSelfMs, refreshWallMs, refreshSelfMs, refreshChildMs
            ))
            let openSwitchSelfCPU = (openSelfMs + switchSelfMs + refreshSelfMs) / (totalWall * 1000.0) * 100.0

            let ownPID = getpid()
            func findSelf(_ nodes: [ProcessNode]) -> ProcessNode? {
                for n in nodes {
                    if n.entry.pid == ownPID { return n }
                    if let hit = findSelf(n.children) { return hit }
                }
                return nil
            }
            if let selfNode = findSelf(appState.processTreeRoots) {
                log(String(
                    format: "SELF_TREE_CHECK pid=%d totalCount=%d children=%d reportedCPU=%.1f%% measuredSelfWindowCPU=%.2f%% totalRSS=%@",
                    selfNode.entry.pid,
                    selfNode.totalProcessCount,
                    selfNode.children.count,
                    selfNode.totalCPUPercent,
                    openSwitchSelfCPU,
                    SaumFormat.bytes(selfNode.totalRSSBytes)
                ))
            } else {
                log("SELF_TREE_CHECK not_found")
            }
        }

        // 9. Alerts & Settings UI (alert mute/snooze/restore + language hot-switch + settings cards)
        if shouldRun("alerts_settings") {
            let savedPrefs = appState.prefs
            let savedLang = appState.language
            appState.selectedTab = .overview
            appState.showSettings = false
            openAction()
            try? await Task.sleep(for: .milliseconds(350))
            await capturePopoverSnapshot(filename: "01_overview_alerts.png")

            await measure("9_alerts_and_settings_ui") {
                // Exercise alert mute -> snooze -> restore round-trip without persisting to UserDefaults
                var alertOps = 0
                if let sampleAlert = appState.anomalies.first {
                    let countBefore = appState.anomalies.count
                    appState.muteAnomaly(sampleAlert)
                    try? await Task.sleep(for: .milliseconds(60))
                    if appState.anomalies.count < countBefore { alertOps += 1 }
                    appState.unmuteAnomalyKey(sampleAlert.muteKey)
                    try? await Task.sleep(for: .milliseconds(60))
                    appState.snoozeAnomaly(sampleAlert, duration: 3600)
                    try? await Task.sleep(for: .milliseconds(60))
                    if appState.anomalies.count < countBefore { alertOps += 1 }
                    appState.restoreAllSuppressedAnomalies()
                    try? await Task.sleep(for: .milliseconds(60))
                }

                appState.showSettings = true
                try? await Task.sleep(for: .milliseconds(320))
                appState.prefs.notchIslandEnabled = true
                appState.prefs.menuBarShelfMode = .bartenderBar
                appState.prefs.menuBarUseHideBarrier = true
                featureHooks?.syncNotchState()
                try? await Task.sleep(for: .milliseconds(250))

                let settingsWindow = featureHooks?.settingsWindowProvider()
                let settingsVerified = settingsWindow?.isVisible == true && appState.showSettings
                if !settingsVerified { exitStatus = 2 }
                if let settingsWindow {
                    await captureWindowSnapshot(settingsWindow, filename: "02_settings_shelf_notch.png")
                }

                let savedSection = appState.selectedSettingsSection
                appState.selectedSettingsSection = .notch
                if appState.hasHardwareNotchScreen, let hooks = featureHooks {
                    appState.prefs.notchShowLyrics = true
                    for effect in NotchPreviewEffect.allCases {
                        appState.onPreviewNotchEffect?(effect)
                        let expected: NotchIslandPhase = switch effect {
                        case .hover: .hoverPeek
                        case .expand: .expanded
                        case .collapse: .collapsed
                        case .schedule, .countdown: .schedulePeek
                        case .usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval, .displayConnect, .displayDisconnect: .usbConnection
                        case .headphonesConnect, .airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect: .audioConnection
                        case .airPodsCaseOpen, .airPodsPro3CaseOpen, .airPodsPro1CaseOpen, .airPodsGen4CaseOpen, .airPodsGen3CaseOpen,
                             .airPodsGen1_2CaseOpen, .airPodsMaxShowcase, .powerbeatsPro2CaseOpen, .beatsEarbudsCaseOpen,
                             .beatsSoloBudsCaseOpen, .beatsStudioBudsPlusCaseOpen, .beatsHeadphonesShowcase,
                             .beatsSolo4Showcase, .beatsFlexShowcase, .beatsPillShowcase: .airPodsShowcase
                        case .weatherSunny, .weatherRainCold: .weatherGreeting
                        case .volumeUp, .volumeMute, .brightnessDisplay: .volumeHUD
                        case .batteryLimitReached, .batteryLow, .bluetoothKeyboard, .bluetoothMouse, .networkHotspot, .networkOffline,
                             .privacyCamera, .privacyMic, .privacyScreenRecording, .timerComplete, .processExited, .keepAwakeLowBattery, .airPodsListeningMode: .systemEvent
                        case .dropShelf: .dropShelf
                        case .nowPlaying: .nowPlaying
                        case .notification, .notificationPair, .notificationBurst, .alert: .notificationStack
                        default: .focusHUD
                        }
                        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                        while hooks.settingsPreviewPhase() != expected, ContinuousClock.now < deadline {
                            try? await Task.sleep(for: .milliseconds(12))
                        }
                        if hooks.settingsPreviewPhase() != expected || !appState.showSettings || hooks.settingsWindowProvider()?.isVisible != true {
                            log("UI_BENCH_ASSERT_FAIL preview=\(effect) phase=\(String(describing: hooks.settingsPreviewPhase())) settings=\(appState.showSettings) settingsWinVisible=\(hooks.settingsWindowProvider()?.isVisible == true)")
                            exitStatus = 2
                        }
                        if [.weatherSunny, .weatherRainCold].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.weatherWingWidth == nil {
                                log("UI_BENCH_ASSERT_FAIL preview=\(effect) collapsed into crowded below-notch layout")
                                exitStatus = 2
                            }
                            try? await Task.sleep(for: .milliseconds(360))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_weather_\(effect.rawValue).png")
                            }
                        }
                        if [.volumeUp, .volumeMute, .brightnessDisplay].contains(effect), let preview = hooks.settingsPreviewController() {
                            try? await Task.sleep(for: .milliseconds(680))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_vol_\(effect.rawValue).png")
                            }
                        }
                        if [.batteryLimitReached, .batteryLow, .keepAwakeLowBattery, .bluetoothKeyboard, .bluetoothMouse, .networkHotspot, .networkOffline, .privacyCamera, .privacyMic, .privacyScreenRecording, .timerComplete, .processExited, .airPodsListeningMode].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.systemEventWingWidth == nil {
                                log("UI_BENCH_ASSERT_FAIL preview=\(effect) collapsed into crowded below-notch layout")
                                exitStatus = 2
                            }
                            try? await Task.sleep(for: .milliseconds(380))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_sys_\(effect.rawValue).png")
                            }
                            if effect == .privacyScreenRecording {
                                preview.collapse()
                                try? await Task.sleep(for: .milliseconds(220))
                                if !preview.model.showsPrivacyDotOnRightEar || !preview.model.privacySensorSnapshot.screenRecordingActive {
                                    log("UI_BENCH_ASSERT_FAIL privacyScreenRecording collapsed resting red dot inactive")
                                    exitStatus = 2
                                }
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_privacy_red_dot.png")
                                }
                                preview.previewExpand()
                                try? await Task.sleep(for: .milliseconds(280))
                                if preview.model.phase != .expanded || !preview.model.privacySensorSnapshot.screenRecordingActive {
                                    log("UI_BENCH_ASSERT_FAIL privacyScreenRecording expanded pill state invalid")
                                    exitStatus = 2
                                }
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_privacy_expanded_recording.png")
                                }
                                preview.previewCollapse()
                                try? await Task.sleep(for: .milliseconds(180))
                                preview.model.privacySensorSnapshot = PrivacySensorSnapshot()
                            }
                        }
                        if effect == .dropShelf, let preview = hooks.settingsPreviewController() {
                            // Verify isolated clipboard image paste (Cmd+V pipeline) without touching NSPasteboard.general.
                            let pb = NSPasteboard(name: NSPasteboard.Name("com.leeinx.saum.bench.paste.\(UUID().uuidString)"))
                            pb.clearContents()
                            let rep = NSBitmapImageRep(
                                bitmapDataPlanes: nil,
                                pixelsWide: 64,
                                pixelsHigh: 64,
                                bitsPerSample: 8,
                                samplesPerPixel: 4,
                                hasAlpha: true,
                                isPlanar: false,
                                colorSpaceName: .deviceRGB,
                                bytesPerRow: 0,
                                bitsPerPixel: 0
                            )
                            if let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                                NSGraphicsContext.saveGraphicsState()
                                NSGraphicsContext.current = ctx
                                NSColor(srgbRed: 0.20, green: 0.56, blue: 0.98, alpha: 1.0).setFill()
                                NSRect(x: 0, y: 0, width: 64, height: 64).fill()
                                NSColor.white.withAlphaComponent(0.92).setFill()
                                NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
                                NSGraphicsContext.restoreGraphicsState()
                                if let pngData = rep.representation(using: .png, properties: [:]) {
                                    pb.setData(pngData, forType: .png)
                                }
                            }
                            let beforeCount = preview.model.dropShelfItems.count
                            let pasted = preview.pasteFromClipboardToDropShelf(from: pb)
                            let pastedItem = preview.model.dropShelfItems.first
                            let pastedTwice = preview.pasteFromClipboardToDropShelf(from: pb)
                            let dedupOK = pasted && pastedTwice && preview.model.dropShelfItems.count == beforeCount + 1
                            let stagedExists = pastedItem.map { FileManager.default.fileExists(atPath: $0.url.path) } ?? false
                            let hasThumb = pastedItem.map { preview.model.dropShelfThumbnailIDs.contains($0.id) } ?? false
                            if !dedupOK || !stagedExists || !hasThumb {
                                log("UI_BENCH_ASSERT_FAIL dropShelf clipboard paste failed (dedupOK=\(dedupOK) stagedExists=\(stagedExists) hasThumb=\(hasThumb))")
                                exitStatus = 2
                            }
                            try? await Task.sleep(for: .milliseconds(360))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_drop_\(effect.rawValue).png")
                            }
                            if let pastedItem {
                                preview.removeDropShelfItem(id: pastedItem.id)
                                if FileManager.default.fileExists(atPath: pastedItem.url.path) {
                                    log("UI_BENCH_ASSERT_FAIL dropShelf managed temp clipboard file was not cleaned on remove")
                                    exitStatus = 2
                                }
                            }
                            pb.releaseGlobally()
                        }
                        if effect == .nowPlaying, let preview = hooks.settingsPreviewController() {
                            if !preview.model.showLyrics {
                                log("UI_BENCH_ASSERT_FAIL now playing preview did not enable lyrics")
                                exitStatus = 2
                            }
                            try? await Task.sleep(for: .milliseconds(360))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_music_\(effect.rawValue).png")
                            }
                        }
                        if [.usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval, .displayConnect, .displayDisconnect].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.usbLayout?.usesWings != true {
                                log("UI_BENCH_ASSERT_FAIL preview=\(effect) collapsed into crowded below-notch layout")
                                exitStatus = 2
                            }
                            if effect == .usbDrive {
                                guard preview.model.usbNotice?.kind == .storageConnected else { exitStatus = 2; continue }
                                let readyDeadline = ContinuousClock.now.advanced(by: .seconds(2))
                                while preview.model.usbNotice?.isVolume != true, ContinuousClock.now < readyDeadline {
                                    try? await Task.sleep(for: .milliseconds(25))
                                }
                            }
                            guard preview.model.usbNotice?.isVolume == (effect == .usbDrive) else { exitStatus = 2; continue }
                            if effect == .displayConnect, let view = preview.panelContentViewForBench {
                                let t0 = ContinuousClock.now
                                for ms in [40, 130, 220, 340] {
                                    try? await Task.sleep(until: t0.advanced(by: .milliseconds(ms)), clock: .continuous)
                                    captureViewSnapshot(view, filename: "02_usb_displayConnect_\(ms).png")
                                }
                            } else {
                                try? await Task.sleep(for: .milliseconds(480))
                            }
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_usb_\(effect.rawValue).png")
                            }
                            if effect == .usbIPhone {
                                for tag in ["notch", "se", "classic"] {
                                    appState.onPreviewNotchEffect?(.usbIPhone)
                                    try? await Task.sleep(for: .milliseconds(480))
                                    if let view = hooks.settingsPreviewController()?.panelContentViewForBench {
                                        captureViewSnapshot(view, filename: "02_usb_iPhone_\(tag).png")
                                    }
                                }
                            } else if effect == .usbIPad {
                                for tag in ["mini", "home"] {
                                    appState.onPreviewNotchEffect?(.usbIPad)
                                    try? await Task.sleep(for: .milliseconds(480))
                                    if let view = hooks.settingsPreviewController()?.panelContentViewForBench {
                                        captureViewSnapshot(view, filename: "02_usb_iPad_\(tag).png")
                                    }
                                }
                            }
                        }
                        if effect == .airPodsCaseOpen, let preview = hooks.settingsPreviewController() {
                            if let dir = captureDirectory {
                                let showcaseModels: [AirPodsModel] = [
                                    .airPodsPro3, .airPodsPro2, .airPodsPro1, .airPodsGen4, .airPodsGen3, .airPodsGen1_2, .airPodsMax,
                                    .powerbeatsPro2, .powerbeatsFit, .beatsSoloBuds, .beatsStudioBudsPlus, .beatsStudioPro,
                                    .beatsSolo4, .beatsFlex, .beatsPill
                                ]
                                for m in showcaseModels {
                                    AirPodsSceneKitBuilder.renderMultiAngleVerificationSheet(
                                        for: m,
                                        to: dir.appendingPathComponent("02_audio_3D_\(m.rawValue)_angles.png")
                                    )
                                }
                            }
                            try? await Task.sleep(for: .milliseconds(520))
                            if let window = preview.panelContentViewForBench?.window {
                                await captureWindowSnapshot(window, filename: "02_audio_airPodsCaseOpen.png")
                            } else if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_airPodsCaseOpen.png")
                            }
                            // Wait for the built-in showcase -> slow turn-to-front -> shrink-to-wing handoff to complete cleanly.
                            let handoffDeadline = ContinuousClock.now.advanced(by: .seconds(4.8))
                            while preview.model.phase != .audioConnection, ContinuousClock.now < handoffDeadline {
                                try? await Task.sleep(for: .milliseconds(40))
                            }
                            if preview.model.phase != .audioConnection {
                                log("UI_BENCH_ASSERT_FAIL airPodsCaseOpen failed to hand off to audioConnection (phase=\(preview.model.phase))")
                                exitStatus = 2
                            } else {
                                try? await Task.sleep(for: .milliseconds(260))
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_audio_airPodsCaseOpen_handoff.png")
                                }
                            }
                        } else if [.airPodsMaxShowcase, .beatsEarbudsCaseOpen].contains(effect), let preview = hooks.settingsPreviewController() {
                            try? await Task.sleep(for: .milliseconds(520))
                            if let window = preview.panelContentViewForBench?.window {
                                await captureWindowSnapshot(window, filename: "02_audio_\(effect.rawValue).png")
                            } else if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue).png")
                            }
                            let handoffDeadline = ContinuousClock.now.advanced(by: .seconds(4.8))
                            while preview.model.phase != .audioConnection, ContinuousClock.now < handoffDeadline {
                                try? await Task.sleep(for: .milliseconds(40))
                            }
                            if preview.model.phase != .audioConnection {
                                log("UI_BENCH_ASSERT_FAIL \(effect.rawValue) failed to hand off to audioConnection (phase=\(preview.model.phase))")
                                exitStatus = 2
                            } else {
                                try? await Task.sleep(for: .milliseconds(260))
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue)_handoff.png")
                                }
                            }
                        } else if [
                            .airPodsPro3CaseOpen, .airPodsPro1CaseOpen, .airPodsGen4CaseOpen, .airPodsGen3CaseOpen,
                            .airPodsGen1_2CaseOpen, .powerbeatsPro2CaseOpen, .beatsSoloBudsCaseOpen,
                            .beatsStudioBudsPlusCaseOpen, .beatsHeadphonesShowcase, .beatsSolo4Showcase,
                            .beatsFlexShowcase, .beatsPillShowcase
                        ].contains(effect), let preview = hooks.settingsPreviewController() {
                            try? await Task.sleep(for: .milliseconds(480))
                            if let window = preview.panelContentViewForBench?.window {
                                await captureWindowSnapshot(window, filename: "02_audio_\(effect.rawValue).png")
                            } else if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue).png")
                            }
                        }
                        if [.airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.audioWingWidth == nil {
                                log("UI_BENCH_ASSERT_FAIL preview=\(effect) collapsed into crowded below-notch layout")
                                exitStatus = 2
                            }
                            try? await Task.sleep(for: .milliseconds(640))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue).png")
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    appState.prefs.notchShowWeatherGreeting = true
                    appState.prefs.weatherManualCity = SavedWeatherCity(name: appState.t("notch.weather.sample_city"), admin1: appState.t("notch.weather.sample_city"), country: "China", latitude: 31.2304, longitude: 121.4737)
                    try? await Task.sleep(for: .milliseconds(120))
                    if let settingsWindow = hooks.settingsWindowProvider() {
                        await captureWindowSnapshot(settingsWindow, filename: "02b_settings_animation_previews.png")
                    }
                    let dismissDeadline = ContinuousClock.now.advanced(by: .seconds(6))
                    while let phase = hooks.settingsPreviewPhase(),
                          phase == .usbConnection || phase == .audioConnection || phase == .airPodsShowcase || phase == .weatherGreeting || phase == .volumeHUD || phase == .systemEvent || phase == .dropShelf || phase == .nowPlaying,
                          ContinuousClock.now < dismissDeadline {
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                    let usbDismissed = hooks.settingsPreviewPhase() == nil || hooks.settingsPreviewPhase() == .collapsed
                    let settingsOpen = appState.showSettings && hooks.settingsWindowProvider()?.isVisible == true
                    log("USB_PREVIEW dismissed=\(usbDismissed) settingsOpen=\(settingsOpen)")
                    if !usbDismissed || !settingsOpen { exitStatus = 2 }
                }
                appState.selectedSettingsSection = savedSection
                appState.onPreviewOverflowBar?()
                appState.onToggleYieldSpace?()
                try? await Task.sleep(for: .milliseconds(200))
                if featureHooks?.settingsWindowProvider()?.isVisible != true || !appState.showSettings || !appState.isYieldingMenuBarSpace {
                    log("UI_BENCH_ASSERT_FAIL menu bar previews closed settings or failed to yield")
                    exitStatus = 2
                }
                appState.onToggleYieldSpace?()

                // Rapidly flip shelf modes & live language switching (zh-Hans <-> en)
                for mode in [MenuBarShelfMode.off, .yieldSpace, .bartenderBar, .yieldSpace] {
                    appState.prefs.menuBarShelfMode = mode
                    try? await Task.sleep(for: .milliseconds(80))
                }
                appState.language = .en
                try? await Task.sleep(for: .milliseconds(100))
                appState.language = .zhHans
                try? await Task.sleep(for: .milliseconds(100))
                appState.language = savedLang

                appState.showSettings = false
                appState.prefs = savedPrefs
                featureHooks?.syncNotchState()
                try? await Task.sleep(for: .milliseconds(200))
                let settingsClosed = !(featureHooks?.isSettingsWindowAlive() ?? false)
                if !settingsClosed { exitStatus = 2 }
                return "alertOps=\(alertOps) langSwitch=ok settingsVerified=\(settingsVerified) settingsClosed=\(settingsClosed)"
            }
        }

        if shouldRun("menubar_readouts"), let hooks = featureHooks {
            await measure("9b_menubar_readouts_settings_position") {
                let (passed, note) = await verifyMenuBarReadouts(hooks)
                if !passed { exitStatus = 2 }
                return note
            }
        }

        if shouldRun("menubar_appearance"), let hooks = featureHooks {
            await measure("9c_menubar_appearance") {
                let (passed, note) = await verifyMenuBarAppearance(hooks)
                if !passed { exitStatus = 2 }
                return note
            }
        }

        if shouldRun("shelf_idle"), let hooks = featureHooks {
            await measure("9d_shelf_idle_collapse") {
                let (passed, note) = await verifyShelfIdle(hooks)
                if !passed { exitStatus = 2 }
                return note
            }
        }

        if shouldRun("shelf_motion"), let hooks = featureHooks {
            await measure("9e_shelf_dismissal_motion") {
                let (passed, note) = await verifyShelfMotion(hooks)
                if !passed { exitStatus = 2 }
                return note
            }
        }

        // 10. Menu Bar Shelf: Force-Touch yield width reduction, hide barrier lifecycle, and Bartender-style bar
        if shouldRun("menubar_shelf"), let hooks = featureHooks {
            let savedPrefs = appState.prefs
            var yieldVerified = false
            var fallbackVerified = false
            var toggleVerified = true
            await measure("10_menubar_shelf_yield_and_bar") {
                appState.prefs.notchIslandEnabled = false
                hooks.syncNotchState()
                appState.prefs.menuBarDotOnly = false
                appState.prefs.showMenuBarCPU = true
                appState.prefs.showMenuBarMemory = true
                appState.prefs.menuBarShelfMode = .yieldSpace
                try? await Task.sleep(for: .milliseconds(220))
                let normalWidth = hooks.statusBarWidthProvider()

                var minYieldWidth = normalWidth
                for _ in 0..<6 {
                    hooks.setYieldSpace(true)
                    try? await Task.sleep(for: .milliseconds(90))
                    minYieldWidth = min(minYieldWidth, hooks.statusBarWidthProvider())
                    hooks.setYieldSpace(false)
                    try? await Task.sleep(for: .milliseconds(90))
                }
                let restoredWidth = hooks.statusBarWidthProvider()
                yieldVerified = (minYieldWidth < normalWidth - 20.0) && (abs(restoredWidth - normalWidth) <= 24.0)

                // Exercise hide barrier mount/unmount
                appState.prefs.menuBarUseHideBarrier = true
                try? await Task.sleep(for: .milliseconds(150))
                appState.prefs.menuBarUseHideBarrier = false
                try? await Task.sleep(for: .milliseconds(120))

                // Exercise Bartender-style floating overflow panel open/close cycles + snapshot
                appState.prefs.menuBarShelfMode = .bartenderBar
                var barOpen = false
                for cycle in 0..<3 {
                    hooks.toggleOverflowBar()
                    try? await Task.sleep(for: .milliseconds(cycle == 0 ? 400 : 180))
                    if let barView = hooks.overflowPanelViewProvider() {
                        barOpen = true
                        if cycle == 0 {
                            barView.window?.layoutIfNeeded()
                            barView.window?.displayIfNeeded()
                            captureViewSnapshot(barView, filename: "03_overflow_bar.png")
                            fallbackVerified = await hooks.verifyUnavailableOverflowTarget()
                            if let feedbackView = hooks.overflowPanelViewProvider() {
                                captureViewSnapshot(feedbackView, filename: "03b_overflow_click_unavailable.png")
                            }
                        }
                    }
                    toggleVerified = toggleVerified && hooks.overflowPanelViewProvider() != nil
                    hooks.toggleOverflowBar()
                    let released = await waitForShelfRelease(hooks)
                    toggleVerified = toggleVerified && released
                }
                let barReleased = hooks.overflowPanelViewProvider() == nil

                appState.prefs = savedPrefs
                hooks.setYieldSpace(false)
                return String(
                    format: "normalW=%.0f yieldW=%.0f restoredW=%.0f yieldOK=%@ barOpen=%@ barReleased=%@ fallbackVerified=%@",
                    normalWidth, minYieldWidth, restoredWidth,
                    yieldVerified ? "true" : "false",
                    barOpen ? "true" : "false",
                    barReleased ? "true" : "false",
                    fallbackVerified ? "true" : "false"
                )
            }
            if !yieldVerified {
                log("UI_BENCH_ASSERT_FAIL menubar_shelf yield width did not shrink as expected")
                exitStatus = 2
            }
            if !toggleVerified {
                log("UI_BENCH_ASSERT_FAIL menubar_shelf secondary action did not toggle the shelf")
                exitStatus = 2
            }
            if !fallbackVerified {
                log("UI_BENCH_ASSERT_FAIL menubar_shelf unavailable icon did not keep the shelf open with feedback")
                exitStatus = 2
            }
        }

        if shouldRun("usb_handoff"), let hooks = featureHooks, appState.hasHardwareNotchScreen {
            let savedPrefs = appState.prefs
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowUSBConnections = true
            hooks.syncNotchState()
            await measure("10b_usb_notification_handoff") {
                guard let controller = hooks.notchController() else { exitStatus = 2; return "missing_controller" }
                controller.previewCollapse()
                let id = UInt64.max - 1
                let port: UInt32 = 0x2210000
                let connected = USBConnectionNotice(id: id, name: "AS2115", kind: .storageConnected, port: port)
                let ready = USBConnectionNotice(id: id, name: appState.t("notch.usb.sample_drive"), kind: .volumeReady, port: port,
                    usage: .init(total: 128_000_000_000, available: 82_000_000_000))
                // A physical reconnect always has a fresh registry ID, even on the same USB port.
                controller.receiveUSBEvent(USBConnectionNotice(id: id - 1, name: ready.name, kind: .disconnected, port: port))
                controller.receiveUSBEvent(connected)
                let reconnected = controller.model.usbNotice == connected
                let wing = controller.model.usbLayout?.wing ?? 0
                let centered = abs(controller.model.currentHorizontalOffset - controller.model.hardwareNotchCenterOffset) < 0.01
                    && abs(controller.model.currentWidth - controller.model.notchWidth - 2 * wing) < 0.01
                let introducedAt = ContinuousClock.now
                await captureUSBInsertion(controller, prefix: "04_drive")
                try? await Task.sleep(until: introducedAt.advanced(by: .milliseconds(480)), clock: .continuous)
                if let view = controller.panelContentViewForBench { captureViewSnapshot(view, filename: "04_usb_connected.png") }
                controller.receiveUSBEvent(ready)
                let held = controller.model.phase == .usbConnection && controller.model.usbNotice == connected
                await observeUSBMount(controller, prefix: "04_usb")
                let mounted = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                if let view = controller.panelContentViewForBench { captureViewSnapshot(view, filename: "04_usb_ready.png") }
                controller.previewSingleNotification()
                let readable = controller.model.phase == .usbConnection
                try? await Task.sleep(for: .milliseconds(1050))
                let notificationShown = controller.model.phase == .notificationStack
                controller.receiveUSBEvent(connected)
                controller.receiveUSBEvent(ready)
                let queued = controller.model.phase == .notificationStack
                controller.previewCollapse()
                let introduced = controller.model.phase == .usbConnection && controller.model.usbNotice == connected
                try? await Task.sleep(for: .milliseconds(1100))
                let handedOff = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                let ejected = USBConnectionNotice(id: id, name: ready.name, kind: .ejected, port: port)
                controller.receiveUSBEvent(ejected)
                try? await Task.sleep(for: .milliseconds(310))
                let ejectionShown = controller.model.phase == .usbConnection && controller.model.usbNotice == ejected
                let unplugged = USBConnectionNotice(id: id, name: ready.name, kind: .disconnected, port: port, isStorageDevice: true)
                controller.receiveUSBEvent(ejected)
                controller.receiveUSBEvent(unplugged)
                try? await Task.sleep(for: .milliseconds(420))
                let removed = controller.model.phase == .usbConnection && controller.model.usbNotice == unplugged
                if let view = controller.panelContentViewForBench { captureViewSnapshot(view, filename: "04_usb_disconnected.png") }
                let serial = USBConnectionNotice(id: id - 2, name: "CP2102 USB to UART Bridge", kind: .accessory, port: port)
                controller.receiveUSBEvent(serial)
                let serialShown = controller.model.phase == .usbConnection && controller.model.usbNotice == serial
                await captureUSBInsertion(controller, prefix: "04_cable")
                controller.previewCollapse()
                controller.previewExpand()
                controller.receiveUSBEvent(connected)
                let unsafe = USBConnectionNotice(id: id, name: ready.name, kind: .unsafeRemoval, port: port)
                controller.receiveUSBEvent(unsafe)
                controller.previewCollapse()
                let warningShown = controller.model.phase == .usbConnection && controller.model.usbNotice == unsafe
                controller.previewCollapse()
                let cancelled = controller.model.phase == .collapsed
                controller.receiveUSBEvent(ready)
                let directMount = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                controller.previewCollapse()
                // Replaying the settings button before the first mount must start a fresh attachment.
                appState.onPreviewNotchEffect?(.usbDrive)
                let firstPreviewID = hooks.settingsPreviewController()?.model.usbNotice?.id
                appState.onPreviewNotchEffect?(.usbDrive)
                guard let preview = hooks.settingsPreviewController() else { exitStatus = 2; return "missing_preview" }
                let previewConnected = preview.model.usbNotice
                let replayed = previewConnected?.kind == .storageConnected && firstPreviewID != nil && previewConnected?.id != firstPreviewID
                try? await Task.sleep(for: .milliseconds(320))
                if let view = preview.panelContentViewForBench { captureViewSnapshot(view, filename: "04_preview_connected.png") }
                await observeUSBMount(preview, prefix: "04_preview")
                let previewMounted = preview.model.usbNotice?.id == previewConnected?.id && preview.model.usbNotice?.kind == .volumeReady
                if let view = preview.panelContentViewForBench { captureViewSnapshot(view, filename: "04_preview_ready.png") }
                controller.endSettingsPreview()
                let checks = [reconnected, centered, held, mounted, readable, notificationShown, queued, introduced, handedOff,
                              ejectionShown, removed, serialShown, warningShown, cancelled, directMount, replayed, previewMounted]
                if checks.contains(false) { exitStatus = 2 }
                return "reconnected=\(reconnected) wing=\(wing) centered=\(centered) held=\(held) mounted=\(mounted) readable=\(readable) notification=\(notificationShown) queued=\(queued) introduced=\(introduced) handedOff=\(handedOff) ejected=\(ejectionShown) removed=\(removed) warning=\(warningShown) serial=\(serialShown) cancelled=\(cancelled) directMount=\(directMount) replayed=\(replayed) previewMounted=\(previewMounted)"
            }
            appState.prefs = savedPrefs
            hooks.syncNotchState()
        }

        if shouldRun("audio_connection"), let hooks = featureHooks, appState.hasHardwareNotchScreen {
            let savedPrefs = appState.prefs
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowAudioConnections = false
            appState.prefs.notchNotificationMode = .off
            appState.prefs.notchShowSystemPulse = false
            appState.prefs.notchShowCalendar = false
            hooks.syncNotchState()
            await measure("10c_audio_connection") {
                guard let controller = hooks.notchController() else { exitStatus = 2; return "missing_controller" }
                let wired = NotchAudioNotice(id: "bench-wired", kind: .headphones)
                let wireless = NotchAudioNotice(id: "bench-airpods", kind: .airPods)
                controller.previewCollapse()
                controller.receiveAudioEvent(wired)
                let disabled = controller.model.phase == .collapsed

                var previewVerified = true
                var exclusiveVisibility = controller.isPanelVisibleForBench
                let now = Date()
                let residentCountdown = CalendarEventSummary(
                    id: "bench-resident-countdown",
                    title: appState.t("notch.preview.sample_event_title"),
                    startDate: now.addingTimeInterval(90),
                    endDate: now.addingTimeInterval(1800),
                    isAllDay: false,
                    calendarTitle: appState.t("settings.notch.preview.agenda"),
                    colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98
                )
                controller.injectBenchSampleData(focusActive: false, sampleEvents: [residentCountdown])
                controller.previewSchedulePeek(countdown: true)
                let residentEvent = controller.model.previewEvent?.id
                let cases: [(NotchPreviewEffect, NotchAudioNotice.Kind, Bool, String)] = [
                    (.headphonesConnect, .headphones, false, "wired"),
                    (.airPodsConnect, .airPods, false, "airpods"),
                    (.headphonesConnect, .headphones, true, "wired_reduce_motion"),
                    (.airPodsConnect, .airPods, true, "airpods_reduce_motion")
                ]
                for (effect, kind, reducedMotion, name) in cases {
                    controller.playSettingsPreview(effect, reduceAudioMotion: reducedMotion)
                    guard let preview = hooks.settingsPreviewController(),
                          let view = preview.panelContentViewForBench,
                          preview.model.phase == .audioConnection,
                          preview.model.audioWingWidth != nil,
                          preview.model.audioNotice?.kind == kind,
                          preview.model.reduceAudioPreviewMotion == reducedMotion else {
                        previewVerified = false
                        continue
                    }
                    exclusiveVisibility = exclusiveVisibility && preview.isPanelVisibleForBench && !controller.isPanelVisibleForBench
                    // Exercise the same rebinding entry point used for display/Space changes.
                    controller.refreshDisplayBinding()
                    exclusiveVisibility = exclusiveVisibility && preview.isPanelVisibleForBench && !controller.isPanelVisibleForBench
                        && controller.isPanelIgnoringMouseEvents
                    if captureDirectory != nil {
                        let start = ContinuousClock.now
                        for (ms, step) in [(105, "early"), (220, "mid"), (470, "connected")] {
                            try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
                            exclusiveVisibility = exclusiveVisibility && preview.isPanelVisibleForBench && !controller.isPanelVisibleForBench
                            captureViewSnapshot(view, filename: "audio_\(name)_\(step).png")
                        }
                    }
                    controller.endSettingsPreview()
                    exclusiveVisibility = exclusiveVisibility && !preview.isPanelVisibleForBench && controller.isPanelVisibleForBench
                }
                controller.endSettingsPreview()
                let manualRestore = residentEvent != nil && controller.model.phase == .schedulePeek
                    && controller.model.previewEvent?.id == residentEvent

                controller.previewSchedulePeek(countdown: true)
                controller.playSettingsPreview(.headphonesConnect)
                let replacedPreview = hooks.settingsPreviewController()
                controller.playSettingsPreview(.airPodsConnect)
                let replayExclusive = replacedPreview != nil && replacedPreview === hooks.settingsPreviewController()
                    && replacedPreview?.isPanelVisibleForBench == true && !controller.isPanelVisibleForBench
                let dismissDeadline = ContinuousClock.now.advanced(by: .seconds(4))
                while hooks.settingsPreviewController() != nil, ContinuousClock.now < dismissDeadline {
                    try? await Task.sleep(for: .milliseconds(40))
                    if hooks.settingsPreviewController() != nil {
                        exclusiveVisibility = exclusiveVisibility && !controller.isPanelVisibleForBench
                    }
                }
                let naturalRestore = hooks.settingsPreviewController() == nil && controller.isPanelVisibleForBench
                    && replacedPreview?.isPanelVisibleForBench == false && controller.model.phase == .schedulePeek
                controller.endSettingsPreview()
                controller.previewCollapse()

                appState.prefs.notchShowAudioConnections = true
                hooks.syncNotchState()
                if !(await verifyResidentAudioConnection(controller)) { exitStatus = 2 }
                controller.receiveAudioEvent(wired)
                controller.receiveAudioEvent(wireless)
                let holdsFirst = controller.model.audioNotice == wired
                controller.removeAudioEvent(id: wired.id)
                let handedOff = controller.model.phase == .audioConnection && controller.model.audioNotice == wireless
                // Synthetic in-window notification, with the external backend disabled above.
                controller.previewSingleNotification()
                let readable = controller.model.phase == .audioConnection
                try? await Task.sleep(for: .milliseconds(1350))
                let notificationShown = controller.model.phase == .notificationStack
                controller.receiveAudioEvent(wired)
                controller.removeAudioEvent(id: wired.id)
                controller.previewCollapse()
                let removed = controller.model.phase == .collapsed

                controller.receiveAudioEvent(wired)
                controller.receiveAudioEvent(wireless)
                appState.prefs.notchShowAudioConnections = false
                hooks.syncNotchState()
                let cleared = controller.model.phase == .collapsed && controller.model.audioNotice == nil
                appState.prefs.notchShowAudioConnections = true
                hooks.syncNotchState()
                controller.previewCollapse()
                let stayedClear = controller.model.phase == .collapsed
                controller.playSettingsPreview(.airPodsConnect)
                let stoppingPreview = hooks.settingsPreviewController()
                appState.prefs.notchIslandEnabled = false
                hooks.syncNotchState()
                let stoppedExclusive = stoppingPreview?.isPanelVisibleForBench == false && !controller.isPanelAlive
                    && hooks.settingsPreviewController() == nil
                if [disabled, previewVerified, exclusiveVisibility, manualRestore, replayExclusive, naturalRestore,
                    holdsFirst, handedOff, readable, notificationShown, removed, cleared, stayedClear, stoppedExclusive].contains(false) {
                    exitStatus = 2
                }
                return "disabled=\(disabled) previews=\(previewVerified) exclusive=\(exclusiveVisibility) manualRestore=\(manualRestore) replayExclusive=\(replayExclusive) naturalRestore=\(naturalRestore) stoppedExclusive=\(stoppedExclusive) held=\(holdsFirst) handoff=\(handedOff) readable=\(readable) notification=\(notificationShown) removed=\(removed) cleared=\(cleared) stayedClear=\(stayedClear)"
            }
            appState.prefs = savedPrefs
            hooks.syncNotchState()
        }

        if shouldRun("notch_symmetry"), let hooks = featureHooks, appState.hasHardwareNotchScreen {
            let savedPrefs = appState.prefs
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowCalendar = false
            appState.prefs.notchShowFocusPrompts = false
            hooks.syncNotchState()
            await measure("10d_notch_symmetry") {
                guard let controller = hooks.notchController() else { exitStatus = 2; return "missing_controller" }
                let verified = await verifyRestingNotch(controller)
                if !verified { exitStatus = 2 }
                return "pixelSymmetry=\(verified)"
            }
            appState.prefs = savedPrefs
            hooks.syncNotchState()
        }

        // 11. Minimalist Notch Island: ring countdown, hover peek, Focus HUD, sub-notch schedule peek, expand/collapse & passthrough guard
        if shouldRun("notch_island"), let hooks = featureHooks {
            let savedPrefs = appState.prefs
            var panelOpened = false
            var panelReleased = false
            var passthroughVerified = false

            await measure("11a_notch_island_motion_and_hud") {
                closeAction()
                appState.prefs.notchIslandEnabled = true
                appState.prefs.notchShowFocusPrompts = true
                appState.prefs.notchShowCalendar = true
                appState.prefs.notchShowSystemPulse = true
                hooks.syncNotchState()
                try? await Task.sleep(for: .milliseconds(250))

                panelOpened = hooks.isNotchPanelAlive()
                passthroughVerified = hooks.isNotchIgnoringMouseEvents()

                let now = Date()
                // Event 1: currently in-progress (elapsed 70%, 42 min left) to showcase circular end-countdown ring!
                // Event 2: upcoming next event (secondary compact row)
                let sampleEvents = [
                    CalendarEventSummary(
                        id: "bench-evt-inprogress",
                        title: "汇编语言与微机接口实验 (304519020)",
                        startDate: now.addingTimeInterval(-38 * 60),
                        endDate: now.addingTimeInterval(142 * 60),
                        isAllDay: false,
                        calendarTitle: "Courses",
                        colorRed: 0.24,
                        colorGreen: 0.58,
                        colorBlue: 0.98,
                        location: "微机实验室 204"
                    ),
                    CalendarEventSummary(
                        id: "bench-evt-upcoming",
                        title: "汇编语言与微机接口 (304518050)",
                        startDate: now.addingTimeInterval(185 * 60),
                        endDate: now.addingTimeInterval(340 * 60),
                        isAllDay: false,
                        calendarTitle: "Courses",
                        colorRed: 0.24,
                        colorGreen: 0.80,
                        colorBlue: 0.48,
                        location: "东中院 3-204"
                    )
                ]
                hooks.injectNotchSample(true, sampleEvents)
                // Allow up to 2 debounced settle passes (180ms each) for monotonic lock-once convergence
                try? await Task.sleep(for: .milliseconds(550))
                if let clearance = hooks.notchMenuBarClearanceProvider() {
                    let gap = max(
                        clearance.statusMinX - clearance.islandMaxX,
                        clearance.islandMinX - clearance.statusMaxX
                    )
                    log(String(
                        format: "NOTCH_MENUBAR_FIT islandMinX=%.0f islandMaxX=%.0f statusMinX=%.0f statusMaxX=%.0f gap=%.0f",
                        clearance.islandMinX, clearance.islandMaxX, clearance.statusMinX, clearance.statusMaxX, gap
                    ))
                    if gap < 0 {
                        log("UI_BENCH_ASSERT_FAIL notch_island collided with Saum status item (gap=\(gap))")
                        exitStatus = 2
                    }
                }
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "04a_notch_collapsed_ring.png")
                }

                // Exercise milestone countdown chin (discrete 30m + continuous final 15s + user disable switch).
                if let controller = hooks.notchController() {
                    appState.prefs.notchShowCountdownHints = true
                    hooks.syncNotchState()
                    let milestoneEvt = sampleEvents[0]
                    controller.model.activeCountdownHint = NotchCountdownHint(
                        source: .schedule(
                            eventID: milestoneEvt.id,
                            title: milestoneEvt.title,
                            colorRed: milestoneEvt.colorRed,
                            colorGreen: milestoneEvt.colorGreen,
                            colorBlue: milestoneEvt.colorBlue
                        ),
                        milestoneKey: "bench@1800",
                        remainingSeconds: 1800,
                        isContinuous: false
                    )
                    try? await Task.sleep(for: .milliseconds(220))
                    if let notchView = hooks.notchPanelViewProvider() {
                        notchView.window?.layoutIfNeeded()
                        notchView.window?.displayIfNeeded()
                        captureViewSnapshot(notchView, filename: "04a2_notch_countdown_hint_milestone.png")
                    }
                    controller.model.activeCountdownHint = NotchCountdownHint(
                        source: .schedule(
                            eventID: milestoneEvt.id,
                            title: milestoneEvt.title,
                            colorRed: milestoneEvt.colorRed,
                            colorGreen: milestoneEvt.colorGreen,
                            colorBlue: milestoneEvt.colorBlue
                        ),
                        milestoneKey: "bench@final15",
                        remainingSeconds: 12,
                        isContinuous: true
                    )
                    try? await Task.sleep(for: .milliseconds(220))
                    if let notchView = hooks.notchPanelViewProvider() {
                        notchView.window?.layoutIfNeeded()
                        notchView.window?.displayIfNeeded()
                        captureViewSnapshot(notchView, filename: "04a3_notch_countdown_hint_final15.png")
                    }
                    // Verify turning the setting OFF immediately dismisses the chin.
                    appState.prefs.notchShowCountdownHints = false
                    hooks.syncNotchState()
                    try? await Task.sleep(for: .milliseconds(160))
                    if controller.model.hasActiveCountdownHint {
                        log("UI_BENCH_ASSERT_FAIL notchShowCountdownHints=false did not dismiss countdown chin")
                        exitStatus = 2
                    }
                    appState.prefs.notchShowCountdownHints = true
                    hooks.syncNotchState()
                }

                // Hover peek (gentle enlargement waiting for intentional click)
                hooks.previewNotchHoverPeek()
                try? await Task.sleep(for: .milliseconds(420))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "04b_notch_hover_peek.png")
                }

                // Focus HUD transient banner
                hooks.previewNotchFocusHUD()
                try? await Task.sleep(for: .milliseconds(460))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "05a_notch_focus_hud.png")
                }

                // Sub-notch compact final-3m countdown strip (drops just below the notch with classroom/location, rolling m:ss & Join)
                let upcomingAlert = CalendarEventSummary(
                    id: "bench-evt-imminent",
                    title: "汇编语言与微机接口 (304518050)",
                    startDate: now.addingTimeInterval(165),
                    endDate: now.addingTimeInterval(110 * 60),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.58,
                    colorBlue: 0.98,
                    location: "东中院 3-204",
                    meetingURL: "https://zoom.us/j/999000111",
                    alarmDates: [now]
                )
                hooks.injectNotchSample(false, [upcomingAlert])
                hooks.previewNotchSchedulePeek()
                try? await Task.sleep(for: .milliseconds(460))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "05b_notch_schedule_peek.png")
                }

                // Capture the same two distinct application icons before, during and after the older row expires.
                if captureDirectory != nil {
                    hooks.collapseNotch()
                    hooks.previewNotchNotificationStack(2)
                    let start = ContinuousClock.now
                    for (ms, name) in [(350, "pair"), (1690, "expiry"), (1740, "transition"), (2080, "remaining")] {
                        try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
                        if let view = hooks.notchPanelViewProvider() {
                            captureViewSnapshot(view, filename: "05_notch_notifications_\(name).png")
                        }
                    }
                }

                // Notification vertical stack burst exercise (3 visible rows + overflow + clean collapse)
                hooks.collapseNotch()
                try? await Task.sleep(for: .milliseconds(260))
                hooks.previewNotchNotificationStack(4)
                try? await Task.sleep(for: .milliseconds(420))
                hooks.collapseNotch()
                try? await Task.sleep(for: .milliseconds(240))

                // Restore in-progress event + expanded peninsula snapshot + custom icon consistency snapshot + 6 smooth expand/collapse cycles
                hooks.injectNotchSample(false, sampleEvents)
                hooks.expandNotch()
                try? await Task.sleep(for: .milliseconds(500))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "06_notch_expanded_ring.png")
                }

                // Verify expanded Notch Island respects custom MenuBarIconPreferences (e.g. labeled CPU/RAM + segmented battery)
                let savedIcons = appState.prefs.menuBarIcons
                appState.prefs.menuBarIcons[.cpu] = .cpuLabel
                appState.prefs.menuBarIcons[.memory] = .ramLabel
                appState.prefs.menuBarIcons[.battery] = .cells
                try? await Task.sleep(for: .milliseconds(160))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "06b_notch_expanded_custom_icons.png")
                }
                appState.prefs.menuBarIcons = savedIcons

                appState.startKeepAwakeIndefinitely()
                try? await Task.sleep(for: .milliseconds(180))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "06c_notch_expanded_keep_awake.png")
                }
                appState.stopKeepAwake(reason: .manual, silent: true)

                for _ in 0..<6 {
                    hooks.collapseNotch()
                    try? await Task.sleep(for: .milliseconds(320))
                    hooks.expandNotch()
                    try? await Task.sleep(for: .milliseconds(380))
                }
                hooks.collapseNotch()
                // Allow the calm collapse spring (~0.38s response) to fully settle before measuring steady-state idle CPU.
                try? await Task.sleep(for: .milliseconds(900))
                return "panelOpened=\(panelOpened) passthrough=\(passthroughVerified) cycles=6"
            }

            // Collapsed idle CPU verification (must stay near-zero with no timer churn)
            await measure("11b_notch_island_collapsed_idle") {
                try? await Task.sleep(for: .seconds(2))
                return "collapsed_idle_2s"
            }

            // Disable Notch Island and verify complete window teardown
            appState.prefs = savedPrefs
            appState.prefs.notchIslandEnabled = false
            hooks.syncNotchState()
            try? await Task.sleep(for: .milliseconds(200))
            panelReleased = !hooks.isNotchPanelAlive()
            let hasNotchScreen = appState.hasHardwareNotchScreen
            log("NOTCH_TEARDOWN hasNotchScreen=\(hasNotchScreen) opened=\(panelOpened) passthrough=\(passthroughVerified) released=\(panelReleased)")
            let lifecycleOK = hasNotchScreen
                ? (panelOpened && panelReleased && passthroughVerified)
                : (!panelOpened && panelReleased)
            if !lifecycleOK {
                log("UI_BENCH_ASSERT_FAIL notch_island lifecycle/passthrough failed (hasNotch=\(hasNotchScreen), opened=\(panelOpened), passthrough=\(passthroughVerified), released=\(panelReleased))")
                exitStatus = 2
            }
        }

        // 12. Remaining tabs deep interactive stress: Startup, Ports/Logs, Fans, Battery detailed stats & Process RAM sort
        if shouldRun("all_tabs_interactive") {
            let savedPrefs = appState.prefs
            openAction()
            await measure("12_startup_ports_fans_battery_stress") {
                // Startup tab: filter toggle + focus expand + hover sweep
                appState.selectedTab = .startup
                try? await Task.sleep(for: .milliseconds(300))
                appState.showOnlyStartupIssues = true
                try? await Task.sleep(for: .milliseconds(120))
                appState.showOnlyStartupIssues = false
                try? await Task.sleep(for: .milliseconds(120))
                if let firstStartup = appState.startupItems.first {
                    appState.inspectStartupItem(id: firstStartup.id)
                    try? await Task.sleep(for: .milliseconds(120))
                }
                await sweepCurrentTabHover(ticks: 60)

                // Ports & Logs tab: hide-system toggle + port trust/restore + hover sweep
                appState.selectedTab = .ports
                try? await Task.sleep(for: .milliseconds(300))
                appState.hideExpectedSystemPorts = false
                try? await Task.sleep(for: .milliseconds(120))
                appState.hideExpectedSystemPorts = true
                try? await Task.sleep(for: .milliseconds(120))
                if let exposed = appState.listeningPorts.first(where: \.needsNetworkWarning) {
                    let key = AnomalyEngine.portMuteKey(command: exposed.muteIdentifier, port: exposed.port)
                    appState.muteAnomalyKey(key, displayName: exposed.command)
                    try? await Task.sleep(for: .milliseconds(80))
                    appState.unmuteAnomalyKey(key)
                    try? await Task.sleep(for: .milliseconds(80))
                }
                await sweepCurrentTabHover(ticks: 60)

                // Fans tab: render + hover sweep
                appState.selectedTab = .fans
                try? await Task.sleep(for: .milliseconds(250))
                await sweepCurrentTabHover(ticks: 60)

                // Battery tab: toggle detailed electrical stats & energy threshold filter
                appState.selectedTab = .battery
                try? await Task.sleep(for: .milliseconds(250))
                appState.prefs.batteryShowDetailedStats.toggle()
                try? await Task.sleep(for: .milliseconds(140))
                appState.prefs.highEnergyThreshold = .low
                try? await Task.sleep(for: .milliseconds(120))
                appState.prefs.highEnergyThreshold = .high
                try? await Task.sleep(for: .milliseconds(120))
                appState.prefs = savedPrefs

                // Processes tab: CPU <-> RAM sort + inspector toggle
                appState.selectedTab = .processes
                try? await Task.sleep(for: .milliseconds(250))
                appState.processSortMode = .ram
                try? await Task.sleep(for: .milliseconds(180))
                if let topPID = appState.processTreeRoots.first?.entry.pid {
                    appState.toggleProcessInspected(pid: topPID)
                    try? await Task.sleep(for: .milliseconds(120))
                    appState.toggleProcessInspected(pid: topPID)
                }
                appState.processSortMode = .cpu
                appState.selectedTab = .overview
                try? await Task.sleep(for: .milliseconds(150))

                return "startup=\(appState.startupItems.count) ports=\(appState.listeningPorts.count) fans=\(appState.fans.count)"
            }
        }

        if shouldRun("cache_scan_restart") {
            await measure("13_cache_scan_cancel_restart") {
                appState.selectedTab = .ports
                let verified = await appState.verifyDevCacheScanRestart()
                if !verified { exitStatus = 2 }
                return "verified=\(verified) entries=\(appState.devCaches.count) finished=\(appState.lastCacheAuditAt != nil)"
            }
        }

        if shouldRun("onboarding"), let hooks = featureHooks {
            await measure("14_onboarding_walkthrough") {
                let savedPrefs = appState.prefs
                let savedLang = appState.language
                closeAction()
                try? await Task.sleep(for: .milliseconds(180))

                appState.language = .zhHans
                hooks.openOnboarding(.welcome)
                try? await Task.sleep(for: .milliseconds(550))
                let aliveOnOpen = hooks.isOnboardingAlive()
                if let win = hooks.onboardingWindowProvider() {
                    await captureWindowSnapshot(win, filename: "onboarding_01_welcome_zh.png")
                }

                appState.language = .en
                try? await Task.sleep(for: .milliseconds(250))
                if let win = hooks.onboardingWindowProvider() {
                    await captureWindowSnapshot(win, filename: "onboarding_01_welcome_en.png")
                }

                appState.language = .zhHans
                hooks.selectOnboardingStep(.permissions)
                try? await Task.sleep(for: .milliseconds(320))
                if let win = hooks.onboardingWindowProvider() {
                    await captureWindowSnapshot(win, filename: "onboarding_02_permissions.png")
                }

                hooks.selectOnboardingStep(.ready)
                try? await Task.sleep(for: .milliseconds(320))
                if let win = hooks.onboardingWindowProvider() {
                    await captureWindowSnapshot(win, filename: "onboarding_03_ready.png")
                }

                hooks.closeOnboarding()
                try? await Task.sleep(for: .milliseconds(160))
                let aliveAfterClose = hooks.isOnboardingAlive()
                appState.prefs = savedPrefs
                appState.language = savedLang

                if !aliveOnOpen || aliveAfterClose {
                    exitStatus = 2
                }
                return "aliveOnOpen=\(aliveOnOpen) aliveAfterClose=\(aliveAfterClose)"
            }
        }

        if filter == "visual_audit" {
            await runVisualAudit()
        } else if filter == "gif_showcase" {
            await runGifShowcase()
        } else if filter == "gif_music_airpods" {
            await runGifMusicAndAirPods()
        } else if filter == "natural_reclaim" {
            for tab in appState.visibleTabs {
                appState.selectedTab = tab
                try? await Task.sleep(for: .milliseconds(250))
            }
            var reclaimReport: NaturalReclaimReport?
            await measure("8_natural_reclaim") {
                let preCloseMB = currentFootprintMB()
                let preCloseRoots = appState.processTreeRoots.count
                closeAction()
                var structuredSamples: [NaturalReclaimSample] = []
                var textSamples: [String] = []
                for sec in [1, 11, 13, 16] {
                    let wait = (sec == 1) ? 1 : (sec == 11 ? 10 : (sec == 13 ? 2 : 3))
                    try? await Task.sleep(for: .seconds(wait))
                    let fp = currentFootprintMB()
                    let roots = appState.processTreeRoots.count
                    let popAlive = popoverProvider() != nil
                    structuredSamples.append(
                        NaturalReclaimSample(
                            elapsedSeconds: sec,
                            footprintMB: fp,
                            processTreeRoots: roots,
                            popoverAlive: popAlive
                        )
                    )
                    textSamples.append(String(format: "t%ds=%.1fMB(roots=%d,pop=%@)", sec, fp, roots, popAlive ? "Y" : "N"))
                }
                let sample13 = structuredSamples.first(where: { $0.elapsedSeconds == 13 })
                let sample16 = structuredSamples.first(where: { $0.elapsedSeconds == 16 })
                let rootsCleared = (sample13?.processTreeRoots == 0) && (sample16?.processTreeRoots == 0)
                let popoverReleased = (sample13?.popoverAlive == false) && (sample16?.popoverAlive == false)
                let verified = preCloseRoots > 0 && rootsCleared && popoverReleased
                let report = NaturalReclaimReport(
                    preCloseMB: preCloseMB,
                    preCloseRoots: preCloseRoots,
                    samples: structuredSamples,
                    rootsClearedAt13s: rootsCleared,
                    popoverReleasedAt13s: popoverReleased,
                    reclaimVerified: verified
                )
                reclaimReport = report
                log(String(format: "NATURAL_RECLAIM preClose=%.1fMB(roots=%d) %@ verified=%@", preCloseMB, preCloseRoots, textSamples.joined(separator: " "), verified ? "PASS" : "FAIL"))
                if let jsonData = try? JSONEncoder().encode(report),
                   let jsonStr = String(data: jsonData, encoding: .utf8) {
                    log("NATURAL_RECLAIM_JSON \(jsonStr)")
                }
                return String(format: "preClose=%.1fMB(roots=%d) verified=%@", preCloseMB, preCloseRoots, verified ? "true" : "false")
            }
            if reclaimReport?.reclaimVerified != true {
                exitStatus = 2
            }
        } else {
            closeAction()
            try? await Task.sleep(for: .milliseconds(350))
            let preReclaimMB = currentFootprintMB()
            await reclaimAction()
            try? await Task.sleep(for: .milliseconds(250))
            let finalMB = currentFootprintMB()
            log(String(format: "UI_BENCH_DONE forced_reclaim pre_reclaim_mb=%.1f post_reclaim_mb=%.1f", preReclaimMB, finalMB))
        }

        if let jsonData = try? JSONEncoder().encode(recordedMetrics),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            log("UI_BENCH_JSON \(jsonStr)")
        }
        log("UI_BENCH_RESULT exitStatus=\(exitStatus)")
        await beforeExit()
        exit(exitStatus)
    }

    private func waitUntilDataReady(timeout: TimeInterval) async {
        let deadline = monotonicSeconds() + timeout
        while monotonicSeconds() < deadline {
            if appState.vitals != nil && !appState.processTreeRoots.isEmpty {
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func verifyResidentAudioConnection(_ controller: NotchIslandController) async -> Bool {
        guard let view = controller.panelContentViewForBench, let window = view.window,
              let screen = window.screen, let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return false }
        let model = controller.model
        let savedReduceMotion = model.reduceAudioPreviewMotion
        defer {
            controller.previewCollapse()
            model.reduceAudioPreviewMotion = savedReduceMotion
        }
        model.reduceAudioPreviewMotion = false
        let systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let bar = CGRect(x: 0, y: 0, width: 1200, height: 32)
        let cutout = CGRect(x: 510, y: 0, width: 180, height: 32)
        let clearWing = NotchAudioConnectionCard.wingWidth(cutout: cutout, bar: bar, statusFrames: [])
        let leftBlocked = CGRect(x: cutout.minX - 28, y: 0, width: 24, height: bar.height)
        let rightBlocked = CGRect(x: cutout.maxX + 4, y: 0, width: 24, height: bar.height)
        let leftCrowded = NotchAudioConnectionCard.wingWidth(cutout: cutout, bar: bar, statusFrames: [leftBlocked])
        let rightCrowded = NotchAudioConnectionCard.wingWidth(cutout: cutout, bar: bar, statusFrames: [rightBlocked])
        guard let clearWing, leftCrowded == nil, rightCrowded == nil else {
            log("AUDIO_WING_GEOMETRY clear=\(String(describing: clearWing)) left=\(String(describing: leftCrowded)) right=\(String(describing: rightCrowded))")
            return false
        }

        var filter: SCContentFilter?
        if CGPreflightScreenCaptureAccess(),
           let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
           let target = content.windows.first(where: { $0.windowID == UInt32(window.windowNumber) }) {
            filter = SCContentFilter(desktopIndependentWindow: target)
        }
        @discardableResult
        func capture(_ name: String, sample: Bool = false) async -> (bitmap: NSBitmapImageRep, windowServer: Bool)? {
            guard captureDirectory != nil || sample else { return nil }
            let filename = "audio_resident_\(name).png"
            let bitmap: NSBitmapImageRep
            let windowServer: Bool
            var windowImage: CGImage?
            if let filter {
                let configuration = SCStreamConfiguration()
                configuration.width = Int((window.frame.width * window.backingScaleFactor).rounded())
                configuration.height = Int((window.frame.height * window.backingScaleFactor).rounded())
                configuration.ignoreShadowsSingleWindow = true
                configuration.showsCursor = false
                windowImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
            if let windowImage {
                bitmap = NSBitmapImageRep(cgImage: windowImage)
                windowServer = true
            } else {
                view.layoutSubtreeIfNeeded()
                guard let hosted = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
                view.cacheDisplay(in: view.bounds, to: hosted)
                bitmap = hosted
                windowServer = false
            }
            if let dir = captureDirectory,
               let png = bitmap.representation(using: .png, properties: [:]) {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let path = dir.appendingPathComponent(filename)
                    try png.write(to: path)
                    let event = windowServer ? "CAPTURE_SAVED_WINDOW_SERVER" : "CAPTURE_SAVED"
                    log("\(event) \(path.path) size=\(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
                } catch {
                    log("CAPTURE_WRITE_FAILED \(filename)")
                }
            }
            return (bitmap, windowServer)
        }
        func verifyPlacement(
            _ name: String, leftLifted: Bool?, rightLifted: Bool?, lidOpen: Bool
        ) async -> Bool {
            guard let frame = await capture(name, sample: true) else {
                log("AUDIO_PLACEMENT \(name) missing panel image")
                return false
            }
            let bitmap = frame.bitmap
            let scaleX = CGFloat(bitmap.pixelsWide) / view.bounds.width
            let scaleY = CGFloat(bitmap.pixelsHigh) / view.bounds.height
            let artworkScale = min(1, max(0.60, (clearWing - 10) / 54))
            let glyphX = view.bounds.midX + model.currentHorizontalOffset - (model.notchWidth + clearWing) / 2
            let glyphTop = (model.notchHeight - 28 * artworkScale) / 2

            func brightFraction(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> Double {
                let region = CGRect(x: glyphX + x * artworkScale, y: glyphTop + y * artworkScale,
                                    width: width * artworkScale, height: height * artworkScale)
                    .applying(CGAffineTransform(scaleX: scaleX, y: scaleY)).integral
                var bright = 0
                for pixelY in Int(region.minY)..<Int(region.maxY) {
                    for pixelX in Int(region.minX)..<Int(region.maxX) {
                        guard let color = bitmap.colorAt(x: pixelX, y: pixelY)?.usingColorSpace(.sRGB),
                              color.alphaComponent >= 0.9,
                              min(color.redComponent, color.greenComponent, color.blueComponent) >= 0.70 else { continue }
                        bright += 1
                    }
                }
                return Double(bright) / (region.width * region.height)
            }
            // The raised vector earbud heads occupy opposite upper corners flanking the open case;
            // lid center is bright only when shut; lower case body stays bright across both states.
            let leftLight = brightFraction(x: -19.0, y: 3.2, width: 6.2, height: 6.2)
            let rightLight = brightFraction(x: 12.8, y: 3.2, width: 6.2, height: 6.2)
            let lidLight = brightFraction(x: -1.8, y: 9.6, width: 3.6, height: 2.6)
            let bodyLight = brightFraction(x: -6.0, y: 18.0, width: 4.0, height: 3.5)
            let actualLeft = leftLight >= 0.25
            let actualRight = rightLight >= 0.25
            let actualLidOpen = lidLight < 0.50
            let verified = (leftLifted == nil || actualLeft == leftLifted) && (rightLifted == nil || actualRight == rightLifted)
                && actualLidOpen == lidOpen && bodyLight >= 0.60
            let source = frame.windowServer ? "window-server" : "hosted-view"
            log(String(format: "AUDIO_PLACEMENT %@ source=%@ left=%@ (%.2f) right=%@ (%.2f) lidOpen=%@ (%.2f) body=%.2f verified=%@",
                       name, source, String(actualLeft), leftLight, String(actualRight), rightLight,
                       String(actualLidOpen), lidLight, bodyLight, String(verified)))
            return verified
        }
        let accessibleApp = AXUIElementCreateApplication(getpid())
        func findReadout(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value)
            if value as? String == "notch.audio.connection" { return element }
            guard depth < 18 else { return nil }
            value = nil
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
            for child in (value as? [AXUIElement] ?? []) {
                if let readout = findReadout(child, depth: depth + 1) { return readout }
            }
            return nil
        }
        func verifyReadout(_ frame: String, title: String, readings: [(String, Int)]) -> Bool {
            view.layoutSubtreeIfNeeded()
            var windows: CFTypeRef?
            AXUIElementCopyAttributeValue(accessibleApp, kAXWindowsAttribute as CFString, &windows)
            guard let readout = (windows as? [AXUIElement] ?? []).lazy.compactMap({ findReadout($0) }).first else {
                log("AUDIO_READOUT \(frame) missing accessibility element")
                return false
            }
            var description: CFTypeRef?
            var label: CFTypeRef?
            AXUIElementCopyAttributeValue(readout, kAXDescriptionAttribute as CFString, &description)
            AXUIElementCopyAttributeValue(readout, kAXTitleAttribute as CFString, &label)
            let expected = ([title, appState.t("notch.audio.connected")] + readings.map { field, percent in
                L10n.format("notch.audio.battery.\(field)", language: appState.language, percent)
            }).joined(separator: appState.t("notch.audio.battery.separator"))
            let actualLabel = (description as? String ?? label as? String) ?? ""
            let verified = description as? String == expected || label as? String == expected
            log("AUDIO_READOUT \(frame) verified=\(verified) label=\(actualLabel)")
            return verified
        }

        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(350))
        let beganCollapsed = model.phase == .collapsed && model.audioNotice == nil && controller.isPanelVisibleForBench
        await capture("01_collapsed")
        let notice = NotchAudioNotice(id: "bench-resident-audio", kind: .airPods, displayName: "AirPods Pro",
                                      battery: .init(leftPercent: 82, casePercent: 94),
                                      placement: .init(left: true, right: false))
        let start = ContinuousClock.now
        controller.receiveAudioEvent(notice)
        model.audioWingWidth = clearWing
        let beganWithExpectedReveal = model.phase == .audioConnection && model.audioNotice == notice
            && model.audioDetailsRevealed == systemReduceMotion
        let shownAt = controller.audioShownAt
        for (ms, name) in [(75, "02_early"), (175, "03_opening"), (305, "04_reveal")] {
            try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
            log("AUDIO_FRAME \(name) elapsed=\(start.duration(to: .now)) revealed=\(model.audioDetailsRevealed)")
            await capture(name)
        }
        try? await Task.sleep(until: start.advanced(by: .milliseconds(720)), clock: .continuous)
        let leftOnly = await verifyPlacement("05_left_ear_only", leftLifted: true, rightLifted: false, lidOpen: true)
        let singleEarReadout = verifyReadout("05_left_ear_only", title: "AirPods Pro", readings: [("left", 82), ("case", 94)])
        let wide = model.audioDetailsRevealed && controller.audioShownAt == shownAt
            && model.currentWidth == model.notchWidth + 2 * (clearWing + model.currentEarRadius)
            && model.currentHeight == model.notchHeight + NotchAudioConnectionCard.wideDetailsHeight
            && model.audioNotice == notice && singleEarReadout

        view.layoutSubtreeIfNeeded()
        var centered = false
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / view.bounds.width
            let row = Int(left.height * scale / 2)
            let opaquePixels = (0..<rep.pixelsWide).filter { (rep.colorAt(x: $0, y: row)?.alphaComponent ?? 0) >= 0.9 }
            if let first = opaquePixels.first, let last = opaquePixels.last {
                let leftPixels = (left.maxX - window.frame.minX) * scale - CGFloat(first)
                let rightPixels = CGFloat(last + 1) - (right.minX - window.frame.minX) * scale
                centered = min(leftPixels, rightPixels) > 0 && abs(leftPixels - rightPixels) <= 2
                log("AUDIO_WINGS leftPx=\(leftPixels) rightPx=\(rightPixels) verified=\(centered)")
            }
        }
        let wideWidth = model.currentWidth
        let wideHeight = model.currentHeight

        let updatedTitle = "Bernard’s AirPods Pro"
        let updated = NotchAudioNotice(id: notice.id, kind: .airPods, displayName: updatedTitle,
                                       battery: .init(leftPercent: 82, rightPercent: 59, casePercent: 94),
                                       placement: .init(left: true, right: true), previousPlacement: notice.placement)
        let leftUpdate = ContinuousClock.now
        controller.updateAudioEvent(updated)
        let updatedInPlace = model.audioNotice == updated && model.audioDetailsRevealed && shownAt != nil
            && controller.audioShownAt == shownAt && model.currentHeight == wideHeight
        try? await Task.sleep(until: leftUpdate.advanced(by: .milliseconds(45)), clock: .continuous)
        let leftStayedUp = await verifyPlacement("17_left_stays_lifted", leftLifted: true, rightLifted: nil, lidOpen: true)
        try? await Task.sleep(until: leftUpdate.advanced(by: .milliseconds(440)), clock: .continuous)
        let updatedReadout = verifyReadout("06_updated", title: updatedTitle, readings: [("left", 82), ("right", 59), ("case", 94)])
        let bothFromLeft = await verifyPlacement("06_updated", leftLifted: true, rightLifted: true, lidOpen: true)

        let returned = NotchAudioNotice(id: notice.id, kind: .airPods, displayName: updatedTitle, battery: updated.battery,
                                        placement: .init(left: false, right: false), previousPlacement: updated.placement)
        let returnUpdate = ContinuousClock.now
        controller.updateAudioEvent(returned)
        try? await Task.sleep(until: returnUpdate.advanced(by: .milliseconds(90)), clock: .continuous)
        let lidWaitedForReturn = await verifyPlacement("18_earbuds_returning",
                                                        leftLifted: systemReduceMotion ? false : nil,
                                                        rightLifted: systemReduceMotion ? false : nil,
                                                        lidOpen: !systemReduceMotion)
        try? await Task.sleep(until: returnUpdate.advanced(by: .milliseconds(680)), clock: .continuous)
        let bothReturned = await verifyPlacement("19_both_back_in_case", leftLifted: false, rightLifted: false, lidOpen: false)
        try? await Task.sleep(until: start.advanced(by: .milliseconds(2450)), clock: .continuous)
        let retained = model.phase == .audioConnection && model.audioNotice == returned && controller.audioShownAt == shownAt
        try? await Task.sleep(until: start.advanced(by: .milliseconds(3150)), clock: .continuous)
        let keptDeadline = retained && model.phase == .collapsed && model.audioNotice == nil
        await capture("07_closed")

        let crowdedTitle = "AirPods Pro — a deliberately long Bluetooth device name"
        let crowded = NotchAudioNotice(id: "bench-crowded-audio", kind: .airPods, displayName: crowdedTitle,
                                      battery: .init(leftPercent: 56, rightPercent: 82, casePercent: 90),
                                      placement: .init(left: true, right: true))
        controller.receiveAudioEvent(crowded)
        model.audioWingWidth = rightCrowded
        try? await Task.sleep(for: .milliseconds(600))
        let crowdedReadout = verifyReadout("08_crowded_long_name", title: crowdedTitle,
                                          readings: [("left", 56), ("right", 82), ("case", 90)])
        let belowNotch = model.phase == .audioConnection && model.audioNotice == crowded
            && model.audioDetailsRevealed && model.currentWidth < wideWidth
            && model.currentHeight == model.notchHeight + NotchAudioConnectionCard.crowdedEarDetailsHeight
            && crowdedReadout
        await capture("08_crowded_long_name")
        controller.removeAudioEvent(id: crowded.id)
        controller.updateAudioEvent(crowded)
        let lateUpdateIgnored = model.phase == .collapsed && model.audioNotice == nil

        let variants: [(file: String, title: String, battery: NotchAudioNotice.Battery?, reducedMotion: Bool, readings: [(String, Int)])] = [
            ("09_no_battery", "AirPods Pro", nil, false, []),
            ("10_case_only", "AirPods Pro", .init(casePercent: 87), false, [("case", 87)]),
            ("11_reduce_motion", "AirPods Pro", updated.battery, true, [("left", 82), ("right", 59), ("case", 94)]),
            ("12_right_ear_only", "AirPods Pro", .init(rightPercent: 67, mainPercent: 24), true, [("right", 67)]),
            ("13_ear_battery_endpoints", "AirPods Pro", .init(leftPercent: 0, rightPercent: 100), false, [("left", 0), ("right", 100)]),
            ("14_main_only", "AirPods", .init(mainPercent: 71), true, [("main", 71)]),
            ("15_freeclip_readings_replay", "华为 FreeClip", .init(leftPercent: 100, rightPercent: 100, casePercent: 41),
             false, [("left", 100), ("right", 100), ("case", 41)]),
            ("16_main_and_case", "AirPods", .init(casePercent: 92, mainPercent: 16), true, [("main", 16), ("case", 92)])
        ]
        var variantsVerified = true
        var reducedPose = false
        var unknownPose = false
        for (file, title, battery, reducedMotion, readings) in variants {
            try? await Task.sleep(for: .milliseconds(350))
            model.reduceAudioPreviewMotion = reducedMotion
            let placement: NotchAudioNotice.Placement = file == "11_reduce_motion" ? .init(left: false, right: true) : .init()
            let variant = NotchAudioNotice(id: file, kind: .airPods, displayName: title, battery: battery, placement: placement)
            controller.receiveAudioEvent(variant)
            model.audioWingWidth = clearWing
            let began = model.audioDetailsRevealed == (reducedMotion || systemReduceMotion)
            try? await Task.sleep(for: .milliseconds(reducedMotion || systemReduceMotion ? 200 : 600))
            let shown = model.phase == .audioConnection && model.audioNotice == variant && model.audioDetailsRevealed
                && model.currentWidth == wideWidth && model.currentHeight == wideHeight
            let readout = verifyReadout(file, title: title, readings: readings)
            variantsVerified = variantsVerified && began && shown && readout
            log("AUDIO_VARIANT \(file) started=\(began) shown=\(shown)")
            if file == "11_reduce_motion" {
                reducedPose = await verifyPlacement(file, leftLifted: false, rightLifted: true, lidOpen: true)
                let reducedUpdate = NotchAudioNotice(id: file, kind: .airPods, displayName: title, battery: battery,
                                                     placement: .init(left: true, right: true), previousPlacement: placement)
                controller.updateAudioEvent(reducedUpdate)
                try? await Task.sleep(for: .milliseconds(65))
                let reducedBoth = await verifyPlacement("20_reduce_motion_both", leftLifted: true, rightLifted: true, lidOpen: true)
                reducedPose = reducedPose && reducedBoth
            } else if file == "13_ear_battery_endpoints" {
                unknownPose = await verifyPlacement(file, leftLifted: false, rightLifted: false, lidOpen: false)
            } else {
                await capture(file)
            }
            controller.removeAudioEvent(id: variant.id)
        }

        try? await Task.sleep(for: .milliseconds(350))
        model.reduceAudioPreviewMotion = false
        let rightNotice = NotchAudioNotice(id: "bench-right-ear", kind: .airPods, displayName: "AirPods Pro",
                                           placement: .init(left: nil, right: true))
        let rightStart = ContinuousClock.now
        controller.receiveAudioEvent(rightNotice)
        model.audioWingWidth = clearWing
        let rightShownAt = controller.audioShownAt
        try? await Task.sleep(until: rightStart.advanced(by: .milliseconds(245)), clock: .continuous)
        controller.updateAudioEvent(NotchAudioNotice(id: rightNotice.id, kind: .airPods, displayName: rightNotice.displayName,
                                                     placement: .init(left: false, right: true)))
        try? await Task.sleep(until: rightStart.advanced(by: .milliseconds(620)), clock: .continuous)
        let rightOnly = await verifyPlacement("21_right_lifted_without_battery", leftLifted: false, rightLifted: true, lidOpen: true)
        let rightUpdate = ContinuousClock.now
        let bothOutside = NotchAudioNotice(id: rightNotice.id, kind: .airPods, displayName: rightNotice.displayName,
                                           placement: .init(left: true, right: true),
                                           previousPlacement: .init(left: false, right: true))
        controller.updateAudioEvent(bothOutside)
        try? await Task.sleep(until: rightUpdate.advanced(by: .milliseconds(45)), clock: .continuous)
        let rightStayedUp = await verifyPlacement("22_right_stays_lifted", leftLifted: nil, rightLifted: true, lidOpen: true)
        try? await Task.sleep(until: rightUpdate.advanced(by: .milliseconds(440)), clock: .continuous)
        let bothFromRight = await verifyPlacement("23_both_lifted_from_right", leftLifted: true, rightLifted: true, lidOpen: true)
        let rightKeptStart = rightShownAt != nil && controller.audioShownAt == rightShownAt && model.audioDetailsRevealed

        func waitForAudioDismissal() async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(3200))
            while model.phase == .audioConnection, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
            return model.phase == .collapsed && model.audioNotice == nil
        }

        var lateReturnsVerified = false
        let originalDismissed = await waitForAudioDismissal()
        let metadata = NotchAudioNotice(id: bothOutside.id, kind: .airPods, displayName: bothOutside.displayName,
                                        battery: .init(leftPercent: 64, rightPercent: 57), placement: bothOutside.placement)
        if originalDismissed,
           let leftReturn = metadata.confirmingInsertion(.init(left: false)),
           let rightReturn = leftReturn.confirmingInsertion(.init(right: false)) {
            controller.updateAudioEvent(metadata)
            try? await Task.sleep(for: .milliseconds(350))
            let metadataStayedClosed = model.phase == .collapsed && model.audioNotice == nil
            await capture("24_metadata_stays_closed")

            let leftReturnAt = ContinuousClock.now
            controller.updateAudioEvent(leftReturn)
            model.audioWingWidth = clearWing
            let leftReturnShownAt = controller.audioShownAt
            let leftReopened = model.phase == .audioConnection && model.audioNotice == leftReturn
                && leftReturnShownAt != nil && leftReturnShownAt != rightShownAt
            try? await Task.sleep(until: leftReturnAt.advanced(by: .milliseconds(520)), clock: .continuous)
            let reopenedLeftPose = await verifyPlacement("25_left_returns_after_dismissal", leftLifted: false,
                                                         rightLifted: true, lidOpen: true)
            try? await Task.sleep(until: leftReturnAt.advanced(by: .milliseconds(660)), clock: .continuous)
            let firstHeld = model.phase == .audioConnection && model.audioNotice == leftReturn
                && controller.audioShownAt == leftReturnShownAt
            let firstDismissed = await waitForAudioDismissal()
            // Let the second return occur beyond the ordinary 2.8-second connection window.
            try? await Task.sleep(until: leftReturnAt.advanced(by: .milliseconds(3200)), clock: .continuous)

            let rightReturnAt = ContinuousClock.now
            controller.updateAudioEvent(rightReturn)
            model.audioWingWidth = clearWing
            let rightReturnShownAt = controller.audioShownAt
            let rightReopened = model.phase == .audioConnection && model.audioNotice == rightReturn
                && rightReturnShownAt != nil && rightReturnShownAt != leftReturnShownAt
            controller.removeAudioEvent(id: rightReturn.id)
            let survivedRemoval = model.phase == .audioConnection && model.audioNotice == rightReturn
            try? await Task.sleep(until: rightReturnAt.advanced(by: .milliseconds(720)), clock: .continuous)
            let secondHeld = model.phase == .audioConnection && model.audioNotice == rightReturn
                && controller.audioShownAt == rightReturnShownAt
            let reopenedRightPose = await verifyPlacement("26_right_returns_then_disconnects", leftLifted: false,
                                                          rightLifted: false, lidOpen: false)
            let secondDismissed = await waitForAudioDismissal()

            // Verify rapid left-then-right return plays continuously in sequence without interrupting left.
            let rapidBase = NotchAudioNotice(id: "bench-rapid-return", kind: .airPods, displayName: "AirPods Pro",
                                             battery: .init(leftPercent: 80, rightPercent: 84, casePercent: 52),
                                             placement: .init(left: true, right: true))
            var rapidSequentialVerified = false
            var midDisconnectContinuousVerified = false
            if let rapidLeft = rapidBase.confirmingInsertion(.init(left: false)),
               let rapidRight = rapidLeft.confirmingInsertion(.init(right: false)) {
                let rapidStart = ContinuousClock.now
                controller.updateAudioEvent(rapidLeft)
                model.audioWingWidth = clearWing
                let rapidShownAt = controller.audioShownAt
                try? await Task.sleep(until: rapidStart.advanced(by: .milliseconds(60)), clock: .continuous)
                controller.updateAudioEvent(rapidRight)
                let rapidKeptCard = model.phase == .audioConnection && controller.audioShownAt == rapidShownAt
                // At 340ms: left has descended into the case while right is still visibly lifted (not interrupted).
                try? await Task.sleep(until: rapidStart.advanced(by: .milliseconds(340)), clock: .continuous)
                let midSequentialPose = await verifyPlacement(
                    "27_rapid_return_left_first",
                    leftLifted: systemReduceMotion ? false : false,
                    rightLifted: systemReduceMotion ? false : true,
                    lidOpen: !systemReduceMotion
                )
                // After right descends and lid shuts (~1060ms), both ears are seated with lid closed.
                try? await Task.sleep(until: rapidStart.advanced(by: .milliseconds(1060)), clock: .continuous)
                let rapidFinalPose = await verifyPlacement(
                    "28_rapid_return_both_closed",
                    leftLifted: false,
                    rightLifted: false,
                    lidOpen: false
                )
                let rapidDismissed = await waitForAudioDismissal()
                rapidSequentialVerified = rapidKeptCard && midSequentialPose && rapidFinalPose && rapidDismissed
                log("AUDIO_RAPID_RETURN keptCard=\(rapidKeptCard) leftFirst=\(midSequentialPose) bothClosed=\(rapidFinalPose) dismissed=\(rapidDismissed)")

                // Verify HAL disconnect after left returns (>750ms) does not collapse the card before right arrives.
                let graceBase = NotchAudioNotice(id: "bench-grace-return", kind: .airPods, displayName: "AirPods Pro",
                                                 battery: rapidBase.battery, placement: .init(left: true, right: true))
                if let graceLeft = graceBase.confirmingInsertion(.init(left: false)),
                   let graceRight = graceLeft.confirmingInsertion(.init(right: false)) {
                    let graceStart = ContinuousClock.now
                    controller.updateAudioEvent(graceLeft)
                    model.audioWingWidth = clearWing
                    let graceShownAt = controller.audioShownAt
                    try? await Task.sleep(until: graceStart.advanced(by: .milliseconds(850)), clock: .continuous)
                    controller.removeAudioEvent(id: graceLeft.id)
                    let survivedMidReturnDisconnect = model.phase == .audioConnection && controller.audioShownAt == graceShownAt
                    try? await Task.sleep(until: graceStart.advanced(by: .milliseconds(1050)), clock: .continuous)
                    controller.updateAudioEvent(graceRight)
                    let sameCardReceivedRight = model.phase == .audioConnection && controller.audioShownAt == graceShownAt
                        && model.audioNotice == graceRight
                    try? await Task.sleep(until: graceStart.advanced(by: .milliseconds(1760)), clock: .continuous)
                    let graceFinalPose = await verifyPlacement(
                        "29_grace_return_both_closed",
                        leftLifted: false,
                        rightLifted: false,
                        lidOpen: false
                    )
                    let graceDismissed = await waitForAudioDismissal()
                    midDisconnectContinuousVerified = survivedMidReturnDisconnect && sameCardReceivedRight
                        && graceFinalPose && graceDismissed
                    log("AUDIO_GRACE_RETURN survivedDisconnect=\(survivedMidReturnDisconnect) sameCard=\(sameCardReceivedRight) bothClosed=\(graceFinalPose) dismissed=\(graceDismissed)")
                }
            }

            lateReturnsVerified = [metadataStayedClosed, leftReopened, reopenedLeftPose, firstHeld, firstDismissed,
                                   rightReopened, survivedRemoval, reopenedRightPose, secondHeld, secondDismissed,
                                   rapidSequentialVerified, midDisconnectContinuousVerified].allSatisfy { $0 }
            log("AUDIO_CASE_RETURN metadataStayedClosed=\(metadataStayedClosed) leftReopened=\(leftReopened) leftPose=\(reopenedLeftPose) firstHeld=\(firstHeld) firstDismissed=\(firstDismissed) rightReopened=\(rightReopened) survivedRemoval=\(survivedRemoval) rightPose=\(reopenedRightPose) secondHeld=\(secondHeld) secondDismissed=\(secondDismissed) rapidSequential=\(rapidSequentialVerified) graceContinuous=\(midDisconnectContinuousVerified)")
        } else {
            log("AUDIO_CASE_RETURN originalDismissed=\(originalDismissed) missing return transition")
        }

        let placementVerified = [leftOnly, leftStayedUp, bothFromLeft, lidWaitedForReturn, bothReturned, unknownPose,
                                 reducedPose, rightOnly, rightStayedUp, bothFromRight, rightKeptStart,
                                 lateReturnsVerified].allSatisfy { $0 }
        let checks = [beganCollapsed, beganWithExpectedReveal, wide, centered, updatedInPlace, updatedReadout, keptDeadline,
                      belowNotch, lateUpdateIgnored, variantsVerified, placementVerified]
        log("AUDIO_RESIDENT collapsed=\(beganCollapsed) reveal=\(beganWithExpectedReveal) wide=\(wide) centered=\(centered) metadata=\(updatedInPlace && updatedReadout) originalDeadline=\(keptDeadline) crowded=\(belowNotch) lateUpdateIgnored=\(lateUpdateIgnored) variants=\(variantsVerified) placement=\(placementVerified) systemReducedMotion=\(systemReduceMotion)")
        return !checks.contains(false)
    }

    private func verifyRestingNotch(_ controller: NotchIslandController) async -> Bool {
        guard let view = controller.panelContentViewForBench, let window = view.window, let screen = window.screen,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return false }
        let savedCapsLock = controller.model.isCapsLockActive
        defer { controller.model.isCapsLockActive = savedCapsLock }
        let now = Date()
        let event = CalendarEventSummary(id: "bench-symmetry", title: "Test", startDate: now.addingTimeInterval(-600),
                                         endDate: now.addingTimeInterval(3600), isAllDay: false, calendarTitle: "Test",
                                         colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98)
        let cases = [("idle", false, false, false), ("countdown", true, false, false), ("focus", false, true, false),
                     ("caps", false, false, true), ("both", true, true, false)]
        var verified = true
        for (name, schedule, focus, caps) in cases {
            controller.injectBenchSampleData(focusActive: focus, sampleEvents: schedule ? [event] : [])
            controller.model.isCapsLockActive = caps
            for hover in [false, true] {
                if hover { controller.previewHoverPeek() } else { controller.previewCollapse() }
                try? await Task.sleep(for: .milliseconds(450))
                let state = name + (hover ? "_hover" : "_collapsed")
                view.layoutSubtreeIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
                view.cacheDisplay(in: view.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / view.bounds.width
                // Halfway down the hardware menu bar the peninsula has two straight walls.
                let row = Int(left.height * scale / 2)
                let xs = (0..<rep.pixelsWide).filter { (rep.colorAt(x: $0, y: row)?.alphaComponent ?? 0) >= 0.9 }
                guard let first = xs.first, let last = xs.last else {
                    log("NOTCH_WINGS \(state) missing rendered body")
                    return false
                }
                let leftPixels = (left.maxX - window.frame.minX) * scale - CGFloat(first)
                let rightPixels = CGFloat(last + 1) - (right.minX - window.frame.minX) * scale
                let phase: NotchIslandPhase = hover ? .hoverPeek : .collapsed
                let ok = controller.model.phase == phase && controller.model.hasLeftEarContent == schedule
                    && controller.model.hasRightEarContent == (focus || caps)
                    && min(leftPixels, rightPixels) >= -1 && abs(leftPixels - rightPixels) <= 1
                verified = verified && ok
                log("NOTCH_WINGS \(state) leftPx=\(leftPixels) rightPx=\(rightPixels) verified=\(ok)")
                captureViewSnapshot(view, filename: "notch_symmetry_\(state).png")
            }
        }
        return verified
    }

    private func verifyMenuBarReadouts(_ hooks: FeatureHooks) async -> (Bool, String) {
        let previousVitals = appState.vitals
        let previousPrefs = appState.prefs
        let previousSettings = appState.showSettings
        let previousSection = appState.selectedSettingsSection
        defer {
            appState.vitals = previousVitals
            appState.prefs = previousPrefs
            appState.selectedSettingsSection = previousSection
            appState.showSettings = previousSettings
        }
        var prefs = previousPrefs
        prefs.menuBarDotOnly = false
        prefs.showMenuBarCPU = true
        prefs.showMenuBarMemory = true
        prefs.showMenuBarGPU = false
        prefs.showMenuBarBattery = true
        prefs.showMenuBarPowerWatts = false
        prefs.showMenuBarTemp = false
        prefs.showMenuBarFanRPM = false
        appState.prefs = prefs
        appState.showSettings = true
        appState.selectedSettingsSection = .menuBar
        try? await Task.sleep(for: .milliseconds(400))
        guard let button = hooks.statusBarButton(),
              let window = hooks.settingsWindowProvider() else {
            return (false, "missing menu bar button or settings window")
        }

        var widths: [CGFloat] = []
        var positions: [CGFloat] = []
        for n in [9, 10, 99, 100, 9] {
            let sample = SystemVitals(
                timestamp: .now, cpuTotalPercent: Double(n), cpuUserPercent: Double(n), cpuSystemPercent: 0,
                load1: 0, load5: 0, load15: 0, logicalCores: 8,
                memoryTotalBytes: 100, memoryUsedBytes: UInt64(n), memoryAppBytes: 0,
                memoryWiredBytes: 0, memoryCompressedBytes: 0, memoryCachedBytes: 0, swapUsedBytes: 0,
                swapTotalBytes: 0, memoryPressure: n == 100 ? .critical : .normal,
                diskTotalBytes: 100, diskFreeBytes: 50, diskImportantFreeBytes: 50, diskMountPath: "/",
                netRxBytesPerSec: 0, netTxBytesPerSec: 0, uptimeSeconds: 600
            )
            let cpu = "\(appState.t("settings.menubar.cpu")) \(n)%"
            let memory = "\(appState.t("settings.menubar.memory")) \(n)%"
            // A live sampler may publish between frames. Measure frames displaying the requested sample.
            var frames = 0
            for _ in 0..<24 {
                if appState.vitals != sample { appState.vitals = sample }
                try? await Task.sleep(for: .milliseconds(15))
                guard let help = button.accessibilityHelp(), help.contains(cpu), help.contains(memory) else { continue }
                guard appState.showSettings, window.isVisible,
                      let width = button.image?.size.width, width > 0 else { return (false, "settings closed or missing readout") }
                widths.append(width)
                positions.append(window.frame.minX)
                frames += 1
                if frames == 8 { break }
            }
            guard frames == 8 else { return (false, "readouts did not update to \(n)%") }
            if n == 100, captureDirectory != nil {
                captureViewSnapshot(button, filename: "02c_menubar_readouts.png")
                await captureWindowSnapshot(window, filename: "02d_menubar_settings.png")
            }
        }
        let widthDelta = widths.max()! - widths.min()!
        let xDelta = positions.max()! - positions.min()!
        let passed = widthDelta == 0 && xDelta <= 1 / window.backingScaleFactor
        return (passed, "samples=9,10,99,100,9 frames=\(widths.count) imageWidth=\(widths[0]) widthDelta=\(widthDelta) settingsXDelta=\(xDelta) verified=\(passed)")
    }

    private func waitForShelfScan(_ hooks: FeatureHooks) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !hooks.shelfScanFinished(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return hooks.shelfScanFinished()
    }

    private func waitForShelfRelease(_ hooks: FeatureHooks) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while hooks.overflowPanelViewProvider() != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(12))
        }
        return hooks.overflowPanelViewProvider() == nil
    }

    private func sampleShelfDismissal(_ view: NSView, timeout: Duration = .milliseconds(350)) async -> (Float, CGFloat)? {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline, view.window != nil {
            if let live = view.layer?.presentation(), live.opacity > 0.2, live.opacity < 0.9,
               reduced || live.transform.m11 < 0.998 {
                return (live.opacity, live.transform.m11)
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return nil
    }

    private func verifyShelfMotion(_ hooks: FeatureHooks) async -> (Bool, String) {
        let saved = appState.prefs
        defer { appState.prefs = saved }
        appState.prefs.menuBarShelfMode = .bartenderBar
        // The previous scenario may have initiated a close during cleanup.
        if hooks.overflowPanelViewProvider() != nil, !(await waitForShelfRelease(hooks)) {
            hooks.toggleOverflowBar()
            guard await waitForShelfRelease(hooks) else { return (false, "previous shelf still visible") }
        }
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(500))
        guard await waitForShelfScan(hooks), let view = hooks.overflowPanelViewProvider(), let window = view.window else { return (false, "missing shelf or unfinished scan") }

        var filter: SCContentFilter?
        if captureDirectory != nil, CGPreflightScreenCaptureAccess(),
           let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
           let target = content.windows.first(where: { $0.windowID == UInt32(window.windowNumber) }) {
            filter = SCContentFilter(desktopIndependentWindow: target)
        }
        func captureFrame(_ name: String) async {
            guard let filter, let dir = captureDirectory else { return }
            let config = SCStreamConfiguration()
            config.width = Int((window.frame.width * window.backingScaleFactor).rounded())
            config.height = Int((window.frame.height * window.backingScaleFactor).rounded())
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? png.write(to: dir.appendingPathComponent(name + ".png"))
        }
        hooks.toggleOverflowBar()
        guard let (alpha, scale) = await sampleShelfDismissal(view) else { return (false, "toggle skipped visible exit") }
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(350))
        guard hooks.overflowPanelViewProvider() === view, view.window === window, !window.ignoresMouseEvents,
              (view.layer?.presentation()?.opacity ?? 0) >= 0.99 else { return (false, "reopening lost the live shelf") }

        guard await waitForShelfScan(hooks) else { return (false, "reopened shelf did not finish scanning") }
        await captureFrame("shelf_open")
        window.cancelOperation(nil)
        guard await sampleShelfDismissal(view) != nil else { return (false, "Escape skipped visible exit") }
        await captureFrame("shelf_closing")
        guard await waitForShelfRelease(hooks) else { return (false, "Escape did not release") }
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(400))
        guard await waitForShelfScan(hooks), let next = hooks.overflowPanelViewProvider(), let nextWindow = next.window else {
            return (false, "missing reopened shelf")
        }
        guard nextWindow.contentView != nil else { return (false, "missing shelf content") }
        let app = AXUIElementCreateApplication(getpid())
        func findButton(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value)
            if value as? String == "SaumOverflowClose" { return element }
            guard depth < 18, AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
                  let children = value as? [AXUIElement] else { return nil }
            for child in children { if let button = findButton(child, depth: depth + 1) { return button } }
            return nil
        }
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        let button = (windows as? [AXUIElement] ?? []).compactMap { window -> AXUIElement? in
            var identifier: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXIdentifierAttribute as CFString, &identifier)
            return identifier as? String == "SaumOverflowBar" ? findButton(window, depth: 0) : nil
        }.first
        guard let button, AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            return (false, "edge button missing or refused accessibility press")
        }
        guard await sampleShelfDismissal(next) != nil, await waitForShelfRelease(hooks) else { return (false, "edge button skipped visible exit") }
        return (true, "toggleAlpha=\(alpha) toggleScale=\(scale) reversalSameWindow=true escape=true edgeButton=true")
    }

    private func verifyShelfIdle(_ hooks: FeatureHooks) async -> (Bool, String) {
        let saved = appState.prefs
        if hooks.overflowPanelViewProvider() != nil { hooks.toggleOverflowBar() }
        defer {
            hooks.setShelfBenchPointer(nil)
            if hooks.overflowPanelViewProvider() != nil { hooks.toggleOverflowBar() }
            appState.prefs = saved
        }
        appState.prefs.menuBarShelfMode = .bartenderBar
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(500))
        guard await waitForShelfScan(hooks), let window = hooks.overflowPanelViewProvider()?.window else {
            return (false, "missing shelf or unfinished scan")
        }
        let anchoredFrame = window.frame
        let inside = NSPoint(x: anchoredFrame.midX, y: anchoredFrame.midY)
        let outside = NSPoint(x: anchoredFrame.midX, y: anchoredFrame.minY - 10)
        hooks.setShelfBenchPointer(outside)
        appState.prefs.menuBarOverflowIdleSeconds = 0.65
        try? await Task.sleep(for: .milliseconds(100))
        hooks.setShelfBenchPointer(inside)
        try? await Task.sleep(for: .milliseconds(900))
        guard hooks.overflowPanelViewProvider()?.window === window, window.frame == anchoredFrame else { return (false, "closed or moved under stationary pointer") }
        hooks.setShelfBenchPointer(outside)
        try? await Task.sleep(for: .milliseconds(150))
        guard hooks.overflowPanelViewProvider()?.window === window, window.frame == anchoredFrame else { return (false, "closed or moved before grace period") }
        guard let idleView = hooks.overflowPanelViewProvider(), await sampleShelfDismissal(idleView, timeout: .seconds(1)) != nil,
              await waitForShelfRelease(hooks) else { return (false, "idle exit skipped animation or release") }
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(900))
        return (hooks.overflowPanelViewProvider() != nil, "hoverHeld=true exitDelay=true manualReopen=true")
    }

    private func verifyMenuBarAppearance(_ hooks: FeatureHooks) async -> (Bool, String) {
        let savedPrefs = appState.prefs
        let savedSection = appState.selectedSettingsSection
        let savedSettings = appState.showSettings
        let savedLang = appState.language
        defer {
            appState.prefs = savedPrefs
            appState.selectedSettingsSection = savedSection
            appState.showSettings = savedSettings
            appState.language = savedLang
        }
        var prefs = savedPrefs
        prefs.showMenuBarCPU = true
        prefs.showMenuBarMemory = true
        prefs.showMenuBarGPU = true
        prefs.showMenuBarBattery = false
        prefs.showMenuBarPowerWatts = false
        prefs.showMenuBarTemp = false
        prefs.showMenuBarFanRPM = false
        prefs.menuBarDotOnly = false
        prefs.menuBarIcons = .init()
        appState.prefs = prefs
        appState.language = .zhHans
        appState.showSettings = true
        appState.selectedSettingsSection = .appearance
        try? await Task.sleep(for: .milliseconds(450))
        guard let button = hooks.statusBarButton(),
              let window = hooks.settingsWindowProvider(),
              let root = window.contentView else {
            return (false, "missing appearance window")
        }
        func findPickers(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl, control.accessibilityIdentifier().hasPrefix("appearance.") { return [control] }
            return view.subviews.flatMap { findPickers(in: $0) }
        }
        // Enable the optional GPU reading through its normal sampling path before measuring geometry.
        let gpuDeadline = ContinuousClock.now.advanced(by: .seconds(6))
        while appState.vitals?.gpuUtilizationPercent == nil, ContinuousClock.now < gpuDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        let gpuSample = appState.vitals?.gpuUtilizationPercent
        let controls = findPickers(in: root)
        var selected = 0
        // Changing the visible readings on entry can reposition a window.
        // Measure style changes after the new status item's anchor has settled.
        var previousFrame = window.frame
        var previousWidth = button.image?.size.width
        var stableFrames = 0
        for _ in 0..<35 {
            try? await Task.sleep(for: .milliseconds(50))
            let width = button.image?.size.width
            if window.frame == previousFrame, width == previousWidth { stableFrames += 1 } else { stableFrames = 0 }
            previousFrame = window.frame
            previousWidth = width
            if stableFrames >= 8 { break }
        }
        guard stableFrames >= 8 else { return (false, "initial status item anchor did not settle") }
        let originalX = window.frame.minX
        for metric in MenuBarMetric.allCases {
            guard let control = controls.first(where: { $0.accessibilityIdentifier() == "appearance." + metric.rawValue }) else {
                return (false, "missing title or icon in picker for \(metric)")
            }
            let sample = MenuBarReading.example(for: metric)
            for scale: CGFloat in [1, 2] {
                let images = metric.icons.compactMap {
                    MenuBarRenderer.specimen(sample.item(icon: $0), scale: scale).tiffRepresentation
                }
                guard Set(images).count == metric.icons.count else { return (false, "indistinct \(metric) at \(scale)x") }
            }
            for index in metric.icons.indices {
                let prior = button.image
                if let menu = control as? NSPopUpButton, let item = menu.item(at: index), item.image != nil, !item.title.isEmpty {
                    menu.selectItem(at: index)
                } else if let segments = control as? NSSegmentedControl, segments.image(forSegment: index) != nil, segments.label(forSegment: index) != nil {
                    segments.selectedSegment = index
                } else {
                    return (false, "missing artwork or label: \(metric) at \(index)")
                }
                _ = control.sendAction(control.action, to: control.target)
                try? await Task.sleep(for: .milliseconds(50))
                guard appState.prefs.menuBarIcons[metric] == metric.icons[index], window.isVisible,
                      abs(window.frame.minX - originalX) <= 1 / window.backingScaleFactor else {
                    return (false, "metric=\(metric) index=\(index) stored=\(appState.prefs.menuBarIcons[metric]) visible=\(window.isVisible) xDelta=\(window.frame.minX - originalX)")
                }
                if index > 0, metric == .cpu || metric == .memory || (metric == .gpu && gpuSample != nil), button.image === prior {
                    return (false, "status item did not update for \(metric)")
                }
                selected += 1
            }
        }
        if captureDirectory != nil {
            let priorWindowAppearance = window.appearance
            defer {
                window.appearance = priorWindowAppearance
            }
            appState.prefs.menuBarIcons[.cpu] = .cpuLabel
            appState.prefs.menuBarIcons[.memory] = .ramLabel
            appState.prefs.menuBarIcons[.gpu] = .gpuLabel
            window.appearance = NSAppearance(named: .aqua)
            try? await Task.sleep(for: .milliseconds(200))
            await captureWindowSnapshot(window, filename: "appearance_zh.png")
            appState.prefs.menuBarIcons[.cpu] = .cpuBadge
            appState.prefs.menuBarIcons[.memory] = .ramBadge
            appState.language = .en
            window.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(250))
            await captureWindowSnapshot(window, filename: "appearance_en.png")
        }
        return (true, "pickers=\(MenuBarMetric.allCases.count) gpu=\(gpuSample.map { String(format: "%.0f%%", $0) } ?? "unavailable") selections=\(selected) distinctAt1xAnd2x=true fixedWindow=true")
    }

    private func measure(_ name: String, work: () async -> String) async {
        let fpBefore = currentFootprintMB()
        var fpPeak = fpBefore
        let ruBefore = currentRUsage()
        let t0 = monotonicSeconds()

        let peakTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { break }
                let cur = self.currentFootprintMB()
                if cur > fpPeak {
                    fpPeak = cur
                }
            }
        }

        log("PHASE_BEGIN \(name)")
        let note = await work()
        peakTask.cancel()

        let wall = max(0.001, monotonicSeconds() - t0)
        let ruAfter = currentRUsage()
        let fpAfter = currentFootprintMB()
        fpPeak = max(fpPeak, fpAfter)

        let selfUserMs = (ruAfter.selfUser - ruBefore.selfUser) * 1000.0
        let selfSysMs = (ruAfter.selfSys - ruBefore.selfSys) * 1000.0
        let selfCPUPct = ((selfUserMs + selfSysMs) / (wall * 1000.0)) * 100.0

        let childUserMs = (ruAfter.childUser - ruBefore.childUser) * 1000.0
        let childSysMs = (ruAfter.childSys - ruBefore.childSys) * 1000.0
        let childCPUPct = ((childUserMs + childSysMs) / (wall * 1000.0)) * 100.0

        recordedMetrics.append(
            PhaseMetric(
                name: name,
                wallSeconds: wall,
                selfUserMs: selfUserMs,
                selfSysMs: selfSysMs,
                selfCPUPercent: selfCPUPct,
                childUserMs: childUserMs,
                childSysMs: childSysMs,
                childCPUPercent: childCPUPct,
                fpBeforeMB: fpBefore,
                fpAfterMB: fpAfter,
                fpPeakMB: fpPeak,
                note: note
            )
        )

        let paddedName = name.padding(toLength: 38, withPad: " ", startingAt: 0)
        log(String(
            format: "PHASE_END %@ wall=%.2fs selfCPU=%.2f%%(u=%.1f,s=%.1fms) childCPU=%.2f%%(u=%.1f,s=%.1fms) fp=%.1f->%.1f(peak=%.1f)MB (%@)",
            paddedName, wall, selfCPUPct, selfUserMs, selfSysMs, childCPUPct, childUserMs, childSysMs, fpBefore, fpAfter, fpPeak, note
        ))
    }

    private func collectHoverViews(in view: NSView) -> [HoverBackdropNSView] {
        guard !view.isHidden else { return [] }
        var found: [HoverBackdropNSView] = []
        if let hover = view as? HoverBackdropNSView {
            found.append(hover)
        }
        for sub in view.subviews {
            found.append(contentsOf: collectHoverViews(in: sub))
        }
        return found
    }

    private func hitHoverView(atWindowPoint pt: NSPoint, in views: [HoverBackdropNSView]) -> HoverBackdropNSView? {
        for v in views where !v.isHiddenOrHasHiddenAncestor {
            let local = v.convert(pt, from: nil)
            if v.bounds.contains(local) {
                return v
            }
        }
        return nil
    }

    private func makeMouseEvent(window: NSWindow?, type: NSEvent.EventType, point: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: (type == .leftMouseDown || type == .leftMouseUp) ? 1 : 0,
            pressure: (type == .leftMouseDown) ? 1.0 : 0.0
        )
    }

    private func monotonicSeconds() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }

    private func currentRUsage() -> RUsageSnapshot {
        var ruSelf = rusage()
        getrusage(RUSAGE_SELF, &ruSelf)
        var ruChild = rusage()
        getrusage(RUSAGE_CHILDREN, &ruChild)
        return RUsageSnapshot(
            selfUser: Double(ruSelf.ru_utime.tv_sec) + Double(ruSelf.ru_utime.tv_usec) / 1_000_000.0,
            selfSys: Double(ruSelf.ru_stime.tv_sec) + Double(ruSelf.ru_stime.tv_usec) / 1_000_000.0,
            childUser: Double(ruChild.ru_utime.tv_sec) + Double(ruChild.ru_utime.tv_usec) / 1_000_000.0,
            childSys: Double(ruChild.ru_stime.tv_sec) + Double(ruChild.ru_stime.tv_usec) / 1_000_000.0
        )
    }

    private func currentFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    private func sweepCurrentTabHover(ticks: Int) async {
        guard let pop = popoverProvider(),
              let popWin = pop.contentViewController?.view.window,
              let contentView = pop.contentViewController?.view else {
            return
        }
        let hoverViews = collectHoverViews(in: contentView)
        let bounds = contentView.bounds
        var currentHover: HoverBackdropNSView?
        for i in 0..<ticks {
            let t = Double(i) / Double(max(1, ticks))
            let x = 30.0 + (bounds.width - 60.0) * (0.5 + 0.45 * sin(t * 14.0))
            let y = 70.0 + (bounds.height - 140.0) * (0.5 + 0.45 * cos(t * 11.0))
            let pt = NSPoint(x: x, y: y)
            if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: pt) {
                popWin.sendEvent(ev)
                let hit = hitHoverView(atWindowPoint: pt, in: hoverViews)
                if hit !== currentHover {
                    currentHover?.mouseExited(with: ev)
                    hit?.mouseEntered(with: ev)
                    currentHover = hit
                }
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: .zero) {
            currentHover?.mouseExited(with: ev)
        }
    }

    private func runVisualAudit() async {
        let savedPrefs = appState.prefs
        let savedLang = appState.language
        let savedAppearance = NSApp.appearance
        let savedFans = appState.fans
        let savedPorts = appState.listeningPorts
        let savedStartup = appState.startupItems
        let savedAnomalies = appState.anomalies

        let darkBg = NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
        let lightBg = NSColor(calibratedRed: 0.94, green: 0.94, blue: 0.96, alpha: 1.0)
        let darkApp = NSAppearance(named: .darkAqua)
        let lightApp = NSAppearance(named: .aqua)
        let hcDarkApp = NSAppearance(named: .accessibilityHighContrastDarkAqua)

        func setAppearance(_ app: NSAppearance?) {
            NSApp.appearance = app
            if let pop = popoverProvider() {
                pop.appearance = app
                pop.contentViewController?.view.window?.appearance = app
            }
        }

        func capturePopover(_ name: String, bg: NSColor, grayName: String? = nil, delayMs: Int = 280, beforeCapture: (() -> Void)? = nil) async {
            try? await Task.sleep(for: .milliseconds(delayMs))
            beforeCapture?()
            try? await Task.sleep(for: .milliseconds(60))
            await capturePopoverSnapshot(filename: name, fallbackBackground: bg, grayscaleFilename: grayName)
        }

        openAction()
        try? await Task.sleep(for: .milliseconds(300))

        // Inject realistic mixed warning + critical anomalies so Overview & Tab indicators show real severity shapes
        let stressAnomalies: [Anomaly] = [
            Anomaly(
                id: "audit-crit-cpu",
                muteKey: "cpu:webkit",
                severity: .critical,
                title: "高 CPU 占用：com.apple.WebKit.WebContent.DevelopmentHelper (98765)",
                detail: "CPU 142% 已持续 12m",
                advice: "进程持续高占用 CPU，可定位进程树排查或发送 SIGTERM 终止。",
                category: .cpu,
                target: .process(pid: 98765, name: "com.apple.WebKit.WebContent.DevelopmentHelper", canTerminate: true)
            ),
            Anomaly(
                id: "audit-warn-port",
                muteKey: "port:哔哩哔哩:63339",
                severity: .warning,
                title: "哔哩哔哩 正在监听端口 63339",
                detail: "局域网中的其他设备可能连接此端口（*:63339）",
                advice: "监听在所有网卡地址，如为常用可信应用可直接信任端口。",
                category: .network,
                target: .listeningPort(id: "audit-port-1", command: "哔哩哔哩", pid: 6182, port: 63339, address: "*", user: NSUserName())
            )
        ]
        appState.anomalies = stressAnomalies

        // 1. Overview: Dark ZH (+ Grayscale), Light ZH, Increase Contrast Dark ZH, Dark EN
        appState.showSettings = false
        appState.selectedTab = .overview
        appState.language = .zhHans
        setAppearance(darkApp)
        await capturePopover("va_01_overview_dark_zh.png", bg: darkBg, grayName: "va_01_overview_dark_zh_gray.png") {
            self.appState.anomalies = stressAnomalies
        }
        setAppearance(lightApp)
        await capturePopover("va_01_overview_light_zh.png", bg: lightBg) {
            self.appState.anomalies = stressAnomalies
        }
        setAppearance(hcDarkApp)
        await capturePopover("va_01_overview_hc_dark_zh.png", bg: darkBg) {
            self.appState.anomalies = stressAnomalies
        }
        appState.language = .en
        setAppearance(darkApp)
        await capturePopover("va_01_overview_dark_en.png", bg: darkBg) {
            self.appState.anomalies = stressAnomalies
        }

        // 2. Battery: Dark ZH (+ Grayscale), Light ZH, Dark EN (charge limit active at 80%)
        appState.prefs.chargeLimitEnabled = true
        appState.prefs.chargeLimitPercent = 80
        appState.selectedTab = .battery
        appState.language = .zhHans
        setAppearance(darkApp)
        await capturePopover("va_02_battery_dark_zh.png", bg: darkBg, grayName: "va_02_battery_dark_zh_gray.png")
        setAppearance(lightApp)
        await capturePopover("va_02_battery_light_zh.png", bg: lightBg)
        appState.language = .en
        setAppearance(darkApp)
        await capturePopover("va_02_battery_dark_en.png", bg: darkBg)

        // 3. Fans: 4-digit RPM stress with real asymmetric MBP ranges (1499–4296 & 1499–4744 RPM)
        // in System Auto (ZH & EN) AND Manual Active (ZH)
        let stressFansAuto = [
            FanInfo(index: 0, name: "Left Fan", actualRPM: 3842, minRPM: 1499, maxRPM: 4296, targetRPM: 4200, mode: .auto, rpmDataType: "flt "),
            FanInfo(index: 1, name: "Right Fan", actualRPM: 0, minRPM: 1499, maxRPM: 4744, targetRPM: 1499, mode: .auto, rpmDataType: "flt ")
        ]
        let stressFansManual = [
            FanInfo(index: 0, name: "Left Fan", actualRPM: 3842, minRPM: 1499, maxRPM: 4296, targetRPM: 4200, mode: .manual, rpmDataType: "flt "),
            FanInfo(index: 1, name: "Right Fan", actualRPM: 4185, minRPM: 1499, maxRPM: 4744, targetRPM: 4200, mode: .manual, rpmDataType: "flt ")
        ]
        appState.fans = stressFansAuto
        appState.selectedTab = .fans
        appState.language = .zhHans
        setAppearance(darkApp)
        await capturePopover("va_03_fans_stress_zh.png", bg: darkBg) {
            self.appState.fans = stressFansAuto
        }
        appState.language = .en
        await capturePopover("va_03_fans_stress_en.png", bg: darkBg) {
            self.appState.fans = stressFansAuto
        }
        appState.language = .zhHans
        appState.fans = stressFansManual
        try? await Task.sleep(for: .milliseconds(550))
        await capturePopover("va_03_fans_manual_zh.png", bg: darkBg) {
            self.appState.fans = stressFansManual
        }
        appState.fans = stressFansAuto

        // 4. Processes: EN top + scrolled to bottom
        appState.selectedTab = .processes
        appState.language = .en
        setAppearance(darkApp)
        await capturePopover("va_04_processes_en.png", bg: darkBg)
        if let rootView = popoverProvider()?.contentViewController?.view {
            let scrolled = scrollActiveScrollViewToBottom(in: rootView)
            log("AUDIT_SCROLL tab=processes scrolled=\(scrolled)")
        }
        await capturePopover("va_04_processes_bottom.png", bg: darkBg)

        // 5. Startup: long labels, independent runtime/enablement states, top + scrolled to bottom.
        let savedStartupIncomplete = appState.startupAuditIncomplete
        var stressStartup: [StartupItem] = [
            StartupItem(
                id: "audit-startup-unknown",
                label: "com.example.runtime-unavailable",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.example.runtime-unavailable.plist",
                executablePath: nil,
                runtimeState: .unknown,
                pid: nil,
                enablement: .enabled,
                lastExitCode: nil,
                runs: nil,
                keepAlive: false,
                runAtLoad: false,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-1",
                label: "com.microsoft.autoupdate.helper.background.updater",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist",
                executablePath: "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app/Contents/MacOS/msupdate",
                isLoaded: true,
                isRunning: false,
                pid: nil,
                isDisabled: false,
                lastExitCode: 78,
                runs: 14,
                keepAlive: true,
                runAtLoad: true,
                issue: .crashLoop(runs: 14, exitCode: 78),
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-3",
                label: "com.oray.sunlogin.desktopagent",
                scope: .globalAgent,
                plistPath: "/Library/LaunchAgents/com.oray.sunlogin.desktopagent.plist",
                executablePath: "/Applications/AweSun.app/Contents/MacOS/AweSun",
                isLoaded: true,
                isRunning: true,
                pid: 1842,
                isDisabled: false,
                lastExitCode: 0,
                runs: 1,
                keepAlive: true,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-4",
                label: "com.oray.sunlogin.service",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.oray.sunlogin.service.plist",
                executablePath: "/Applications/AweSun.app/Contents/Helpers/SunloginService",
                runtimeState: .running,
                pid: 912,
                enablement: .disabled,
                lastExitCode: 0,
                runs: 1,
                keepAlive: true,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-2",
                label: "com.openai.codex.desktop.background-agent",
                scope: .userAgent,
                plistPath: "~/Library/LaunchAgents/com.openai.codex.plist",
                executablePath: "/Applications/Codex.app/Contents/MacOS/Codex",
                isLoaded: false,
                isRunning: false,
                pid: nil,
                isDisabled: true,
                lastExitCode: 0,
                runs: 1,
                keepAlive: false,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            )
        ]
        stressStartup.append(contentsOf: savedStartup)
        appState.applyStartupAudit(AuditSnapshot(entries: stressStartup, isComplete: false))
        appState.selectedTab = .startup
        appState.language = .en
        await capturePopover("va_05_startup_en.png", bg: darkBg)
        if let rootView = popoverProvider()?.contentViewController?.view {
            let scrolled = scrollActiveScrollViewToBottom(in: rootView)
            log("AUDIT_SCROLL tab=startup scrolled=\(scrolled)")
        }
        await capturePopover("va_05_startup_bottom.png", bg: darkBg)
        appState.applyStartupAudit(AuditSnapshot(entries: savedStartup, isComplete: !savedStartupIncomplete))

        // 6. Ports: wildcard, specific interface, loopback and unknown bindings.
        var stressPorts: [ListeningPort] = [
            ListeningPort(id: "audit-p1", command: "wpsclouds", pid: 33335, user: NSUserName(), protocolVersion: "IPv4", address: "*", port: 65118, isExpectedSystemService: false),
            ListeningPort(id: "audit-p2", command: "com.apple.WebKit.WebContent.DevelopmentHelper", pid: 98765, user: NSUserName(), protocolVersion: "IPv4", address: "127.0.0.1", port: 54321, isExpectedSystemService: false),
            ListeningPort(id: "audit-p3", command: "node", pid: 14001, user: NSUserName(), protocolVersion: "IPv6", address: "[::1]", port: 4001, isExpectedSystemService: false),
            ListeningPort(id: "audit-p4", command: "Developer Preview", pid: 14002, user: NSUserName(), protocolVersion: "IPv6", address: "[2001:db8::10]", port: 4002, isExpectedSystemService: false),
            ListeningPort(id: "audit-p5", command: "Listener", pid: 14003, user: NSUserName(), protocolVersion: "IPv4", address: "unavailable", port: 4003, isExpectedSystemService: false)
        ]
        stressPorts.append(contentsOf: savedPorts)
        appState.listeningPorts = stressPorts
        appState.hideExpectedSystemPorts = false
        appState.selectedTab = .ports
        appState.selectedPortsSection = .ports
        appState.language = .en
        await capturePopover("va_06_ports_en.png", bg: darkBg)
        if let rootView = popoverProvider()?.contentViewController?.view {
            let scrolled = scrollActiveScrollViewToBottom(in: rootView)
            log("AUDIT_SCROLL tab=ports scrolled=\(scrolled)")
        }
        await capturePopover("va_06_ports_bottom.png", bg: darkBg)

        // 7. Settings: Light ZH, Dark EN, and scrolled to absolute bottom
        appState.showSettings = true
        appState.prefs.notchIslandEnabled = true
        appState.prefs.menuBarShelfMode = .yieldSpace
        appState.language = .zhHans
        appState.selectedSettingsSection = .general
        setAppearance(lightApp)
        try? await Task.sleep(for: .milliseconds(480))
        if let settingsWin = featureHooks?.settingsWindowProvider() {
            settingsWin.appearance = lightApp
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_light_zh.png")
        }
        appState.language = .en
        setAppearance(darkApp)
        try? await Task.sleep(for: .milliseconds(280))
        if let settingsWin = featureHooks?.settingsWindowProvider() {
            settingsWin.appearance = darkApp
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_dark_en.png")
        }
        appState.selectedSettingsSection = .monitoring
        try? await Task.sleep(for: .milliseconds(280))
        if let settingsWin = featureHooks?.settingsWindowProvider() {
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_monitoring_en.png")
        }
        appState.selectedSettingsSection = .menuBar
        try? await Task.sleep(for: .milliseconds(280))
        if let settingsWin = featureHooks?.settingsWindowProvider() {
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_menubar_en.png")
        }
        appState.selectedSettingsSection = .notch
        try? await Task.sleep(for: .milliseconds(280))
        if let settingsWin = featureHooks?.settingsWindowProvider() {
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_notch_en.png")
            if let rootView = settingsWin.contentView {
                let scrolled = scrollActiveScrollViewToBottom(in: rootView)
                log("AUDIT_SCROLL tab=settings scrolled=\(scrolled)")
            }
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_bottom.png")
        }

        // 8. Notch Island: 57m collapsed in ZH & EN + Expanded with long `>>` hierarchical location + Grayscale
        if let hooks = featureHooks {
            closeAction()
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowFocusPrompts = true
            appState.prefs.notchShowCalendar = true
            appState.prefs.notchShowSystemPulse = true
            hooks.syncNotchState()
            try? await Task.sleep(for: .milliseconds(300))

            let now = Date()
            let cal = Calendar.current
            let todayStart = cal.startOfDay(for: now)
            let tomorrowStart = cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
            let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
            let day3Start = cal.date(byAdding: .day, value: 3, to: todayStart) ?? todayStart.addingTimeInterval(3 * 86_400)

            let stressEvents = [
                CalendarEventSummary(
                    id: "audit-evt-yest",
                    title: "数据结构上机实验",
                    startDate: yesterdayStart.addingTimeInterval(14 * 3600),
                    endDate: yesterdayStart.addingTimeInterval(16 * 3600),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.68,
                    colorGreen: 0.48,
                    colorBlue: 0.96,
                    location: "软件学院机房 301"
                ),
                CalendarEventSummary(
                    id: "audit-evt-done-1",
                    title: "线性代数 (上午已结束)",
                    startDate: todayStart.addingTimeInterval(8 * 3600),
                    endDate: todayStart.addingTimeInterval(9.75 * 3600),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.96,
                    colorGreen: 0.62,
                    colorBlue: 0.20,
                    location: "东上院 102"
                ),
                CalendarEventSummary(
                    id: "audit-evt-done-2",
                    title: "团队周会同步",
                    startDate: todayStart.addingTimeInterval(10.5 * 3600),
                    endDate: todayStart.addingTimeInterval(11.5 * 3600),
                    isAllDay: false,
                    calendarTitle: "Work",
                    colorRed: 0.24,
                    colorGreen: 0.80,
                    colorBlue: 0.48,
                    location: "线上会议"
                ),
                CalendarEventSummary(
                    id: "audit-evt-57m",
                    title: "汇编语言与微机接口实验 (304519020)",
                    startDate: now.addingTimeInterval(-33 * 60),
                    endDate: now.addingTimeInterval(57 * 60),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.58,
                    colorBlue: 0.98,
                    location: "上海交通大学闵行主校区 >> 东中院 >> 微机实验室 204"
                ),
                CalendarEventSummary(
                    id: "audit-evt-next",
                    title: "Computer Architecture Seminar",
                    startDate: now.addingTimeInterval(120 * 60),
                    endDate: now.addingTimeInterval(180 * 60),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.80,
                    colorBlue: 0.48,
                    location: "Campus A > Bldg 2 > Room 305",
                    meetingURL: "https://zoom.us/j/123456789"
                ),
                CalendarEventSummary(
                    id: "audit-evt-night",
                    title: "晚间自习与实验报告整理",
                    startDate: now.addingTimeInterval(210 * 60),
                    endDate: now.addingTimeInterval(270 * 60),
                    isAllDay: false,
                    calendarTitle: "Personal",
                    colorRed: 0.48,
                    colorGreen: 0.52,
                    colorBlue: 1.0,
                    location: "包玉刚图书馆 4F"
                ),
                CalendarEventSummary(
                    id: "audit-evt-tmrw-allday",
                    title: "实验报告提交截止",
                    startDate: tomorrowStart,
                    endDate: tomorrowStart.addingTimeInterval(86_399),
                    isAllDay: true,
                    calendarTitle: "Deadlines",
                    colorRed: 0.96,
                    colorGreen: 0.36,
                    colorBlue: 0.36
                ),
                CalendarEventSummary(
                    id: "audit-evt-tmrw-1",
                    title: "操作系统原理与实践",
                    startDate: tomorrowStart.addingTimeInterval(10 * 3600),
                    endDate: tomorrowStart.addingTimeInterval(11.75 * 3600),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.58,
                    colorBlue: 0.98,
                    location: "闵行校区 >> 东中院 >> 1-201"
                ),
                CalendarEventSummary(
                    id: "audit-evt-tmrw-2",
                    title: "Design Review Sync",
                    startDate: tomorrowStart.addingTimeInterval(15 * 3600),
                    endDate: tomorrowStart.addingTimeInterval(16 * 3600),
                    isAllDay: false,
                    calendarTitle: "Work",
                    colorRed: 0.24,
                    colorGreen: 0.80,
                    colorBlue: 0.48,
                    meetingURL: "https://meet.google.com/abc-defg-hij"
                ),
                CalendarEventSummary(
                    id: "audit-evt-d3",
                    title: "周末技术分享沙龙",
                    startDate: day3Start.addingTimeInterval(14 * 3600),
                    endDate: day3Start.addingTimeInterval(17 * 3600),
                    isAllDay: false,
                    calendarTitle: "Events",
                    colorRed: 1.0,
                    colorGreen: 0.66,
                    colorBlue: 0.24,
                    location: "创新中心报告厅"
                )
            ]

            appState.language = .zhHans
            hooks.injectNotchSample(true, stressEvents)
            hooks.collapseNotch()
            try? await Task.sleep(for: .milliseconds(420))
            if let notchView = hooks.notchPanelViewProvider() {
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureViewSnapshot(notchView, filename: "va_08_notch_collapsed_57m_zh.png")
            }

            appState.language = .en
            hooks.injectNotchSample(true, stressEvents)
            try? await Task.sleep(for: .milliseconds(300))
            if let notchView = hooks.notchPanelViewProvider() {
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureViewSnapshot(notchView, filename: "va_08_notch_collapsed_57m_en.png")
            }

            // Isolate the calendar preview from live hover, click-outside and EventKit updates.
            appState.language = .zhHans
            appState.onPreviewNotchEffect?(.expand)
            let preview = hooks.settingsPreviewController()
            preview?.injectBenchSampleData(focusActive: true, sampleEvents: stressEvents)
            try? await Task.sleep(for: .milliseconds(480))
            if let notchView = preview?.panelContentViewForBench {
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureCompositedSnapshot(
                    notchView,
                    filename: "va_08_notch_expanded_long_loc.png",
                    background: nil,
                    grayscaleFilename: "va_08_notch_expanded_gray.png"
                )
                let scrolled = scrollActiveScrollViewToBottom(in: notchView)
                log("AUDIT_SCROLL tab=notch_today scrolled=\(scrolled)")
                try? await Task.sleep(for: .milliseconds(160))
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureViewSnapshot(notchView, filename: "va_08_notch_expanded_today_bottom.png")
            }

            // Switch horizontally to Tomorrow (+1)
            preview?.previewSelectDayOffset(1)
            try? await Task.sleep(for: .milliseconds(420))
            if let notchView = preview?.panelContentViewForBench {
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureViewSnapshot(notchView, filename: "va_08_notch_expanded_tomorrow.png")
            }

            // Switch horizontally to Yesterday (-1)
            preview?.previewSelectDayOffset(-1)
            try? await Task.sleep(for: .milliseconds(420))
            if let notchView = preview?.panelContentViewForBench {
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureViewSnapshot(notchView, filename: "va_08_notch_expanded_yesterday.png")
            }

            // Single notification toast & 3-row vertically expanded burst stack (+ grayscale)
            hooks.endSettingsPreview()
            hooks.collapseNotch()
            try? await Task.sleep(for: .milliseconds(320))
            hooks.previewNotchNotificationStack(1)
            try? await Task.sleep(for: .milliseconds(420))
            if let notchView = hooks.notchPanelViewProvider() {
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureViewSnapshot(notchView, filename: "va_08_notch_notif_single.png")
            }

            hooks.previewNotchNotificationStack(4)
            try? await Task.sleep(for: .milliseconds(420))
            if let notchView = hooks.notchPanelViewProvider() {
                notchView.window?.layoutIfNeeded()
                notchView.window?.displayIfNeeded()
                captureCompositedSnapshot(
                    notchView,
                    filename: "va_08_notch_notif_stack.png",
                    background: nil,
                    grayscaleFilename: "va_08_notch_notif_stack_gray.png"
                )
            }

            hooks.collapseNotch()
            appState.prefs.notchIslandEnabled = false
            hooks.syncNotchState()
        }

        // Restore all live state & preferences
        setAppearance(savedAppearance)
        appState.showSettings = false
        appState.fans = savedFans
        appState.listeningPorts = savedPorts
        appState.startupItems = savedStartup
        appState.anomalies = savedAnomalies
        appState.language = savedLang
        appState.prefs = savedPrefs
        log("VISUAL_AUDIT_DONE")
    }

    private func scrollActiveScrollViewToBottom(in rootView: NSView) -> Bool {
        func findVisibleScrollViews(in view: NSView) -> [NSScrollView] {
            guard !view.isHidden else { return [] }
            var result: [NSScrollView] = []
            if let sv = view as? NSScrollView, sv.documentView != nil {
                result.append(sv)
            }
            for sub in view.subviews {
                result.append(contentsOf: findVisibleScrollViews(in: sub))
            }
            return result
        }
        let scrollViews = findVisibleScrollViews(in: rootView)
        guard let sv = scrollViews.max(by: { $0.bounds.height < $1.bounds.height }),
              let doc = sv.documentView else {
            return false
        }
        let maxY = max(0, doc.bounds.height - sv.contentView.bounds.height)
        let targetPoint = doc.isFlipped ? NSPoint(x: 0, y: maxY) : NSPoint(x: 0, y: 0)
        sv.contentView.scroll(to: targetPoint)
        sv.reflectScrolledClipView(sv.contentView)
        return maxY > 0
    }

    private func capturePopoverSnapshot(
        filename: String, fallbackBackground: NSColor? = nil, grayscaleFilename: String? = nil
    ) async {
        guard let dir = captureDirectory, let window = popoverProvider()?.contentViewController?.view.window,
              let view = window.contentView else { return }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        if CGPreflightScreenCaptureAccess(),
           let image = await captureWindowServerImage(window) {
            let rep = NSBitmapImageRep(cgImage: image)
            if let png = rep.representation(using: .png, properties: [:]) {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let path = dir.appendingPathComponent(filename)
                    try png.write(to: path)
                    log("CAPTURE_SAVED_WINDOW_SERVER \(path.path) size=\(image.width)x\(image.height)")
                    if let grayscaleFilename,
                       let gray = rep.converting(to: .genericGray, renderingIntent: .perceptual),
                       let grayPNG = gray.representation(using: .png, properties: [:]) {
                        try grayPNG.write(to: dir.appendingPathComponent(grayscaleFilename))
                    }
                    return
                } catch {
                    log("CAPTURE_WRITE_FAILED \(filename)")
                }
            }
        }
        log("CAPTURE_APPKIT_FALLBACK \(filename)")
        captureCompositedSnapshot(view, filename: filename, background: fallbackBackground, grayscaleFilename: grayscaleFilename)
    }

    private func captureWindowSnapshot(_ window: NSWindow, filename: String) async {
        guard let dir = captureDirectory, let view = window.contentView else { return }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        if CGPreflightScreenCaptureAccess(),
           let image = await captureWindowServerImage(window) {
            let rep = NSBitmapImageRep(cgImage: image)
            if let png = rep.representation(using: .png, properties: [:]) {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let path = dir.appendingPathComponent(filename)
                    try png.write(to: path)
                    log("CAPTURE_SAVED_WINDOW_SERVER \(path.path) size=\(image.width)x\(image.height)")
                    return
                } catch {
                    log("CAPTURE_WRITE_FAILED \(filename)")
                }
            }
        }
        log("CAPTURE_APPKIT_FALLBACK \(filename)")
        captureCompositedSnapshot(view, filename: filename, background: nil, grayscaleFilename: nil)
    }

    private func tabDeck(in view: NSView) -> AppKitTabDeckNSView? {
        if let deck = view as? AppKitTabDeckNSView { return deck }
        return view.subviews.lazy.compactMap { self.tabDeck(in: $0) }.first
    }

    private func captureWindowServerImage(_ window: NSWindow) async -> CGImage? {
        guard window.windowNumber > 0,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let target = content.windows.first(where: { $0.windowID == UInt32(window.windowNumber) }) else {
            return nil
        }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((target.frame.width * window.backingScaleFactor).rounded()))
        configuration.height = max(1, Int((target.frame.height * window.backingScaleFactor).rounded()))
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: target)
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private func captureCompositedSnapshot(
        _ view: NSView,
        filename: String,
        background: NSColor?,
        grayscaleFilename: String? = nil
    ) {
        guard let dir = captureDirectory else { return }
        autoreleasepool {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            view.layoutSubtreeIfNeeded()
            let bounds = view.bounds
            guard bounds.width > 1, bounds.height > 1,
                  let rawRep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                return
            }
            view.cacheDisplay(in: bounds, to: rawRep)

            let finalRep: NSBitmapImageRep
            if let bg = background {
                let w = rawRep.pixelsWide
                let h = rawRep.pixelsHigh
                guard let composited = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: w,
                    pixelsHigh: h,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) else { return }
                let img = NSImage(size: NSSize(width: w, height: h))
                img.addRepresentation(rawRep)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: composited)
                bg.setFill()
                NSRect(x: 0, y: 0, width: w, height: h).fill()
                img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
                NSGraphicsContext.restoreGraphicsState()
                finalRep = composited
            } else {
                finalRep = rawRep
            }

            if let pngData = finalRep.representation(using: .png, properties: [:]) {
                let dest = dir.appendingPathComponent(filename)
                try? pngData.write(to: dest)
                log("CAPTURE_SAVED \(dest.path) size=\(Int(bounds.width))x\(Int(bounds.height))")
            }

            if let grayName = grayscaleFilename,
               let grayRep = finalRep.converting(to: .genericGray, renderingIntent: .perceptual),
               let grayData = grayRep.representation(using: .png, properties: [:]) {
                let dest = dir.appendingPathComponent(grayName)
                try? grayData.write(to: dest)
                log("CAPTURE_SAVED_GRAY \(dest.path)")
            }
        }
    }

    private func captureUSBInsertion(_ controller: NotchIslandController, prefix: String) async {
        guard captureDirectory != nil, let view = controller.panelContentViewForBench else { return }
        let start = ContinuousClock.now
        for ms in [100, 150, 190, 220, 250, 280, 320, 370, 420, 480] {
            try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
            captureViewSnapshot(view, filename: "\(prefix)_\(ms).png")
        }
    }

    private func observeUSBMount(_ controller: NotchIslandController, prefix: String) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while controller.model.usbNotice?.kind != .volumeReady, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let mount = ContinuousClock.now
        if captureDirectory != nil, let view = controller.panelContentViewForBench {
            for ms in [45, 105, 165, 225] {
                try? await Task.sleep(until: mount.advanced(by: .milliseconds(ms)), clock: .continuous)
                captureViewSnapshot(view, filename: "\(prefix)_mark_\(ms).png")
            }
        }
        try? await Task.sleep(until: mount.advanced(by: .milliseconds(330)), clock: .continuous)
    }

    private func captureViewSnapshot(_ view: NSView, filename: String) {
        guard let dir = captureDirectory else { return }
        autoreleasepool {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            view.layoutSubtreeIfNeeded()
            let bounds = view.bounds
            guard bounds.width > 1, bounds.height > 1,
                  let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                return
            }
            view.cacheDisplay(in: bounds, to: rep)
            guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
            let dest = dir.appendingPathComponent(filename)
            try? pngData.write(to: dest)
            log("CAPTURE_SAVED \(dest.path) size=\(Int(bounds.width))x\(Int(bounds.height))")
        }
    }

    /// Captures deterministic 25fps frame sequences of Notch Island animations for README showcase GIFs.
    private func runGifShowcase() async {
        guard let dir = captureDirectory,
              let hooks = featureHooks,
              appState.hasHardwareNotchScreen else {
            log("GIF_SHOWCASE skipped (requires --ui-bench-capture and notched display)")
            return
        }

        let savedPrefs = appState.prefs
        let savedLang = appState.language
        closeAction()

        appState.language = .zhHans
        appState.prefs.notchIslandEnabled = true
        appState.prefs.notchShowCalendar = true
        appState.prefs.notchShowSystemPulse = true
        appState.prefs.notchShowFocusPrompts = true
        appState.prefs.notchShowUSBConnections = true
        appState.prefs.notchShowDisplayConnections = true
        appState.prefs.notchShowAudioConnections = true
        appState.prefs.notchShowWeatherGreeting = true
        appState.prefs.notchShowBatteryMilestones = true
        appState.prefs.notchShowBluetoothPeripherals = true
        appState.prefs.notchShowVolumeHUD = true
        appState.prefs.notchShowBrightnessHUD = true
        appState.prefs.notchShowPrivacyIndicators = true
        appState.prefs.notchDropShelfEnabled = true
        appState.prefs.notchShowNowPlaying = true
        appState.prefs.notchShowLyrics = true
        appState.prefs.notchShowCollapsedLyrics = true
        appState.prefs.notchShowNetworkStatus = true
        appState.prefs.menuBarIcons[.cpu] = .cpuLabel
        appState.prefs.menuBarIcons[.memory] = .ramLabel
        appState.prefs.menuBarIcons[.battery] = .cells
        hooks.syncNotchState()
        try? await Task.sleep(for: .milliseconds(300))

        guard let controller = hooks.notchController(),
              let view = controller.panelContentViewForBench else {
            appState.language = savedLang
            appState.prefs = savedPrefs
            hooks.syncNotchState()
            log("GIF_SHOWCASE missing_controller")
            return
        }

        func captureSequence(
            subdir: String,
            totalFrames: Int,
            intervalMs: Int = 40,
            events: [Int: () -> Void]
        ) async {
            let folder = dir.appendingPathComponent(subdir, isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let start = ContinuousClock.now
            for frame in 0..<totalFrames {
                if let trigger = events[frame] {
                    trigger()
                }
                if frame > 0 {
                    try? await Task.sleep(until: start.advanced(by: .milliseconds(frame * intervalMs)), clock: .continuous)
                }
                autoreleasepool {
                    view.layoutSubtreeIfNeeded()
                    let bounds = view.bounds
                    guard bounds.width > 1, bounds.height > 1,
                          let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
                    view.cacheDisplay(in: bounds, to: rep)
                    if let pngData = rep.representation(using: .png, properties: [:]) {
                        let dest = folder.appendingPathComponent(String(format: "frame_%04d.png", frame))
                        try? pngData.write(to: dest)
                    }
                }
            }
            log("GIF_SHOWCASE_SEQ \(subdir) frames=\(totalFrames)")
        }

        // 1. AirPods Sequential Wear / Case Return + Wired Headphones
        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        let airPodsID = "gif-airpods"
        let airPodsBat = NotchAudioNotice.Battery(leftPercent: 82, rightPercent: 85, casePercent: 41)
        let leftOnly = NotchAudioNotice.Placement(left: true, right: false)
        let bothEars = NotchAudioNotice.Placement(left: true, right: true)
        let rightOnly = NotchAudioNotice.Placement(left: false, right: true)
        let inCase = NotchAudioNotice.Placement(left: false, right: false)

        await captureSequence(
            subdir: "seq_airpods",
            totalFrames: 170,
            events: [
                8: {
                    controller.receiveAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: leftOnly))
                },
                26: {
                    controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: bothEars, previousPlacement: leftOnly))
                },
                48: {
                    controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: rightOnly, previousPlacement: bothEars))
                },
                66: {
                    controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: inCase, previousPlacement: rightOnly))
                },
                92: { controller.previewCollapse() },
                108: {
                    controller.receiveAudioEvent(NotchAudioNotice(id: "gif-wired", kind: .headphones))
                },
                152: { controller.previewCollapse() }
            ]
        )

        // 2. USB Drive Mount Morph, Safe Eject & External Display
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        let usbID: UInt64 = 900_001

        await captureSequence(
            subdir: "seq_usb_display",
            totalFrames: 214,
            events: [
                8: {
                    controller.receiveUSBEvent(USBConnectionNotice(id: usbID, name: "SanDisk Extreme Pro", kind: .storageConnected))
                },
                38: {
                    controller.receiveUSBEvent(USBConnectionNotice(
                        id: usbID,
                        name: "WorkSSD",
                        kind: .volumeReady,
                        usage: .init(total: 128_000_000_000, available: 82_000_000_000)
                    ))
                },
                82: {
                    controller.receiveUSBEvent(USBConnectionNotice(id: usbID, name: "WorkSSD", kind: .ejected))
                },
                124: { controller.previewCollapse() },
                140: {
                    controller.receiveUSBEvent(USBConnectionNotice(id: usbID + 1, name: "Studio Display", kind: .displayConnected))
                },
                194: { controller.previewCollapse() }
            ]
        )

        // 3. Bluetooth HID Peripherals (Magic Keyboard Connected + Magic Mouse Low Battery)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_bluetooth_hid",
            totalFrames: 146,
            events: [
                8: { controller.performSampleEffect(.bluetoothKeyboard) },
                56: { controller.previewCollapse() },
                72: { controller.performSampleEffect(.bluetoothMouse) },
                126: { controller.previewCollapse() }
            ]
        )

        // 4. Power Adapter & Battery Milestones (AC Connected -> 80% Charge Limit -> 20% Low Battery)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_power_battery",
            totalFrames: 184,
            events: [
                8: { controller.performSampleEffect(.powerConnected) },
                46: { controller.previewCollapse() },
                58: { controller.performSampleEffect(.batteryLimitReached) },
                104: { controller.previewCollapse() },
                118: { controller.performSampleEffect(.batteryLow) },
                164: { controller.previewCollapse() }
            ]
        )

        // 5. CoreAudio Liquid Volume HUD & Rotating Display Brightness Sun
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_volume_hud",
            totalFrames: 186,
            events: [
                8: { controller.presentVolumeHUD(NotchVolumeState(level: 0.28, isMuted: false)) },
                18: { controller.presentVolumeHUD(NotchVolumeState(level: 0.56, isMuted: false)) },
                28: { controller.presentVolumeHUD(NotchVolumeState(level: 0.84, isMuted: false)) },
                38: { controller.presentVolumeHUD(NotchVolumeState(level: 1.00, isMuted: false)) },
                56: { controller.presentVolumeHUD(NotchVolumeState(level: 0.64, isMuted: true)) },
                76: { controller.presentVolumeHUD(NotchVolumeState(level: 0.64, isMuted: false)) },
                96: { controller.previewCollapse() },
                110: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.28, isMuted: false)) },
                122: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.58, isMuted: false)) },
                134: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.86, isMuted: false)) },
                146: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 1.00, isMuted: false)) },
                168: { controller.previewCollapse() }
            ]
        )

        // 5b. Privacy Indicators (Camera Sonar + Mic Vocal Cadence) & Notch Drop Shelf
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_privacy_drop",
            totalFrames: 196,
            events: [
                8: { controller.performSampleEffect(.privacyCamera) },
                54: { controller.previewCollapse() },
                68: { controller.performSampleEffect(.privacyMic) },
                112: { controller.previewCollapse() },
                126: { controller.performSampleEffect(.dropShelf) },
                176: { controller.previewCollapse() }
            ]
        )

        // 5c. Now Playing Music Card (Resting Cover + GPU Spectrum -> Hover -> Expanded -> Pause Shrink -> Track Switch -> Collapse)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        let cover1 = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
        let cover2 = NotchNowPlayingArtworkFactory.previewCover(variant: 1)
        let musicTrack1 = NowPlayingTrack(
            source: .appleMusic,
            trackID: "gif:midnight-city",
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            duration: 243,
            elapsedAtSnapshot: 78,
            snapshotDate: Date(),
            isPlaying: true
        )
        let musicTrack1Paused = musicTrack1.updating(isPlaying: false, elapsed: 80, snapshotDate: Date())
        let musicTrack1Resumed = musicTrack1.updating(isPlaying: true, elapsed: 80, snapshotDate: Date())
        let musicTrack2 = NowPlayingTrack(
            source: .spotify,
            trackID: "gif:starlight",
            title: "Starlight",
            artist: "Muse",
            album: "Black Holes and Revelations",
            duration: 240,
            elapsedAtSnapshot: 42,
            snapshotDate: Date(),
            isPlaying: true
        )
        let musicLyrics1 = NotchNowPlayingCardView.previewSyncedLyrics(for: musicTrack1, language: .zhHans)
        let musicLyrics2 = NotchNowPlayingCardView.previewSyncedLyrics(for: musicTrack2, language: .zhHans)
        let darkAccent = NSColor(srgbRed: 0.12, green: 0.07, blue: 0.19, alpha: 1)

        await captureSequence(
            subdir: "seq_now_playing",
            totalFrames: 210,
            events: [
                6: { controller.injectBenchNowPlaying(track: musicTrack1, artwork: cover1.image, accent: cover1.accent, lyrics: musicLyrics1) },
                28: { controller.previewHoverPeek() },
                46: { controller.openNowPlayingForBench() },
                88: { controller.injectBenchNowPlaying(track: musicTrack1Paused, artwork: cover1.image, accent: cover1.accent, lyrics: musicLyrics1) },
                118: { controller.injectBenchNowPlaying(track: musicTrack1Resumed, artwork: cover1.image, accent: cover1.accent, lyrics: musicLyrics1) },
                146: {
                    let track = musicTrack2.updating(elapsed: musicTrack2.elapsedAtSnapshot, snapshotDate: Date())
                    controller.injectBenchNowPlaying(track: track, artwork: cover2.image, accent: cover2.accent, lyrics: musicLyrics2)
                },
                160: {
                    let elapsed = musicTrack2.elapsedAtSnapshot + 0.56
                    let track = musicTrack2.updating(elapsed: elapsed, snapshotDate: Date())
                    controller.injectBenchNowPlaying(track: track, artwork: cover2.image, accent: darkAccent, lyrics: musicLyrics2)
                },
                186: { controller.previewCollapse() },
                198: { controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil) }
            ]
        )

        // 6. Focus Mode, Caps Lock, Personal Hotspot & Offline Alert
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_focus_network",
            totalFrames: 212,
            events: [
                8: { controller.performSampleEffect(.focusWork) },
                44: { controller.previewCollapse() },
                56: { controller.performSampleEffect(.capsOn) },
                88: { controller.previewCollapse() },
                100: { controller.performSampleEffect(.networkHotspot) },
                142: { controller.previewCollapse() },
                154: { controller.performSampleEffect(.networkOffline) },
                194: { controller.previewCollapse() }
            ]
        )

        // 7. Daily Weather Greetings (Sunny Morning 20° -> Cold Rainy Evening 6° + 85% Rain)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_weather",
            totalFrames: 152,
            events: [
                8: { controller.performSampleEffect(.weatherSunny) },
                60: { controller.previewCollapse() },
                76: { controller.performSampleEffect(.weatherRainCold) },
                132: { controller.previewCollapse() }
            ]
        )

        // 8. Notification Stack, Imminent 3-Minute Schedule Countdown & Focus Timer Complete
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        let notifNow = Date()
        let imminentMeeting = CalendarEventSummary(
            id: "gif-evt-imminent",
            title: "产品交互与动效评审",
            startDate: notifNow.addingTimeInterval(158),
            endDate: notifNow.addingTimeInterval(45 * 60),
            isAllDay: false,
            calendarTitle: "Work",
            colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98,
            location: "Studio A",
            meetingURL: "https://meet.example.com/saum"
        )

        await captureSequence(
            subdir: "seq_notifications_schedule",
            totalFrames: 204,
            events: [
                8: { controller.injectBenchNotificationStack(count: 2) },
                60: { controller.previewCollapse() },
                76: {
                    controller.injectBenchSampleData(focusActive: false, sampleEvents: [imminentMeeting])
                    controller.previewSchedulePeek(countdown: true)
                },
                126: { controller.previewCollapse() },
                140: { controller.performSampleEffect(.timerComplete) },
                186: { controller.previewCollapse() }
            ]
        )

        // 9. Expanded Workspace & 7-Day Agenda + Focus Timer + Synced Menu Bar Icons
        let now = Date()
        let cal = Calendar.current
        let tomorrowNoon = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!.addingTimeInterval(10 * 3600)
        let showcaseEvents: [CalendarEventSummary] = [
            CalendarEventSummary(
                id: "gif-evt-1",
                title: "产品交互与动效评审",
                startDate: now.addingTimeInterval(-18 * 60),
                endDate: now.addingTimeInterval(42 * 60),
                isAllDay: false,
                calendarTitle: "Work",
                colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98,
                location: "Studio A"
            ),
            CalendarEventSummary(
                id: "gif-evt-2",
                title: "系统性能基线同步",
                startDate: now.addingTimeInterval(95 * 60),
                endDate: now.addingTimeInterval(140 * 60),
                isAllDay: false,
                calendarTitle: "Work",
                colorRed: 0.24, colorGreen: 0.82, colorBlue: 0.48,
                location: "线上会议"
            ),
            CalendarEventSummary(
                id: "gif-evt-3",
                title: "macOS 26 架构复盘",
                startDate: tomorrowNoon,
                endDate: tomorrowNoon.addingTimeInterval(3600),
                isAllDay: false,
                calendarTitle: "Work",
                colorRed: 0.72, colorGreen: 0.48, colorBlue: 0.98,
                location: "Room 302"
            )
        ]
        controller.injectBenchSampleData(focusActive: true, sampleEvents: showcaseEvents)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(450))

        await captureSequence(
            subdir: "seq_workspace",
            totalFrames: 158,
            events: [
                12: { controller.previewHoverPeek() },
                28: { controller.previewExpand() },
                58: { controller.previewSelectDayOffset(1) },
                84: { controller.previewSelectDayOffset(0) },
                106: { controller.startTimer(duration: 25 * 60) },
                134: { controller.previewCollapse() }
            ]
        )

        appState.language = savedLang
        appState.prefs = savedPrefs
        hooks.syncNotchState()
        log("GIF_SHOWCASE_DONE")
    }

    /// Captures live QQ Music Apple Music Sing lyrics + AirPods sequential & listening-mode GIF frames.
    private func runGifMusicAndAirPods() async {
        guard let dir = captureDirectory,
              let hooks = featureHooks,
              appState.hasHardwareNotchScreen else {
            log("GIF_LIVE skipped (requires --ui-bench-capture and notched display)")
            return
        }
        let savedLang = appState.language
        let savedPrefs = appState.prefs
        closeAction()
        appState.language = .zhHans
        appState.prefs.notchIslandEnabled = true
        appState.prefs.notchShowAudioConnections = true
        appState.prefs.notchShowNowPlaying = true
        appState.prefs.notchShowLyrics = true
        appState.prefs.notchShowCollapsedLyrics = true
        appState.prefs.notchOnlineArtwork = true
        hooks.syncNotchState()
        try? await Task.sleep(for: .milliseconds(300))

        guard let controller = hooks.notchController(),
              let view = controller.panelContentViewForBench else {
            appState.language = savedLang
            appState.prefs = savedPrefs
            hooks.syncNotchState()
            log("GIF_LIVE missing_controller")
            return
        }
        controller.model.showLyrics = true
        controller.model.showCollapsedLyrics = true

        func captureSequence(
            subdir: String,
            totalFrames: Int,
            intervalMs: Int = 40,
            events: [Int: () -> Void]
        ) async {
            let folder = dir.appendingPathComponent(subdir, isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let start = ContinuousClock.now
            for frame in 0..<totalFrames {
                if let trigger = events[frame] {
                    trigger()
                }
                if frame > 0 {
                    try? await Task.sleep(until: start.advanced(by: .milliseconds(frame * intervalMs)), clock: .continuous)
                }
                autoreleasepool {
                    view.layoutSubtreeIfNeeded()
                    let bounds = view.bounds
                    guard bounds.width > 1, bounds.height > 1,
                          let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
                    view.cacheDisplay(in: bounds, to: rep)
                    if let pngData = rep.representation(using: .png, properties: [:]) {
                        let dest = folder.appendingPathComponent(String(format: "frame_%04d.png", frame))
                        try? pngData.write(to: dest)
                    }
                }
            }
            log("GIF_LIVE_SEQ \(subdir) frames=\(totalFrames)")
        }

        // 1. Live QQ Music Song with Real Album Cover + Real QRC Word-Timed Apple Music Sing Lyrics
        var liveTrack: NowPlayingTrack?
        var liveArt: NSImage?
        var liveTint: NSColor?
        var liveLyrics: SongLyrics?

        if let qqApp = NSRunningApplication.runningApplications(withBundleIdentifier: NowPlayingSource.qqMusic.bundleIdentifier).first {
            let reader = DesktopPlayerReader()
            if let sampled = await reader.read([.qqMusic: qqApp.processIdentifier])[.qqMusic] {
                let catalog = DesktopMusicCatalog.shared
                let rec = try? await catalog.recording(for: sampled)
                let qrc = try? await catalog.wordTimedLyrics(for: sampled)
                let fallbackLrc = (qrc == nil) ? (try? await catalog.lyrics(for: sampled)) : nil
                let rawLoaded = qrc ?? fallbackLrc
                if let loaded = rawLoaded,
                   let cue = sampled.liveLyric,
                   loaded.lines.contains(where: { SongLyrics.detectsTraditionalPreference(displayed: cue.text, source: $0.text) == true }) {
                    liveLyrics = loaded.convertingToTraditionalChinese()
                } else {
                    liveLyrics = rawLoaded
                }

                if let artURL = rec?.artwork {
                    let cfg = URLSessionConfiguration.ephemeral
                    cfg.timeoutIntervalForRequest = 6
                    if let (data, resp) = try? await URLSession(configuration: cfg).data(from: artURL),
                       (resp as? HTTPURLResponse)?.statusCode == 200,
                       let img = NSImage(data: data) {
                        liveArt = img
                        liveTint = NotchNowPlayingMonitor.extractAccentColor(from: img) ?? .systemGreen
                    }
                }
                let duration = max(sampled.duration, rec?.duration ?? 0, 200)
                let startElapsed: TimeInterval = {
                    guard let lines = liveLyrics?.lines, !lines.isEmpty else { return max(12, sampled.elapsedAtSnapshot) }
                    func isCreditLine(_ s: String) -> Bool {
                        s.contains("：") || s.contains(":") || s.contains(" - ")
                            || s.contains("作词") || s.contains("作曲") || s.contains("编曲") || s.contains("制作")
                    }
                    if sampled.isPlaying, sampled.elapsedAtSnapshot > 14,
                       let frame = liveLyrics?.frame(at: sampled.elapsedAtSnapshot, trackDuration: duration),
                       !frame.isInterlude, let activeText = frame.activeText, !isCreditLine(activeText) {
                        return max(0, frame.lineStart - 0.12)
                    }
                    // Prefer 3 consecutive back-to-back vocal verse/chorus phrases (>15s) with QRC word timings
                    // and no interlude gap so collapsed chin -> hover -> expanded card flows without dots.
                    for maxSpan in [3.8, 5.8] {
                        for minTime in [15.0, 0.0] {
                            for i in 0..<max(0, lines.count - 3) {
                                let a = lines[i], b = lines[i + 1], c = lines[i + 2]
                                let aEnd = a.words.last?.end ?? (a.time + 2.5)
                                let bEnd = b.words.last?.end ?? (b.time + 2.5)
                                if a.time >= minTime && !a.words.isEmpty && !b.words.isEmpty && !c.words.isEmpty
                                    && !isCreditLine(a.text) && !isCreditLine(b.text) && !isCreditLine(c.text)
                                    && a.text.count >= 5 && b.text.count >= 5
                                    && (b.time - a.time) >= 1.8 && (b.time - a.time) <= maxSpan
                                    && (c.time - b.time) >= 1.8 && (c.time - b.time) <= maxSpan
                                    && (b.time - aEnd) <= 1.2 && (c.time - bEnd) <= 1.2 {
                                    return max(0, a.time - 0.08)
                                }
                            }
                        }
                    }
                    return max(0, (lines.first(where: { !$0.text.isEmpty && !isCreditLine($0.text) })?.time ?? 15) - 0.10)
                }()
                liveTrack = NowPlayingTrack(
                    source: .qqMusic,
                    trackID: sampled.trackID,
                    title: sampled.title,
                    artist: sampled.artist,
                    album: rec?.album ?? sampled.album,
                    duration: duration,
                    elapsedAtSnapshot: startElapsed,
                    snapshotDate: Date(),
                    isPlaying: true,
                    canSeek: sampled.canSeek
                )
                log("GIF_LIVE_TRACK title=\(sampled.title) artist=\(sampled.artist) album=\(rec?.album ?? "") wordTimed=\(liveLyrics?.lines.contains { !$0.words.isEmpty } == true) start=\(String(format: "%.2f", startElapsed))")
            }
        }

        let fallbackCover = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
        let baseTrack = liveTrack ?? NowPlayingTrack(
            source: .appleMusic,
            trackID: "gif-live:fallback",
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            duration: 243,
            elapsedAtSnapshot: 78,
            snapshotDate: Date(),
            isPlaying: true
        )
        let art = liveArt ?? fallbackCover.image
        let tint = liveTint ?? fallbackCover.accent
        let showcaseLyrics = liveLyrics ?? NotchNowPlayingCardView.previewSyncedLyrics(for: baseTrack, language: .zhHans)

        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_now_playing_live",
            totalFrames: 256,
            events: [
                4: {
                    let anchored = baseTrack.updating(elapsed: baseTrack.elapsedAtSnapshot, snapshotDate: Date())
                    controller.injectBenchNowPlaying(track: anchored, artwork: art, accent: tint, lyrics: showcaseLyrics)
                },
                48: { controller.previewHoverPeek() },
                70: { controller.openNowPlayingForBench() },
                214: { controller.previewCollapse() },
                244: { controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil, lyrics: nil) }
            ]
        )

        // 2. AirPods Sequential Wear / Case Return + Listening Mode (ANC -> Transparency -> Adaptive) + Wired Headphones
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        let airPodsID = "gif-airpods"
        let airPodsBat = NotchAudioNotice.Battery(leftPercent: 82, rightPercent: 85, casePercent: 41)
        let leftOnly = NotchAudioNotice.Placement(left: true, right: false)
        let bothEars = NotchAudioNotice.Placement(left: true, right: true)
        let rightOnly = NotchAudioNotice.Placement(left: false, right: true)
        let inCase = NotchAudioNotice.Placement(left: false, right: false)

        await captureSequence(
            subdir: "seq_airpods_modes",
            totalFrames: 240,
            events: [
                6: { controller.receiveAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: leftOnly)) },
                22: { controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: bothEars, previousPlacement: leftOnly)) },
                42: { controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: rightOnly, previousPlacement: bothEars)) },
                58: { controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: inCase, previousPlacement: rightOnly)) },
                80: { controller.previewCollapse() },
                92: {
                    controller.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: "gif-mode", deviceName: "AirPods Pro", mode: .noiseCancellation, previousMode: .off)),
                        forceImmediate: true
                    )
                },
                118: {
                    controller.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: "gif-mode", deviceName: "AirPods Pro", mode: .transparency, previousMode: .noiseCancellation)),
                        forceImmediate: true
                    )
                },
                144: {
                    controller.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: "gif-mode", deviceName: "AirPods Pro", mode: .adaptive, previousMode: .transparency)),
                        forceImmediate: true
                    )
                },
                172: { controller.previewCollapse() },
                186: { controller.receiveAudioEvent(NotchAudioNotice(id: "gif-wired", kind: .headphones)) },
                224: { controller.previewCollapse() }
            ]
        )

        controller.previewCollapse()
        controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil, lyrics: nil)
        try? await Task.sleep(for: .milliseconds(250))
        appState.language = savedLang
        appState.prefs = savedPrefs
        hooks.syncNotchState()
        log("GIF_LIVE_DONE dir=\(dir.path)")
    }

    private func log(_ message: String) {
        print(message)
        fflush(stdout)
    }
}
