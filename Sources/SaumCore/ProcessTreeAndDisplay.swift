import Darwin
import Foundation

/// Tracks consecutive high-CPU durations per `(pid, name)` pair to flag runaway processes.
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

/// Pure builder converting flat `ProcessEntry` rows into hierarchical `ProcessNode` trees and ancestor chains.
public enum ProcessTreeBuilder {
    public static func buildTree(
        from entries: [ProcessEntry],
        sortByCPU: Bool
    ) -> (roots: [ProcessNode], ancestorChainByPID: [Int32: [ProcessEntry]]) {
        guard !entries.isEmpty else { return ([], [:]) }

        var byPID: [Int32: ProcessEntry] = [:]
        byPID.reserveCapacity(entries.count)
        for entry in entries {
            byPID[entry.pid] = entry
        }

        var childrenByPPID: [Int32: [ProcessEntry]] = [:]
        for entry in entries {
            childrenByPPID[entry.ppid, default: []].append(entry)
        }

        // Compute full ancestor chain (root -> ... -> self) with O(1) fast path for top-level roots (~85% of processes).
        var ancestorChainByPID: [Int32: [ProcessEntry]] = [:]
        ancestorChainByPID.reserveCapacity(entries.count)
        for entry in entries {
            guard entry.ppid > 1, let firstParent = byPID[entry.ppid] else {
                ancestorChainByPID[entry.pid] = [entry]
                continue
            }
            var chain: [ProcessEntry] = [entry, firstParent]
            var visited: Set<Int32> = [entry.pid, firstParent.pid]
            var currentPPID = firstParent.ppid
            var hops = 1
            while hops < 32, let parent = byPID[currentPPID], !visited.contains(parent.pid) {
                visited.insert(parent.pid)
                chain.append(parent)
                currentPPID = parent.ppid
                hops += 1
            }
            chain.reverse()
            ancestorChainByPID[entry.pid] = chain
        }

        func makeNode(for entry: ProcessEntry, visited: inout Set<Int32>) -> ProcessNode {
            visited.insert(entry.pid)
            let rawChildren = childrenByPPID[entry.pid] ?? []
            var childNodes: [ProcessNode] = []
            childNodes.reserveCapacity(rawChildren.count)

            for child in rawChildren where !visited.contains(child.pid) {
                childNodes.append(makeNode(for: child, visited: &visited))
            }
            childNodes = sortNodes(childNodes, sortByCPU: sortByCPU)

            return summarizeNode(entry: entry, children: childNodes, ancestorChainByPID: ancestorChainByPID)
        }

        // Identify top-level roots (`ppid <= 1` or parent missing from snapshot, excluding kernel/launchd pid 0/1 themselves if desired—keep pid != 1 unless pid == 1 is the only process).
        let topEntries = entries.filter { entry in
            if entry.pid == 1 { return false }
            return entry.ppid <= 1 || byPID[entry.ppid] == nil
        }

        var visited = Set<Int32>([0, 1])
        var rawRoots = topEntries.map { makeNode(for: $0, visited: &visited) }

        // Catch any orphaned cyclic entries if any ever existed.
        for entry in entries where entry.pid > 1 && !visited.contains(entry.pid) {
            rawRoots.append(makeNode(for: entry, visited: &visited))
        }

        // Group reparented `.app` helpers (ppid == 1) under the matching main app root when present.
        // Pre-resolve `primaryIdx` once per app group in O(K) instead of re-scanning per sibling in O(K^2).
        var groupedIndicesByApp: [String: [Int]] = [:]
        for (idx, node) in rawRoots.enumerated() {
            if let appName = node.entry.appGroupName {
                groupedIndicesByApp[appName, default: []].append(idx)
            }
        }

        var primaryIndexByApp: [String: Int] = [:]
        primaryIndexByApp.reserveCapacity(groupedIndicesByApp.count)
        for (appName, siblingIndices) in groupedIndicesByApp where siblingIndices.count > 1 {
            let expectedSuffix = "/\(appName).app/Contents/MacOS/\(appName)"
            var bestIdx = siblingIndices[0]
            var bestRank = primaryAppRank(rawRoots[bestIdx].entry, appName: appName, expectedSuffix: expectedSuffix)
            for idx in siblingIndices.dropFirst() {
                let rank = primaryAppRank(rawRoots[idx].entry, appName: appName, expectedSuffix: expectedSuffix)
                if rank < bestRank {
                    bestRank = rank
                    bestIdx = idx
                }
            }
            primaryIndexByApp[appName] = bestIdx
        }

        var mergedRoots: [ProcessNode] = []
        mergedRoots.reserveCapacity(rawRoots.count)

        for (idx, root) in rawRoots.enumerated() {
            if let appName = root.entry.appGroupName,
               let primaryIdx = primaryIndexByApp[appName],
               let siblingIndices = groupedIndicesByApp[appName] {
                guard idx == primaryIdx else { continue }

                let primary = rawRoots[primaryIdx]
                var combinedChildren = primary.children
                combinedChildren.reserveCapacity(primary.children.count + siblingIndices.count - 1)
                for sIdx in siblingIndices where sIdx != primaryIdx {
                    combinedChildren.append(rawRoots[sIdx])
                }
                combinedChildren = sortNodes(combinedChildren, sortByCPU: sortByCPU)
                mergedRoots.append(
                    summarizeNode(
                        entry: primary.entry,
                        children: combinedChildren,
                        ancestorChainByPID: ancestorChainByPID
                    )
                )
            } else {
                mergedRoots.append(root)
            }
        }

        let sortedRoots = sortNodes(mergedRoots, sortByCPU: sortByCPU)
        return (sortedRoots, ancestorChainByPID)
    }

