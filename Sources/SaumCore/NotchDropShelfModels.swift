import CoreGraphics
import CryptoKit
import Foundation

/// A single local file or folder temporarily stowed inside the Notch Island Drop Shelf.
public struct NotchDropItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let fileName: String
    public let isDirectory: Bool
    public let fileSizeBytes: Int64?
    public let addedAt: Date
    /// True when this item points to a Saum-managed temporary staging file created from clipboard data.
    public let isManagedTempFile: Bool
    /// Optional content fingerprint used to deduplicate repeated clipboard pastes of the same image.
    public let contentHash: String?

    public init(
        id: UUID = UUID(),
        url: URL,
        fileName: String? = nil,
        isDirectory: Bool = false,
        fileSizeBytes: Int64? = nil,
        addedAt: Date = Date(),
        isManagedTempFile: Bool = false,
        contentHash: String? = nil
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
        self.isManagedTempFile = isManagedTempFile
        self.contentHash = contentHash
    }

    /// Standardized path key used for deduplication across repeated drops of the same item.
    public var canonicalPath: String {
        url.standardizedFileURL.path
    }
}

/// Pure bounded FIFO/LRU queue backing the Notch Drop Shelf.
/// Deduplicates repeated drops by canonical file path (or clipboard content hash) and enforces a memory-safe cap.
public struct NotchDropShelfQueue: Equatable, Sendable {
    public static let maxItems = 12

    public private(set) var items: [NotchDropItem] = []

    public init(items: [NotchDropItem] = []) {
        self.items = Array(items.prefix(Self.maxItems))
    }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }
    public var urls: [URL] { items.map(\.url) }

    /// Returns only the incoming URLs that can survive the queue's front-insert FIFO cap.
    /// `addReturningEvicted` keeps the first `maxItems` unique paths from each batch.
    public static func effectiveIncomingURLs(_ urls: [URL]) -> [URL] {
        guard !urls.isEmpty else { return [] }
        var seenPaths: Set<String> = []
        var effective: [URL] = []
        effective.reserveCapacity(min(urls.count, Self.maxItems))
        for url in urls {
            let standardized = url.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else { continue }
            effective.append(standardized)
            if effective.count == Self.maxItems { break }
        }
        return effective
    }

    /// Finds an already-stowed item matching the given clipboard content fingerprint.
    public func existingItem(matchingContentHash hash: String) -> NotchDropItem? {
        items.first { $0.contentHash == hash }
    }

    /// Inserts new items at the front of the shelf, deduplicating by canonical file path and content hash,
    /// capping to `maxItems`, and returning both the added count and any items evicted by the cap.
    @discardableResult
    public mutating func addReturningEvicted(_ incoming: [NotchDropItem]) -> (addedCount: Int, evicted: [NotchDropItem]) {
        guard !incoming.isEmpty else { return (0, []) }
        var seenPaths: Set<String> = []
        var seenHashes: Set<String> = []
        var uniqueBatch: [NotchDropItem] = []
        uniqueBatch.reserveCapacity(incoming.count)
        for item in incoming {
            let pathKey = item.canonicalPath
            if !seenPaths.insert(pathKey).inserted { continue }
            if let hash = item.contentHash, !seenHashes.insert(hash).inserted { continue }
            uniqueBatch.append(item)
        }
        items.removeAll { existing in
            if seenPaths.contains(existing.canonicalPath) { return true }
            if let h = existing.contentHash, seenHashes.contains(h) { return true }
            return false
        }
        items.insert(contentsOf: uniqueBatch, at: 0)
        var evicted: [NotchDropItem] = []
        if items.count > Self.maxItems {
            evicted = Array(items.suffix(items.count - Self.maxItems))
            items.removeLast(evicted.count)
        }
        return (uniqueBatch.count, evicted)
    }

    /// Inserts new items at the front of the shelf, deduplicating by canonical file path and capping to `maxItems`.
    /// Returns the number of newly added or promoted items.
    @discardableResult
    public mutating func add(_ incoming: [NotchDropItem]) -> Int {
        addReturningEvicted(incoming).addedCount
    }

    @discardableResult
    public mutating func remove(id: UUID) -> NotchDropItem? {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: idx)
    }

    public mutating func remove(urls: [URL]) {
        let targets = Set(urls.map { $0.standardizedFileURL.path })
        guard !targets.isEmpty else { return }
        items.removeAll { targets.contains($0.canonicalPath) }
    }

    @discardableResult
    public mutating func clear() -> [NotchDropItem] {
        let removed = items
        items.removeAll(keepingCapacity: false)
        return removed
    }
}

