import Foundation

/// A single local file or folder temporarily stowed inside the Notch Island Drop Shelf.
public struct NotchDropItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let fileName: String
    public let isDirectory: Bool
    public let fileSizeBytes: Int64?
    public let addedAt: Date

    public init(
        id: UUID = UUID(),
        url: URL,
        fileName: String? = nil,
        isDirectory: Bool = false,
        fileSizeBytes: Int64? = nil,
        addedAt: Date = Date()
    ) {
        let standardized = url.standardizedFileURL
        self.id = id
        self.url = standardized
        let resolvedName = (fileName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? standardized.lastPathComponent
        self.fileName = resolvedName.isEmpty ? standardized.path : resolvedName
        self.isDirectory = isDirectory
        self.fileSizeBytes = fileSizeBytes
        self.addedAt = addedAt
    }

    /// Standardized path key used for deduplication across repeated drops of the same item.
    public var canonicalPath: String {
        url.standardizedFileURL.path
    }
}

/// Pure bounded FIFO/LRU queue backing the Notch Drop Shelf.
/// Deduplicates repeated drops of the same file (promoting it to the front) and enforces a memory-safe cap.
public struct NotchDropShelfQueue: Equatable, Sendable {
    public static let maxItems = 12

    public private(set) var items: [NotchDropItem] = []

    public init(items: [NotchDropItem] = []) {
        self.items = Array(items.prefix(Self.maxItems))
    }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }
    public var urls: [URL] { items.map(\.url) }

    /// Inserts new items at the front of the shelf, deduplicating by canonical file path and capping to `maxItems`.
    /// Returns the number of newly added or promoted items.
    @discardableResult
    public mutating func add(_ incoming: [NotchDropItem]) -> Int {
        guard !incoming.isEmpty else { return 0 }
        var seenInBatch: Set<String> = []
        var uniqueBatch: [NotchDropItem] = []
        uniqueBatch.reserveCapacity(incoming.count)
        for item in incoming {
            let key = item.canonicalPath
            if seenInBatch.insert(key).inserted {
                uniqueBatch.append(item)
            }
        }
        items.removeAll { seenInBatch.contains($0.canonicalPath) }
        items.insert(contentsOf: uniqueBatch, at: 0)
        if items.count > Self.maxItems {
            items.removeLast(items.count - Self.maxItems)
        }
        return uniqueBatch.count
    }

    public mutating func remove(id: UUID) {
        items.removeAll { $0.id == id }
    }

    public mutating func remove(urls: [URL]) {
        let targets = Set(urls.map { $0.standardizedFileURL.path })
        guard !targets.isEmpty else { return }
        items.removeAll { targets.contains($0.canonicalPath) }
    }

    public mutating func clear() {
        items.removeAll(keepingCapacity: false)
    }
}