    private static func primaryAppRank(_ entry: ProcessEntry, appName: String, expectedSuffix: String) -> (Int, Int32) {
        let exactBinary = entry.executablePath.hasSuffix(expectedSuffix)
            || entry.name == appName
        return (exactBinary ? 0 : 1, entry.pid)
    }

    private static func summarizeNode(
        entry: ProcessEntry,
        children: [ProcessNode],
        ancestorChainByPID: [Int32: [ProcessEntry]]
    ) -> ProcessNode {
        let totalCPU = entry.cpuPercent + children.reduce(0) { $0 + $1.totalCPUPercent }
        let totalEnergy = entry.energyImpact + children.reduce(0) { $0 + $1.totalEnergyImpact }
        let totalRSS = entry.rssBytes + children.reduce(0) { $0 + $1.totalRSSBytes }
        let totalCount = 1 + children.reduce(0) { $0 + $1.totalProcessCount }
        let chain = ancestorChainByPID[entry.pid] ?? [entry]
        let ancestorNames = chain.dropLast().filter { $0.pid > 1 }.map(\.name)

        return ProcessNode(
            entry: entry,
            children: children,
            totalCPUPercent: totalCPU,
            totalEnergyImpact: totalEnergy,
            totalRSSBytes: totalRSS,
            totalProcessCount: totalCount,
            ancestorNames: ancestorNames
        )
    }

    private static func sortNodes(_ nodes: [ProcessNode], sortByCPU: Bool) -> [ProcessNode] {
        nodes.sorted { lhs, rhs in
            if sortByCPU {
                if lhs.totalCPUPercent != rhs.totalCPUPercent {
                    return lhs.totalCPUPercent > rhs.totalCPUPercent
                }
                if lhs.totalRSSBytes != rhs.totalRSSBytes {
                    return lhs.totalRSSBytes > rhs.totalRSSBytes
                }
            } else {
                if lhs.totalRSSBytes != rhs.totalRSSBytes {
                    return lhs.totalRSSBytes > rhs.totalRSSBytes
                }
                if lhs.totalCPUPercent != rhs.totalCPUPercent {
                    return lhs.totalCPUPercent > rhs.totalCPUPercent
                }
            }
            return lhs.entry.pid < rhs.entry.pid
        }
    }
}

/// Pre-formatted, equatable row model decoupled from full `ProcessEntry` (omits per-second `elapsedText`
/// and raw unrounded floats so SwiftUI `.equatable()` short-circuits unchanged rows).
public struct DerivedProcessRow: Identifiable, Equatable, Sendable {
    public let id: Int32
    public let depth: Int
    public let executablePath: String
    public let title: String
    public let subtitle: String
    public let cpuText: String
    public let isHighCPU: Bool
    public let rssText: String
    public let hasChildren: Bool
    public let childBadge: String?
    public let hotBadge: String?
    public let isExpanded: Bool
    public let isInspected: Bool
    public var showDividerAfter: Bool

