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
                guard let (popWin, contentView) = currentPopoverSurface() else {
                    checkBenchmark(false, "2a missing popover window or content view")
                    return "failed_missing_surface"
                }
                let hoverViews = collectHoverViews(in: contentView)
                checkBenchmark(!hoverViews.isEmpty, "2a hoverViews=\(hoverViews.count)")
                let bounds = contentView.bounds
                let ticks = 360
                let result = await sweepHoverTrajectory(in: popWin, hoverViews: hoverViews, ticks: ticks) { i in
                    let t = Double(i) / Double(ticks)
                    let x = 24.0 + (bounds.width - 48.0) * (0.5 + 0.48 * sin(t * 24.0))
                    let y = 24.0 + (bounds.height - 48.0) * (0.5 + 0.48 * cos(t * 17.0))
                    return NSPoint(x: x, y: y)
                }
                checkBenchmark(result.transitions > 0, "2a hover transitions=\(result.transitions)")
                return String(format: "hoverViews=%d transitions=%d ticks=%d actualHz=%.1f", hoverViews.count, result.transitions, ticks, result.actualHz)
            }
        }

        // 2b. Stress ALL HoverBackdropNSView enter/exit directly (worst-case rapid zig-zag over rows)
        if shouldRun(filter: filter, "hover_calayer") {
            await selectBenchmarkTab(.overview, settlingFor: 300)
            await measure("2b_hover_calayer_zigzag") {
                guard let contentView = currentPopoverRootView else {
                    checkBenchmark(false, "2b missing popover content view")
                    return "failed_missing_content_view"
                }
                let hoverViews = collectHoverViews(in: contentView)
                guard checkBenchmark(!hoverViews.isEmpty, "2b hoverViews=\(hoverViews.count)") else {
                    return "failed_empty_hover_views"
                }
                guard let dummyEvent = makeMouseEvent(window: contentView.window, type: .mouseMoved, point: .zero) else {
                    checkBenchmark(false, "2b could not create hover event")
                    return "no_mouse_event"
                }
                let ticks = 360
                var transitions = 0
                let sweepStart = monotonicSeconds()
                for i in 0..<ticks {
                    let prev = hoverViews[(i + hoverViews.count - 1) % hoverViews.count]
                    let curr = hoverViews[i % hoverViews.count]
                    prev.mouseExited(with: dummyEvent)
                    curr.mouseEntered(with: dummyEvent)
                    transitions += 2
                    try? await Task.sleep(for: .milliseconds(8))
                }
                let actualHz = Double(ticks) / max(0.001, monotonicSeconds() - sweepStart)
                hoverViews.forEach { $0.mouseExited(with: dummyEvent) }
                checkBenchmark(transitions > 0, "2b hover transitions=\(transitions)")
                return String(format: "hoverViews=%d transitions=%d ticks=%d actualHz=%.1f", hoverViews.count, transitions, ticks, actualHz)
            }
        }

        // 2c. mouseMoved sweep ONLY over top Liquid Glass chrome (header glass buttons + interactive glass TabBar)
        if shouldRun(filter: filter, "hover_glass_chrome") {
            await selectBenchmarkTab(.overview, settlingFor: 300)
            await measure("2c_mouseMoved_top_glass") {
                guard let (popWin, contentView) = currentPopoverSurface() else {
                    checkBenchmark(false, "2c missing popover window or content view")
                    return "failed_missing_surface"
                }
                let hoverViews = collectHoverViews(in: contentView)
                checkBenchmark(!hoverViews.isEmpty, "2c hoverViews=\(hoverViews.count)")
                let bounds = contentView.bounds
                let ticks = 360
                let result = await sweepHoverTrajectory(in: popWin, hoverViews: hoverViews, ticks: ticks) { i in
                    let t = Double(i) / Double(ticks)
                    let x = 20.0 + (bounds.width - 40.0) * (0.5 + 0.48 * sin(t * 30.0))
                    let y = bounds.height - 16.0 - 85.0 * (0.5 + 0.48 * cos(t * 19.0))
                    return NSPoint(x: x, y: y)
                }
                checkBenchmark(result.transitions > 0, "2c hover transitions=\(result.transitions)")
                return String(format: "hoverViews=%d transitions=%d ticks=%d actualHz=%.1f", hoverViews.count, result.transitions, ticks, result.actualHz)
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
                guard let (popWin, contentView) = currentPopoverSurface() else {
                    checkBenchmark(false, "4 missing popover window or content view")
                    return "failed_missing_surface"
                }
                contentView.layoutSubtreeIfNeeded()
                let hoverViews = collectHoverViews(in: contentView)
                checkBenchmark(!hoverViews.isEmpty, "4 hoverViews=\(hoverViews.count)")
                let rootRect = contentView.convert(contentView.bounds, to: nil)
                let visibleCenters: [NSPoint] = hoverViews.compactMap { view in
                    guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 2, view.bounds.height > 2 else { return nil }
                    let rectInWindow = view.convert(view.bounds, to: nil)
                    let visible = rootRect.isEmpty ? rectInWindow : rectInWindow.intersection(rootRect)
                    guard !visible.isNull, !visible.isEmpty, visible.width > 2, visible.height > 2 else { return nil }
                    return NSPoint(x: visible.midX, y: visible.midY)
                }
                var waypoints: [NSPoint] = []
                let anchor = NSPoint(x: rootRect.midX, y: rootRect.midY)
                for center in visibleCenters.prefix(8) {
                    waypoints.append(center)
                    waypoints.append(anchor)
                }
                let bounds = contentView.bounds
                let ticks = 360
                let result = await sweepHoverTrajectory(in: popWin, hoverViews: hoverViews, ticks: ticks) { i in
                    if !waypoints.isEmpty {
                        return self.interpolatedHoverPoint(tick: i, ticks: ticks, width: bounds.width, waypoints: waypoints)
                    }
                    let t = Double(i) / Double(ticks)
                    let x = 30.0 + (bounds.width - 60.0) * (0.5 + 0.45 * sin(t * 16.0))
                    let y = 120.0 + 360.0 * (0.5 + 0.45 * cos(t * 13.0))
                    return NSPoint(x: x, y: y)
                }
                checkBenchmark(result.transitions > 0, "4 hover transitions=\(result.transitions)")
                return String(
                    format: "hoverViews=%d transitions=%d battery=%d%% ticks=%d actualHz=%.1f",
                    hoverViews.count, result.transitions, appState.battery?.chargePercent ?? -1, ticks, result.actualHz
                )
            }
        }

        // 5a. Host's live process tree: verified expand/collapse row changes plus hover sweep.
        if shouldRun(filter: filter, "processes_stress") {
            appState.selectedTab = .processes
            appState.processViewMode = .tree
            try? await Task.sleep(for: .milliseconds(500))
            await measure("5a_processes_expand_collapse_hover") {
                guard let (popWin, contentView) = currentPopoverSurface() else {
                    checkBenchmark(false, "5a missing popover window")
                    return "failed_missing_surface"
                }
                let roots = appState.processTreeRoots
                let liveMetrics = BenchmarkGate.ProcessTreeMetrics.measure(roots: roots)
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
                let rowDelta = maxRows - minRows
                checkBenchmark(rowDelta > 0, "5a rowDelta=\(rowDelta) rows=\(minRows)..\(maxRows) target=\(multiName)")
                return "verifiedFlips=\(flips)/20 target=\(multiName)(\(multiChildren)ch) rows=\(minRows)..\(maxRows) rowDelta=\(rowDelta) "
                    + "liveProcs=\(liveMetrics.totalProcesses) liveMeets950=\(liveMetrics.meets950Scale) maxDepth=\(liveMetrics.maxDepth) roots=\(roots.count)"
            }

            // 5b. Processes search input & mode switch off-main-thread latency (revision-verified commit + presentation)
            await measure("5b_processes_search_and_flat_mode") {
                guard let (popWin, _) = currentPopoverSurface() else {
                    checkBenchmark(false, "5b missing popover window")
                    return "failed_missing_surface"
                }
                let queries = ["a", "ap", "app", "helper", "sys", ""]
                let modes: [AppState.ProcessViewMode] = [.tree, .flat]
                let rounds = 3
                var submissionToDerivationStartMs: [Double] = []
                var modelDerivationMs: [Double] = []
                var syncFlushRequestMs: [Double] = []
                var clearSubmissionToDerivationStartMs: [Double] = []
                var submissionToDerivationStartByMode: [String: [Double]] = [:]
                var modelDerivationByMode: [String: [Double]] = [:]
                var syncFlushRequestByMode: [String: [Double]] = [:]
                var timeouts = 0
                var modeTimeouts: [String] = []
                var queryTimeouts: [String] = []

                for mode in modes {
                    if appState.processViewMode == mode {
                        appState.processViewMode = mode == .tree ? .flat : .tree
                    }
                    appState.processViewMode = mode
                    let modeTarget = appState.currentDisplayInputRevision
                    let modeDeadline = monotonicSeconds() + 0.5
                    var modeCommitted = false
                    while monotonicSeconds() < modeDeadline {
                        if appState.committedDisplayInputRevision >= modeTarget,
                           appState.lastProcessDisplayTiming?.revision == modeTarget {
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
                        while monotonicSeconds() < warmupDeadline {
                            if appState.committedDisplayInputRevision >= warmupTarget,
                               appState.lastProcessDisplayTiming?.revision == warmupTarget {
                                break
                            }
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
                                if appState.committedDisplayInputRevision >= targetRev,
                                   appState.lastProcessDisplayTiming?.revision == targetRev {
                                    committed = true
                                    break
                                }
                                try? await Task.sleep(for: .milliseconds(2))
                            }
                            if !committed {
                                timeouts += 1
                                queryTimeouts.append(
                                    "mode=\(mode.rawValue) query=\(q.isEmpty ? "<clear>" : q) revision=\(targetRev) committed=\(appState.committedDisplayInputRevision)"
                                )
                            }
                            let timing = appState.lastProcessDisplayTiming
                            checkBenchmark(
                                timing?.revision == targetRev,
                                "5b timing revision mismatch target=\(targetRev) actual=\(timing?.revision as Any)"
                            )
                            let syncStart = monotonicSeconds()
                            popWin.layoutIfNeeded()
                            popWin.displayIfNeeded()
                            CATransaction.flush()
                            let syncMs = (monotonicSeconds() - syncStart) * 1000.0

                            if modeCommitted && committed, let timing, timing.revision == targetRev {
                                submissionToDerivationStartMs.append(timing.debounceMs)
                                modelDerivationMs.append(timing.modelMs)
                                syncFlushRequestMs.append(syncMs)
                                submissionToDerivationStartByMode[mode.rawValue, default: []].append(timing.debounceMs)
                                modelDerivationByMode[mode.rawValue, default: []].append(timing.modelMs)
                                syncFlushRequestByMode[mode.rawValue, default: []].append(syncMs)
                                if q.isEmpty {
                                    clearSubmissionToDerivationStartMs.append(timing.debounceMs)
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
                let expectedSamples = modes.count * rounds * queries.count
                checkBenchmark(
                    submissionToDerivationStartMs.count == expectedSamples && modelDerivationMs.count == expectedSamples &&
                        syncFlushRequestMs.count == expectedSamples,
                    "5b insufficient exact samples requestToDerivationStart=\(submissionToDerivationStartMs.count)/\(expectedSamples) "
                        + "modelDerivation=\(modelDerivationMs.count)/\(expectedSamples) "
                        + "syncFlushRequest=\(syncFlushRequestMs.count)/\(expectedSamples)"
                )
                func percentile(_ values: [Double], _ probability: Double) -> Double {
                    guard !values.isEmpty else { return 0 }
                    let rank = max(1, min(values.count, Int(ceil(probability * Double(values.count)))))
                    return values.sorted()[rank - 1]
                }
                let clearMaxRequestToDerivationStart = clearSubmissionToDerivationStartMs.max() ?? 0
                checkBenchmark(
                    clearSubmissionToDerivationStartMs.allSatisfy { $0 <= 5.0 },
                    "5b clear request-to-derivation-start exceeded 5ms values=\(clearSubmissionToDerivationStartMs)"
                )
                let modeSummary = modes.map { mode in
                    let key = mode.rawValue
                    return String(
                        format: "%@ requestToDerivationStartP95Ms=%.1f modelDerivationP95Ms=%.1f "
                            + "syncFlushRequestP95Ms=%.1f n=%d",
                        key, percentile(submissionToDerivationStartByMode[key] ?? [], 0.95),
                        percentile(modelDerivationByMode[key] ?? [], 0.95),
                        percentile(syncFlushRequestByMode[key] ?? [], 0.95),
                        modelDerivationByMode[key]?.count ?? 0
                    )
                }.joined(separator: " | ")
                log(String(
                    format: "UI_BENCH_PROCESS_DISPLAY_STAGE_DIAGNOSTICS scenario=5b "
                        + "scope=stage_durations screenPresentationLatencyMeasured=false "
                        + "requestToDerivationStartN=%d requestToDerivationStartP95Ms=%.1f "
                        + "clearRequestToDerivationStartMaxMs=%.1f modelDerivationN=%d "
                        + "modelDerivationP95Ms=%.1f syncFlushRequestN=%d syncFlushRequestP95Ms=%.1f modes=[%@]",
                    submissionToDerivationStartMs.count,
                    percentile(submissionToDerivationStartMs, 0.95),
                    clearMaxRequestToDerivationStart,
                    modelDerivationMs.count,
                    percentile(modelDerivationMs, 0.95),
                    syncFlushRequestMs.count,
                    percentile(syncFlushRequestMs, 0.95),
                    modeSummary
                ))
                return String(
                    format: "requestToDerivationStartN=%d requestToDerivationStartP95Ms=%.1f "
                        + "modelDerivationN=%d modelDerivationP95Ms=%.1f syncFlushRequestN=%d "
                        + "syncFlushRequestP95Ms=%.1f clearRequestToDerivationStartMaxMs=%.1f "
                        + "timeouts=%d screenPresentationLatencyMeasured=false modes=[%@]",
                    submissionToDerivationStartMs.count,
                    percentile(submissionToDerivationStartMs, 0.95),
                    modelDerivationMs.count,
                    percentile(modelDerivationMs, 0.95),
                    syncFlushRequestMs.count,
                    percentile(syncFlushRequestMs, 0.95),
                    clearMaxRequestToDerivationStart,
                    timeouts,
                    modeSummary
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

        // 5d. Deterministic 1,000-process tree stress, independent of the host process count.
        if shouldRun(filter: filter, "processes_synthetic_stress") {
            await measure("5d_processes_synthetic_1000_stress") {
                let savedTopProcesses = appState.topProcesses
                let savedTreeRoots = appState.processTreeRoots
                let savedDisplay = appState.derivedProcessDisplay
                let savedQuery = appState.processSearchQuery
                let savedMode = appState.processViewMode
                let savedSortMode = appState.processSortMode
                let savedSelectedTab = appState.selectedTab
                let savedExpanded = appState.expandedProcessPIDs
                let savedInspected = appState.inspectedProcessPID
                let savedAncestorChains = appState.ancestorChainByPID
                let savedHoverOrder = appState.processHoverOrder
                let savedTiming = appState.lastProcessDisplayTiming
                let savedSearchEditAt = appState.lastProcessSearchEditAt
                let savedCommitGuard = appState.commitGuard
                let savedBackground = appState.backgroundUserProcesses
                let savedSnapshot = appState.backgroundProcessSnapshot
                let savedPendingVitalsRefresh = appState.pendingVitalsRefresh
                let savedBindings = appState.motionBindings
                let syntheticBindings = savedBindings ?? MotionBindings()
                if savedBindings == nil {
                    appState.motionBindings = syntheticBindings
                }
                let savedPause = syntheticBindings.pausesForegroundTelemetry
                defer {
                    appState.inFlightProcessDeriveTask?.cancel()
                    appState.inFlightProcessDeriveTask = nil
                    appState.inFlightTreeRebuildTask?.cancel()
                    appState.inFlightTreeRebuildTask = nil
                    appState.topProcesses = savedTopProcesses
                    appState.processTreeRoots = savedTreeRoots
                    appState.ancestorChainByPID = savedAncestorChains
                    appState.expandedProcessPIDs = savedExpanded
                    appState.inspectedProcessPID = savedInspected
                    appState.backgroundUserProcesses = savedBackground
                    appState.backgroundProcessSnapshot = savedSnapshot
                    appState.processSortMode = savedSortMode
                    appState.processViewMode = savedMode
                    appState.processSearchQuery = savedQuery
                    appState.processHoverOrder = savedHoverOrder
                    appState.commitGuard = savedCommitGuard
                    appState.derivedProcessDisplay = savedDisplay
                    appState.lastProcessDisplayTiming = savedTiming
                    appState.lastProcessSearchEditAt = savedSearchEditAt
                    appState.selectedTab = savedSelectedTab
                    appState.pendingVitalsRefresh = savedPendingVitalsRefresh
                    syntheticBindings.pausesForegroundTelemetry = savedPause
                    if savedBindings == nil {
                        appState.motionBindings = nil
                    }
                    appState.inFlightProcessDeriveTask?.cancel()
                    appState.inFlightProcessDeriveTask = nil
                }

                syntheticBindings.pausesForegroundTelemetry = true
                appState.pendingVitalsRefresh = false
                appState.inFlightTreeRebuildTask?.cancel()
                appState.inFlightTreeRebuildTask = nil
                appState.inFlightProcessDeriveTask?.cancel()
                appState.inFlightProcessDeriveTask = nil
                let entries = ProcessStressFixture.makeEntries(count: 1_000)
                let built = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)
                let metrics = BenchmarkGate.ProcessTreeMetrics.measure(roots: built.roots)
                checkBenchmark(metrics.totalProcesses == 1_000, "5d totalProcesses=\(metrics.totalProcesses)")
                checkBenchmark(metrics.maxDepth >= 3, "5d maxDepth=\(metrics.maxDepth)")
                checkBenchmark(metrics.maxChildren >= 20, "5d maxChildren=\(metrics.maxChildren)")

                appState.topProcesses = ProcessTreeBuilder.sortFlatEntries(entries, sortByCPU: true)
                appState.processTreeRoots = built.roots
                appState.ancestorChainByPID = built.ancestorChainByPID
                appState.expandedProcessPIDs.removeAll()
                appState.inspectedProcessPID = nil
                appState.processViewMode = .tree
                appState.processSearchQuery = ""
                appState.selectedTab = .processes
                appState.deriveProcessDisplaySynchronouslyIfFast()

                guard let expandTarget = built.roots.first(where: { $0.children.count >= 20 })?.entry.pid else {
                    checkBenchmark(false, "5d missing root with 20 children")
                    return "failed_missing_expandable_root"
                }
                var flips = 0
                var minRows = appState.derivedProcessDisplay.rows.count
                var maxRows = minRows
                for _ in 0..<20 {
                    let before = appState.expandedProcessPIDs.contains(expandTarget)
                    appState.toggleProcessExpanded(pid: expandTarget)
                    let after = appState.expandedProcessPIDs.contains(expandTarget)
                    if before != after { flips += 1 }
                    let rows = appState.derivedProcessDisplay.rows.count
                    minRows = min(minRows, rows)
                    maxRows = max(maxRows, rows)
                }
                let rowDelta = maxRows - minRows
                checkBenchmark(flips == 20, "5d expansion toggles=\(flips)/20")
                checkBenchmark(rowDelta >= 10, "5d rowDelta=\(rowDelta) rows=\(minRows)..\(maxRows)")

                @MainActor
                func waitForDisplayCommit(_ revision: UInt64) async -> Bool {
                    let deadline = monotonicSeconds() + 1.0
                    while monotonicSeconds() < deadline {
                        if appState.committedDisplayInputRevision >= revision,
                           appState.lastProcessDisplayTiming?.revision == revision {
                            return true
                        }
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    return false
                }

                var searchCommits = 0
                for mode in [AppState.ProcessViewMode.tree, .flat] {
                    appState.processSearchQuery = ""
                    appState.processViewMode = mode
                    appState.processSearchQuery = "SaumStressApp01"
                    let targetRevision = appState.currentDisplayInputRevision
                    let committed = await waitForDisplayCommit(targetRevision)
                    let hasRows = !appState.derivedProcessDisplay.rows.isEmpty
                    checkBenchmark(
                        committed && hasRows,
                        "5d search mode=\(mode.rawValue) committed=\(committed) revision=\(targetRevision) rows=\(appState.derivedProcessDisplay.rows.count)"
                    )
                    if committed && hasRows { searchCommits += 1 }
                }
                checkBenchmark(searchCommits == 2, "5d search commits=\(searchCommits)/2")
                return "entries=\(metrics.totalProcesses) roots=\(metrics.rootCount) maxDepth=\(metrics.maxDepth) "
                    + "maxChildren=\(metrics.maxChildren) toggles=\(flips)/20 rowDelta=\(rowDelta) searchCommits=\(searchCommits)/2"
            }
        }

        // 6. Rapid Popover Open/Close Cycle (10 cycles with 0.20s entrance animation)
        if shouldRun(filter: filter, "popover_open_close") {
            await selectBenchmarkTab(.overview, settlingFor: 250)
            await measure("6_popover_open_close_10x") {
                guard let popover = popoverProvider() else {
                    checkBenchmark(false, "6 missing NSPopover")
                    return "failed_missing_popover"
                }
                @MainActor
                func windowVisible() -> Bool {
                    popover.contentViewController?.view.window?.isVisible == true
                }
                let initialVisible = popover.isShown && windowVisible() &&
                    (popover.contentViewController?.view.window?.alphaValue ?? 0) >= 0.95 && appState.isPopoverOpen
                checkBenchmark(initialVisible, "6 initial popover state shown=\(popover.isShown) windowVisible=\(windowVisible()) "
                    + "alpha=\(popover.contentViewController?.view.window?.alphaValue ?? 0) appStateOpen=\(appState.isPopoverOpen)")
                let cycles = 10
                for cycle in 1...cycles {
                    closeAction()
                    try? await Task.sleep(for: .milliseconds(220))
                    let closed = !popover.isShown && !windowVisible() && !appState.isPopoverOpen
                    checkBenchmark(
                        closed,
                        "6 cycle=\(cycle) close shown=\(popover.isShown) windowVisible=\(windowVisible()) "
                            + "appStateOpen=\(appState.isPopoverOpen)"
                    )
                    openAction()
                    try? await Task.sleep(for: .milliseconds(280))
                    let openedWindow = popover.contentViewController?.view.window
                    let opened = popover.isShown && openedWindow?.isVisible == true &&
                        (openedWindow?.alphaValue ?? 0) >= 0.95 && appState.isPopoverOpen
                    checkBenchmark(
                        opened,
                        "6 cycle=\(cycle) open shown=\(popover.isShown) windowVisible=\(openedWindow?.isVisible ?? false) "
                            + "alpha=\(openedWindow?.alphaValue ?? 0) appStateOpen=\(appState.isPopoverOpen)"
                    )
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
