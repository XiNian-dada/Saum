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
        XCTAssertTrue(BenchmarkGate.validFilter("motion_audit"))
        XCTAssertFalse(BenchmarkGate.validFilter("unknown_scenario_typo"))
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
        XCTAssertTrue(BenchmarkGate.withinBudget(wallSeconds: 2.0, cpuPercent: 12.0, footprintMB: 120.0, budget: idle, environment: [:]))
        XCTAssertFalse(BenchmarkGate.withinBudget(wallSeconds: idle.maxWallSeconds + 1, cpuPercent: 10, footprintMB: 120, budget: idle, environment: [:]))
        XCTAssertFalse(BenchmarkGate.withinBudget(wallSeconds: 2, cpuPercent: idle.maxCPUPercent + 5, footprintMB: 120, budget: idle, environment: [:]))
        XCTAssertFalse(BenchmarkGate.withinBudget(wallSeconds: 2, cpuPercent: 10, footprintMB: idle.maxFootprintMB + 10, budget: idle, environment: [:]))

        let relaxed = BenchmarkGate.budget(for: "01_open_idle", environment: ["SAUM_BENCH_BUDGET_MULTIPLIER": "2.0"])
        XCTAssertEqual(relaxed.maxCPUPercent, idle.maxCPUPercent * 2.0)
        XCTAssertEqual(relaxed.maxChildCPUPercent, idle.maxChildCPUPercent * 2.0)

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
