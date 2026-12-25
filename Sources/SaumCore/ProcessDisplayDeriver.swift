import Foundation

/// Formats CPU and RSS values identically in flat and tree display rows.
enum ProcessDisplayFormatting {
    static func metrics(cpuPercent: Double, rssBytes: UInt64) -> (cpuText: String, isHighCPU: Bool, rssText: String) {
        (
            formatCPUPercent(cpuPercent),
            cpuPercent >= 85.0,
            SaumFormat.bytes(rssBytes)
        )
    }

    static func formatCPUPercent(_ cpuPercent: Double) -> String {
        guard cpuPercent.isFinite, cpuPercent.sign == .plus, cpuPercent < 1_000_000_000 else {
            return String(format: "%.1f%%", cpuPercent)
        }
        let base = (cpuPercent * 10.0).rounded(.down)
        let diff = (-(base + 0.5)).addingProduct(cpuPercent, 10.0)
        var tenths = UInt64(base)
        if diff > 0 || (diff == 0 && (tenths & 1) == 1) {
            tenths &+= 1
        }
        return "\(tenths / 10).\(tenths % 10)%"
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
    public let isOwnedByCurrentUser: Bool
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
        isOwnedByCurrentUser: Bool = true,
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
        self.isOwnedByCurrentUser = isOwnedByCurrentUser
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
    public let isFiltered: Bool
    public let inspectedEntry: ProcessEntry?

    public init(
        rows: [DerivedProcessRow],
        matchedCount: Int,
        totalProcessCount: Int = 0,
        isFiltered: Bool = false,
        inspectedEntry: ProcessEntry?
    ) {
        self.rows = rows
        self.matchedCount = matchedCount
        self.totalProcessCount = totalProcessCount
        self.isFiltered = isFiltered
        self.inspectedEntry = inspectedEntry
    }

    public static let empty = DerivedProcessDisplay(
        rows: [],
        matchedCount: 0,
        totalProcessCount: 0,
        isFiltered: false,
        inspectedEntry: nil
    )
}

/// Pure off-main-thread deriver for Processes tab tree/flat filtering, sorting, and row text formatting.
public enum ProcessDisplayDeriver {
    public static func derive(
        isTreeMode: Bool,
        sortByCPU: Bool,
        query: String,
        roots: [ProcessNode],
        flatEntries: [ProcessEntry],
        flatEntriesArePresorted: Bool = false,
        ancestorChainByPID: [Int32: [ProcessEntry]],
        expandedPIDs: Set<Int32>,
        inspectedPID: Int32?,
        runawayThresholdSeconds: TimeInterval,
        language: AppLanguage,
        maxTreeRoots: Int = 50,
        maxTreeVisibleRows: Int = 180,
        maxFlatRows: Int = 60,
        hoverOrder: ProcessHoverOrder? = nil,
        shouldCancel: @Sendable () -> Bool = { false }
    ) -> DerivedProcessDisplay {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFiltered = !trimmedQuery.isEmpty
        let rootSysLabel = L10n.string("processes.root_sys", language: language)
        let inspectedEntry: ProcessEntry? = inspectedPID.flatMap { pid in
            if let chain = ancestorChainByPID[pid], let last = chain.last, last.pid == pid {
                return last
            }
            return flatEntries.first(where: { $0.pid == pid })
        }

        if isTreeMode {
            let visibleRoots: ArraySlice<ProcessNode>
            let keptPIDs: Set<Int32>?
            let matchedCount: Int
            if !isFiltered {
                matchedCount = flatEntries.count
                keptPIDs = nil
                if let hoverOrder {
                    visibleRoots = ArraySlice(hoverOrder.orderedNodes(roots, limit: maxTreeRoots))
                } else {
                    visibleRoots = roots.prefix(maxTreeRoots)
                }
            } else {
                let search = ProcessSearchQuery(trimmedQuery)
                let matches = search.matchingPIDs(in: flatEntries, shouldCancel: shouldCancel)
                guard !shouldCancel() else { return .empty }
                guard !matches.isEmpty else {
                    return DerivedProcessDisplay(
                        rows: [],
                        matchedCount: 0,
                        totalProcessCount: flatEntries.count,
                        isFiltered: true,
                        inspectedEntry: inspectedEntry
                    )
                }
                matchedCount = matches.count
                var kept = Set<Int32>()
                kept.reserveCapacity(min(flatEntries.count, matches.count * 2 + 8))
                var matchedRoots: [ProcessNode] = []
                matchedRoots.reserveCapacity(min(roots.count, maxTreeRoots))
                let stopAtLimit = (hoverOrder == nil)
                for root in roots {
                    if shouldCancel() { return .empty }
                    if markKeptNodes(root, matches: matches, kept: &kept, shouldCancel: shouldCancel) {
                        matchedRoots.append(root)
                        if stopAtLimit && matchedRoots.count >= maxTreeRoots {
                            break
                        }
                    }
                }
                guard !shouldCancel() else { return .empty }
                guard !matchedRoots.isEmpty else {
                    return DerivedProcessDisplay(
                        rows: [],
                        matchedCount: 0,
                        totalProcessCount: flatEntries.count,
                        isFiltered: true,
                        inspectedEntry: inspectedEntry
                    )
                }
                keptPIDs = kept
                if let hoverOrder {
                    visibleRoots = ArraySlice(hoverOrder.orderedNodes(matchedRoots, limit: maxTreeRoots))
                } else {
                    visibleRoots = matchedRoots.prefix(maxTreeRoots)
                }
            }
            guard !visibleRoots.isEmpty else {
                return DerivedProcessDisplay(
                    rows: [],
                    matchedCount: 0,
                    totalProcessCount: flatEntries.count,
                    isFiltered: isFiltered,
                    inspectedEntry: inspectedEntry
                )
            }
            let rows = flattenTree(
                roots: visibleRoots,
                keptPIDs: keptPIDs,
                forceExpand: isFiltered,
                expandedPIDs: expandedPIDs,
                inspectedPID: inspectedPID,
                rootSysLabel: rootSysLabel,
                runawayThreshold: runawayThresholdSeconds,
                language: language,
                maxRows: maxTreeVisibleRows,
                hoverOrder: hoverOrder,
                shouldCancel: shouldCancel
            )
            guard !shouldCancel() else { return .empty }
            return DerivedProcessDisplay(
                rows: rows,
                matchedCount: matchedCount,
                totalProcessCount: flatEntries.count,
                isFiltered: isFiltered,
                inspectedEntry: inspectedEntry
            )
        } else {
            let matchedCount: Int
            let topSlice: ArraySlice<ProcessEntry>
            if flatEntriesArePresorted {
                if !isFiltered {
                    matchedCount = flatEntries.count
                    guard matchedCount > 0 else {
                        return DerivedProcessDisplay(
                            rows: [],
                            matchedCount: 0,
                            totalProcessCount: flatEntries.count,
                            isFiltered: false,
                            inspectedEntry: inspectedEntry
                        )
                    }
                    if let hoverOrder {
                        topSlice = ArraySlice(hoverOrder.orderedEntries(flatEntries, limit: maxFlatRows))
                    } else {
                        topSlice = flatEntries.prefix(maxFlatRows)
                    }
                } else {
                    let search = ProcessSearchQuery(trimmedQuery)
                    if let hoverOrder {
                        var matching: [ProcessEntry] = []
                        matching.reserveCapacity(min(flatEntries.count, maxFlatRows * 2))
                        for entry in flatEntries {
                            guard !shouldCancel() else { return .empty }
                            if search.matches(entry) { matching.append(entry) }
                        }
                        matchedCount = matching.count
                        guard matchedCount > 0 else {
                            return DerivedProcessDisplay(
                                rows: [],
                                matchedCount: 0,
                                totalProcessCount: flatEntries.count,
                                isFiltered: true,
                                inspectedEntry: inspectedEntry
                            )
                        }
                        topSlice = ArraySlice(hoverOrder.orderedEntries(matching, limit: maxFlatRows))
                    } else {
                        var topMatches: [ProcessEntry] = []
                        topMatches.reserveCapacity(min(flatEntries.count, maxFlatRows))
                        var totalMatched = 0
                        for entry in flatEntries {
                            guard !shouldCancel() else { return .empty }
                            if search.matches(entry) {
                                totalMatched += 1
                                if topMatches.count < maxFlatRows {
                                    topMatches.append(entry)
                                }
                            }
                        }
                        matchedCount = totalMatched
                        guard matchedCount > 0 else {
                            return DerivedProcessDisplay(
                                rows: [],
                                matchedCount: 0,
                                totalProcessCount: flatEntries.count,
                                isFiltered: true,
                                inspectedEntry: inspectedEntry
                            )
                        }
                        topSlice = ArraySlice(topMatches)
                    }
                }
            } else {
                let matching: [ProcessEntry]
                if !isFiltered {
                    matching = flatEntries
                } else {
                    let search = ProcessSearchQuery(trimmedQuery)
                    var results: [ProcessEntry] = []
                    results.reserveCapacity(flatEntries.count)
                    for entry in flatEntries {
                        guard !shouldCancel() else { return .empty }
                        if search.matches(entry) { results.append(entry) }
                    }
                    matching = results
                }
                matchedCount = matching.count
                guard matchedCount > 0 else {
                    return DerivedProcessDisplay(
                        rows: [],
                        matchedCount: 0,
                        totalProcessCount: flatEntries.count,
                        isFiltered: isFiltered,
                        inspectedEntry: inspectedEntry
                    )
                }
                let sorted = matching.sorted { lhs, rhs in
                    if let stableComparison = hoverOrder?.precedes(lhs.pid, rhs.pid) { return stableComparison }
                    return ProcessEntryMetricOrder.precedes(
                        lhsCPU: lhs.cpuPercent,
                        lhsRSS: lhs.rssBytes,
                        lhsPID: lhs.pid,
                        rhsCPU: rhs.cpuPercent,
                        rhsRSS: rhs.rssBytes,
                        rhsPID: rhs.pid,
                        sortByCPU: sortByCPU
                    )
                }
                topSlice = sorted.prefix(maxFlatRows)
            }

            let sliceCount = topSlice.count
            var rows: [DerivedProcessRow] = []
            rows.reserveCapacity(sliceCount)

            for (index, proc) in topSlice.enumerated() {
                guard !shouldCancel() else { return .empty }
                let metrics = ProcessDisplayFormatting.metrics(cpuPercent: proc.cpuPercent, rssBytes: proc.rssBytes)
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
                        cpuText: metrics.cpuText,
                        isHighCPU: metrics.isHighCPU,
                        rssText: metrics.rssText,
                        hasChildren: false,
                        childBadge: nil,
                        hotBadge: hotBadge,
                        isOwnedByCurrentUser: proc.isOwnedByCurrentUser,
                        isExpanded: false,
                        isInspected: inspectedPID == proc.pid,
                        showDividerAfter: index < sliceCount - 1
                    )
                )
            }

