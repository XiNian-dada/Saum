import AppKit
import Darwin
import Foundation
import QuartzCore
import SwiftUI
import SysPulseCore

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

    private let appState: AppState
    private let popoverProvider: () -> NSPopover?
    private let openAction: () -> Void
    private let closeAction: () -> Void
    private let reclaimAction: () async -> Void
    private var recordedMetrics: [PhaseMetric] = []

    init(
        appState: AppState,
        popoverProvider: @escaping () -> NSPopover?,
        openAction: @escaping () -> Void,
        closeAction: @escaping () -> Void,
        reclaimAction: @escaping () async -> Void
    ) {
        self.appState = appState
        self.popoverProvider = popoverProvider
        self.openAction = openAction
        self.closeAction = closeAction
        self.reclaimAction = reclaimAction
    }

    func run(filter: String?) async {
        let pid = getpid()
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
        if shouldRun("open_idle") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(400))
            await measure("1_open_overview_idle") {
                try? await Task.sleep(for: .seconds(4))
                return "live_sampling_no_input"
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
                for tab in tabs {
                    appState.selectedTab = tab
                    switches += 1
                    try? await Task.sleep(for: .milliseconds(220))
                }
                return "tabs=\(tabs.count) switches=\(switches)"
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
                    SysPulseFormat.bytes(selfNode.totalRSSBytes)
                ))
            } else {
                log("SELF_TREE_CHECK not_found")
            }
        }

        // 8. Natural 12s timer reclaim measurement (invoked via `--ui-bench=natural_reclaim`)
        var exitStatus: Int32 = 0
        if filter == "natural_reclaim" {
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
        fflush(stdout)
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

    private func log(_ message: String) {
        print(message)
        fflush(stdout)
    }
}
