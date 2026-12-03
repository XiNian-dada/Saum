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
        maxFlatRows: Int = 60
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

            let visibleRoots = filteredRoots.prefix(maxTreeRoots)
            let forceExpand = !trimmedQuery.isEmpty
            let rows = flattenTree(
                roots: visibleRoots,
                forceExpand: forceExpand,
                expandedPIDs: expandedPIDs,
                inspectedPID: inspectedPID,
                rootSysLabel: rootSysLabel,
                runawayThreshold: runawayThresholdSeconds,
                language: language,
                maxRows: maxTreeVisibleRows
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
        maxRows: Int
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
                for (childIdx, child) in node.children.enumerated() {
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
public enum FullProcessSampleOutcome: Sendable, Equatable {
    case complete([ProcessEntry])
    case degradedLightweight([ProcessEntry])
}

/// Which backend path produced the most recent full process snapshot (for diagnostics and A/B benchmarking).
public enum FullProcessSampleBackend: String, Sendable, Equatable {
    case nativeHotPath
    case psSeed
    case psPeriodicSystemRefresh
    case psFallback
    case degradedLightweight
}

/// Process sampler supporting lightweight native `libproc` polling, zero-fork `KERN_PROC_ALL` + `KERN_PROCARGS2`
/// warm full snapshots, and `/bin/ps` seed/fallback snapshots with hierarchy & Energy Impact.
public actor ProcessMonitor {
    private struct RusageSample {
        let cpuTicks: UInt64
        let idleWakeups: UInt64
        let startAbstime: UInt64
        let timestamp: Date
        let lastCPUPercent: Double
        let lastEnergyImpact: Double
    }

    private struct CachedIdentity {
        let uid: UInt32
        let startAbstime: UInt64
        let startTimeSec: Int64
        let startTimeUsec: Int32
        let hasFullArgs: Bool
        let commandLine: String
        let name: String
        let executablePath: String
        let appGroupName: String?
        let contextDetail: String?
    }

    private struct CachedSystemMetrics {
        let uid: UInt32
        let startTimeSec: Int64
        let startTimeUsec: Int32
        let cpuPercent: Double
        let rssBytes: UInt64
    }

    struct NativeKInfoProc: Sendable, Equatable {
        let pid: Int32
        let ppid: Int32
        let uid: UInt32
        let startTimeSec: Int64
        let startTimeUsec: Int32
        let comm: String
    }

    private struct LightweightCandidate {
        let pid: Int32
        let cpuPercent: Double
        let energyImpact: Double
        let footprintBytes: UInt64
    }

    struct NativeRusageOverride: Sendable {
        let cpuPercent: Double?
        let energyImpact: Double?
        let footprintBytes: UInt64?
        let startAbstime: UInt64
    }

    private var tracker: RunawayCPUTracker
    private var previousRusage: [Int32: RusageSample] = [:]
    private var cachedPathsByPID: [Int32: String] = [:]
    private var cachedIdentityByPID: [Int32: CachedIdentity] = [:]
    private var cachedSystemMetricsByPID: [Int32: CachedSystemMetrics] = [:]
    private var hasCompletedFullSeed = false
    private var lastSystemPSRefreshAt: Date?
    public private(set) var lastFullSampleBackend: FullProcessSampleBackend?
    private let systemPSRefreshInterval: TimeInterval
    private let enableNativeHotPath: Bool
    private let currentUID: UInt32
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private static let cappedArgMax: Int = {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 {
            return min(Int(argmax), 1_048_576)
        }
        return 262_144
    }()

    public init(
        cpuThresholdPercent: Double = 85.0,
        systemPSRefreshInterval: TimeInterval = 30.0,
        enableNativeHotPath: Bool = true
    ) {
        self.tracker = RunawayCPUTracker(cpuThresholdPercent: cpuThresholdPercent)
        self.systemPSRefreshInterval = max(0, systemPSRefreshInterval)
        self.enableNativeHotPath = enableNativeHotPath
        self.currentUID = getuid()
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.timebaseNumer = UInt64(tb.numer > 0 ? tb.numer : 1)
        self.timebaseDenom = UInt64(tb.denom > 0 ? tb.denom : 1)
    }

    func cachedIdentityEntryCount() -> Int {
        cachedIdentityByPID.count
    }

    /// Lightweight zero-fork native sampler for background runaway-CPU & Energy Impact tracking (user-owned processes).
    public func sampleLightweightUserProcesses(now: Date = Date()) -> [ProcessEntry] {
        let pids = Self.listAllPIDs()
        var nextRusage: [Int32: RusageSample] = [:]
        nextRusage.reserveCapacity(pids.count)
        var nextPaths: [Int32: String] = [:]
        nextPaths.reserveCapacity(pids.count)
        var nextIdentityCache: [Int32: CachedIdentity] = [:]
        nextIdentityCache.reserveCapacity(pids.count)
        var candidates: [LightweightCandidate] = []
        candidates.reserveCapacity(pids.count)
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(pids.count)

        for pid in pids where pid > 0 {
            var ri = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &ri) { ptr in
                proc_pid_rusage(
                    pid,
                    RUSAGE_INFO_V6,
                    UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                )
            }
            guard ok == 0 else { continue }

            let totalTicks = ri.ri_user_time &+ ri.ri_system_time
            let idleWkups = ri.ri_pkg_idle_wkups
            let startAbstime = ri.ri_proc_start_abstime
            let prevSample = previousRusage[pid]
            let isReusedPID = prevSample.map {
                $0.startAbstime != 0 && startAbstime != 0 && $0.startAbstime != startAbstime
            } ?? false

            let (cpuPercent, energyImpact): (Double, Double)
            if isReusedPID {
                (cpuPercent, energyImpact) = (0, 0)
            } else {
                (cpuPercent, energyImpact) = computeDeltaMetrics(
                    pid: pid,
                    totalTicks: totalTicks,
                    idleWakeups: idleWkups,
                    startAbstime: startAbstime,
                    now: now
                )
            }

            nextRusage[pid] = RusageSample(
                cpuTicks: totalTicks,
                idleWakeups: idleWkups,
                startAbstime: startAbstime,
                timestamp: now,
                lastCPUPercent: cpuPercent,
                lastEnergyImpact: energyImpact
            )

            let path: String
            if !isReusedPID, let cached = cachedPathsByPID[pid] {
                path = cached
            } else {
                path = Self.readProcessPath(pid: pid)
            }
            if !path.isEmpty {
                nextPaths[pid] = path
            }

            let identity: CachedIdentity
            if !isReusedPID,
               let cachedId = cachedIdentityByPID[pid],
               Self.isSameProcessInstance(
                   cachedId,
                   uid: currentUID,
                   startAbstime: startAbstime,
                   startTimeSec: 0,
                   startTimeUsec: 0,
                   knownPath: path
               ) {
                if cachedId.startAbstime == 0 && startAbstime != 0 {
                    identity = CachedIdentity(
                        uid: cachedId.uid,
                        startAbstime: startAbstime,
                        startTimeSec: cachedId.startTimeSec,
                        startTimeUsec: cachedId.startTimeUsec,
                        hasFullArgs: cachedId.hasFullArgs,
                        commandLine: cachedId.commandLine,
                        name: cachedId.name,
                        executablePath: cachedId.executablePath,
                        appGroupName: cachedId.appGroupName,
                        contextDetail: cachedId.contextDetail
                    )
                } else {
                    identity = cachedId
                }
            } else {
                let parsed = Self.extractIdentity(fromCommandLine: path, knownExecutablePath: path)
                identity = CachedIdentity(
                    uid: currentUID,
                    startAbstime: startAbstime,
                    startTimeSec: 0,
                    startTimeUsec: 0,
                    hasFullArgs: false,
                    commandLine: path,
                    name: parsed.name,
                    executablePath: parsed.executablePath,
                    appGroupName: parsed.appGroupName,
                    contextDetail: parsed.contextDetail
                )
            }
            nextIdentityCache[pid] = identity

            trackerInputs.append(RunawayCPUTracker.SampleInput(pid: pid, name: identity.name, cpuPercent: cpuPercent))
            let footprintBytes = ri.ri_phys_footprint > 0 ? ri.ri_phys_footprint : ri.ri_resident_size
            candidates.append(
                LightweightCandidate(
                    pid: pid,
                    cpuPercent: cpuPercent,
                    energyImpact: energyImpact,
                    footprintBytes: footprintBytes
                )
            )
        }

        previousRusage = nextRusage
        cachedPathsByPID = nextPaths
        cachedIdentityByPID = nextIdentityCache
        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        // Closed background anomaly check only constructs ProcessEntry structs for active or sustained-CPU processes.
        var activeEntries: [ProcessEntry] = []
        for cand in candidates {
            let sustained = sustainedMap[cand.pid] ?? 0
            guard cand.cpuPercent >= 20.0 || sustained > 0,
                  let identity = nextIdentityCache[cand.pid] else { continue }
            activeEntries.append(
                ProcessEntry(
                    pid: cand.pid,
                    ppid: 0,
                    uid: currentUID,
                    cpuPercent: cand.cpuPercent,
                    energyImpact: cand.energyImpact,
                    rssBytes: cand.footprintBytes,
                    elapsedText: "",
                    name: identity.name,
                    executablePath: identity.executablePath,
                    commandLine: identity.commandLine,
                    appGroupName: identity.appGroupName,
                    contextDetail: identity.contextDetail,
                    isOwnedByCurrentUser: true,
                    sustainedHighCPUSeconds: sustained
                )
            )
        }
        return activeEntries
    }

    /// Full process snapshot using incremental `/bin/ps` (`etime=` without `args=` after seed — 2× faster, 5× smaller stdout)
    /// fetching `args=` ONLY for newly spawned PIDs, merged with zero-fork `proc_pid_rusage` Mach-timebase deltas.
    public func sampleFullProcesses(now: Date = Date()) async -> [ProcessEntry] {
        switch await sampleFullProcessesOutcome(now: now) {
        case .complete(let entries), .degradedLightweight(let entries):
            return entries
        }
    }

    /// Full process snapshot that explicitly distinguishes a complete snapshot from a degraded lightweight fallback.
    /// Uses zero-fork `KERN_PROC_ALL` + `proc_pid_rusage` + incremental `KERN_PROCARGS2` on warm ticks,
    /// retaining `/bin/ps` for initial seed, periodic non-user system metric refresh, or incomplete native data.
    public func sampleFullProcessesOutcome(now: Date = Date()) async -> FullProcessSampleOutcome {
        await sampleFullProcessesOutcome(
            now: now,
            psRunner: { args, timeout in
                await CommandRunner.run(
                    executable: "/bin/ps",
                    arguments: args,
                    timeout: timeout,
                    captureStderr: false
                )
            },
            nativeOverrides: nil
        )
    }

    func sampleFullProcessesOutcome(
        now: Date = Date(),
        psRunner: @escaping @Sendable ([String], TimeInterval) async -> CommandResult,
        nativeOverrides: [Int32: NativeRusageOverride]?,
        kinfoProvider: (@Sendable () -> [NativeKInfoProc]?)? = nil,
        argsProvider: (@Sendable (Int32) -> String?)? = nil,
        pathProvider: (@Sendable (Int32) -> String)? = nil,
        rusageProvider: (@Sendable (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6))? = nil
    ) async -> FullProcessSampleOutcome {
        let isInitialSeed = !hasCompletedFullSeed || cachedIdentityByPID.isEmpty
        let systemBaselineFresh: Bool = {
            guard let last = lastSystemPSRefreshAt else { return false }
            let age = now.timeIntervalSince(last)
            return age >= 0 && age < systemPSRefreshInterval
        }()
        let canAttemptNativeHotPath = enableNativeHotPath
            && nativeOverrides == nil
            && !isInitialSeed
            && systemBaselineFresh
            && !previousRusage.isEmpty

        let fetchedKInfo: [NativeKInfoProc]?
        if nativeOverrides == nil {
            if let kinfoProvider {
                fetchedKInfo = kinfoProvider()
            } else {
                fetchedKInfo = Self.listAllKInfoProcs()
            }
        } else {
            fetchedKInfo = nil
        }

        // Fast zero-fork native hot path: `KERN_PROC_ALL` + `proc_pid_rusage` (user UIDs) + `KERN_PROCARGS2` (cache misses only).
        if canAttemptNativeHotPath,
           let kinfoList = fetchedKInfo,
           !kinfoList.isEmpty,
           let nativeEntries = trySampleFullNativeHotPath(
               kinfoList: kinfoList,
               now: now,
               argsProvider: argsProvider,
               pathProvider: pathProvider,
               rusageProvider: rusageProvider
           ) {
            lastFullSampleBackend = .nativeHotPath
            return .complete(nativeEntries)
        }

        let psReason: FullProcessSampleBackend = isInitialSeed
            ? .psSeed
            : (canAttemptNativeHotPath ? .psFallback : .psPeriodicSystemRefresh)

        let psArgs = [
            "-axo",
            isInitialSeed
                ? "pid=,ppid=,uid=,%cpu=,rss=,etime=,args="
                : "pid=,ppid=,uid=,%cpu=,rss=,etime="
        ]
        async let psResultTask = psRunner(psArgs, 4.0)

        var nextPaths: [Int32: String] = [:]
        var nextRusage: [Int32: RusageSample] = [:]
        var startAbstimeByPID: [Int32: UInt64] = [:]
        var startTimeByPID: [Int32: (sec: Int64, usec: Int32)] = [:]
        var rusageCPUByPID: [Int32: Double] = [:]
        var rusageEnergyByPID: [Int32: Double] = [:]
        var rusageFootprintByPID: [Int32: UInt64] = [:]

        if let nativeOverrides {
            for (pid, ov) in nativeOverrides {
                if let cpu = ov.cpuPercent { rusageCPUByPID[pid] = cpu }
                if let impact = ov.energyImpact { rusageEnergyByPID[pid] = impact }
                if let fp = ov.footprintBytes { rusageFootprintByPID[pid] = fp }
                if ov.startAbstime != 0 { startAbstimeByPID[pid] = ov.startAbstime }
            }
        } else {
            let resolvePath = pathProvider ?? { Self.readProcessPath(pid: $0) }
            if let kinfoList = fetchedKInfo, !kinfoList.isEmpty {
                nextPaths.reserveCapacity(kinfoList.count)
                nextRusage.reserveCapacity(kinfoList.count)
                startAbstimeByPID.reserveCapacity(kinfoList.count)
                startTimeByPID.reserveCapacity(kinfoList.count)
                rusageFootprintByPID.reserveCapacity(kinfoList.count)

                for kp in kinfoList {
                    let pid = kp.pid
                    startTimeByPID[pid] = (kp.startTimeSec, kp.startTimeUsec)

                    var isReusedPID = false
                    if let cachedId = cachedIdentityByPID[pid],
                       cachedId.startTimeSec != 0,
                       (cachedId.startTimeSec != kp.startTimeSec || cachedId.startTimeUsec != kp.startTimeUsec) {
                        isReusedPID = true
                    }

                    // Only invoke `proc_pid_rusage` for current-user processes; non-owned UIDs always return EPERM unprivileged.
                    if kp.uid == currentUID {
                        let rusageRes: (ok: Int32, err: Int32, info: rusage_info_v6)
                        if let rusageProvider {
                            rusageRes = rusageProvider(pid)
                        } else {
                            var rawRI = rusage_info_v6()
                            errno = 0
                            let rawOK = withUnsafeMutablePointer(to: &rawRI) { ptr in
                                proc_pid_rusage(
                                    pid,
                                    RUSAGE_INFO_V6,
                                    UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                                )
                            }
                            rusageRes = (rawOK, errno, rawRI)
                        }
                        if rusageRes.ok == 0 {
                            let ri = rusageRes.info
                            let startAbstime = ri.ri_proc_start_abstime
                            if startAbstime != 0 {
                                startAbstimeByPID[pid] = startAbstime
                            }
                            if let prev = previousRusage[pid],
                               prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
                                isReusedPID = true
                            }
                            if ri.ri_phys_footprint > 0 {
                                rusageFootprintByPID[pid] = ri.ri_phys_footprint
                            }
                            let totalTicks = ri.ri_user_time &+ ri.ri_system_time
                            let idleWkups = ri.ri_pkg_idle_wkups
                            var measuredCPU = 0.0
                            var measuredImpact = 0.0
                            if !isReusedPID, let prev = previousRusage[pid] {
                                let dt = now.timeIntervalSince(prev.timestamp)
                                if dt > 0.05 {
                                    let metrics = computeDeltaMetrics(
                                        pid: pid,
                                        totalTicks: totalTicks,
                                        idleWakeups: idleWkups,
                                        startAbstime: startAbstime,
                                        now: now
                                    )
                                    measuredCPU = metrics.cpuPercent
                                    measuredImpact = metrics.energyImpact
                                    rusageEnergyByPID[pid] = metrics.energyImpact
                                    // Use exact Mach-timebase CPU % (same counter as Activity Monitor) over 1.2s..15s windows.
                                    if dt >= 1.2 && dt <= 15.0 {
                                        rusageCPUByPID[pid] = metrics.cpuPercent
                                    }
                                } else {
                                    measuredCPU = prev.lastCPUPercent
                                    measuredImpact = prev.lastEnergyImpact
                                }
                            }
                            nextRusage[pid] = RusageSample(
                                cpuTicks: totalTicks,
                                idleWakeups: idleWkups,
                                startAbstime: startAbstime,
                                timestamp: now,
                                lastCPUPercent: measuredCPU,
                                lastEnergyImpact: measuredImpact
                            )
                        }
                    }

                    if !isReusedPID, let cached = cachedPathsByPID[pid] {
                        nextPaths[pid] = cached
                    } else {
                        let p = resolvePath(pid)
                        if !p.isEmpty {
                            nextPaths[pid] = p
                        }
                    }
                }
            } else {
                let livePIDs = Self.listAllPIDs()
                nextPaths.reserveCapacity(livePIDs.count)
                nextRusage.reserveCapacity(livePIDs.count)
                startAbstimeByPID.reserveCapacity(livePIDs.count)
                rusageFootprintByPID.reserveCapacity(livePIDs.count)

                for pid in livePIDs where pid > 0 {
                    let rusageRes: (ok: Int32, err: Int32, info: rusage_info_v6)
                    if let rusageProvider {
                        rusageRes = rusageProvider(pid)
                    } else {
                        var rawRI = rusage_info_v6()
                        errno = 0
                        let rawOK = withUnsafeMutablePointer(to: &rawRI) { ptr in
                            proc_pid_rusage(
                                pid,
                                RUSAGE_INFO_V6,
                                UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                            )
                        }
                        rusageRes = (rawOK, errno, rawRI)
                    }

                    var isReusedPID = false
                    if rusageRes.ok == 0 {
                        let ri = rusageRes.info
                        let startAbstime = ri.ri_proc_start_abstime
                        if startAbstime != 0 {
                            startAbstimeByPID[pid] = startAbstime
                        }
                        if let prev = previousRusage[pid],
                           prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
                            isReusedPID = true
                        }

                        if ri.ri_phys_footprint > 0 {
                            rusageFootprintByPID[pid] = ri.ri_phys_footprint
                        }
                        let totalTicks = ri.ri_user_time &+ ri.ri_system_time
                        let idleWkups = ri.ri_pkg_idle_wkups
                        var measuredCPU = 0.0
                        var measuredImpact = 0.0
                        if !isReusedPID, let prev = previousRusage[pid] {
                            let dt = now.timeIntervalSince(prev.timestamp)
                            if dt > 0.05 {
                                let metrics = computeDeltaMetrics(
                                    pid: pid,
                                    totalTicks: totalTicks,
                                    idleWakeups: idleWkups,
                                    startAbstime: startAbstime,
                                    now: now
                                )
                                measuredCPU = metrics.cpuPercent
                                measuredImpact = metrics.energyImpact
                                rusageEnergyByPID[pid] = metrics.energyImpact
                                // Use exact Mach-timebase CPU % (same counter as Activity Monitor) over 1.2s..15s windows.
                                if dt >= 1.2 && dt <= 15.0 {
                                    rusageCPUByPID[pid] = metrics.cpuPercent
                                }
                            } else {
                                measuredCPU = prev.lastCPUPercent
                                measuredImpact = prev.lastEnergyImpact
                            }
                        }
                        nextRusage[pid] = RusageSample(
                            cpuTicks: totalTicks,
                            idleWakeups: idleWkups,
                            startAbstime: startAbstime,
                            timestamp: now,
                            lastCPUPercent: measuredCPU,
                            lastEnergyImpact: measuredImpact
                        )
                    }

                    if !isReusedPID, let cached = cachedPathsByPID[pid] {
                        nextPaths[pid] = cached
                    } else {
                        let p = resolvePath(pid)
                        if !p.isEmpty {
                            nextPaths[pid] = p
                        }
                    }
                }
            }
        }

        let result = await psResultTask
        if result.cancelled || Task.isCancelled {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight([])
        }
        guard result.exitCode == 0 && !result.timedOut && !result.truncated else {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight(sampleLightweightUserProcesses(now: now))
        }

        var nextIdentityCache: [Int32: CachedIdentity] = [:]
        nextIdentityCache.reserveCapacity(max(64, nextPaths.count))

        let ownPID = getpid()
        let transientProbes: Set<String> = ["ps", "lsof", "launchctl", "saum-smc"]

        let rawPrelim: [ProcessEntry]
        if isInitialSeed {
            rawPrelim = Self.parsePSOutput(
                result.stdout,
                currentUID: currentUID,
                sustainedByPID: [:],
                knownPathsByPID: nextPaths,
                startAbstimeByPID: startAbstimeByPID,
                startTimeByPID: startTimeByPID,
                cachedIdentityByPID: cachedIdentityByPID,
                updatedIdentityCache: &nextIdentityCache
            )
        } else {
            var missingPIDs: [Int32] = []
            let compactRows = Self.parseCompactPSOutput(
                result.stdout,
                ownPID: ownPID,
                knownPathsByPID: nextPaths,
                startAbstimeByPID: startAbstimeByPID,
                startTimeByPID: startTimeByPID,
                cachedIdentityByPID: cachedIdentityByPID,
                missingPIDs: &missingPIDs
            )

            // Resolve full `args=` ONLY for newly spawned or reused PIDs not yet valid in cache.
            if !missingPIDs.isEmpty {
                let chunkSize = 80
                var startIdx = 0
                while startIdx < missingPIDs.count {
                    if Task.isCancelled {
                        lastFullSampleBackend = .degradedLightweight
                        return .degradedLightweight([])
                    }
                    let endIdx = min(missingPIDs.count, startIdx + chunkSize)
                    let pidArg = missingPIDs[startIdx..<endIdx].map(String.init).joined(separator: ",")
                    let deltaRes = await psRunner(
                        ["-o", "pid=,ppid=,uid=,%cpu=,rss=,etime=,args=", "-p", pidArg],
                        2.5
                    )
                    if deltaRes.cancelled || Task.isCancelled {
                        lastFullSampleBackend = .degradedLightweight
                        return .degradedLightweight([])
                    }
                    if deltaRes.exitCode == 0
                        && !deltaRes.timedOut
                        && !deltaRes.truncated
                        && !deltaRes.stdout.isEmpty {
                        _ = Self.parsePSOutput(
                            deltaRes.stdout,
                            currentUID: currentUID,
                            sustainedByPID: [:],
                            knownPathsByPID: nextPaths,
                            startAbstimeByPID: startAbstimeByPID,
                            startTimeByPID: startTimeByPID,
                            cachedIdentityByPID: cachedIdentityByPID,
                            updatedIdentityCache: &nextIdentityCache
                        )
                    }
                    startIdx = endIdx
                }
            }

            var built: [ProcessEntry] = []
            built.reserveCapacity(compactRows.count)
            for idx in compactRows.indices {
                let row = compactRows[idx]
                let startAbstime = startAbstimeByPID[row.pid] ?? 0
                let st = startTimeByPID[row.pid] ?? (0, 0)
                let knownPath = nextPaths[row.pid]
                let resolved: CachedIdentity
                if let fromDelta = nextIdentityCache[row.pid] {
                    resolved = fromDelta
                } else if let hit = cachedIdentityByPID[row.pid],
                          Self.isSameProcessInstance(
                              hit,
                              uid: row.uid,
                              startAbstime: startAbstime,
                              startTimeSec: st.sec,
                              startTimeUsec: st.usec,
                              knownPath: knownPath
                          ) {
                    if hit.startTimeSec == 0 && st.sec != 0 {
                        let upgraded = CachedIdentity(
                            uid: hit.uid,
                            startAbstime: hit.startAbstime != 0 ? hit.startAbstime : startAbstime,
                            startTimeSec: st.sec,
                            startTimeUsec: st.usec,
                            hasFullArgs: hit.hasFullArgs,
                            commandLine: hit.commandLine,
                            name: hit.name,
                            executablePath: hit.executablePath,
                            appGroupName: hit.appGroupName,
                            contextDetail: hit.contextDetail
                        )
                        nextIdentityCache[row.pid] = upgraded
                        resolved = upgraded
                    } else {
                        nextIdentityCache[row.pid] = hit
                        resolved = hit
                    }
                } else {
                    let fallbackPath = knownPath ?? ""
                    let parsed = Self.extractIdentity(fromCommandLine: fallbackPath, knownExecutablePath: fallbackPath)
                    let fallback = CachedIdentity(
                        uid: row.uid,
                        startAbstime: startAbstime,
                        startTimeSec: st.sec,
                        startTimeUsec: st.usec,
                        hasFullArgs: false,
                        commandLine: fallbackPath,
                        name: parsed.name,
                        executablePath: parsed.executablePath,
                        appGroupName: parsed.appGroupName,
                        contextDetail: parsed.contextDetail
                    )
                    nextIdentityCache[row.pid] = fallback
                    resolved = fallback
                }

                built.append(
                    ProcessEntry(
                        pid: row.pid,
                        ppid: row.ppid,
                        uid: row.uid,
                        cpuPercent: row.cpuPercent,
                        rssBytes: row.rssBytes,
                        elapsedText: row.elapsedText,
                        name: resolved.name,
                        executablePath: resolved.executablePath,
                        commandLine: resolved.commandLine,
                        appGroupName: resolved.appGroupName,
                        contextDetail: resolved.contextDetail,
                        isOwnedByCurrentUser: row.uid == currentUID,
                        sustainedHighCPUSeconds: 0
                    )
                )
            }
            rawPrelim = built
        }

        if Task.isCancelled {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight([])
        }

        guard !rawPrelim.isEmpty else {
            lastFullSampleBackend = .degradedLightweight
            return .degradedLightweight(sampleLightweightUserProcesses(now: now))
        }

        // Commit all actor state atomically only after every `await` (including chunked `ps -p` delta fetches) succeeded uncancelled.
        if nativeOverrides == nil {
            cachedPathsByPID = nextPaths
            previousRusage = nextRusage
        }
        if isInitialSeed {
            hasCompletedFullSeed = true
        }

        let prelim = rawPrelim.filter { !($0.ppid == ownPID && transientProbes.contains($0.name)) }
        cachedIdentityByPID = nextIdentityCache

        // Refresh non-user system process baseline metrics (CPU & RSS from setuid `/bin/ps`) keyed by `(uid, startTime)`.
        var nextSystemMetrics: [Int32: CachedSystemMetrics] = [:]
        nextSystemMetrics.reserveCapacity(prelim.count / 2)
        for entry in prelim where entry.uid != currentUID {
            let st = startTimeByPID[entry.pid] ?? (0, 0)
            nextSystemMetrics[entry.pid] = CachedSystemMetrics(
                uid: entry.uid,
                startTimeSec: st.sec,
                startTimeUsec: st.usec,
                cpuPercent: entry.cpuPercent,
                rssBytes: entry.rssBytes
            )
        }
        cachedSystemMetricsByPID = nextSystemMetrics
        lastSystemPSRefreshAt = now
        lastFullSampleBackend = psReason

        // Resolve each process's effective metrics FIRST so RunawayCPUTracker and UI rows consume the exact same CPU value.
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(prelim.count)
        var effectiveMetrics: [(cpu: Double, impact: Double, memory: UInt64)] = []
        effectiveMetrics.reserveCapacity(prelim.count)

        for entry in prelim {
            let cpu = rusageCPUByPID[entry.pid] ?? entry.cpuPercent
            let impact = rusageEnergyByPID[entry.pid] ?? cpu
            // Prefer true kernel `phys_footprint` (matches Activity Monitor's Memory column, excluding ~70MB shared dyld frameworks).
            let memoryBytes = rusageFootprintByPID[entry.pid] ?? entry.rssBytes
            effectiveMetrics.append((cpu: cpu, impact: impact, memory: memoryBytes))
            trackerInputs.append(RunawayCPUTracker.SampleInput(pid: entry.pid, name: entry.name, cpuPercent: cpu))
        }

        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        var finalized: [ProcessEntry] = []
        finalized.reserveCapacity(prelim.count)
        for idx in prelim.indices {
            let entry = prelim[idx]
            let m = effectiveMetrics[idx]
            finalized.append(
                ProcessEntry(
                    pid: entry.pid,
                    ppid: entry.ppid,
                    uid: entry.uid,
                    cpuPercent: m.cpu,
                    energyImpact: m.impact,
                    rssBytes: m.memory,
                    elapsedText: entry.elapsedText,
                    name: entry.name,
                    executablePath: entry.executablePath,
                    commandLine: entry.commandLine,
                    appGroupName: entry.appGroupName,
                    contextDetail: entry.contextDetail,
                    isOwnedByCurrentUser: entry.isOwnedByCurrentUser,
                    sustainedHighCPUSeconds: sustainedMap[entry.pid] ?? 0
                )
            )
        }
        return .complete(finalized)
    }

    /// Zero-fork native full snapshot using `KERN_PROC_ALL` + `proc_pid_rusage` + `KERN_PROCARGS2` (for cache misses only).
    /// Returns `nil` (without mutating caches or runaway state) to trigger `/bin/ps` fallback whenever any live
    /// current-user process fails `proc_pid_rusage`, any delta window is stale, or system baseline metrics are missing.
    private func trySampleFullNativeHotPath(
        kinfoList: [NativeKInfoProc],
        now: Date,
        argsProvider: ((Int32) -> String?)?,
        pathProvider: ((Int32) -> String)?,
        rusageProvider: ((Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6))?
    ) -> [ProcessEntry]? {
        let ownPID = getpid()
        let transientProbes: Set<String> = ["ps", "lsof", "launchctl", "saum-smc"]
        let nowSec = Int64(now.timeIntervalSince1970)
        let resolvePath = pathProvider ?? { Self.readProcessPath(pid: $0) }
        let readRusage: (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6) = rusageProvider ?? { targetPID in
            var ri = rusage_info_v6()
            errno = 0
            let ok = withUnsafeMutablePointer(to: &ri) { ptr in
                proc_pid_rusage(
                    targetPID,
                    RUSAGE_INFO_V6,
                    UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                )
            }
            return (ok, errno, ri)
        }

        var nextRusage: [Int32: RusageSample] = [:]
        nextRusage.reserveCapacity(kinfoList.count)
        var nextPaths: [Int32: String] = [:]
        nextPaths.reserveCapacity(kinfoList.count)
        var nextIdentityCache: [Int32: CachedIdentity] = [:]
        nextIdentityCache.reserveCapacity(kinfoList.count)
        var nextSystemMetrics: [Int32: CachedSystemMetrics] = [:]
        nextSystemMetrics.reserveCapacity(kinfoList.count / 2)

        var scratchArgsBuf: [UInt8] = []
        var userRusageSucceeded = 0
        var nonUserSeen = 0

        struct PendingEntry {
            let pid: Int32
            let ppid: Int32
            let uid: UInt32
            let cpuPercent: Double
            let energyImpact: Double
            let rssBytes: UInt64
            let elapsedText: String
            let identity: CachedIdentity
            let isOwnedByCurrentUser: Bool
        }

        var pending: [PendingEntry] = []
        pending.reserveCapacity(kinfoList.count)
        var trackerInputs: [RunawayCPUTracker.SampleInput] = []
        trackerInputs.reserveCapacity(kinfoList.count)

        for kp in kinfoList {
            let pid = kp.pid
            let isOwned = (kp.uid == currentUID)
            var startAbstime: UInt64 = 0
            var cpuPercent: Double = 0
            var energyImpact: Double = 0
            var memoryBytes: UInt64 = 0
            var isReusedPID = false

            if let cachedId = cachedIdentityByPID[pid],
               cachedId.startTimeSec != 0,
               (cachedId.startTimeSec != kp.startTimeSec || cachedId.startTimeUsec != kp.startTimeUsec) {
                isReusedPID = true
            }

            if isOwned {
                let rusageRes = readRusage(pid)
                if rusageRes.ok != 0 {
                    if rusageRes.err == ESRCH {
                        // Process exited between `KERN_PROC_ALL` and `proc_pid_rusage`: omit dead ghost instead of publishing 0%/0B.
                        continue
                    }
                    // Any non-ESRCH failure on a live current-user process means native metrics are incomplete:
                    // abort native hot path without mutating caches/tracker and fall back cleanly to `/bin/ps`.
                    return nil
                }

                let ri = rusageRes.info
                userRusageSucceeded += 1
                startAbstime = ri.ri_proc_start_abstime
                if let prev = previousRusage[pid],
                   prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
                    isReusedPID = true
                }
                memoryBytes = ri.ri_phys_footprint > 0 ? ri.ri_phys_footprint : ri.ri_resident_size
                let totalTicks = ri.ri_user_time &+ ri.ri_system_time
                let idleWkups = ri.ri_pkg_idle_wkups

                if !isReusedPID, let prev = previousRusage[pid] {
                    let dt = now.timeIntervalSince(prev.timestamp)
                    if dt >= 0.10 && dt <= 60.0 {
                        let metrics = computeDeltaMetrics(
                            pid: pid,
                            totalTicks: totalTicks,
                            idleWakeups: idleWkups,
                            startAbstime: startAbstime,
                            now: now
                        )
                        cpuPercent = metrics.cpuPercent
                        energyImpact = metrics.energyImpact
                    } else if dt >= 0 && dt < 0.10 {
                        cpuPercent = prev.lastCPUPercent
                        energyImpact = prev.lastEnergyImpact
                    } else {
                        // Stale or backward-jumped rusage baseline cannot compute accurate CPU deltas: fall back to `/bin/ps`.
                        return nil
                    }
                }

                nextRusage[pid] = RusageSample(
                    cpuTicks: totalTicks,
                    idleWakeups: idleWkups,
                    startAbstime: startAbstime,
                    timestamp: now,
                    lastCPUPercent: cpuPercent,
                    lastEnergyImpact: energyImpact
                )
            } else {
                nonUserSeen += 1
                if let sysCached = cachedSystemMetricsByPID[pid],
                   sysCached.uid == kp.uid,
                   (sysCached.startTimeSec == 0 || (sysCached.startTimeSec == kp.startTimeSec && sysCached.startTimeUsec == kp.startTimeUsec)) {
                    cpuPercent = sysCached.cpuPercent
                    energyImpact = sysCached.cpuPercent
                    memoryBytes = sysCached.rssBytes
                    nextSystemMetrics[pid] = CachedSystemMetrics(
                        uid: kp.uid,
                        startTimeSec: kp.startTimeSec,
                        startTimeUsec: kp.startTimeUsec,
                        cpuPercent: sysCached.cpuPercent,
                        rssBytes: sysCached.rssBytes
                    )
                }
            }

            // Resolve identity: O(1) cache hit for steady-state PIDs, `KERN_PROCARGS2` + `proc_pidpath` / `p_comm` only on miss.
            let identity: CachedIdentity
            if !isReusedPID,
               let hit = cachedIdentityByPID[pid],
               (hit.hasFullArgs || !isOwned),
               Self.isSameProcessInstance(
                   hit,
                   uid: kp.uid,
                   startAbstime: startAbstime,
                   startTimeSec: kp.startTimeSec,
                   startTimeUsec: kp.startTimeUsec,
                   knownPath: nil
               ) {
                if (hit.startTimeSec == 0 && kp.startTimeSec != 0) || (hit.startAbstime == 0 && startAbstime != 0) {
                    identity = CachedIdentity(
                        uid: hit.uid,
                        startAbstime: hit.startAbstime != 0 ? hit.startAbstime : startAbstime,
                        startTimeSec: hit.startTimeSec != 0 ? hit.startTimeSec : kp.startTimeSec,
                        startTimeUsec: hit.startTimeSec != 0 ? hit.startTimeUsec : kp.startTimeUsec,
                        hasFullArgs: hit.hasFullArgs,
                        commandLine: hit.commandLine,
                        name: hit.name,
                        executablePath: hit.executablePath,
                        appGroupName: hit.appGroupName,
                        contextDetail: hit.contextDetail
                    )
                } else {
                    identity = hit
                }
                if !identity.executablePath.isEmpty {
                    nextPaths[pid] = identity.executablePath
                } else if let cachedPath = cachedPathsByPID[pid] {
                    nextPaths[pid] = cachedPath
                }
            } else {
                let path: String
                if !isReusedPID, let cachedPath = cachedPathsByPID[pid], !cachedPath.isEmpty {
                    path = cachedPath
                } else {
                    path = resolvePath(pid)
                }
                if !path.isEmpty {
                    nextPaths[pid] = path
                }

                let fullArgs: String?
                if isOwned {
                    if let customArgs = argsProvider {
                        fullArgs = customArgs(pid)
                    } else {
                        fullArgs = Self.readProcessCommandLine(pid: pid, scratchBuffer: &scratchArgsBuf)
                    }
                } else {
                    fullArgs = nil
                }

                let commandLine: String
                let hasFullArgs: Bool
                if let fullArgs, !fullArgs.isEmpty {
                    commandLine = fullArgs
                    hasFullArgs = true
                } else if !path.isEmpty {
                    commandLine = path
                    hasFullArgs = false
                } else {
                    commandLine = kp.comm
                    hasFullArgs = false
                }

                let parsed = Self.extractIdentity(
                    fromCommandLine: commandLine,
                    knownExecutablePath: path.isEmpty ? nil : path
                )
                let resolvedName = parsed.name.isEmpty ? kp.comm : parsed.name
                identity = CachedIdentity(
                    uid: kp.uid,
                    startAbstime: startAbstime,
                    startTimeSec: kp.startTimeSec,
                    startTimeUsec: kp.startTimeUsec,
                    hasFullArgs: hasFullArgs,
                    commandLine: commandLine,
                    name: resolvedName,
                    executablePath: parsed.executablePath.isEmpty ? path : parsed.executablePath,
                    appGroupName: parsed.appGroupName,
                    contextDetail: parsed.contextDetail
                )
            }

            if kp.ppid == ownPID && transientProbes.contains(identity.name) {
                continue
            }

            nextIdentityCache[pid] = identity

            // Only feed freshly measured user-owned CPU samples into RunawayCPUTracker so carried-forward
            // non-user baselines cannot fabricate sustained runaway CPU alerts between periodic system refreshes.
            if isOwned {
                trackerInputs.append(RunawayCPUTracker.SampleInput(pid: pid, name: identity.name, cpuPercent: cpuPercent))
            }

            let elapsed = Self.formatElapsedTime(startTimeSec: kp.startTimeSec, nowSec: nowSec)
            pending.append(
                PendingEntry(
                    pid: pid,
                    ppid: kp.ppid,
                    uid: kp.uid,
                    cpuPercent: cpuPercent,
                    energyImpact: energyImpact,
                    rssBytes: memoryBytes,
                    elapsedText: elapsed,
                    identity: identity,
                    isOwnedByCurrentUser: isOwned
                )
            )
        }

        // Require at least one live current-user rusage sample and a populated system baseline when non-user PIDs exist.
        guard userRusageSucceeded > 0 else {
            return nil
        }
        if nonUserSeen > 0 && cachedSystemMetricsByPID.isEmpty {
            return nil
        }

        previousRusage = nextRusage
        cachedPathsByPID = nextPaths
        cachedIdentityByPID = nextIdentityCache
        cachedSystemMetricsByPID = nextSystemMetrics

        let sustainedMap = tracker.update(samples: trackerInputs, at: now)

        var finalized: [ProcessEntry] = []
        finalized.reserveCapacity(pending.count)
        for item in pending {
            finalized.append(
                ProcessEntry(
                    pid: item.pid,
                    ppid: item.ppid,
                    uid: item.uid,
                    cpuPercent: item.cpuPercent,
                    energyImpact: item.energyImpact,
                    rssBytes: item.rssBytes,
                    elapsedText: item.elapsedText,
                    name: item.identity.name,
                    executablePath: item.identity.executablePath,
                    commandLine: item.identity.commandLine,
                    appGroupName: item.identity.appGroupName,
                    contextDetail: item.identity.contextDetail,
                    isOwnedByCurrentUser: item.isOwnedByCurrentUser,
                    sustainedHighCPUSeconds: sustainedMap[item.pid] ?? 0
                )
            )
        }
        return finalized
    }

    @inline(__always)
    private static func isSameProcessInstance(
        _ cached: CachedIdentity,
        uid: UInt32,
        startAbstime: UInt64,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        knownPath: String?
    ) -> Bool {
        guard cached.uid == uid else { return false }
        if cached.startAbstime != 0 && startAbstime != 0 && cached.startAbstime != startAbstime {
            return false
        }
        if cached.startTimeSec != 0 && startTimeSec != 0
            && (cached.startTimeSec != startTimeSec || cached.startTimeUsec != startTimeUsec) {
            return false
        }
        if let knownPath, !knownPath.isEmpty, !cached.executablePath.isEmpty, cached.executablePath != knownPath {
            return false
        }
        return true
    }

    /// Computes `(cpuPercent, energyImpact)` from `proc_pid_rusage` deltas.
    /// Energy Impact mirrors Activity Monitor: `(cpu_us + pkg_idle_wkups * 200us) / elapsed_us * 100`.
    private func computeDeltaMetrics(
        pid: Int32,
        totalTicks: UInt64,
        idleWakeups: UInt64,
        startAbstime: UInt64,
        now: Date
    ) -> (cpuPercent: Double, energyImpact: Double) {
        guard let prev = previousRusage[pid] else { return (0, 0) }
        if prev.startAbstime != 0 && startAbstime != 0 && prev.startAbstime != startAbstime {
            return (0, 0)
        }
        let dt = now.timeIntervalSince(prev.timestamp)
        guard dt > 0.05 else { return (0, 0) }

        let dTicks = totalTicks >= prev.cpuTicks ? (totalTicks - prev.cpuTicks) : 0
        let dWkups = idleWakeups >= prev.idleWakeups ? (idleWakeups - prev.idleWakeups) : 0

        let deltaNS = Double(dTicks) * Double(timebaseNumer) / Double(timebaseDenom)
        let cpuPct = max(0, (deltaNS / (dt * 1_000_000_000.0)) * 100.0)
        let wakeupTaxUs = Double(dWkups) * 200.0
        let impact = max(0, ((deltaNS / 1000.0) + wakeupTaxUs) / (dt * 1_000_000.0) * 100.0)
        return (cpuPct, impact)
    }

    private struct CompactPSRow {
        let pid: Int32
        let ppid: Int32
        let uid: UInt32
        let cpuPercent: Double
        let rssBytes: UInt64
        let elapsedText: String
    }

    private static func parseCompactPSOutput(
        _ output: String,
        ownPID: Int32,
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: CachedIdentity],
        missingPIDs: inout [Int32]
    ) -> [CompactPSRow] {
        var rows: [CompactPSRow] = []
        rows.reserveCapacity(512)

        let utf8 = output.utf8
        var lineStart = utf8.startIndex
        let end = utf8.endIndex

        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end && utf8[lineEnd] != 10 && utf8[lineEnd] != 13 {
                lineEnd = utf8.index(after: lineEnd)
            }

            var idx = lineStart
            func nextToken() -> Substring.UTF8View? {
                while idx < lineEnd && isASCIIWhitespace(utf8[idx]) {
                    idx = utf8.index(after: idx)
                }
                guard idx < lineEnd else { return nil }
                let tokStart = idx
                while idx < lineEnd && !isASCIIWhitespace(utf8[idx]) {
                    idx = utf8.index(after: idx)
                }
                return utf8[tokStart..<idx]
            }

            if let pidSlice = nextToken(),
               let ppidSlice = nextToken(),
               let uidSlice = nextToken(),
               let cpuSlice = nextToken(),
               let rssSlice = nextToken(),
               let etimeSlice = nextToken(),
               let pid = Int32(Substring(pidSlice)),
               let ppid = Int32(Substring(ppidSlice)),
               let uid = UInt32(Substring(uidSlice)),
               let cpu = Double(Substring(cpuSlice)),
               let rssKB = UInt64(Substring(rssSlice))
            {
                // Skip our own already-exited transient `/bin/ps` probe so it neither pollutes the tree
                // nor triggers a pointless delta `ps -p` lookup for a dead PID.
                if ppid == ownPID && (knownPathsByPID[pid] ?? "").isEmpty && cachedIdentityByPID[pid] == nil {
                    lineStart = lineEnd
                    while lineStart < end && (utf8[lineStart] == 10 || utf8[lineStart] == 13) {
                        lineStart = utf8.index(after: lineStart)
                    }
                    continue
                }

                let elapsed = String(Substring(etimeSlice))
                rows.append(
                    CompactPSRow(
                        pid: pid,
                        ppid: ppid,
                        uid: uid,
                        cpuPercent: cpu,
                        rssBytes: rssKB * 1024,
                        elapsedText: elapsed
                    )
                )

                let startAbstime = startAbstimeByPID[pid] ?? 0
                let st = startTimeByPID[pid] ?? (0, 0)
                if let hit = cachedIdentityByPID[pid],
                   hit.hasFullArgs,
                   isSameProcessInstance(
                       hit,
                       uid: uid,
                       startAbstime: startAbstime,
                       startTimeSec: st.sec,
                       startTimeUsec: st.usec,
                       knownPath: knownPathsByPID[pid]
                   ) {
                    // Valid full-args cache hit for the exact same process instance.
                } else {
                    missingPIDs.append(pid)
                }
            }

            lineStart = lineEnd
            while lineStart < end && (utf8[lineStart] == 10 || utf8[lineStart] == 13) {
                lineStart = utf8.index(after: lineStart)
            }
        }

        return rows
    }

    /// Pure parser for `/bin/ps -axo pid=,ppid=,uid=,%cpu=,rss=,etime=,args=`.
    public static func parsePSOutput(
        _ output: String,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String] = [:]
    ) -> [ProcessEntry] {
        var unusedCache: [Int32: CachedIdentity] = [:]
        return parsePSOutput(
            output,
            currentUID: currentUID,
            sustainedByPID: sustainedByPID,
            knownPathsByPID: knownPathsByPID,
            startAbstimeByPID: [:],
            startTimeByPID: [:],
            cachedIdentityByPID: [:],
            updatedIdentityCache: &unusedCache
        )
    }

    private static func parsePSOutput(
        _ output: String,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: CachedIdentity],
        updatedIdentityCache: inout [Int32: CachedIdentity]
    ) -> [ProcessEntry] {
        var entries: [ProcessEntry] = []
        entries.reserveCapacity(512)

        let utf8 = output.utf8
        var lineStart = utf8.startIndex
        let end = utf8.endIndex

        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end && utf8[lineEnd] != 10 && utf8[lineEnd] != 13 {
                lineEnd = utf8.index(after: lineEnd)
            }

            if let entry = parsePSUTF8Line(
                utf8,
                start: lineStart,
                end: lineEnd,
                currentUID: currentUID,
                sustainedByPID: sustainedByPID,
                knownPathsByPID: knownPathsByPID,
                startAbstimeByPID: startAbstimeByPID,
                startTimeByPID: startTimeByPID,
                cachedIdentityByPID: cachedIdentityByPID,
                updatedIdentityCache: &updatedIdentityCache
            ) {
                entries.append(entry)
            }

            lineStart = lineEnd
            while lineStart < end && (utf8[lineStart] == 10 || utf8[lineStart] == 13) {
                lineStart = utf8.index(after: lineStart)
            }
        }

        return entries
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9
    }

    private static func parsePSUTF8Line(
        _ utf8: String.UTF8View,
        start: String.UTF8View.Index,
        end: String.UTF8View.Index,
        currentUID: UInt32,
        sustainedByPID: [Int32: TimeInterval],
        knownPathsByPID: [Int32: String],
        startAbstimeByPID: [Int32: UInt64],
        startTimeByPID: [Int32: (sec: Int64, usec: Int32)],
        cachedIdentityByPID: [Int32: CachedIdentity],
        updatedIdentityCache: inout [Int32: CachedIdentity]
    ) -> ProcessEntry? {
        var idx = start
        var trimEnd = end
        while trimEnd > idx && isASCIIWhitespace(utf8[utf8.index(before: trimEnd)]) {
            trimEnd = utf8.index(before: trimEnd)
        }

        func nextToken() -> Substring.UTF8View? {
            while idx < trimEnd && isASCIIWhitespace(utf8[idx]) {
                idx = utf8.index(after: idx)
            }
            guard idx < trimEnd else { return nil }
            let tokStart = idx
            while idx < trimEnd && !isASCIIWhitespace(utf8[idx]) {
                idx = utf8.index(after: idx)
            }
            return utf8[tokStart..<idx]
        }

        guard let pidSlice = nextToken(),
              let ppidSlice = nextToken(),
              let uidSlice = nextToken(),
              let cpuSlice = nextToken(),
              let rssSlice = nextToken(),
              let etimeSlice = nextToken() else {
            return nil
        }

        while idx < trimEnd && isASCIIWhitespace(utf8[idx]) {
            idx = utf8.index(after: idx)
        }
        guard idx < trimEnd else { return nil }

        guard let pid = Int32(Substring(pidSlice)),
              let ppid = Int32(Substring(ppidSlice)),
              let uid = UInt32(Substring(uidSlice)),
              let cpu = Double(Substring(cpuSlice)),
              let rssKB = UInt64(Substring(rssSlice)) else {
            return nil
        }

        let elapsed = String(Substring(etimeSlice))
        let fullArgs = String(Substring(utf8[idx..<trimEnd]))
        let startAbstime = startAbstimeByPID[pid] ?? 0
        let st = startTimeByPID[pid] ?? (0, 0)

        let resolved: CachedIdentity
        if let hit = cachedIdentityByPID[pid],
           hit.hasFullArgs,
           hit.commandLine == fullArgs,
           isSameProcessInstance(
               hit,
               uid: uid,
               startAbstime: startAbstime,
               startTimeSec: st.sec,
               startTimeUsec: st.usec,
               knownPath: knownPathsByPID[pid]
           ) {
            if (hit.startAbstime == 0 && startAbstime != 0) || (hit.startTimeSec == 0 && st.sec != 0) {
                resolved = CachedIdentity(
                    uid: hit.uid,
                    startAbstime: hit.startAbstime != 0 ? hit.startAbstime : startAbstime,
                    startTimeSec: hit.startTimeSec != 0 ? hit.startTimeSec : st.sec,
                    startTimeUsec: hit.startTimeSec != 0 ? hit.startTimeUsec : st.usec,
                    hasFullArgs: true,
                    commandLine: hit.commandLine,
                    name: hit.name,
                    executablePath: hit.executablePath,
                    appGroupName: hit.appGroupName,
                    contextDetail: hit.contextDetail
                )
            } else {
                resolved = hit
            }
        } else {
            let parsed = extractIdentity(
                fromCommandLine: fullArgs,
                knownExecutablePath: knownPathsByPID[pid]
            )
            resolved = CachedIdentity(
                uid: uid,
                startAbstime: startAbstime,
                startTimeSec: st.sec,
                startTimeUsec: st.usec,
                hasFullArgs: true,
                commandLine: fullArgs,
                name: parsed.name,
                executablePath: parsed.executablePath,
                appGroupName: parsed.appGroupName,
                contextDetail: parsed.contextDetail
            )
        }
        updatedIdentityCache[pid] = resolved

        return ProcessEntry(
            pid: pid,
            ppid: ppid,
            uid: uid,
            cpuPercent: cpu,
            rssBytes: rssKB * 1024,
            elapsedText: elapsed,
            name: resolved.name,
            executablePath: resolved.executablePath,
            commandLine: fullArgs,
            appGroupName: resolved.appGroupName,
            contextDetail: resolved.contextDetail,
            isOwnedByCurrentUser: uid == currentUID,
            sustainedHighCPUSeconds: sustainedByPID[pid] ?? 0
        )
    }

    /// Extracts display name, executable path, enclosing `.app` bundle group, and runtime/helper context from full `args=`.
    public static func extractIdentity(
        fromCommandLine commandLine: String,
        knownExecutablePath: String? = nil
    ) -> (name: String, executablePath: String, appGroupName: String?, contextDetail: String?) {
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ("unknown", "", nil, nil)
        }

        let (execPath, argsString) = splitExecutableAndArgs(commandLine: trimmed, knownExecutablePath: knownExecutablePath)
        let name: String
        if execPath.hasPrefix("/") {
            let trimmedSlashes = execPath.drop { _ in false }
            if let slashIdx = trimmedSlashes.lastIndex(of: "/") {
                let after = trimmedSlashes[trimmedSlashes.index(after: slashIdx)...]
                name = after.isEmpty ? execPath : String(after)
            } else {
                name = execPath
            }
        } else {
            name = execPath
        }

        let appGroupName = extractAppGroupName(from: execPath)
        let contextDetail = extractContextDetail(
            name: name,
            execPath: execPath,
            argsString: argsString
        )

        return (name, execPath, appGroupName, contextDetail)
    }

    private static func splitExecutableAndArgs(
        commandLine: String,
        knownExecutablePath: String?
    ) -> (executablePath: String, argsString: String) {
        if let known = knownExecutablePath, !known.isEmpty, commandLine.hasPrefix(known) {
            let nextIdx = commandLine.index(commandLine.startIndex, offsetBy: known.count)
            if nextIdx == commandLine.endIndex || commandLine[nextIdx].isWhitespace {
                let rest = String(commandLine[nextIdx...]).trimmingCharacters(in: .whitespaces)
                return (known, rest)
            }
        }

        guard commandLine.hasPrefix("/") else {
            if let wsIdx = commandLine.firstIndex(where: \.isWhitespace) {
                let exec = String(commandLine[..<wsIdx])
                let rest = String(commandLine[wsIdx...]).trimmingCharacters(in: .whitespaces)
                return (exec, rest)
            }
            return (commandLine, "")
        }

        // Check for `.app/` or `.framework/` or `.appex/` paths that commonly contain spaces.
        let bundleMarkers = [".app/Contents/MacOS/", ".app/Contents/Helpers/", ".app/Contents/SharedSupport/", ".app/Contents/PlugIns/", ".app/Contents/Resources/", ".appex/Contents/MacOS/", ".bundle/Contents/MacOS/"]
        var anchorEnd: String.Index?
        for marker in bundleMarkers {
            if let range = commandLine.range(of: marker, options: .backwards) {
                if anchorEnd == nil || range.upperBound > anchorEnd! {
                    anchorEnd = range.upperBound
                }
            }
        }

        if let afterAnchor = anchorEnd {
            let boundaryTokens = [" --", " -", " /", " Run "]
            var splitIdx = commandLine.endIndex
            for token in bundleMarkers.isEmpty ? [] : boundaryTokens {
                if let range = commandLine.range(of: token, range: afterAnchor..<commandLine.endIndex),
                   range.lowerBound < splitIdx {
                    splitIdx = range.lowerBound
                }
            }
            let exec = String(commandLine[..<splitIdx]).trimmingCharacters(in: .whitespaces)
            let rest = splitIdx < commandLine.endIndex
                ? String(commandLine[splitIdx...]).trimmingCharacters(in: .whitespaces)
                : ""
            return (exec, rest)
        }

        // Fallback: check `" -"` or `" /"` when path has `Application Support`, else split on first whitespace.
        if commandLine.contains("Application Support/") {
            var splitIdx = commandLine.endIndex
            for token in [" --", " -", " /"] {
                if let range = commandLine.range(of: token), range.lowerBound < splitIdx {
                    splitIdx = range.lowerBound
                }
            }
            let exec = String(commandLine[..<splitIdx]).trimmingCharacters(in: .whitespaces)
            let rest = splitIdx < commandLine.endIndex
                ? String(commandLine[splitIdx...]).trimmingCharacters(in: .whitespaces)
                : ""
            return (exec, rest)
        }

        if let wsIdx = commandLine.firstIndex(where: \.isWhitespace) {
            let exec = String(commandLine[..<wsIdx])
            let rest = String(commandLine[wsIdx...]).trimmingCharacters(in: .whitespaces)
            return (exec, rest)
        }
        return (commandLine, "")
    }

    private static func extractAppGroupName(from path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        for component in path.split(separator: "/") where component.hasSuffix(".app") {
            let raw = String(component.dropLast(4))
            if !raw.isEmpty {
                return raw
            }
        }
        return nil
    }

    private static func extractContextDetail(
        name: String,
        execPath: String,
        argsString: String
    ) -> String? {
        // 1. Electron / Chromium / CEF helper roles
        if argsString.contains("--type=renderer") {
            return argsString.contains("--extension-process") ? "Extension Renderer" : "Renderer"
        }
        if argsString.contains("--type=gpu-process") {
            return "GPU Process"
        }
        if let range = argsString.range(of: "--utility-sub-type=") {
            let tail = argsString[range.upperBound...].prefix(while: { !$0.isWhitespace })
            let short = tail.split(separator: ".").last.map(String.init) ?? String(tail)
            if !short.isEmpty {
                return short
            }
        }
        if argsString.contains("ptype=crashpad-handler") {
            return "Crashpad"
        }

        // 2. App extension (.appex)
        for component in execPath.split(separator: "/") where component.hasSuffix(".appex") {
            return String(component.dropLast(6))
        }

        // 3. Generic interpreters & shells
        let lowerName = name.lowercased()
        let isInterpreter = lowerName == "node"
            || lowerName.hasPrefix("python")
            || lowerName == "ruby"
            || lowerName == "perl"
            || lowerName == "java"
            || lowerName == "zsh"
            || lowerName == "bash"
            || lowerName == "sh"

        if isInterpreter && !argsString.isEmpty {
            let tokens = argsString.split(whereSeparator: \.isWhitespace).map(String.init)
            var idx = 0
            let flagsWithValues = Set(["--config", "--host", "--port", "--upstream", "-d", "-f", "--style", "--predicate", "--level", "-r", "--require", "--import"])
            while idx < tokens.count {
                let tok = tokens[idx]
                if tok == "-c", idx + 1 < tokens.count {
                    let snippet = tokens[(idx + 1)...].joined(separator: " ")
                    return String(snippet.prefix(54))
                }
                if tok == "-m", idx + 1 < tokens.count {
                    return "-m \(tokens[idx + 1])"
                }
                if flagsWithValues.contains(tok) {
                    idx += 2
                    continue
                }
                if tok.hasPrefix("-") {
                    idx += 1
                    continue
                }
                return compactTargetToken(tok)
            }
        }

        // 4. Special known tools (gunicorn / uvicorn / llama-server)
        if lowerName == "gunicorn" && !argsString.isEmpty {
            if let lastToken = argsString.split(whereSeparator: \.isWhitespace).last {
                return String(lastToken)
            }
        }

        return nil
    }

    private static func compactTargetToken(_ token: String) -> String {
        for marker in ["/Code/", "/scratch/"] {
            if let range = token.range(of: marker) {
                let rel = String(token[range.upperBound...])
                if !rel.isEmpty {
                    return rel
                }
            }
        }
        if token.contains("/") {
            let parts = token.split(separator: "/").map(String.init)
            if parts.count >= 2 {
                return parts.suffix(2).joined(separator: "/")
            }
            return URL(fileURLWithPath: token).lastPathComponent
        }
        return token
    }

    static func listAllPIDs() -> [pid_t] {
        collectAllPIDs()
    }

    static func collectAllPIDs(
        using fetcher: (UnsafeMutablePointer<pid_t>?, Int32) -> Int32 = { proc_listallpids($0, $1) }
    ) -> [pid_t] {
        let estimatedCount = Int(fetcher(nil, 0))
        guard estimatedCount > 0 else { return [] }

        var capacity = max(64, estimatedCount + 64)
        for attempt in 0..<4 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let byteSize = Int32(clamping: capacity * MemoryLayout<pid_t>.stride)
            let countReturned = Int(pids.withUnsafeMutableBufferPointer { buf in
                fetcher(buf.baseAddress, byteSize)
            })
            guard countReturned > 0 else { return [] }
            if countReturned < capacity || attempt == 3 {
                let actualCount = min(capacity, countReturned)
                return Array(pids.prefix(actualCount))
            }
            capacity = max(capacity * 2, countReturned + 128)
        }
        return []
    }

    static func listAllKInfoProcs() -> [NativeKInfoProc]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var byteSize: Int = 0
        guard sysctl(&mib, 3, nil, &byteSize, nil, 0) == 0, byteSize > 0 else {
            return nil
        }

        let entryStride = MemoryLayout<kinfo_proc>.stride
        let estimated = byteSize / entryStride
        var capacity = max(64, estimated + max(64, estimated / 4))

        for _ in 0..<4 {
            var buffer = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            var actualBytes = capacity * entryStride
            let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return sysctl(&mib, 3, base, &actualBytes, nil, 0)
            }
            if rc == 0 {
                let count = min(capacity, actualBytes / entryStride)
                if count < capacity {
                    var result: [NativeKInfoProc] = []
                    result.reserveCapacity(count)
                    for idx in 0..<count {
                        let kp = buffer[idx]
                        let pid = kp.kp_proc.p_pid
                        guard pid > 0 else { continue }
                        let comm = withUnsafeBytes(of: kp.kp_proc.p_comm) { raw -> String in
                            let prefix = raw.prefix { $0 != 0 }
                            return String(decoding: prefix, as: UTF8.self)
                        }
                        result.append(
                            NativeKInfoProc(
                                pid: pid,
                                ppid: kp.kp_eproc.e_ppid,
                                uid: kp.kp_eproc.e_ucred.cr_uid,
                                startTimeSec: Int64(kp.kp_proc.p_starttime.tv_sec),
                                startTimeUsec: Int32(kp.kp_proc.p_starttime.tv_usec),
                                comm: comm
                            )
                        )
                    }
                    return result
                }
                capacity = max(capacity * 2, count + 128)
            } else if errno == ENOMEM {
                capacity = max(capacity * 2, capacity + 256)
            } else {
                return nil
            }
        }
        return nil
    }

    package static func commandLines(matchingProcessNames names: Set<String>) -> [String] {
        guard !names.isEmpty else { return [] }
        let pids = collectAllPIDs()
        guard !pids.isEmpty else { return [] }
        var nameBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        var scratch: [UInt8] = []
        var result: [String] = []
        for pid in pids where pid > 0 {
            nameBuf[0] = 0
            let len = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            guard len > 0 else { continue }
            let name = String(decoding: nameBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard names.contains(name) else { continue }
            if let cmd = readProcessCommandLine(pid: pid, scratchBuffer: &scratch) {
                result.append(cmd)
            }
        }
        return result
    }

    enum ProcArgs2ParseResult: Equatable {
        case complete(String)
        case truncated
        case invalid
    }

    static func readProcessCommandLine(
        pid: pid_t,
        scratchBuffer: inout [UInt8],
        maxBufferSize: Int = cappedArgMax,
        fetcher: ((pid_t, inout [UInt8]) -> (rc: Int32, err: Int32, size: Int))? = nil
    ) -> String? {
        let ceiling = max(64, maxBufferSize)
        if scratchBuffer.isEmpty {
            scratchBuffer = [UInt8](repeating: 0, count: min(16_384, ceiling))
        }

        let runFetch: (pid_t, inout [UInt8]) -> (rc: Int32, err: Int32, size: Int) = fetcher ?? { targetPID, buf in
            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, targetPID]
            var size = buf.count
            errno = 0
            let rc = buf.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return sysctl(&mib, 3, base, &size, nil, 0)
            }
            return (rc, errno, size)
        }

        for _ in 0..<6 {
            let cap = scratchBuffer.count
            let res = runFetch(pid, &scratchBuffer)
            if res.rc == 0 && res.size >= MemoryLayout<Int32>.size {
                // Darwin XNU `sysctl_procargsx` copies from the high end of the user stack (`usrstack - buflen`)
                // and returns `rc == 0` with `size == cap` on short buffers. Even if the truncated suffix happens to
                // contain `>= argc + 1` NUL bytes, its prefix is chopped/corrupted — never parse a filled buffer.
                if res.size >= cap {
                    if cap < ceiling {
                        let nextCap = min(ceiling, max(cap * 4, cap + 16_384))
                        scratchBuffer = [UInt8](repeating: 0, count: nextCap)
                        continue
                    }
                    return nil
                }

                let validLen = min(res.size, scratchBuffer.count)
                let parsed = scratchBuffer.withUnsafeBufferPointer { buf in
                    let slice = UnsafeBufferPointer(rebasing: buf[..<validLen])
                    return parseProcArgs2BufferDetailed(slice)
                }
                switch parsed {
                case .complete(let cmd):
                    return cmd
                case .truncated, .invalid:
                    return nil
                }
            }
            if res.rc != 0 && res.err == ENOMEM && cap < ceiling {
                let nextCap = min(ceiling, max(cap * 4, cap + 16_384))
                scratchBuffer = [UInt8](repeating: 0, count: nextCap)
                continue
            }
            return nil
        }
        return nil
    }

    /// Pure parser for Darwin `KERN_PROCARGS2` layout:
    /// `[Int32 argc][exec_path\0][\0 padding...][argv[0]\0]...[argv[argc-1]\0][envp...]`
    /// Stops strictly after `argc` arguments so environment variables are never read; returns `nil` if truncated.
    static func parseProcArgs2Buffer(_ bytes: UnsafeBufferPointer<UInt8>) -> String? {
        if case .complete(let cmd) = parseProcArgs2BufferDetailed(bytes) {
            return cmd
        }
        return nil
    }

    static func parseProcArgs2BufferDetailed(_ bytes: UnsafeBufferPointer<UInt8>) -> ProcArgs2ParseResult {
        let count = bytes.count
        guard count >= 4 else { return .invalid }

        let rawArgc = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let argc = Int(Int32(bitPattern: rawArgc))
        guard argc >= 0, argc <= 65_536 else { return .invalid }

        var cursor = 4
        let execStart = cursor
        while cursor < count && bytes[cursor] != 0 {
            cursor += 1
        }
        // `exec_path` must be NUL-terminated within the buffer; hitting `count` means the buffer truncated mid-path.
        guard cursor < count else { return .truncated }
        let execPath = cursor > execStart
            ? String(decoding: bytes[execStart..<cursor], as: UTF8.self)
            : ""

        if argc == 0 {
            let trimmedExec = execPath.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedExec.isEmpty ? .invalid : .complete(trimmedExec)
        }

        // Skip alignment NUL bytes between exec_path and argv[0].
        while cursor < count && bytes[cursor] == 0 {
            cursor += 1
        }
        guard cursor < count else { return .truncated }

        var args: [String] = []
        args.reserveCapacity(min(argc, 64))
        for _ in 0..<argc {
            guard cursor < count else { return .truncated }
            let argStart = cursor
            while cursor < count && bytes[cursor] != 0 {
                cursor += 1
            }
            // Every argument `argv[0..<argc]` must have its NUL terminator inside the buffer; otherwise it was cut off.
            guard cursor < count else { return .truncated }
            if cursor > argStart {
                let rawArg = String(decoding: bytes[argStart..<cursor], as: UTF8.self)
                // Normalize embedded newlines so multi-line script flags stay single-line in UI & diagnostic reports.
                if rawArg.contains("\n") || rawArg.contains("\r") {
                    let sanitized = rawArg
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "\r", with: " ")
                    args.append(sanitized)
                } else {
                    args.append(rawArg)
                }
            }
            // Advance past the single NUL terminator separating argv entries.
            cursor += 1
        }

        let joined = args.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty {
            return .complete(joined)
        }
        let trimmedExec = execPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedExec.isEmpty ? .invalid : .complete(trimmedExec)
    }

    /// Formats process uptime identically to `/bin/ps -o etime=` (`MM:SS`, `HH:MM:SS`, or `D-HH:MM:SS`).
    static func formatElapsedTime(startTimeSec: Int64, nowSec: Int64) -> String {
        guard startTimeSec > 0 else { return "00:00" }
        let elapsed = max(0, nowSec - startTimeSec)
        let days = elapsed / 86_400
        let remAfterDays = elapsed % 86_400
        let hours = remAfterDays / 3_600
        let minutes = (remAfterDays % 3_600) / 60
        let seconds = remAfterDays % 60

        @inline(__always)
        func twoDigit(_ v: Int64) -> String {
            v < 10 ? "0\(v)" : "\(v)"
        }

        if days > 0 {
            return "\(days)-\(twoDigit(hours)):\(twoDigit(minutes)):\(twoDigit(seconds))"
        }
        if hours > 0 {
            return "\(twoDigit(hours)):\(twoDigit(minutes)):\(twoDigit(seconds))"
        }
        return "\(twoDigit(minutes)):\(twoDigit(seconds))"
    }

    /// Resolves the canonical human-readable display name (preferring `.app` bundle name, otherwise executable name)
    /// for a live PID using the exact same zero-fork Darwin `proc_pidpath` + identity parser as the Processes tab.
    public static func resolveDisplayName(forPID pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        let path = readProcessPath(pid: pid)
        guard !path.isEmpty else { return nil }
        let identity = extractIdentity(fromCommandLine: path, knownExecutablePath: path)
        let candidate = (identity.appGroupName?.isEmpty == false ? identity.appGroupName : nil) ?? identity.name
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "unknown" else { return nil }
        return trimmed
    }

    static func readProcessPath(pid: pid_t) -> String {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { buf in
            guard let base = buf.baseAddress else { return "" }
            let len = proc_pidpath(pid, base, UInt32(buf.count))
            guard len > 0 else { return "" }
            let raw = UnsafeRawBufferPointer(start: base, count: Int(len))
            return String(decoding: raw, as: UTF8.self)
        }
    }
}