            return DerivedProcessDisplay(
                rows: rows,
                matchedCount: matchedCount,
                totalProcessCount: flatEntries.count,
                isFiltered: isFiltered,
                inspectedEntry: inspectedEntry
            )
        }
    }

    @discardableResult
    private static func markKeptNodes(
        _ node: ProcessNode,
        matches: Set<Int32>,
        kept: inout Set<Int32>,
        shouldCancel: @Sendable () -> Bool
    ) -> Bool {
        if shouldCancel() { return false }
        var anyChildKept = false
        for child in node.children {
            if markKeptNodes(child, matches: matches, kept: &kept, shouldCancel: shouldCancel) {
                anyChildKept = true
            }
            if shouldCancel() { return false }
        }
        if anyChildKept || matches.contains(node.entry.pid) {
            kept.insert(node.entry.pid)
            return true
        }
        return false
    }

    public static func filterNode(_ node: ProcessNode, query: String) -> ProcessNode? {
        filterNode(node, matches: ProcessSearchQuery(query).matches, shouldCancel: { false })
    }

    private static func filterNode(
        _ node: ProcessNode,
        matches: (ProcessEntry) -> Bool,
        shouldCancel: @Sendable () -> Bool
    ) -> ProcessNode? {
        guard !shouldCancel() else { return nil }
        let filteredChildren = node.children.compactMap {
            filterNode($0, matches: matches, shouldCancel: shouldCancel)
        }
        if !filteredChildren.isEmpty || matches(node.entry) {
            // Filter visibility only: aggregation continues to describe the original full subtree.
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
        ProcessSearchQuery(query).matches(entry)
    }

    private static func flattenTree(
        roots: ArraySlice<ProcessNode>,
        keptPIDs: Set<Int32>?,
        forceExpand: Bool,
        expandedPIDs: Set<Int32>,
        inspectedPID: Int32?,
        rootSysLabel: String,
        runawayThreshold: TimeInterval,
        language: AppLanguage,
        maxRows: Int,
        hoverOrder: ProcessHoverOrder?,
        shouldCancel: @Sendable () -> Bool
    ) -> [DerivedProcessRow] {
        var result: [DerivedProcessRow] = []
        result.reserveCapacity(min(maxRows, roots.count + 24))

        func appendNode(_ node: ProcessNode, depth: Int, isLastRootGroup: Bool) {
            guard !shouldCancel() else { return }
            if forceExpand && result.count >= maxRows { return }
            let entry = node.entry
            let visibleChildren: [ProcessNode]
            if let keptPIDs {
                visibleChildren = node.children.filter { keptPIDs.contains($0.entry.pid) }
            } else {
                visibleChildren = node.children
            }
            let isExpanded = forceExpand || expandedPIDs.contains(entry.pid)
            let hasChildren = !visibleChildren.isEmpty
            let title = (depth == 0 ? (entry.appGroupName ?? entry.name) : entry.name)
            let displayCPU = isExpanded ? entry.cpuPercent : node.totalCPUPercent
            let displayRSS = isExpanded ? entry.rssBytes : node.totalRSSBytes
            let metrics = ProcessDisplayFormatting.metrics(cpuPercent: displayCPU, rssBytes: displayRSS)

            var parts: [String] = []
            if let ctx = entry.contextDetail, !ctx.isEmpty {
                parts.append(ctx)
            } else if depth == 0, let childCtx = visibleChildren.first?.entry.contextDetail {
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
                    cpuText: metrics.cpuText,
                    isHighCPU: metrics.isHighCPU,
                    rssText: metrics.rssText,
                    hasChildren: hasChildren,
                    childBadge: childBadge,
                    hotBadge: hotBadge,
                    isOwnedByCurrentUser: entry.isOwnedByCurrentUser,
                    isExpanded: isExpanded,
                    isInspected: inspectedPID == entry.pid,
                    showDividerAfter: showDividerOnSelf
                )
            )

            if isExpanded && hasChildren {
                let children = hoverOrder?.orderedNodes(visibleChildren) ?? visibleChildren
                let childCount = children.count
                for (childIdx, child) in children.enumerated() {
                    if shouldCancel() { return }
                    if forceExpand && result.count >= maxRows { break }
                    appendNode(child, depth: depth + 1, isLastRootGroup: true)
                    if depth == 0 && !isLastRootGroup && childIdx == childCount - 1 {
                        if let lastIdx = result.indices.last {
                            result[lastIdx].showDividerAfter = true
                        }
                    }
                }
            }
        }

        let rootCount = roots.count
        for (index, root) in roots.enumerated() {
            if shouldCancel() { return [] }
            if forceExpand && result.count >= maxRows { break }
            appendNode(root, depth: 0, isLastRootGroup: index == rootCount - 1)
        }
        if shouldCancel() { return [] }
        return result
    }
}