    public init(
        id: Int32,
        depth: Int,
        executablePath: String,
        title: String,
        subtitle: String,
        cpuText: String,
        isHighCPU: Bool,
        rssText: String,
        hasChildren: Bool,
        childBadge: String?,
        hotBadge: String?,
        isExpanded: Bool,
        isInspected: Bool,
        showDividerAfter: Bool
    ) {
        self.id = id
        self.depth = depth
        self.executablePath = executablePath
        self.title = title
        self.subtitle = subtitle
        self.cpuText = cpuText
        self.isHighCPU = isHighCPU
        self.rssText = rssText
        self.hasChildren = hasChildren
        self.childBadge = childBadge
        self.hotBadge = hotBadge
        self.isExpanded = isExpanded
        self.isInspected = isInspected
        self.showDividerAfter = showDividerAfter
    }
}

/// Derived display payload produced off-main-thread for the active Processes view mode only.
public struct DerivedProcessDisplay: Sendable, Equatable {
    public let rows: [DerivedProcessRow]
    public let matchedCount: Int
    public let totalProcessCount: Int
    public let inspectedEntry: ProcessEntry?

    public init(rows: [DerivedProcessRow], matchedCount: Int, totalProcessCount: Int = 0, inspectedEntry: ProcessEntry?) {
        self.rows = rows
        self.matchedCount = matchedCount
        self.totalProcessCount = totalProcessCount
        self.inspectedEntry = inspectedEntry
    }

    public static let empty = DerivedProcessDisplay(rows: [], matchedCount: 0, totalProcessCount: 0, inspectedEntry: nil)
}

