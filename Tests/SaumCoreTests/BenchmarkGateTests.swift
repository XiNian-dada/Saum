import XCTest
@testable import SaumCore

final class BenchmarkGateTests: XCTestCase {
    func testFilterValidation() {
        XCTAssertTrue(BenchmarkGate.validFilter(nil))
        XCTAssertTrue(BenchmarkGate.validFilter(""))
        XCTAssertTrue(BenchmarkGate.validFilter("all"))
        XCTAssertTrue(BenchmarkGate.validFilter("natural_reclaim"))
        XCTAssertTrue(BenchmarkGate.validFilter("settings_reclaim"))
        XCTAssertTrue(BenchmarkGate.validFilter("usb_handoff"))
        XCTAssertTrue(BenchmarkGate.validFilter("trusted_apple_devices"))
        XCTAssertTrue(BenchmarkGate.validFilter("processes_synthetic_stress"))
        XCTAssertTrue(BenchmarkGate.validFilter("motion_audit"))
        XCTAssertFalse(BenchmarkGate.validFilter("unknown_scenario_typo"))
    }

    func testProcessTreeMetricsCountsActualNodesAndHierarchy() {
        func node(_ pid: Int32, children: [ProcessNode] = []) -> ProcessNode {
            ProcessNode(
                entry: ProcessTestFixtures.entry(pid: pid, name: "Process \(pid)"), children: children,
                totalCPUPercent: 0, totalRSSBytes: 0, totalProcessCount: 999, ancestorNames: []
            )
        }
        let branch = node(3, children: [node(4), node(5)])
        let roots = [node(2, children: [branch, node(6)]), node(7)]
        let metrics = BenchmarkGate.ProcessTreeMetrics.measure(roots: roots)
        XCTAssertEqual(metrics.totalProcesses, 6)
        XCTAssertEqual(metrics.rootCount, 2)
        XCTAssertEqual(metrics.maxDepth, 3)
        XCTAssertEqual(metrics.maxChildren, 2)
        XCTAssertFalse(metrics.meets950Scale)

        let empty = BenchmarkGate.ProcessTreeMetrics.measure(roots: [])
        XCTAssertEqual(empty.totalProcesses, 0)
        XCTAssertEqual(empty.rootCount, 0)
        XCTAssertEqual(empty.maxDepth, 0)
        XCTAssertEqual(empty.maxChildren, 0)
        XCTAssertFalse(empty.meets950Scale)
    }

