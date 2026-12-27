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
    struct PhaseMetric: Encodable {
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
        let footprintSamplesValid: Bool
        let note: String
    }

    struct NaturalReclaimSample: Encodable {
        let elapsedSeconds: Int
        let footprintMB: Double
        let processTreeRoots: Int
        let popoverAlive: Bool
        let contentAlive: Bool
    }

    struct NaturalReclaimReport: Encodable {
        let preCloseMB: Double
        let preCloseRoots: Int
        let samples: [NaturalReclaimSample]
        let rootsClearedAt13s: Bool
        let popoverReleasedAt13s: Bool
        let contentReleasedAt13s: Bool
        let reclaimVerified: Bool
        let footprintVerified: Bool
        let lifecycleVerified: Bool
        let minReclaimMB: Double
    }

    struct RUsageSnapshot {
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
        let selectOnboardingStep: (OnboardingStep) -> Bool
        let previewExperience: (WelcomeExperience) -> Void
        let closeOnboarding: () -> Void
        let onboardingWindowProvider: () -> NSWindow?
        let isOnboardingAlive: () -> Bool
        let settingsWindowProvider: () -> NSWindow?
        let isSettingsWindowAlive: () -> Bool
    }

    let appState: AppState
    let popoverProvider: () -> NSPopover?
    let uiBenchMode: UIBenchMode
    let benchmarkWindowHost: BenchWindowHost

    var currentPopoverRootView: NSView? { popoverProvider()?.contentViewController?.view }
    var currentPopoverWindow: NSWindow? { currentPopoverRootView?.window }
    let openAction: () -> Void
    let prepareBackgroundAction: () -> Void
    let closeAction: () -> Void
    let reclaimAction: () async -> Void
    let beforeExit: () async -> Void
    let featureHooks: FeatureHooks?
    let captureDirectory: URL?
    var recordedMetrics: [PhaseMetric] = []
    var scenarioResults: [BenchmarkGate.ScenarioResult] = []
    var motionMetricSummaries: [String: BenchFrameSampler.Summary] = [:]

    var exitStatus: Int32 = 0
    private(set) var assertionFailureCount: Int = 0

    func recordAssertionFailure(_ message: String) {
        log("UI_BENCH_ASSERT_FAIL \(message)")
        assertionFailureCount += 1
        exitStatus = 2
    }

    init(
        appState: AppState,
        popoverProvider: @escaping () -> NSPopover?,
        openAction: @escaping () -> Void,
        prepareBackgroundAction: @escaping () -> Void = {},
        closeAction: @escaping () -> Void,
        reclaimAction: @escaping () async -> Void,
        beforeExit: @escaping () async -> Void = {},
        featureHooks: FeatureHooks? = nil,
        captureDirectory: URL? = nil,
        uiBenchMode: UIBenchMode = .background,
        benchmarkWindowHost: BenchWindowHost? = nil
    ) {
        self.appState = appState
        self.popoverProvider = popoverProvider
        self.uiBenchMode = uiBenchMode
        self.benchmarkWindowHost = benchmarkWindowHost ?? BenchWindowHost(mode: uiBenchMode)
        self.openAction = openAction
        self.prepareBackgroundAction = prepareBackgroundAction
        self.closeAction = closeAction
        self.reclaimAction = reclaimAction
        self.beforeExit = beforeExit
        self.featureHooks = featureHooks
        self.captureDirectory = captureDirectory
    }

    func shouldRun(filter: String?, _ name: String) -> Bool {
        guard let filter, !filter.isEmpty, filter != "all" else { return true }
        return filter == name
    }

    func openBenchmarkSurface() {
        if uiBenchMode == .background {
            prepareBackgroundAction()
        } else {
            openAction()
        }
    }

    func run(filter: String?) async {
        let pid = getpid()
        exitStatus = 0
        guard BenchmarkGate.validFilter(filter) else {
            log("UI_BENCH_ERROR code=unknown_filter filter=\(filter ?? "<nil>") allowed=\(BenchmarkGate.knownFilters.sorted().joined(separator: ","))")
            exit(2)
        }
        log("UI_BENCH_START pid=\(pid) filter=\(filter ?? "all") mode=\(uiBenchMode.rawValue)")
        if filter == "motion_audit" || filter == "full_surface_audit" { appState.motionBindings = MotionBindings() }

        // Open popover and let live async AppState samplers populate the host's actual process snapshot.
        try? await Task.sleep(for: .milliseconds(200))
        openBenchmarkSurface()
        if uiBenchMode == .background, let window = currentPopoverWindow {
            checkBenchmark(benchmarkWindowHost.assertBackgroundInvariants(window), "background popover violated window invariants")
        }
        let dataReady = await waitUntilDataReady(timeout: 5.0)
        try? await Task.sleep(for: .milliseconds(400))
        checkBenchmark(!appState.hardwareControlEnabled && appState.lastHelperCheckAt == nil,
                       "Benchmark setup or popover opening contacted the installed SMC helper")

        let liveProcessTree = BenchmarkGate.ProcessTreeMetrics.measure(roots: appState.processTreeRoots)
        let batW = appState.battery?.systemPowerW.map { String(format: "%.1fW", $0) } ?? "nil"
        log(
            "DATA_READY roots=\(liveProcessTree.rootCount) procs=\(liveProcessTree.totalProcesses) "
                + "maxChildren=\(liveProcessTree.maxChildren) maxDepth=\(liveProcessTree.maxDepth) liveMeets950=\(liveProcessTree.meets950Scale) "
                + "battery=\(appState.battery != nil)(\(batW)) fans=\(appState.fans.count) "
                + "startup=\(appState.startupItems.count) ports=\(appState.listeningPorts.count)"
        )
        log("DATA_READY_RESULT status=\(dataReady ? "ready" : "failed")")
        guard dataReady else {
            let scenarioName = filter.flatMap { $0.isEmpty || $0 == "all" ? nil : $0 } ?? "data_preparation"
            let result = BenchmarkGate.ScenarioResult(
                name: scenarioName, status: .failed, reason: "live_data_timeout"
            )
            scenarioResults.append(result)
            let failure = ["scenario": scenarioName, "status": "failed", "reason": "live_data_timeout"]
            if let jsonData = try? JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys]),
               let jsonStr = String(data: jsonData, encoding: .utf8) {
                log("UI_BENCH_DATA_PREPARATION_JSON \(jsonStr)")
            }
            log("UI_BENCH_SUMMARY passed=0 skipped=0 failed=1")
            log("UI_BENCH_RESULT exitStatus=2")
            await beforeExit()
            exit(2)
        }

        if filter == "motion_audit" {
            if #available(macOS 15.0, *) {
                await runMotionAudit()
                appState.motionBindings = nil
            } else {
                recordAssertionFailure("motion_audit requires macOS 15")
            }
            await beforeExit()
            exit(exitStatus)
        }

        if filter == "full_surface_audit" {
            await runFullSurfaceAudit()
            appState.motionBindings = nil
            log("FULL_SURFACE_AUDIT_DONE")
            await beforeExit()
            exit(exitStatus)
        }

        if filter == "interaction_polish" {
            await runInteractionPolishScenarios()
        }
        await runPopoverAndSettingsScenarios(filter: filter, pid: pid)
        if filter == "idle_profile" { await runIdleProfile() }
        await runMenuBarAndNotchScenarios(filter: filter)
        await runExtraTabsAndReclaimScenarios(filter: filter)
        let skippedNames = Set(scenarioResults.map(\.name))
        if !BenchmarkGate.hasExecutedNonSkippedScenario(scenarioResults) {
            if skippedNames.isEmpty {
                recordAssertionFailure("zero_scenarios_executed filter=\(filter ?? "all")")
            } else {
                recordAssertionFailure("all_target_scenarios_skipped filter=\(filter ?? "all") skipped=\(skippedNames.sorted().joined(separator: ","))")
            }
        }
        let passed = scenarioResults.filter { $0.status == .passed }.count
        let failed = scenarioResults.filter { $0.status == .failed }.count
        let skipped = scenarioResults.filter { $0.status == .skipped }.count
        log("UI_BENCH_SUMMARY passed=\(passed) skipped=\(skipped) failed=\(failed)")
        if failed > 0 { exitStatus = max(exitStatus, 2) }
        let report: [String: Any] = [
            "environment": [
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "arch": "\(MemoryLayout<Int>.size * 8)-bit",
                "hasHardwareNotch": appState.hasHardwareNotchScreen,
            ],
            "filter": filter ?? "all",
            "liveProcessTree": [
                "totalProcesses": liveProcessTree.totalProcesses,
                "rootCount": liveProcessTree.rootCount,
                "maxDepth": liveProcessTree.maxDepth,
                "maxChildren": liveProcessTree.maxChildren,
                "liveMeets950": liveProcessTree.meets950Scale,
            ],
            "scenarios": scenarioResults.map { ["name": $0.name, "status": $0.status.rawValue, "reason": $0.reason ?? ""] },
            "summary": ["passed": passed, "skipped": skipped, "failed": failed],
            "metrics": recordedMetrics.map { m in
                let b = BenchmarkGate.budget(for: m.name)
                return [
                    "name": m.name,
                    "wallSeconds": m.wallSeconds,
                    "cpuPercent": m.selfCPUPercent,
                    "footprintMB": m.fpPeakMB,
                    "footprintSamplesValid": m.footprintSamplesValid,
                    "budgetTier": b.tier,
                    "maxWallSeconds": b.maxWallSeconds,
                    "maxCPUPercent": b.maxCPUPercent,
                    "childCPUPercent": m.childCPUPercent,
                    "maxChildCPUPercent": b.maxChildCPUPercent,
                    "maxFootprintMB": b.maxFootprintMB,
                    "budgetSource": b.source,
                    "budgetMultiplier": b.multiplier,
                ]
            },
        ]
        if let jsonData = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            log("UI_BENCH_JSON \(jsonStr)")
        }
        log("UI_BENCH_RESULT exitStatus=\(exitStatus)")
        await beforeExit()
        exit(exitStatus)
    }

    @discardableResult
    func waitUntilDataReady(timeout: TimeInterval) async -> Bool {
        let deadline = monotonicSeconds() + timeout
        while monotonicSeconds() < deadline {
            if appState.vitals != nil && !appState.processTreeRoots.isEmpty {
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    func measure(_ name: String, work: () async -> String) async {
        let fpBefore = currentFootprintMB()
        var footprintSamplesValid = fpBefore.isFinite && fpBefore > 0
        var fpPeak = fpBefore
        let ruBefore = currentRUsage()
        let t0 = monotonicSeconds()

        let peakTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: name.hasPrefix("idle_profile_") ? .seconds(5) : .milliseconds(150))
                guard !Task.isCancelled, let self else { break }
                let cur = self.currentFootprintMB()
                if !cur.isFinite || cur <= 0 {
                    footprintSamplesValid = false
                } else if cur > fpPeak {
                    fpPeak = cur
                }
            }
        }

        let failuresBefore = assertionFailureCount
        log("PHASE_BEGIN \(name)")
        let note = await work()
        peakTask.cancel()
        let phaseLogicFailed = assertionFailureCount != failuresBefore

        let wall = max(0.001, monotonicSeconds() - t0)
        let ruAfter = currentRUsage()
        let fpAfter = currentFootprintMB()
        if !fpAfter.isFinite || fpAfter <= 0 {
            footprintSamplesValid = false
        } else {
            fpPeak = max(fpPeak, fpAfter)
        }

        let selfUserMs = (ruAfter.selfUser - ruBefore.selfUser) * 1000.0
        let selfSysMs = (ruAfter.selfSys - ruBefore.selfSys) * 1000.0
        let selfCPUPct = ((selfUserMs + selfSysMs) / (wall * 1000.0)) * 100.0

        let childUserMs = (ruAfter.childUser - ruBefore.childUser) * 1000.0
        let childSysMs = (ruAfter.childSys - ruBefore.childSys) * 1000.0
        let childCPUPct = ((childUserMs + childSysMs) / (wall * 1000.0)) * 100.0

        let budget = BenchmarkGate.budget(for: name)
        let budgetPassed = footprintSamplesValid && BenchmarkGate.withinBudget(
            wallSeconds: wall,
            cpuPercent: selfCPUPct,
            footprintMB: fpPeak,
            budget: budget,
            childCPUPercent: childCPUPct
        )
        let phasePassed = !phaseLogicFailed && budgetPassed
        let failReason: String? = !footprintSamplesValid
            ? "footprint_sample_failed" : (!budgetPassed ? "performance_budget_exceeded" : (phaseLogicFailed ? "assertion_failed" : nil))
        scenarioResults.append(.init(name: name, status: phasePassed ? .passed : .failed, reason: failReason))
        if !footprintSamplesValid {
            recordAssertionFailure("footprint sample failed for \(name)")
            log("UI_BENCH_FOOTPRINT_SAMPLE_FAIL scenario=\(name) beforeMB=\(fpBefore) afterMB=\(fpAfter) peakMB=\(fpPeak)")
        } else if !budgetPassed {
            recordAssertionFailure("performance budget exceeded for \(name)")
            let wallStr = String(format: "%.2f", wall)
            let cpuStr = String(format: "%.1f", selfCPUPct)
            let fpStr = String(format: "%.1f", fpPeak)
            log(
                "UI_BENCH_BUDGET_FAIL scenario=\(name) tier=\(budget.tier) "
                    + "budgetSource=\(budget.source) budgetMultiplier=\(budget.multiplier) "
                    + "wall=\(wallStr)/\(budget.maxWallSeconds)s "
                    + "cpu=\(cpuStr)/\(budget.maxCPUPercent)% "
                    + "childCPU=\(childCPUPct)/\(budget.maxChildCPUPercent)% "
                    + "footprint=\(fpStr)/\(budget.maxFootprintMB)MB"
            )
        }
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
                footprintSamplesValid: footprintSamplesValid,
                note: note
            )
        )

        let paddedName = name.padding(toLength: 38, withPad: " ", startingAt: 0)
        log(String(
            format: "PHASE_END %@ wall=%.2fs selfCPU=%.2f%%(u=%.1f,s=%.1fms) "
                + "childCPU=%.2f%%(u=%.1f,s=%.1fms) fp=%.1f->%.1f(peak=%.1f)MB "
                + "budgetSource=%@ budgetMultiplier=%.2f (%@)",
            paddedName, wall, selfCPUPct, selfUserMs, selfSysMs, childCPUPct, childUserMs, childSysMs,
            fpBefore, fpAfter, fpPeak, budget.source, budget.multiplier, note
        ))
    }

    func collectHoverViews(in view: NSView) -> [HoverBackdropNSView] {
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

    func hitHoverView(atWindowPoint pt: NSPoint, in views: [HoverBackdropNSView]) -> HoverBackdropNSView? {
        for v in views where !v.isHiddenOrHasHiddenAncestor {
            let local = v.convert(pt, from: nil)
            if v.bounds.contains(local) {
                return v
            }
        }
        return nil
    }

    func makeMouseEvent(window: NSWindow?, type: NSEvent.EventType, point: NSPoint) -> NSEvent? {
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

    func monotonicSeconds() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }

    func currentRUsage() -> RUsageSnapshot {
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

    func currentFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 } // Reclaim gate rejects the zero failure sentinel.
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    @discardableResult
    func sweepHoverTrajectory(
        in window: NSWindow,
        hoverViews: [HoverBackdropNSView],
        ticks: Int,
        pointForTick: (Int) -> NSPoint
    ) async -> (transitions: Int, actualHz: Double) {
        var currentHover: HoverBackdropNSView?
        var transitions = 0
        let sweepStart = monotonicSeconds()
        for i in 0..<ticks {
            let pt = pointForTick(i)
            if let ev = makeMouseEvent(window: window, type: .mouseMoved, point: pt) {
                window.sendEvent(ev)
                let hit = hitHoverView(atWindowPoint: pt, in: hoverViews)
                if hit !== currentHover {
                    currentHover?.mouseExited(with: ev)
                    hit?.mouseEntered(with: ev)
                    currentHover = hit
                    transitions += 1
                }
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        let actualHz = Double(ticks) / max(0.001, monotonicSeconds() - sweepStart)
        if let ev = makeMouseEvent(window: window, type: .mouseMoved, point: .zero) {
            currentHover?.mouseExited(with: ev)
        }
        return (transitions, actualHz)
    }

    func sweepCurrentTabHover(ticks: Int) async {
        guard let pop = popoverProvider(),
              let popWin = pop.contentViewController?.view.window,
              let contentView = pop.contentViewController?.view else {
            return
        }
        let hoverViews = collectHoverViews(in: contentView)
        let bounds = contentView.bounds
        _ = await sweepHoverTrajectory(in: popWin, hoverViews: hoverViews, ticks: ticks) { i in
            let t = Double(i) / Double(max(1, ticks))
            let x = 30.0 + (bounds.width - 60.0) * (0.5 + 0.45 * sin(t * 14.0))
            let y = 70.0 + (bounds.height - 140.0) * (0.5 + 0.45 * cos(t * 11.0))
            return NSPoint(x: x, y: y)
        }
    }

    func log(_ message: String) {
        print(message)
        fflush(stdout)
    }
}