/// Pure off-main-thread deriver for Processes tab tree/flat filtering, sorting, and row text formatting.
public enum ProcessDisplayDeriver {
    public static func derive(
        isTreeMode: Bool,
        sortByCPU: Bool,
        query: String,
        roots: [ProcessNode],
        flatEntries: [ProcessEntry],
        ancestorChainByPID: [Int32: [ProcessEntry]],
        expandedPIDs: Set<Int32>,
        inspectedPID: Int32?,
        runawayThresholdSeconds: TimeInterval,
        language: AppLanguage,
        maxTreeRoots: Int = 50,
        maxTreeVisibleRows: Int = 180,
        maxFlatRows: Int = 60,
        hoverOrder: ProcessHoverOrder? = nil
    ) -> DerivedProcessDisplay {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootSysLabel = L10n.string("processes.root_sys", language: language)
        let inspectedEntry: ProcessEntry? = inspectedPID.flatMap { pid in
            if let chain = ancestorChainByPID[pid], let last = chain.last, last.pid == pid {
                return last
            }
            return flatEntries.first(where: { $0.pid == pid })
        }

        if isTreeMode {
            let filteredRoots: [ProcessNode]
            if trimmedQuery.isEmpty {
                filteredRoots = roots
            } else {
                filteredRoots = roots.compactMap { filterNode($0, query: trimmedQuery) }
            }
            guard !filteredRoots.isEmpty else {
                return DerivedProcessDisplay(rows: [], matchedCount: 0, totalProcessCount: flatEntries.count, inspectedEntry: inspectedEntry)
            }
            let matchedCount = trimmedQuery.isEmpty ? flatEntries.count :
                flatEntries.count(where: { matchesQuery($0, query: trimmedQuery) })
            let visibleRoots = (hoverOrder?.orderedNodes(filteredRoots) ?? filteredRoots).prefix(maxTreeRoots)
            let forceExpand = !trimmedQuery.isEmpty
            let rows = flattenTree(
                roots: visibleRoots,
                forceExpand: forceExpand,
                expandedPIDs: expandedPIDs,
                inspectedPID: inspectedPID,
                rootSysLabel: rootSysLabel,
                runawayThreshold: runawayThresholdSeconds,
                language: language,
                maxRows: maxTreeVisibleRows, hoverOrder: hoverOrder
            )
            return DerivedProcessDisplay(rows: rows, matchedCount: matchedCount, totalProcessCount: flatEntries.count, inspectedEntry: inspectedEntry)
        } else {
            let matching: [ProcessEntry]
            if trimmedQuery.isEmpty {
                matching = flatEntries
            } else {
                matching = flatEntries.filter { matchesQuery($0, query: trimmedQuery) }
            }
            let matchedCount = matching.count
            guard matchedCount > 0 else {
                return DerivedProcessDisplay(rows: [], matchedCount: 0, totalProcessCount: flatEntries.count, inspectedEntry: inspectedEntry)
            }
            let sorted = matching.sorted { lhs, rhs in
                if let stableComparison = hoverOrder?.precedes(lhs.pid, rhs.pid) { return stableComparison }
                if sortByCPU {
                    if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                    if lhs.rssBytes != rhs.rssBytes { return lhs.rssBytes > rhs.rssBytes }
                } else {
                    if lhs.rssBytes != rhs.rssBytes { return lhs.rssBytes > rhs.rssBytes }
                    if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                }
                return lhs.pid < rhs.pid
            }
            let topSlice = sorted.prefix(maxFlatRows)
            let sliceCount = topSlice.count
            var rows: [DerivedProcessRow] = []
            rows.reserveCapacity(sliceCount)

            for (index, proc) in topSlice.enumerated() {
                let chain = ancestorChainByPID[proc.pid] ?? [proc]
                let parentLineage = chain.dropLast().filter { $0.pid > 1 }.map(\.name).joined(separator: " › ")
                var parts: [String] = []
                if !parentLineage.isEmpty { parts.append(parentLineage) }
                if let ctx = proc.contextDetail, !ctx.isEmpty { parts.append(ctx) }
                parts.append("PID \(proc.pid)")
                if !proc.isOwnedByCurrentUser { parts.append(rootSysLabel) }

                let hotBadge: String? = (proc.sustainedHighCPUSeconds >= runawayThresholdSeconds)
                    ? L10n.format("processes.hot_fmt", language: language, SaumFormat.duration(proc.sustainedHighCPUSeconds, language: language))
                    : nil

                rows.append(
                    DerivedProcessRow(
                        id: proc.pid,
                        depth: 0,
                        executablePath: proc.executablePath,
                        title: proc.name,
                        subtitle: parts.joined(separator: " · "),
                        cpuText: String(format: "%.1f%%", proc.cpuPercent),
                        isHighCPU: proc.cpuPercent >= 85.0,
                        rssText: SaumFormat.bytes(proc.rssBytes),
                        hasChildren: false,
                        childBadge: nil,
                        hotBadge: hotBadge,
                        isExpanded: false,
                        isInspected: inspectedPID == proc.pid,
                        showDividerAfter: index < sliceCount - 1
                    )
                )
            }

            return DerivedProcessDisplay(rows: rows, matchedCount: matchedCount, totalProcessCount: flatEntries.count, inspectedEntry: inspectedEntry)
        }
    }

    public static func filterNode(_ node: ProcessNode, query: String) -> ProcessNode? {
        let filteredChildren = node.children.compactMap { filterNode($0, query: query) }
        if matchesQuery(node.entry, query: query) || !filteredChildren.isEmpty {
            return ProcessNode(
                entry: node.entry,
                children: filteredChildren,
                totalCPUPercent: node.totalCPUPercent,
                totalEnergyImpact: node.totalEnergyImpact,
                totalRSSBytes: node.totalRSSBytes,
                totalProcessCount: node.totalProcessCount,
                ancestorNames: node.ancestorNames
            )
        }
        return nil
    }

    public static func matchesQuery(_ entry: ProcessEntry, query: String) -> Bool {
        if query.lowercased().hasPrefix("pid:"), let pid = Int32(query.dropFirst(4)) {
            return entry.pid == pid
        }
        if entry.name.localizedCaseInsensitiveContains(query) { return true }
        if let app = entry.appGroupName, app.localizedCaseInsensitiveContains(query) { return true }
        if let ctx = entry.contextDetail, ctx.localizedCaseInsensitiveContains(query) { return true }
        if entry.commandLine.localizedCaseInsensitiveContains(query) { return true }
        if String(entry.pid).contains(query) { return true }
        return false
    }