    func testProcessTreeMetrics950ScaleThreshold() {
        for count in [949, 950] {
            let entries = ProcessStressFixture.makeEntries(count: count)
            let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)
            let metrics = BenchmarkGate.ProcessTreeMetrics.measure(roots: tree.roots)
            XCTAssertEqual(metrics.totalProcesses, count)
            XCTAssertEqual(metrics.meets950Scale, count >= 950)
        }
    }

    func testProcessStressFixtureIsDeterministicAndPreservesAllCoalitions() throws {
        let entries = ProcessStressFixture.makeEntries()
        XCTAssertEqual(entries, ProcessStressFixture.makeEntries())
        XCTAssertEqual(entries.count, 1_000)
        XCTAssertEqual(Set(entries.map(\.pid)).count, 1_000)
        let appNames = Set(entries.compactMap(\.appGroupName))
        XCTAssertEqual(appNames.count, 12)
        XCTAssertEqual(entries.filter { $0.uid == 0 && $0.appGroupName == nil }.count, 40)
        let allPIDs = Set(entries.map(\.pid))
        XCTAssertTrue(entries.allSatisfy { $0.ppid == 1 || allPIDs.contains($0.ppid) })

        let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)
        let metrics = BenchmarkGate.ProcessTreeMetrics.measure(roots: tree.roots)
        XCTAssertEqual(metrics.totalProcesses, 1_000)
        XCTAssertEqual(metrics.rootCount, 32)
        XCTAssertGreaterThanOrEqual(metrics.maxDepth, 3)
        XCTAssertGreaterThanOrEqual(metrics.maxChildren, 20)
        XCTAssertTrue(metrics.meets950Scale)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(tree.roots.first).children.count, 20)
        for appName in appNames {
            let root = try XCTUnwrap(tree.roots.first { $0.entry.appGroupName == appName })
            XCTAssertEqual(root.entry.name, appName)
            XCTAssertEqual(root.totalProcessCount, entries.filter { $0.appGroupName == appName }.count)
            XCTAssertTrue(root.children.contains { $0.entry.ppid == 1 }, "Reparented helpers must merge beneath \(appName)")
            XCTAssertTrue(root.children.contains { !$0.children.isEmpty }, "Missing multi-tier descendants in \(appName)")
        }
    }

    func testProcessStressFixtureSupportsRequestedCounts() {
        XCTAssertTrue(ProcessStressFixture.makeEntries(count: -1).isEmpty)
        for count in [0, 1, 12, 24, 25, 137, 1_001] {
            let entries = ProcessStressFixture.makeEntries(count: count)
            XCTAssertEqual(entries.count, count)
            let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: false)
            XCTAssertEqual(BenchmarkGate.ProcessTreeMetrics.measure(roots: tree.roots).totalProcesses, count)
        }
    }

    func testZeroNonSkippedScenarioGate() {
        XCTAssertFalse(BenchmarkGate.hasExecutedNonSkippedScenario([]))
        XCTAssertFalse(BenchmarkGate.hasExecutedNonSkippedScenario([
            .init(name: "usb_handoff", status: .skipped, reason: "missing_hardware_notch"),
        ]))
        XCTAssertTrue(BenchmarkGate.hasExecutedNonSkippedScenario([
            .init(name: "usb_handoff", status: .skipped, reason: "missing_hardware_notch"),
            .init(name: "open_idle", status: .passed),
        ]))
    }

    func testHardwareSkipReasonIsStructured() {
        let result = BenchmarkGate.ScenarioResult(
            name: "usb_handoff",
            status: .skipped,
            reason: "missing_hardware_notch"
        )
        XCTAssertEqual(result.status, .skipped)
        XCTAssertEqual(result.reason, "missing_hardware_notch")
    }

    func testNaturalReclaimRequiresBothLifecycleAndFootprintDrop() {
        let noDrop = BenchmarkGate.evaluateReclaim(
            preCloseMB: 65.4,
            samples: [(13, 65.0), (16, 64.8)],
            preCloseRoots: 4,
            rootsCleared: true,
            popoverReleased: true
        )
        XCTAssertTrue(noDrop.lifecyclePassed)
        XCTAssertFalse(noDrop.footprintPassed)
        XCTAssertFalse(noDrop.verified)

        let healthy = BenchmarkGate.evaluateReclaim(
            preCloseMB: 65.4,
            samples: [(13, 56.2), (16, 55.9)],
            preCloseRoots: 4,
            rootsCleared: true,
            popoverReleased: true
        )
        XCTAssertTrue(healthy.lifecyclePassed)
        XCTAssertTrue(healthy.footprintPassed)
        XCTAssertTrue(healthy.verified)
        XCTAssertGreaterThanOrEqual(healthy.bestObservedDropMB, 9.0)

        let leakedPopover = BenchmarkGate.evaluateReclaim(
            preCloseMB: 65.4,
            samples: [(13, 55.0), (16, 55.0)],
            preCloseRoots: 4,
            rootsCleared: true,
            popoverReleased: false
        )
        XCTAssertFalse(leakedPopover.lifecyclePassed)
        XCTAssertTrue(leakedPopover.footprintPassed)
        XCTAssertFalse(leakedPopover.verified)

        for invalidSample in [0.0, -1.0, Double.nan, Double.infinity] {
            let invalid = BenchmarkGate.evaluateReclaim(
                preCloseMB: 65.4,
                samples: [(13, invalidSample), (16, 55.0)],
                preCloseRoots: 4,
                rootsCleared: true,
                popoverReleased: true
            )
            XCTAssertFalse(invalid.footprintPassed, "invalid footprint sample must not verify reclaim")
            XCTAssertFalse(invalid.verified, "invalid footprint sample must not verify reclaim")
        }

        for invalidPreClose in [0.0, -1.0, Double.nan, Double.infinity] {
            let invalid = BenchmarkGate.evaluateReclaim(
                preCloseMB: invalidPreClose,
                samples: [(13, 1.0), (16, 1.0)],
                preCloseRoots: 4,
                rootsCleared: true,
                popoverReleased: true
            )
            XCTAssertFalse(invalid.footprintPassed, "invalid pre-close footprint must not verify reclaim")
            XCTAssertFalse(invalid.verified, "invalid pre-close footprint must not verify reclaim")
        }
    }

    func testIdleProfileAndCollapsedBudgets() {
        XCTAssertTrue(BenchmarkGate.validFilter("idle_profile"))
        let profile = BenchmarkGate.budget(for: "idle_profile_base", environment: [:])
        XCTAssertTrue(BenchmarkGate.withinBudget(wallSeconds: 60, cpuPercent: 1, footprintMB: 110, budget: profile, environment: [:]))
        XCTAssertFalse(BenchmarkGate.withinBudget(wallSeconds: 60, cpuPercent: 5, footprintMB: 110, budget: profile, environment: [:]))
        let island = BenchmarkGate.budget(for: "11b_notch_island_collapsed_idle", environment: [:])
        XCTAssertLessThan(island.maxCPUPercent, 10)
        XCTAssertLessThan(island.maxFootprintMB, 256)
    }

    func testBudgetBoundariesAndEnvOverrides() {
        let idle = BenchmarkGate.budget(for: "01_open_idle", environment: [:])
        XCTAssertEqual(idle.tier, "idle")
        XCTAssertEqual(idle.source, "default")
        XCTAssertEqual(idle.multiplier, 1.0)
        XCTAssertTrue(BenchmarkGate.withinBudget(wallSeconds: 2.0, cpuPercent: 12.0, footprintMB: 120.0, budget: idle, environment: [:]))
        XCTAssertFalse(BenchmarkGate.withinBudget(wallSeconds: idle.maxWallSeconds + 1, cpuPercent: 10, footprintMB: 120, budget: idle, environment: [:]))
        XCTAssertFalse(BenchmarkGate.withinBudget(wallSeconds: 2, cpuPercent: idle.maxCPUPercent + 5, footprintMB: 120, budget: idle, environment: [:]))
        XCTAssertFalse(BenchmarkGate.withinBudget(wallSeconds: 2, cpuPercent: 10, footprintMB: idle.maxFootprintMB + 10, budget: idle, environment: [:]))

        let relaxed = BenchmarkGate.budget(for: "01_open_idle", environment: ["SAUM_BENCH_BUDGET_MULTIPLIER": "2.0"])
        XCTAssertEqual(relaxed.source, "environment")
        XCTAssertEqual(relaxed.multiplier, 2.0)
        XCTAssertEqual(relaxed.maxCPUPercent, idle.maxCPUPercent * 2.0)
        XCTAssertEqual(relaxed.maxChildCPUPercent, idle.maxChildCPUPercent * 2.0)
        XCTAssertEqual(BenchmarkGate.budget(for: "01_open_idle", environment: [
            "SAUM_BENCH_BUDGET_MULTIPLIER": "4.0",
        ]).multiplier, 4.0)
        for value in ["NaN", "inf", "-1", "0", "4.01"] {
            let rejected = BenchmarkGate.budget(for: "01_open_idle", environment: [
                "SAUM_BENCH_BUDGET_MULTIPLIER": value,
            ])
            XCTAssertEqual(rejected.multiplier, 1.0, "invalid multiplier must use the safe default: \(value)")
            XCTAssertEqual(rejected.source, "default_invalid_environment")
            XCTAssertEqual(rejected.maxCPUPercent, idle.maxCPUPercent)
        }

        XCTAssertTrue(BenchmarkGate.withinBudget(
            wallSeconds: 999,
            cpuPercent: 999,
            footprintMB: 9999,
            budget: idle,
            environment: ["SAUM_BENCH_DISABLE_BUDGET": "1"]
        ))
    }

    func testSteadyAndCursorTiersGateChildCPU() {
        for name in ["overview_steady", "01_overview_steady"] {
            XCTAssertEqual(BenchmarkGate.budget(for: name, environment: [:]).tier, "idle")
        }
        for name in ["cursor_sweep", "02_cursor_sweep", "mouseMoved", "03_mouseMoved"] {
            XCTAssertEqual(BenchmarkGate.budget(for: name, environment: [:]).tier, "interactive")
        }
        for name in ["overview_steady", "8_natural_reclaim", "cursor_sweep", "processes_stress"] {
            let budget = BenchmarkGate.budget(for: name, environment: [:])
            XCTAssertEqual(budget.maxChildCPUPercent, budget.tier == "idle" || budget.tier == "reclaim" ? 25 : 80)
            XCTAssertTrue(BenchmarkGate.withinBudget(
                wallSeconds: 1, cpuPercent: 1, footprintMB: 1, budget: budget,
                childCPUPercent: budget.maxChildCPUPercent, environment: [:]
            ))
            XCTAssertFalse(BenchmarkGate.withinBudget(
                wallSeconds: 1, cpuPercent: 1, footprintMB: 1, budget: budget,
                childCPUPercent: budget.maxChildCPUPercent + 0.1, environment: [:]
            ))
            XCTAssertTrue(BenchmarkGate.withinBudget(
                wallSeconds: 1, cpuPercent: 1, footprintMB: 1, budget: budget,
                childCPUPercent: budget.maxChildCPUPercent + 0.1, environment: ["SAUM_BENCH_DISABLE_BUDGET": "1"]
            ))
        }
    }
}
