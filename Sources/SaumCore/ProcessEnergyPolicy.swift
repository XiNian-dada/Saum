import Foundation

/// Tracks sustained high CPU and identifies significant energy consumers.
public struct RunawayCPUTracker: Sendable {
    public struct SampleInput: Sendable {
        public let pid: Int32
        public let name: String
        public let cpuPercent: Double

        public init(pid: Int32, name: String, cpuPercent: Double) {
            self.pid = pid
            self.name = name
            self.cpuPercent = cpuPercent
        }
    }

    private struct ActiveState: Sendable {
        let name: String
        let startedAt: Date
    }

    public let cpuThresholdPercent: Double
    private var active: [Int32: ActiveState] = [:]

    public init(cpuThresholdPercent: Double = 85.0) {
        self.cpuThresholdPercent = cpuThresholdPercent
    }

    @discardableResult
    public mutating func update(samples: [SampleInput], at now: Date) -> [Int32: TimeInterval] {
        var nextActive: [Int32: ActiveState] = [:]
        var durations: [Int32: TimeInterval] = [:]

        for sample in samples {
            guard sample.cpuPercent >= cpuThresholdPercent else { continue }
            if let existing = active[sample.pid], existing.name == sample.name {
                nextActive[sample.pid] = existing
                durations[sample.pid] = max(0, now.timeIntervalSince(existing.startedAt))
            } else {
                nextActive[sample.pid] = ActiveState(name: sample.name, startedAt: now)
                durations[sample.pid] = 0
            }
        }

        active = nextActive
        return durations
    }

    public mutating func reset() {
        active.removeAll()
    }
}

/// matching macOS Battery Menu & AlDente Pro behavior (user-facing apps by default, optional system services).
public enum HighEnergyAppEvaluator {
    public static func evaluate(
        roots: [ProcessNode],
        regularAppPIDs: Set<Int32>,
        regularAppBundleNames: Set<String> = [],
        localizedNameByPID: [Int32: String] = [:],
        threshold: Double = HighEnergyThreshold.medium.impactThreshold,
        includeSystemServices: Bool = false,
        limit: Int = 5
    ) -> [HighEnergyAppItem] {
        let loweredRegularNames = Set(regularAppBundleNames.map { $0.lowercased() })
        var results: [HighEnergyAppItem] = []

        for node in roots {
            let impact = node.totalEnergyImpact
            guard impact >= threshold else { continue }

            let isUserApp = isUserFacingApplication(
                node: node,
                regularAppPIDs: regularAppPIDs,
                loweredRegularNames: loweredRegularNames
            )
            let isSystemService = !isUserApp
            if isSystemService && !includeSystemServices {
                continue
            }

            let resolvedName = resolveDisplayName(node: node, localizedNameByPID: localizedNameByPID)
            results.append(
                HighEnergyAppItem(
                    pid: node.entry.pid,
                    displayName: resolvedName,
                    executablePath: node.entry.executablePath,
                    energyImpact: impact,
                    cpuPercent: node.totalCPUPercent,
                    processCount: node.totalProcessCount,
                    isSystemService: isSystemService
                )
            )
        }

        results.sort { lhs, rhs in
            if lhs.energyImpact != rhs.energyImpact {
                return lhs.energyImpact > rhs.energyImpact
            }
            if lhs.cpuPercent != rhs.cpuPercent {
                return lhs.cpuPercent > rhs.cpuPercent
            }
            return lhs.pid < rhs.pid
        }

        if limit > 0 && results.count > limit {
            return Array(results.prefix(limit))
        }
        return results
    }

    private static func isUserFacingApplication(
        node: ProcessNode,
        regularAppPIDs: Set<Int32>,
        loweredRegularNames: Set<String>
    ) -> Bool {
        if containsAnyPID(node: node, pids: regularAppPIDs) {
            return true
        }
        if let group = node.entry.appGroupName,
           loweredRegularNames.contains(group.lowercased()) {
            return true
        }
        // User-installed `.app` bundles (e.g. menu bar apps in /Applications or ~/Applications),
        // excluding Apple CoreServices/system daemons.
        if node.entry.isOwnedByCurrentUser,
           node.entry.appGroupName != nil,
           !node.entry.executablePath.hasPrefix("/System/Library/"),
           (node.entry.executablePath.hasPrefix("/Applications/") || node.entry.executablePath.contains("/Applications/")) {
            return true
        }
        return false
    }

    private static func containsAnyPID(node: ProcessNode, pids: Set<Int32>) -> Bool {
        if pids.contains(node.entry.pid) {
            return true
        }
        for child in node.children {
            if containsAnyPID(node: child, pids: pids) {
                return true
            }
        }
        return false
    }

    private static func resolveDisplayName(
        node: ProcessNode,
        localizedNameByPID: [Int32: String]
    ) -> String {
        if let localized = localizedNameByPID[node.entry.pid], !localized.isEmpty {
            return localized
        }
        for child in node.children {
            if let localized = localizedNameByPID[child.entry.pid], !localized.isEmpty {
                return localized
            }
        }
        return node.entry.appGroupName ?? node.entry.name
    }
}

