import Foundation

public struct DownloadSelectionState: Equatable, Sendable {
    public private(set) var activeItems: [DownloadProgressItem] = []
    public private(set) var selectedID: String?
    public private(set) var recentCompletion: DownloadProgressItem?

    public init() {}

    public var selectedItem: DownloadProgressItem? {
        activeItems.first(where: { $0.id == selectedID }) ?? activeItems.first
    }

    @discardableResult
    public mutating func select(id: String) -> DownloadProgressItem? {
        guard let item = activeItems.first(where: { $0.id == id }) else { return nil }
        selectedID = id
        return item
    }

    public mutating func dismissRecentCompletion() {
        recentCompletion = nil
    }

    /// A hover gets one chance to recover a missed card, even if the file has since disappeared.
    public mutating func takeRecentCompletion(at now: Date, fileExists: (URL) -> Bool) -> DownloadProgressItem? {
        guard activeItems.isEmpty, let item = recentCompletion else { return nil }
        recentCompletion = nil
        guard (0...30).contains(now.timeIntervalSince(item.completedAt ?? item.updatedAt)),
              DownloadFileAccess.completedFileURL(for: item, allowsFileAccess: true, fileExists: fileExists) != nil else { return nil }
        return item
    }

    @discardableResult
    public mutating func update(active: [DownloadProgressItem], completed: [DownloadProgressItem],
                                displayed: DownloadProgressItem?) -> DownloadProgressItem? {
        activeItems = active.filter { $0.phase == .downloading }
        if let latest = completed.last(where: { $0.phase == .completed && !$0.isPreview }) {
            recentCompletion = latest
        }
        if let recentCompletion, activeItems.contains(where: { $0.destinationURL == recentCompletion.destinationURL }) {
            self.recentCompletion = nil
        }
        if !activeItems.contains(where: { $0.id == selectedID }) {
            selectedID = activeItems.first?.id
        }
        guard let displayed else { return nil }
        guard displayed.phase == .downloading else { return displayed }
        if let finished = completed.first(where: { $0.id == displayed.id && $0.startedAt == displayed.startedAt }) {
            return finished
        }
        if let updated = activeItems.first(where: { $0.id == displayed.id && $0.startedAt == displayed.startedAt }) {
            selectedID = updated.id
            return updated
        }
        return selectedItem
    }
}

public enum DownloadFileAccess {
    public static func completedFileURL(for item: DownloadProgressItem, allowsFileAccess: Bool,
                                        fileExists: (URL) -> Bool) -> URL? {
        guard allowsFileAccess, !item.isPreview, item.phase == .completed,
              item.destinationURL.isFileURL, fileExists(item.destinationURL) else { return nil }
        return item.destinationURL
    }

    public static func folderURL(for item: DownloadProgressItem, allowsFileAccess: Bool) -> URL? {
        guard allowsFileAccess, !item.isPreview, item.folderURL.isFileURL else { return nil }
        return item.folderURL
    }
}