    private static func flattenTree(
        roots: ArraySlice<ProcessNode>,
        forceExpand: Bool,
        expandedPIDs: Set<Int32>,
        inspectedPID: Int32?,
        rootSysLabel: String,
        runawayThreshold: TimeInterval,
        language: AppLanguage,
        maxRows: Int, hoverOrder: ProcessHoverOrder?
    ) -> [DerivedProcessRow] {
        var result: [DerivedProcessRow] = []
        result.reserveCapacity(min(maxRows, roots.count + 24))

        func appendNode(_ node: ProcessNode, depth: Int, isLastRootGroup: Bool) {
            if forceExpand && result.count >= maxRows { return }
            let entry = node.entry
            let isExpanded = forceExpand || expandedPIDs.contains(entry.pid)
            let hasChildren = !node.children.isEmpty
            let title = (depth == 0 ? (entry.appGroupName ?? entry.name) : entry.name)
            let displayCPU = isExpanded ? entry.cpuPercent : node.totalCPUPercent
            let displayRSS = isExpanded ? entry.rssBytes : node.totalRSSBytes

            var parts: [String] = []
            if let ctx = entry.contextDetail, !ctx.isEmpty {
                parts.append(ctx)
            } else if depth == 0, let childCtx = node.children.first?.entry.contextDetail {
                parts.append(childCtx)
            }
            parts.append("PID \(entry.pid)")
            if !entry.isOwnedByCurrentUser {
                parts.append(rootSysLabel)
            }

            let childBadge: String? = (node.totalProcessCount > 1 && !isExpanded)
                ? L10n.format("processes.children_fmt", language: language, node.totalProcessCount - 1)
                : nil
            let hotBadge: String? = (entry.sustainedHighCPUSeconds >= runawayThreshold)
                ? L10n.format("processes.hot_fmt", language: language, SaumFormat.duration(entry.sustainedHighCPUSeconds, language: language))
                : nil

            let showDividerOnSelf = (depth == 0 && !isLastRootGroup && !(isExpanded && hasChildren))
            result.append(
                DerivedProcessRow(
                    id: entry.pid,
                    depth: depth,
                    executablePath: entry.executablePath,
                    title: title,
                    subtitle: parts.joined(separator: " · "),
                    cpuText: String(format: "%.1f%%", displayCPU),
                    isHighCPU: displayCPU >= 85.0,
                    rssText: SaumFormat.bytes(displayRSS),
                    hasChildren: hasChildren,
                    childBadge: childBadge,
                    hotBadge: hotBadge,
                    isExpanded: isExpanded,
                    isInspected: inspectedPID == entry.pid,
                    showDividerAfter: showDividerOnSelf
                )
            )

            if isExpanded && hasChildren {
                let children = hoverOrder?.orderedNodes(node.children) ?? node.children
                for (childIdx, child) in children.enumerated() {
                    if forceExpand && result.count >= maxRows { break }
                    appendNode(child, depth: depth + 1, isLastRootGroup: true)
                    if depth == 0 && !isLastRootGroup && childIdx == node.children.count - 1 {
                        if let lastIdx = result.indices.last {
                            result[lastIdx].showDividerAfter = true
                        }
                    }
                }
            }
        }

        let rootCount = roots.count
        for (index, root) in roots.enumerated() {
            appendNode(root, depth: 0, isLastRootGroup: index == rootCount - 1)
        }
        return result
    }
}

/// Evaluates which app coalitions or processes currently exceed the significant-energy threshold,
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

/// Generation/epoch guard preventing stale full-process snapshots, out-of-order sort rebuilds,
/// or stale display derivations from overwriting newer state or re-populating reclaimed idle caches.
public struct ProcessSnapshotCommitGuard: Sendable, Equatable {
    public struct FullSampleToken: Sendable, Equatable {
        public let lifecycleEpoch: UInt64
        public let requestID: UInt64
        public let sortRevision: UInt64
    }

    public struct SortRebuildToken: Sendable, Equatable {
        public let lifecycleEpoch: UInt64
        public let snapshotGeneration: UInt64
        public let sortRevision: UInt64
        public let displayInputRevision: UInt64
    }

