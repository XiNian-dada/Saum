import Foundation

public enum BenchmarkGate {
    public static let knownFilters: Set<String> = [
        "", "all",
        "idle_profile", "open_idle", "overview_steady", "trusted_apple_devices", "hover_overview", "hover_calayer", "hover_glass_chrome",
        "tab_switch", "battery_flow", "processes_stress", "processes_synthetic_stress", "popover_open_close", "self_tree_check", "interaction_polish",
        "alerts_settings", "all_tabs_interactive", "cache_scan_restart", "onboarding", "disk_details",
        "menubar_readouts", "menubar_appearance", "shelf_idle", "shelf_motion", "menubar_shelf",
        "usb_handoff", "audio_connection", "notch_symmetry", "notch_island",
        "gif_music_airpods", "gif_showcase", "natural_reclaim", "settings_reclaim", "visual_audit", "full_surface_audit", "motion_audit",
        "airpods_reclaim", "popover_reclaim_cycles", "pointer_tracking",
    ]

    public static func validFilter(_ filter: String?) -> Bool {
        guard let filter else { return true }
        return knownFilters.contains(filter)
    }

    public struct ProcessTreeMetrics: Codable, Sendable, Equatable {
        public let totalProcesses: Int
        public let rootCount: Int
        public let maxDepth: Int
        public let maxChildren: Int
        public var meets950Scale: Bool { totalProcesses >= 950 }

        /// Counts the nodes actually present rather than cached subtree totals. A root has depth one.
        public static func measure(roots: [ProcessNode]) -> ProcessTreeMetrics {
            var pending = roots.map { (node: $0, depth: 1) }
            var totalProcesses = 0
            var maxDepth = 0
            var maxChildren = 0
            while let next = pending.popLast() {
                totalProcesses += 1
                maxDepth = max(maxDepth, next.depth)
                maxChildren = max(maxChildren, next.node.children.count)
                pending.append(contentsOf: next.node.children.map { (node: $0, depth: next.depth + 1) })
            }
            return ProcessTreeMetrics(
                totalProcesses: totalProcesses, rootCount: roots.count, maxDepth: maxDepth, maxChildren: maxChildren
            )
        }
    }

    public enum Status: String, Codable, Sendable, Equatable {
        case passed
        case failed
        case skipped
    }

    public struct ScenarioResult: Codable, Sendable, Equatable {
        public let name: String
        public let status: Status
        public let reason: String?

        public init(name: String, status: Status, reason: String? = nil) {
            self.name = name
            self.status = status
            self.reason = reason
        }
    }

    public static func hasExecutedNonSkippedScenario(_ results: [ScenarioResult]) -> Bool {
        results.contains { $0.status != .skipped }
    }

    public struct ReclaimEvaluation: Codable, Sendable, Equatable {
        public let footprintPassed: Bool
        public let lifecyclePassed: Bool
        public let verified: Bool
        public let minReclaimMB: Double
        public let bestObservedDropMB: Double
    }

    public static func evaluateReclaim(
        preCloseMB: Double,
        samples: [(seconds: Int, footprintMB: Double)],
        preCloseRoots: Int,
        rootsCleared: Bool,
        popoverReleased contentReleased: Bool,
        minReclaimMB: Double = 3.0
    ) -> ReclaimEvaluation {
        let validPreCloseFootprint = preCloseMB.isFinite && preCloseMB > 0
        let later = samples
            .filter { ($0.seconds == 13 || $0.seconds == 16) && $0.footprintMB.isFinite && $0.footprintMB > 0 }
            .map(\.footprintMB)
        let hasInvalidLaterSample = samples.contains {
            ($0.seconds == 13 || $0.seconds == 16) && (!$0.footprintMB.isFinite || $0.footprintMB <= 0)
        }
        let bestDrop = validPreCloseFootprint ? (later.map { preCloseMB - $0 }.max() ?? 0) : 0
        let footprintPassed = validPreCloseFootprint && !later.isEmpty && !hasInvalidLaterSample && bestDrop.isFinite
            && minReclaimMB.isFinite && minReclaimMB >= 0 && bestDrop >= minReclaimMB
        let lifecyclePassed = preCloseRoots > 0 && rootsCleared && contentReleased
        return ReclaimEvaluation(
            footprintPassed: footprintPassed,
            lifecyclePassed: lifecyclePassed,
            verified: footprintPassed && lifecyclePassed,
            minReclaimMB: minReclaimMB,
            bestObservedDropMB: bestDrop
        )
    }

