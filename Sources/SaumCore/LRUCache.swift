import Foundation

/// Architecture: combines a key map with a doubly linked recency list for constant-time cache operations.
/// Invariants: head is most recent, tail is least recent, and links are cleared before eviction or teardown.
/// Troubleshooting: check list endpoints and map count when eviction order or retained nodes look incorrect.
/// O(1) bounded Least-Recently-Used cache with per-item eviction (avoids whole-table cache cliffs).
public final class LRUCache<Key: Hashable, Value> {
    private final class Node {
        let key: Key
        var value: Value
        var prev: Node?
        var next: Node?

        init(key: Key, value: Value) {
            self.key = key
            self.value = value
        }
    }

    public let capacity: Int
    private var map: [Key: Node] = [:]
    private var head: Node?
    private var tail: Node?

    public private(set) var hits: Int = 0
    public private(set) var misses: Int = 0
    public private(set) var evictions: Int = 0

    public var count: Int { map.count }

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        self.map.reserveCapacity(self.capacity)
    }

    public func get(_ key: Key) -> Value? {
        guard let node = map[key] else {
            misses += 1
            return nil
        }
        hits += 1
        moveToHead(node)
        return node.value
    }

    public func set(_ key: Key, value: Value) {
        if let existing = map[key] {
            existing.value = value
            moveToHead(existing)
            return
        }

        let node = Node(key: key, value: value)
        map[key] = node
        insertAtHead(node)

        if map.count > capacity, let lru = tail {
            removeNode(lru)
            map.removeValue(forKey: lru.key)
            evictions += 1
        }
    }

    public func removeAll(keepingCapacity: Bool = false) {
        // Break doubly-linked retain cycles explicitly before releasing nodes.
        var cursor = head
        while let current = cursor {
            let next = current.next
            current.prev = nil
            current.next = nil
            cursor = next
        }
        head = nil
        tail = nil
        map.removeAll(keepingCapacity: keepingCapacity)
    }

    deinit {
        removeAll(keepingCapacity: false)
    }

    private func insertAtHead(_ node: Node) {
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
        if tail == nil {
            tail = node
        }
    }

    private func removeNode(_ node: Node) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            head = next
        }
        if let next {
            next.prev = prev
        } else {
            tail = prev
        }
        node.prev = nil
        node.next = nil
    }

    private func moveToHead(_ node: Node) {
        guard head !== node else { return }
        removeNode(node)
        insertAtHead(node)
    }
}