    public struct DisplayDeriveToken: Sendable, Equatable {
        public let lifecycleEpoch: UInt64
        public let snapshotGeneration: UInt64
        public let sortRevision: UInt64
        public let committedSortRevision: UInt64
        public let displayInputRevision: UInt64
        public let deriveRequestID: UInt64
    }

    public private(set) var lifecycleEpoch: UInt64 = 0
    public private(set) var snapshotGeneration: UInt64 = 0
    public private(set) var sortRevision: UInt64 = 0
    public private(set) var committedSortRevision: UInt64 = 0
    public private(set) var displayInputRevision: UInt64 = 0
    public private(set) var committedDisplayInputRevision: UInt64 = 0
    private var nextRequestID: UInt64 = 0
    private var latestRequestID: UInt64 = 0
    private var latestDeriveRequestID: UInt64 = 0

    public init() {}

    public mutating func beginFullSample() -> FullSampleToken {
        nextRequestID &+= 1
        latestRequestID = nextRequestID
        return FullSampleToken(
            lifecycleEpoch: lifecycleEpoch,
            requestID: latestRequestID,
            sortRevision: sortRevision
        )
    }

    public mutating func commitFullSample(
        token: FullSampleToken,
        isPopoverOpen: Bool,
        builtSortRevision: UInt64? = nil
    ) -> Bool {
        guard isPopoverOpen,
              token.lifecycleEpoch == lifecycleEpoch,
              token.requestID == latestRequestID else {
            return false
        }
        snapshotGeneration &+= 1
        if let builtSortRevision {
            committedSortRevision = builtSortRevision
        }
        return true
    }

    public func isSortCurrent(for token: FullSampleToken) -> Bool {
        token.sortRevision == sortRevision
    }

    public mutating func beginSortRebuild() -> SortRebuildToken {
        sortRevision &+= 1
        return SortRebuildToken(
            lifecycleEpoch: lifecycleEpoch,
            snapshotGeneration: snapshotGeneration,
            sortRevision: sortRevision,
            displayInputRevision: displayInputRevision
        )
    }

    public func canCommitSortRebuild(token: SortRebuildToken) -> Bool {
        token.lifecycleEpoch == lifecycleEpoch
            && token.snapshotGeneration == snapshotGeneration
            && token.sortRevision == sortRevision
    }

    public mutating func commitSortRebuild(token: SortRebuildToken) -> Bool {
        guard canCommitSortRebuild(token: token) else {
            return false
        }
        committedSortRevision = token.sortRevision
        return true
    }

    @discardableResult
    public mutating func noteDisplayInputChanged() -> UInt64 {
        displayInputRevision &+= 1
        return displayInputRevision
    }

    public mutating func beginDisplayDerivation() -> DisplayDeriveToken {
        latestDeriveRequestID &+= 1
        return DisplayDeriveToken(
            lifecycleEpoch: lifecycleEpoch,
            snapshotGeneration: snapshotGeneration,
            sortRevision: sortRevision,
            committedSortRevision: committedSortRevision,
            displayInputRevision: displayInputRevision,
            deriveRequestID: latestDeriveRequestID
        )
    }

    public mutating func commitDisplayDerivation(token: DisplayDeriveToken) -> Bool {
        guard token.lifecycleEpoch == lifecycleEpoch,
              token.snapshotGeneration == snapshotGeneration,
              token.sortRevision == sortRevision,
              token.committedSortRevision == committedSortRevision,
              token.displayInputRevision == displayInputRevision,
              token.deriveRequestID == latestDeriveRequestID else {
            return false
        }
        committedDisplayInputRevision = token.displayInputRevision
        return true
    }

    public func canCommitBundledDisplay(displayInputRevision builtRevision: UInt64) -> Bool {
        builtRevision == displayInputRevision
    }

    public mutating func markBundledDisplayCommitted(displayInputRevision builtRevision: UInt64) {
        latestDeriveRequestID &+= 1
        committedDisplayInputRevision = builtRevision
    }

    public mutating func invalidateOnReclaim() {
        lifecycleEpoch &+= 1
        snapshotGeneration &+= 1
        displayInputRevision &+= 1
        latestDeriveRequestID &+= 1
        committedDisplayInputRevision = displayInputRevision
    }
}

/// Outcome of a full process snapshot so callers can preserve the last valid full tree on `/bin/ps` failure or timeout.
