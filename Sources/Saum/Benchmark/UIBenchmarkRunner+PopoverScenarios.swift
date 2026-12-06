import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func runPopoverAndSettingsScenarios(filter: String?, pid: pid_t) async {
        // 1. Open Popover Idle (Overview tab open, live 2.5s vitals + 6s process sampling running, no input)
        if shouldRun(filter: filter, "open_idle") || filter == "overview_steady" {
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
        if shouldRun(filter: filter, "hover_overview") {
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
        if shouldRun(filter: filter, "hover_calayer") {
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
        if shouldRun(filter: filter, "hover_glass_chrome") {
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
        if shouldRun(filter: filter, "battery_flow") {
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
        if shouldRun(filter: filter, "processes_stress") {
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
        if shouldRun(filter: filter, "popover_open_close") {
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
        if shouldRun(filter: filter, "self_tree_check") {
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
        if shouldRun(filter: filter, "alerts_settings") {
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

    }

    func runExtraTabsAndReclaimScenarios(filter: String?) async {
        if shouldRun(filter: filter, "all_tabs_interactive") {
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

        if shouldRun(filter: filter, "cache_scan_restart") {
            await measure("13_cache_scan_cancel_restart") {
                appState.selectedTab = .ports
                let verified = await appState.verifyDevCacheScanRestart()
                if !verified { exitStatus = 2 }
                return "verified=\(verified) entries=\(appState.devCaches.count) finished=\(appState.lastCacheAuditAt != nil)"
            }
        }

        if shouldRun(filter: filter, "onboarding"), let hooks = featureHooks {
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

    }
}
