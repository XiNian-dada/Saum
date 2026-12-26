import Foundation

/// Builds process hierarchies and app-group coalitions from a flat snapshot.
/// Pure builder converting flat `ProcessEntry` rows into hierarchical `ProcessNode` trees and ancestor chains.
enum ProcessEntryMetricOrder {
    static func precedes(
        lhsCPU: Double,
        lhsRSS: UInt64,
        lhsPID: Int32,
        rhsCPU: Double,
        rhsRSS: UInt64,
        rhsPID: Int32,
        sortByCPU: Bool
    ) -> Bool {
        if sortByCPU {
            if lhsCPU != rhsCPU { return lhsCPU > rhsCPU }
            if lhsRSS != rhsRSS { return lhsRSS > rhsRSS }
        } else {
            if lhsRSS != rhsRSS { return lhsRSS > rhsRSS }
            if lhsCPU != rhsCPU { return lhsCPU > rhsCPU }
        }
        return lhsPID < rhsPID
    }
}

public enum ProcessTreeBuilder {
    private struct AppGroupKey: Hashable {
        let uid: UInt32
        let bundleRoot: String
        let appGroupName: String
    }

    public static func sortFlatEntries(_ entries: [ProcessEntry], sortByCPU: Bool) -> [ProcessEntry] {
        entries.sorted { lhs, rhs in
            ProcessEntryMetricOrder.precedes(
                lhsCPU: lhs.cpuPercent,
                lhsRSS: lhs.rssBytes,
                lhsPID: lhs.pid,
                rhsCPU: rhs.cpuPercent,
                rhsRSS: rhs.rssBytes,
                rhsPID: rhs.pid,
                sortByCPU: sortByCPU
            )
        }
    }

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
        var groupedIndicesByApp: [AppGroupKey: [Int]] = [:]
        for (idx, node) in rawRoots.enumerated() {
            if let key = appGroupKey(for: node.entry) {
                groupedIndicesByApp[key, default: []].append(idx)
            }
        }

        var primaryIndexByApp: [AppGroupKey: Int] = [:]
        primaryIndexByApp.reserveCapacity(groupedIndicesByApp.count)
        for (key, siblingIndices) in groupedIndicesByApp where siblingIndices.count > 1 {
            let expectedSuffix = "\(key.bundleRoot)/Contents/MacOS/\(key.appGroupName)"
            var bestIdx = siblingIndices[0]
            var bestRank = primaryAppRank(
                rawRoots[bestIdx].entry, appName: key.appGroupName, expectedSuffix: expectedSuffix
            )
            for idx in siblingIndices.dropFirst() {
                let rank = primaryAppRank(
                    rawRoots[idx].entry, appName: key.appGroupName, expectedSuffix: expectedSuffix
                )
                if rank < bestRank {
                    bestRank = rank
                    bestIdx = idx
                }
            }
            primaryIndexByApp[key] = bestIdx
        }

        var mergedRoots: [ProcessNode] = []
        mergedRoots.reserveCapacity(rawRoots.count)

        for (idx, root) in rawRoots.enumerated() {
            if let key = appGroupKey(for: root.entry),
               let primaryIdx = primaryIndexByApp[key],
               let siblingIndices = groupedIndicesByApp[key] {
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

    private static func appGroupKey(for entry: ProcessEntry) -> AppGroupKey? {
        guard entry.ppid == 1,
              let appGroupName = entry.appGroupName,
              let bundleRoot = normalizedBundleRoot(for: entry.executablePath) else { return nil }
        return AppGroupKey(uid: entry.uid, bundleRoot: bundleRoot, appGroupName: appGroupName)
    }

    private static func normalizedBundleRoot(for executablePath: String) -> String? {
        let normalizedPath = URL(fileURLWithPath: executablePath).standardizedFileURL.path
        guard normalizedPath.hasPrefix("/") else { return nil }
        let components = normalizedPath.split(separator: "/").map(String.init)
        guard let bundleIndex = components.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else {
            return nil
        }
        return "/" + components[...bundleIndex].joined(separator: "/")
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
            ProcessEntryMetricOrder.precedes(
                lhsCPU: lhs.totalCPUPercent,
                lhsRSS: lhs.totalRSSBytes,
                lhsPID: lhs.entry.pid,
                rhsCPU: rhs.totalCPUPercent,
                rhsRSS: rhs.totalRSSBytes,
                rhsPID: rhs.entry.pid,
                sortByCPU: sortByCPU
            )
        }
    }
}

