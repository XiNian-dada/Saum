import Foundation

public struct NotchSystemEventQueue: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case battery
        case lowBattery
        case criticalBattery
        case bluetooth
        case network
        case privacy
        case timer
        case processExit
        case keepAwake
        case listeningMode
    }

    private struct Entry: Sendable, Equatable {
        let priority: Int
        let order: UInt64
    }

    private var entries: [Kind: Entry] = [:]
    private var nextOrder: UInt64 = 0

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }

    public mutating func enqueue(_ kind: Kind, priority: Int) {
        nextOrder &+= 1
        entries[kind] = Entry(priority: priority, order: nextOrder)
    }

    public mutating func popNext() -> Kind? {
        guard let next = entries.max(by: { lhs, rhs in
            if lhs.value.priority != rhs.value.priority {
                return lhs.value.priority < rhs.value.priority
            }
            return lhs.value.order > rhs.value.order
        })?.key else { return nil }
        entries.removeValue(forKey: next)
        return next
    }

    public mutating func remove(_ kind: Kind) {
        entries.removeValue(forKey: kind)
    }

    public mutating func removeAll() {
        entries.removeAll(keepingCapacity: false)
    }
}
