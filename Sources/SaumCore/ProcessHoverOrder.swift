import Foundation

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
