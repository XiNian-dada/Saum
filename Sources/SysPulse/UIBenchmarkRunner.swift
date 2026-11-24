import AppKit
import Darwin
import Foundation
import QuartzCore
import SwiftUI
import SysPulseCore

/// Automated in-process UI stress & CPU/memory profiler invoked ONLY when launched with `--ui-bench`
/// (or `--ui-bench=<scenario>`). Zero runtime overhead during normal menu-bar execution.
@MainActor
final class UIBenchmarkRunner {
    private let appState: AppState
    private let popoverProvider: () -> NSPopover?
    private let openAction: () -> Void
    private let closeAction: () -> Void
    private let reclaimAction: () async -> Void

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

        // 1. Open Popover Idle (Overview tab open, live 2s vitals + 3s process sampling running, no mouse)
        if shouldRun("open_idle") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(400))
            await measure("1_open_overview_idle") {
                try? await Task.sleep(for: .seconds(4))
                return "live_sampling_no_input"
            }
        }

        // 2a. Realistic 120Hz cursor sweep over Overview (mouseMoved + real hit-tested HoverBackdropNSView enter/exit)
        if shouldRun("hover_overview") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(300))
            await measure("2a_overview_cursor_sweep_120hz") {
                guard let pop = popoverProvider(),
                      let popWin = pop.contentViewController?.view.window,
                      let contentView = pop.contentViewController?.view else { return "no_window" }
                let hoverViews = collectHoverViews(in: contentView)
                let bounds = contentView.bounds
                var currentHover: HoverBackdropNSView?
                var hoverTransitions = 0
                let ticks = 360 // ~3s at 120Hz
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
                if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: .zero) {
                    currentHover?.mouseExited(with: ev)
                }
                return "hoverViews=\(hoverViews.count) transitions=\(hoverTransitions) ticks=\(ticks)"
            }
        }

        // 2b. Stress ALL HoverBackdropNSView enter/exit directly at 120Hz (worst-case rapid zig-zag over rows)
        if shouldRun("hover_calayer") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(300))
            await measure("2b_hover_calayer_zigzag_120hz") {
                guard let contentView = popoverProvider()?.contentViewController?.view else { return "no_content_view" }
                let hoverViews = collectHoverViews(in: contentView)
                guard !hoverViews.isEmpty else { return "hoverViews=0" }
                let dummyEvent = makeMouseEvent(window: contentView.window, type: .mouseMoved, point: .zero)
                let ticks = 360
                for i in 0..<ticks {
                    let prev = hoverViews[(i + hoverViews.count - 1) % hoverViews.count]
                    let curr = hoverViews[i % hoverViews.count]
                    if let ev = dummyEvent {
                        prev.mouseExited(with: ev)
                        curr.mouseEntered(with: ev)
                    }
                    try? await Task.sleep(for: .milliseconds(8))
                }
                if let ev = dummyEvent {
                    hoverViews.forEach { $0.mouseExited(with: ev) }
                }
                return "hoverViews=\(hoverViews.count) ticks=\(ticks)"
            }
        }

        // 2c. 120Hz mouseMoved sweep ONLY over top Liquid Glass chrome (header glass buttons + interactive glass TabBar)
        if shouldRun("hover_glass_chrome") {
            appState.selectedTab = .overview
            try? await Task.sleep(for: .milliseconds(300))
            await measure("2c_mouseMoved_top_glass_120hz") {
                guard let popWin = popoverProvider()?.contentViewController?.view.window else { return "no_window" }
                let bounds = popWin.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 480, height: 610)
                let ticks = 360
                for i in 0..<ticks {
                    let t = Double(i) / Double(ticks)
                    let x = 20.0 + (bounds.width - 40.0) * (0.5 + 0.48 * sin(t * 30.0))
                    let y = bounds.height - 16.0 - 85.0 * (0.5 + 0.48 * cos(t * 19.0))
                    if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: NSPoint(x: x, y: y)) {
                        popWin.sendEvent(ev)
                    }
                    try? await Task.sleep(for: .milliseconds(8))
                }
                return "ticks=\(ticks)"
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

        // 4. Battery Tab Open with live GPU PowerFlowView + real battery telemetry + 120Hz cursor sweep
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
                if let ev = makeMouseEvent(window: popWin, type: .mouseMoved, point: .zero) {
                    currentHover?.mouseExited(with: ev)
                }
                return "hoverViews=\(hoverViews.count) battery=\(appState.battery?.chargePercent ?? -1)% ticks=\(ticks)"
            }
        }

        // 5. Processes Tab: REAL 950+ processes, rapid chevron expand/collapse + 120Hz hover sweep
        if shouldRun("processes_stress") {
            appState.selectedTab = .processes
            appState.processViewMode = .tree
            try? await Task.sleep(for: .milliseconds(500))
            await measure("5_processes_expand_collapse_and_hover") {
                guard let pop = popoverProvider(),
                      let popWin = pop.contentViewController?.view.window,
                      let contentView = pop.contentViewController?.view else { return "no_window" }
                let bounds = contentView.bounds
                // Find the row index of the first multi-child root in filteredProcessTreeRoots (usually index 0..3)
                let filtered = appState.filteredProcessTreeRoots
                let multiIdx = filtered.prefix(6).firstIndex(where: { !$0.children.isEmpty }) ?? 0
                let multiName = filtered.indices.contains(multiIdx) ? filtered[multiIdx].entry.name : "none"
                let multiChildren = filtered.indices.contains(multiIdx) ? filtered[multiIdx].children.count : 0

                // Approximate chevron Y for top rows inside ScrollView (header+tab ~108pt, controlsCard ~98pt, each row ~48pt)
                let chevronX: CGFloat = 38.0
                let targetY = bounds.height - 235.0 - CGFloat(multiIdx) * 48.0
                var clicks = 0
                var minHovers = Int.max
                var maxHovers = 0
                for _ in 0..<20 {
                    let pt = NSPoint(x: chevronX, y: max(80, targetY))
                    if let down = makeMouseEvent(window: popWin, type: .leftMouseDown, point: pt),
                       let up = makeMouseEvent(window: popWin, type: .leftMouseUp, point: pt) {
                        popWin.sendEvent(down)
                        popWin.sendEvent(up)
                        clicks += 1
                    }
                    // Sweep mouse across visible rows between clicks
                    let hoverViews = collectHoverViews(in: contentView).filter { !$0.trackingAreas.isEmpty }
                    minHovers = min(minHovers, hoverViews.count)
                    maxHovers = max(maxHovers, hoverViews.count)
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
                return "clicks=\(clicks) target=\(multiName)(\(multiChildren)ch) activeHovers=\(minHovers)..\(maxHovers) roots=\(filtered.count)"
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

        // 7. Realistic warm menu-bar user check: sit closed-idle 4s -> Open -> switch to Processes -> let natural sample complete
        if shouldRun("self_tree_check") {
            closeAction()
            try? await Task.sleep(for: .seconds(4))
            await appState.refreshAllNowForBench()
            try? await Task.sleep(for: .seconds(2))

            let ru0 = currentRUsage()
            let t0 = CFAbsoluteTimeGetCurrent()
            openAction()
            try? await Task.sleep(for: .milliseconds(300))
            let ruOpen = currentRUsage()

            appState.selectedTab = .processes
            try? await Task.sleep(for: .milliseconds(500))
            let ruSwitch = currentRUsage()

            await appState.refreshAllNowForBench()
            let ruRefresh = currentRUsage()
            let totalWall = max(0.001, CFAbsoluteTimeGetCurrent() - t0)

            let openMs = ((ruOpen.user - ru0.user) + (ruOpen.sys - ru0.sys)) * 1000.0
            let switchMs = ((ruSwitch.user - ruOpen.user) + (ruSwitch.sys - ruOpen.sys)) * 1000.0
            let refreshMs = ((ruRefresh.user - ruSwitch.user) + (ruRefresh.sys - ruSwitch.sys)) * 1000.0
            log(String(format: "SELF_BREAKDOWN open=%.1fms switchToProcs=%.1fms refreshProcs=%.1fms", openMs, switchMs, refreshMs))
            let openSwitchCPU = (openMs + switchMs + refreshMs) / (totalWall * 1000.0) * 100.0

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
                    format: "SELF_TREE_CHECK pid=%d totalCount=%d children=%d reportedCPU=%.1f%% measuredWindowCPU=%.2f%% totalRSS=%@",
                    selfNode.entry.pid,
                    selfNode.totalProcessCount,
                    selfNode.children.count,
                    selfNode.totalCPUPercent,
                    openSwitchCPU,
                    SysPulseFormat.bytes(selfNode.totalRSSBytes)
                ))
            } else {
                log("SELF_TREE_CHECK not_found")
            }
        }

        closeAction()
        try? await Task.sleep(for: .milliseconds(350))
        let preReclaimMB = currentFootprintMB()
        await reclaimAction()
        try? await Task.sleep(for: .milliseconds(250))
        let finalMB = currentFootprintMB()
        log(String(format: "UI_BENCH_DONE pre_reclaim_mb=%.1f post_reclaim_mb=%.1f", preReclaimMB, finalMB))
        fflush(stdout)
        exit(0)
    }

    private func waitUntilDataReady(timeout: TimeInterval) async {
        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        while CFAbsoluteTimeGetCurrent() < deadline {
            if appState.vitals != nil && !appState.processTreeRoots.isEmpty {
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func measure(_ name: String, work: () async -> String) async {
        let fpBefore = currentFootprintMB()
        let ruBefore = currentRUsage()
        let t0 = CFAbsoluteTimeGetCurrent()

        log("PHASE_BEGIN \(name)")
        let note = await work()

        let wall = max(0.001, CFAbsoluteTimeGetCurrent() - t0)
        let ruAfter = currentRUsage()
        let fpAfter = currentFootprintMB()

        let userMs = (ruAfter.user - ruBefore.user) * 1000.0
        let sysMs = (ruAfter.sys - ruBefore.sys) * 1000.0
        let totalMs = userMs + sysMs
        let cpuPct = (totalMs / (wall * 1000.0)) * 100.0

        let paddedName = name.padding(toLength: 38, withPad: " ", startingAt: 0)
        log(String(
            format: "PHASE_END %@ wall=%.2fs user=%.1fms sys=%.1fms cpu=%.2f%% fp=%.1f->%.1fMB (%@)",
            paddedName, wall, userMs, sysMs, cpuPct, fpBefore, fpAfter, note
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

    private func currentRUsage() -> (user: Double, sys: Double) {
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let u = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
        let s = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
        return (u, s)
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
