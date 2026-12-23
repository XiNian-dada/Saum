import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Measures popover idle and interaction paths, six-tab LRU, process search, and
/// open/close behavior. Use per-scenario metrics and assertion tags to isolate regressions.
extension UIBenchmarkRunner {
    func runPopoverInteractionScenarios(filter: String?, pid: pid_t) async {

        // 1. Open Popover Idle (Overview tab open, live 2.5s vitals + 6s process sampling running, no input)
        if shouldRun(filter: filter, "open_idle") || filter == "overview_steady" {
            await selectBenchmarkTab(.overview, settlingFor: 400)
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
        if shouldRun(filter: filter, "hover_overview") {
            await selectBenchmarkTab(.overview, settlingFor: 300)
            await measure("2a_overview_cursor_sweep") {
                guard let (popWin, contentView) = currentPopoverSurface() else { return "no_window" }
                let hoverViews = collectHoverViews(in: contentView)
                let bounds = contentView.bounds
                let ticks = 360
                let result = await sweepHoverTrajectory(in: popWin, hoverViews: hoverViews, ticks: ticks) { i in
                    let t = Double(i) / Double(ticks)
                    let x = 24.0 + (bounds.width - 48.0) * (0.5 + 0.48 * sin(t * 24.0))
                    let y = 24.0 + (bounds.height - 48.0) * (0.5 + 0.48 * cos(t * 17.0))
                    return NSPoint(x: x, y: y)
                }
                return String(format: "hoverViews=%d transitions=%d ticks=%d actualHz=%.1f", hoverViews.count, result.transitions, ticks, result.actualHz)
            }
        }

        // 2b. Stress ALL HoverBackdropNSView enter/exit directly (worst-case rapid zig-zag over rows)
        if shouldRun(filter: filter, "hover_calayer") {
            await selectBenchmarkTab(.overview, settlingFor: 300)
            await measure("2b_hover_calayer_zigzag") {
                guard let contentView = currentPopoverRootView else { return "no_content_view" }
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
        if shouldRun(filter: filter, "hover_glass_chrome") {
            await selectBenchmarkTab(.overview, settlingFor: 300)
            await measure("2c_mouseMoved_top_glass") {
                guard let popWin = currentPopoverWindow else { return "no_window" }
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
        if shouldRun(filter: filter, "tab_switch") {
            let tabs = appState.visibleTabs
            await measure("3a_tab_sweep_all6_tabs") {
                var switches = 0
                var maxCachedTabs = 0
                var deckObservations = 0
                for tab in tabs {
                    appState.selectedTab = tab
                    switches += 1
                    try? await Task.sleep(for: .milliseconds(220))
                    if let root = currentPopoverRootView,
                       let deck = tabDeck(in: root) {
                        deckObservations += 1
                        maxCachedTabs = max(maxCachedTabs, deck.hosts.count)
                    }
                }
                let lruVerified = deckObservations == tabs.count && maxCachedTabs == 2
                checkBenchmark(lruVerified, "tab_switch exceeded two-tab cache limit")
                return "tabs=\(tabs.count) switches=\(switches) maxCachedTabs=\(maxCachedTabs) lruVerified=\(lruVerified)"
            }

            // 3b. Rapid real-world bounce between Overview <-> Processes (12 switches hitting 2-Tab LRU)
            await measure("3b_tab_bounce_overview_procs_12x") {
                let pair: [AppState.Tab] = [.overview, .processes]
                for index in 0..<12 {
                    appState.selectedTab = pair[index % 2]
                    try? await Task.sleep(for: .milliseconds(index < 6 ? 220 : 65))
                }
                try? await Task.sleep(for: .milliseconds(300))
                return verifyTabBounce()
            }
        }

        // 4. Battery Tab Open with live GPU PowerFlowView + real battery telemetry + cursor sweep
        if shouldRun(filter: filter, "battery_flow") {
            await selectBenchmarkTab(.battery, settlingFor: 400)
            await measure("4_battery_powerflow_plus_hover") {
                guard let (popWin, contentView) = currentPopoverSurface() else { return "no_window" }
                let hoverViews = collectHoverViews(in: contentView)
                let bounds = contentView.bounds
                let ticks = 360
                let result = await sweepHoverTrajectory(in: popWin, hoverViews: hoverViews, ticks: ticks) { i in
                    let t = Double(i) / Double(ticks)
                    let x = 30.0 + (bounds.width - 60.0) * (0.5 + 0.45 * sin(t * 16.0))
                    let y = 120.0 + 360.0 * (0.5 + 0.45 * cos(t * 13.0))
                    return NSPoint(x: x, y: y)
                }
                return String(format: "hoverViews=%d battery=%d%% ticks=%d actualHz=%.1f", hoverViews.count, appState.battery?.chargePercent ?? -1, ticks, result.actualHz)
            }
        }

        // 5a. Processes Tab: REAL 950+ processes, verified expand/collapse state flips + hover sweep
        if shouldRun(filter: filter, "processes_stress") {
            appState.selectedTab = .processes
            appState.processViewMode = .tree
            try? await Task.sleep(for: .milliseconds(500))
            await measure("5a_processes_expand_collapse_hover") {
                guard let (popWin, contentView) = currentPopoverSurface() else {
                    checkBenchmark(false, "5a missing popover window")
                    return "no_window"
                }
                let roots = appState.processTreeRoots
                let multiRoot = roots.prefix(8).first(where: { !$0.children.isEmpty })
                checkBenchmark(
                    multiRoot != nil,
                    "5a missing expandable process root roots=\(roots.count)"
                )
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
                    _ = await sweepHoverTrajectory(in: popWin, hoverViews: hoverViews, ticks: 10) { j in
                        NSPoint(x: 220, y: 90.0 + 320.0 * Double(j) / 10.0)
                    }
                }
                checkBenchmark(
                    flips == 20,
                    "5a process expansion state flips=\(flips)/20 target=\(multiName)(\(multiChildren)ch)"
                )
                return "verifiedFlips=\(flips)/20 target=\(multiName)(\(multiChildren)ch) rows=\(minRows)..\(maxRows) roots=\(roots.count)"
            }

            // 5b. Processes search input & mode switch off-main-thread latency (revision-verified commit + presentation)
            await measure("5b_processes_search_and_flat_mode") {
                guard let (popWin, _) = currentPopoverSurface() else {
                    checkBenchmark(false, "5b missing popover window")
                    return "no_window"
                }
                let queries = ["a", "ap", "app", "helper", "sys", ""]
                let modes: [AppState.ProcessViewMode] = [.tree, .flat]
                let rounds = 3
                var debouncedModelMs: [Double] = []
                var debouncedFrameMs: [Double] = []
                var clearModelMs: [Double] = []
                var clearFrameMs: [Double] = []
                var debouncedModelByMode: [String: [Double]] = [:]
                var debouncedFrameByMode: [String: [Double]] = [:]
                var clearModelByMode: [String: [Double]] = [:]
                var clearFrameByMode: [String: [Double]] = [:]
                var timeouts = 0
                var modeTimeouts: [String] = []
                var queryTimeouts: [String] = []

                for mode in modes {
                    appState.processViewMode = mode
                    let modeTarget = appState.currentDisplayInputRevision
                    let modeDeadline = monotonicSeconds() + 0.5
                    var modeCommitted = false
                    while monotonicSeconds() < modeDeadline {
                        if appState.committedDisplayInputRevision >= modeTarget {
                            modeCommitted = true
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(2))
                    }
                    if !modeCommitted {
                        modeTimeouts.append("\(mode.rawValue):revision=\(modeTarget) committed=\(appState.committedDisplayInputRevision)")
                    }
                    // Warm both the non-empty debounce path and the clear path before collecting samples.
                    for warmupQuery in ["saum", ""] {
                        appState.processSearchQuery = warmupQuery
                        let warmupTarget = appState.currentDisplayInputRevision
                        let warmupDeadline = monotonicSeconds() + 0.5
                        while monotonicSeconds() < warmupDeadline &&
                              appState.committedDisplayInputRevision < warmupTarget {
                            try? await Task.sleep(for: .milliseconds(2))
                        }
                    }
                    for _ in 0..<rounds {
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
                                queryTimeouts.append(
                                    "mode=\(mode.rawValue) query=\(q.isEmpty ? "<clear>" : q) revision=\(targetRev) committed=\(appState.committedDisplayInputRevision)"
                                )
                            }
                            // Force AppKit/CoreAnimation layout + commit pass to capture presentation work separately.
                            popWin.layoutIfNeeded()
                            popWin.displayIfNeeded()
                            CATransaction.flush()
                            let frameMs = (monotonicSeconds() - t0) * 1000.0

                            if modeCommitted && committed {
                                if q.isEmpty {
                                    clearModelMs.append(modelMs)
                                    clearFrameMs.append(frameMs)
                                    clearModelByMode[mode.rawValue, default: []].append(modelMs)
                                    clearFrameByMode[mode.rawValue, default: []].append(frameMs)
                                } else {
                                    debouncedModelMs.append(modelMs)
                                    debouncedFrameMs.append(frameMs)
                                    debouncedModelByMode[mode.rawValue, default: []].append(modelMs)
                                    debouncedFrameByMode[mode.rawValue, default: []].append(frameMs)
                                }
                            }
                        }
                    }
                }
                appState.processSearchQuery = ""
                appState.processViewMode = .tree
                checkBenchmark(
                    modeTimeouts.isEmpty,
                    "5b process search mode commit exceeded 500ms: \(modeTimeouts.joined(separator: ", "))"
                )
                checkBenchmark(
                    timeouts == 0,
                    "5b process search query timeout count=\(timeouts) exceeded 500ms: \(queryTimeouts.joined(separator: ", "))"
                )
                let expectedDebouncedSamples = modes.count * rounds * (queries.count - 1)
                let expectedClearSamples = modes.count * rounds
                checkBenchmark(
                    debouncedModelMs.count == expectedDebouncedSamples &&
                        debouncedFrameMs.count == expectedDebouncedSamples &&
                        clearModelMs.count == expectedClearSamples &&
                        clearFrameMs.count == expectedClearSamples,
                    "5b insufficient committed samples debouncedModel=\(debouncedModelMs.count)/\(expectedDebouncedSamples) "
                        + "debouncedFrame=\(debouncedFrameMs.count)/\(expectedDebouncedSamples) "
                        + "clearModel=\(clearModelMs.count)/\(expectedClearSamples) "
                        + "clearFrame=\(clearFrameMs.count)/\(expectedClearSamples)"
                )
                let debModelSorted = debouncedModelMs.sorted()
                let debFrameSorted = debouncedFrameMs.sorted()
                let clrModelSorted = clearModelMs.sorted()
                func percentile(_ values: [Double], _ probability: Double) -> Double {
                    guard !values.isEmpty else { return 0 }
                    let rank = max(1, min(values.count, Int(ceil(probability * Double(values.count)))))
                    return values.sorted()[rank - 1]
                }
                let p50Model = debModelSorted.isEmpty ? 0 : debModelSorted[debModelSorted.count / 2]
                let p95Model = percentile(debModelSorted, 0.95)
                let maxModel = debModelSorted.last ?? 0
                let p50Frame = debFrameSorted.isEmpty ? 0 : debFrameSorted[debFrameSorted.count / 2]
                let p95Frame = percentile(debFrameSorted, 0.95)
                let clearMax = clrModelSorted.last ?? 0
                let modeSummary = modes.map { mode in
                    let key = mode.rawValue
                    return String(
                        format: "%@ model(p95=%.1fms) frame(p95=%.1fms) clearMax=%.1fms n=%d",
                        key, percentile(debouncedModelByMode[key] ?? [], 0.95),
                        percentile(debouncedFrameByMode[key] ?? [], 0.95),
                        (clearModelByMode[key] ?? []).max() ?? 0,
                        debouncedModelByMode[key]?.count ?? 0
                    )
                }.joined(separator: " | ")
                return String(
                    format: "debounced=%d model(p50=%.1f p95=%.1f max=%.1fms) frame(p50=%.1f p95=%.1fms) clear(n=%d max=%.1fms) timeouts=%d modes=[%@]",
                    debouncedModelMs.count, p50Model, p95Model, maxModel, p50Frame, p95Frame, clearModelMs.count, clearMax, timeouts, modeSummary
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
                    recordAssertionFailure("process locate target missing")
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
                checkBenchmark(verified && staleSearchCommitted, "stale search locate did not commit target")
                await capturePopoverSnapshot(filename: "03_process_location.png")
                appState.processSearchQuery = ""
                return "verified=\(verified) staleSearchCommitted=\(staleSearchCommitted) target=\(target)"
            }
        }

        // 6. Rapid Popover Open/Close Cycle (10 cycles with 0.20s entrance animation)
        if shouldRun(filter: filter, "popover_open_close") {
            await selectBenchmarkTab(.overview, settlingFor: 250)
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
        if shouldRun(filter: filter, "self_tree_check") {
            let failuresBefore = assertionFailureCount
            closeAction()
            try? await Task.sleep(for: .seconds(4))
            await appState.refreshAllNowForBench()
            try? await Task.sleep(for: .seconds(2))

            let ru0 = currentRUsage()
            let t0 = monotonicSeconds()
            openAction()
            try? await Task.sleep(for: .milliseconds(300))
            let ruOpen = currentRUsage()

            await selectBenchmarkTab(.processes, settlingFor: 500)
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
                recordAssertionFailure("self_tree_check could not find its process tree node")
            }
            let passed = assertionFailureCount == failuresBefore
            scenarioResults.append(.init(name: "self_tree_check", status: passed ? .passed : .failed, reason: passed ? nil : "assertion_failed"))
        }
    }
}