    public struct Budget: Codable, Sendable, Equatable {
        public let tier: String
        public let source: String
        public let multiplier: Double
        public let maxWallSeconds: Double
        public let maxCPUPercent: Double
        public let maxChildCPUPercent: Double
        public let maxFootprintMB: Double

        public init(
            tier: String,
            maxWallSeconds: Double,
            maxCPUPercent: Double,
            maxFootprintMB: Double,
            maxChildCPUPercent: Double = 80,
            source: String = "default",
            multiplier: Double = 1
        ) {
            self.tier = tier
            self.source = source
            self.multiplier = multiplier
            self.maxWallSeconds = maxWallSeconds
            self.maxCPUPercent = maxCPUPercent
            self.maxChildCPUPercent = maxChildCPUPercent
            self.maxFootprintMB = maxFootprintMB
        }
    }

    private static let maximumBudgetMultiplier = 4.0

    public static func budget(
        for phaseName: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Budget {
        let base: Budget
        if phaseName.hasPrefix("idle_profile_") {
            base = Budget(tier: "profile", maxWallSeconds: 66, maxCPUPercent: 3, maxFootprintMB: 180, maxChildCPUPercent: 3)
        } else if phaseName.contains("collapsed_idle") {
            base = Budget(tier: "collapsed", maxWallSeconds: 20, maxCPUPercent: 6, maxFootprintMB: 240, maxChildCPUPercent: 10)
        } else if phaseName.contains("idle") || phaseName.contains("overview_steady") {
            base = Budget(tier: "idle", maxWallSeconds: 20, maxCPUPercent: 12, maxFootprintMB: 200, maxChildCPUPercent: 25)
        } else if phaseName.contains("natural_reclaim") {
            base = Budget(tier: "reclaim", maxWallSeconds: 30, maxCPUPercent: 100, maxFootprintMB: 512, maxChildCPUPercent: 25)
        } else if phaseName.contains("hover") || phaseName.contains("shelf") || phaseName.contains("menubar")
            || phaseName.contains("cursor_sweep") || phaseName.contains("mouseMoved") {
            base = Budget(tier: "interactive", maxWallSeconds: 40, maxCPUPercent: 250, maxFootprintMB: 640, maxChildCPUPercent: 80)
        } else {
            base = Budget(tier: "stress", maxWallSeconds: 60, maxCPUPercent: 350, maxFootprintMB: 768, maxChildCPUPercent: 80)
        }
        let configuredMultiplier = Double(environment["SAUM_BENCH_BUDGET_MULTIPLIER"] ?? "")
        let isValidMultiplier = configuredMultiplier.map {
            $0.isFinite && $0 > 0 && $0 <= maximumBudgetMultiplier
        } ?? false
        let multiplier = isValidMultiplier ? (configuredMultiplier ?? 1.0) : 1.0
        let source = environment["SAUM_BENCH_BUDGET_MULTIPLIER"] == nil
            ? "default" : (isValidMultiplier ? "environment" : "default_invalid_environment")
        return Budget(
            tier: base.tier,
            maxWallSeconds: base.maxWallSeconds * multiplier,
            maxCPUPercent: base.maxCPUPercent * multiplier,
            maxFootprintMB: base.maxFootprintMB * multiplier,
            maxChildCPUPercent: base.maxChildCPUPercent * multiplier,
            source: source,
            multiplier: multiplier
        )
    }

    public static func withinBudget(
        wallSeconds: Double,
        cpuPercent: Double,
        footprintMB: Double,
        budget: Budget,
        childCPUPercent: Double = 0,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["SAUM_BENCH_DISABLE_BUDGET"] == "1" {
            return true
        }
        return wallSeconds <= budget.maxWallSeconds
            && cpuPercent <= budget.maxCPUPercent
            && childCPUPercent <= budget.maxChildCPUPercent
            && footprintMB <= budget.maxFootprintMB
    }
}
