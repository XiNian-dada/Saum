import Foundation

/// Architecture: computes shelf selection, removal, undo restoration, and deferred file deletion decisions.
/// Invariants: duplicate paths and content hashes are not restored, queue capacity is respected, and readers protect files.
/// Troubleshooting: inspect reader counts and undo snapshots when a removed file cannot yet be deleted.
public struct NotchDropShelfSelection: Equatable, Sendable {
    public private(set) var selectedIDs: Set<UUID> = []

    public init() {}

    public mutating func click(id: UUID, extending: Bool) {
        if extending {
            if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
        } else {
            selectedIDs = [id]
        }
    }

    public mutating func retainExisting(in items: [NotchDropItem]) {
        selectedIDs.formIntersection(items.map(\.id))
    }

    public func selectedItems(in items: [NotchDropItem]) -> [NotchDropItem] {
        items.filter { selectedIDs.contains($0.id) }
    }

    public mutating func itemsForDrag(id: UUID, extending: Bool, in items: [NotchDropItem]) -> [NotchDropItem] {
        retainExisting(in: items)
        guard items.contains(where: { $0.id == id }) else { return [] }
        if !selectedIDs.contains(id) {
            if extending { selectedIDs.insert(id) } else { selectedIDs = [id] }
        }
        return selectedItems(in: items)
    }
}

public enum NotchDropShelfRemovalPlan {
    public static func removing(ids: Set<UUID>, from items: [NotchDropItem]) -> [NotchDropItem] {
        items.filter { !ids.contains($0.id) }
    }

    public static func removedItems(snapshot: [NotchDropItem], remaining: [NotchDropItem]) -> [NotchDropItem] {
        let remainingIDs = Set(remaining.map(\.id))
        return snapshot.filter { !remainingIDs.contains($0.id) }
    }

    public static func protectedPaths(active: [NotchDropItem], undoSnapshot: [NotchDropItem]) -> Set<String> {
        Set((active + undoSnapshot).map(\.canonicalPath))
    }

    public static func extending(snapshot: [NotchDropItem], current: [NotchDropItem]) -> [NotchDropItem] {
        let snapshotIDs = Set(snapshot.map(\.id))
        let newlyAdded = current.filter { !snapshotIDs.contains($0.id) }
        return newlyAdded + snapshot
    }

    public static func restoring(snapshot: [NotchDropItem], current: [NotchDropItem]) -> [NotchDropItem] {
        let activeIDs = Set(current.map(\.id))
        var paths = Set(current.map(\.canonicalPath))
        var hashes = Set(current.compactMap(\.contentHash))
        var available = NotchDropShelfQueue.maxItems - current.count
        return extending(snapshot: snapshot, current: current).filter { item in
            if activeIDs.contains(item.id) { return true }
            guard available > 0, !paths.contains(item.canonicalPath) else { return false }
            if let hash = item.contentHash, !hashes.insert(hash).inserted { return false }
            paths.insert(item.canonicalPath)
            available -= 1
            return true
        }
    }
}

public struct NotchDropShelfFileLifetime: Equatable, Sendable {
    private var readerCounts: [String: Int] = [:]
    public private(set) var pendingDeletion: Set<String> = []

    public init() {}

    public var protectedPaths: Set<String> { Set(readerCounts.keys) }

    public mutating func retain(paths: Set<String>) {
        for path in paths { readerCounts[path, default: 0] += 1 }
    }

    public mutating func keep(paths: Set<String>) {
        pendingDeletion.subtract(paths)
    }

    public mutating func requestDeletion(path: String) -> Bool {
        guard readerCounts[path] != nil else { return true }
        pendingDeletion.insert(path)
        return false
    }

    public mutating func release(paths: Set<String>) -> Set<String> {
        var deletable: Set<String> = []
        for path in paths {
            guard let count = readerCounts[path] else { continue }
            if count > 1 {
                readerCounts[path] = count - 1
            } else {
                readerCounts.removeValue(forKey: path)
                if pendingDeletion.remove(path) != nil { deletable.insert(path) }
            }
        }
        return deletable
    }
}
