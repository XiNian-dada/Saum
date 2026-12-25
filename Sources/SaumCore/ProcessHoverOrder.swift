import Foundation

/// Keep the four targets under the pointer even when they fall out of the current top four.
/// Retain only each root entry, so an exited app doesn't keep its entire process tree alive.
public struct OverviewProcessSlot: Identifiable, Sendable {
    public var id: Int32 { entry.pid }
    public let entry: ProcessEntry

    public static func top(in roots: [ProcessNode]) -> [Self] {
        roots.prefix(4).map { Self(entry: $0.entry) }
    }

    public func liveNode(in roots: [ProcessNode]) -> ProcessNode? {
        roots.first { node in
            node.id == id && node.entry.uid == entry.uid && node.entry.executablePath == entry.executablePath && node.entry.name == entry.name
        }
    }
}

public struct ProcessHoverOrder: Equatable, Sendable {
    private var rankByPID: [Int32: Int] = [:]

    public init(rows: [DerivedProcessRow]) {
        include(rows: rows)
    }

    public mutating func include(rows: [DerivedProcessRow]) {
        for row in rows where rankByPID[row.id] == nil {
            rankByPID[row.id] = rankByPID.count
        }
    }

    public func precedes(_ leftPID: Int32, _ rightPID: Int32) -> Bool? {
        let leftRank = rankByPID[leftPID] ?? .max
        let rightRank = rankByPID[rightPID] ?? .max
        return leftRank == rightRank ? nil : leftRank < rightRank
    }

    public func orderedNodes(_ nodes: [ProcessNode], limit: Int? = nil) -> [ProcessNode] {
        ordered(nodes, limit: limit) { $0.entry.pid }
    }

    public func orderedEntries(_ entries: [ProcessEntry], limit: Int? = nil) -> [ProcessEntry] {
        ordered(entries, limit: limit) { $0.pid }
    }

    private func ordered<Element>(_ items: [Element], limit: Int?, pidOf: (Element) -> Int32) -> [Element] {
        if let limit, limit <= 0 { return [] }
        guard !items.isEmpty else { return [] }
        if rankByPID.isEmpty {
            return limit.map { Array(items.prefix($0)) } ?? items
        }

        let targetCount = limit.map { min($0, items.count) } ?? items.count
        var ranked: [(rank: Int, offset: Int, element: Element)] = []
        ranked.reserveCapacity(min(rankByPID.count, items.count))
        var unranked: [Element] = []
        unranked.reserveCapacity(targetCount)

        for (offset, item) in items.enumerated() {
            if let rank = rankByPID[pidOf(item)] {
                ranked.append((rank, offset, item))
            } else if unranked.count < targetCount {
                unranked.append(item)
            }
        }

        ranked.sort { lhs, rhs in
            lhs.rank != rhs.rank ? lhs.rank < rhs.rank : lhs.offset < rhs.offset
        }

        var result: [Element] = []
        result.reserveCapacity(min(targetCount, ranked.count + unranked.count))
        for entry in ranked {
            if result.count >= targetCount { break }
            result.append(entry.element)
        }
        let remaining = targetCount - result.count
        if remaining > 0 {
            result.append(contentsOf: unranked.prefix(remaining))
        }
        return result
    }
}
