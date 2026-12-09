import Foundation

public struct OrderedUniqueFIFO<Element: Hashable & Sendable>: Sendable {
    private var ordered: [Element] = []
    private var members: Set<Element> = []
    public let capacity: Int

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    @discardableResult
    public mutating func insert(_ element: Element) -> Element? {
        guard members.insert(element).inserted else { return nil }
        ordered.append(element)
        guard ordered.count > capacity else { return nil }
        let removed = ordered.removeFirst()
        members.remove(removed)
        return removed
    }

    public func contains(_ element: Element) -> Bool {
        members.contains(element)
    }

    public mutating func removeAll() {
        ordered.removeAll(keepingCapacity: false)
        members.removeAll(keepingCapacity: false)
    }
}
