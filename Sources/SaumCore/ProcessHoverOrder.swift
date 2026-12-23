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

    public func orderedNodes(_ nodes: [ProcessNode]) -> [ProcessNode] {
        nodes.enumerated().sorted { left, right in
            precedes(left.element.entry.pid, right.element.entry.pid) ?? (left.offset < right.offset)
        }.map(\.element)
    }
}