/// Pure helpers for clipboard image staging, naming, fingerprinting, and safe temp-file cleanup.
public enum NotchDropClipboardPlanner {
    public enum ImageFormat: Equatable, Sendable {
        case png
        case jpeg
        case gif
        case heic
        case webp

        public var fileExtension: String {
            switch self {
            case .png: "png"
            case .jpeg: "jpg"
            case .gif: "gif"
            case .heic: "heic"
            case .webp: "webp"
            }
        }
    }

    /// Upper size cap for a single pasted clipboard image payload (100 MB).
    public static let maxClipboardImageBytes = 100 * 1024 * 1024
    /// Minimum plausible header size for a valid encoded image.
    public static let minClipboardImageBytes = 16

    public static func contentFingerprint(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func suggestedFileName(
        format: ImageFormat,
        at date: Date,
        language: AppLanguage,
        collisionSuffix: String? = nil,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH-mm-ss"
        let stamp = formatter.string(from: date)
        let prefix = AppLanguage.resolveCode(for: language) == "zh-Hans" ? "剪贴板图片" : "Clipboard"
        if let suffix = collisionSuffix, !suffix.isEmpty {
            return "\(prefix)_\(stamp)_\(suffix).\(format.fileExtension)"
        }
        return "\(prefix)_\(stamp).\(format.fileExtension)"
    }

    /// Strictly verifies a URL belongs to Saum's clipboard staging directory before deleting it.
    public static func shouldDeleteManagedTempFile(
        url: URL,
        stagingDirectory: URL,
        isManagedTempFile: Bool
    ) -> Bool {
        guard isManagedTempFile, url.isFileURL else { return false }
        let filePath = url.standardizedFileURL.path
        var dirPath = stagingDirectory.standardizedFileURL.path
        if !dirPath.hasSuffix("/") { dirPath.append("/") }
        return filePath.hasPrefix(dirPath) && filePath.count > dirPath.count
    }
}

/// Tight hit-testing policy for the Notch Drop Shelf so external file drags only wake or drop
/// when intentionally brought onto the physical notch cutout or inside the visible open shelf card.
public enum NotchDropShelfHitPolicy {
    public static let collapsedHorizontalMargin: CGFloat = 14
    public static let collapsedBottomLip: CGFloat = 10
    public static let topBezelOverhang: CGFloat = 14
    public static let openCardMargin: CGFloat = 6

    /// True only when the dragged pointer is directly over the physical notch cutout (plus a tiny lip).
    public static func isPointerInCollapsedTriggerZone(
        point: CGPoint,
        notchCenterX: CGFloat,
        screenTopY: CGFloat,
        notchWidth: CGFloat,
        notchHeight: CGFloat
    ) -> Bool {
        let halfWidth = max(notchWidth, 120) * 0.5 + collapsedHorizontalMargin
        let verticalDepth = max(notchHeight, 28) + collapsedBottomLip
        return abs(point.x - notchCenterX) <= halfWidth
            && point.y >= screenTopY - verticalDepth
            && point.y <= screenTopY + topBezelOverhang
    }

    /// True only when the dragged pointer lies inside the visible black `.dropShelf` card silhouette,
    /// rejecting transparent canvas space outside the card so drops pass through to windows below.
    public static func isPointerInsideOpenDropShelf(
        point: CGPoint,
        centerX: CGFloat,
        screenTopY: CGFloat,
        islandWidth: CGFloat,
        islandHeight: CGFloat
    ) -> Bool {
        let halfWidth = max(islandWidth, 120) * 0.5 + openCardMargin
        let verticalDepth = max(islandHeight, 28) + openCardMargin
        return abs(point.x - centerX) <= halfWidth
            && point.y >= screenTopY - verticalDepth
            && point.y <= screenTopY + topBezelOverhang
    }
}
