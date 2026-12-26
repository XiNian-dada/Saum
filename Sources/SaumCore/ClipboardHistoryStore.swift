import Foundation

import CryptoKit
import SQLite3

/// Architecture: provides actor-isolated SQLite history with WAL protection and content-addressed image blobs.
/// Invariants: mutations use transactions, blob names are validated, and unreferenced files are removed after commit.
/// Troubleshooting: check SQLite errors and WAL permissions, then compare item references with the blob directory.
private final class SQLiteConnectionBox {
    var pointer: OpaquePointer?
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    func close() {
        if let pointer {
            sqlite3_close_v2(pointer)
            self.pointer = nil
        }
    }
    deinit { close() }
}

public actor ClipboardHistoryStore: ClipboardHistoryStoring, ClipboardBlobCleanupRetrying {
    // Standard Swift mapping for C SQLITE_TRANSIENT ((sqlite3_destructor_type)-1).
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static let summarySelectPrefix =
        "SELECT COALESCE(summary_payload, payload), (rtf_data IS NOT NULL), (html_data IS NOT NULL) FROM items"
    static let upsertSearchSQL = """
        INSERT INTO item_search (item_id, kind, pinned, last_used_at, search_text) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(item_id) DO UPDATE SET kind=excluded.kind, pinned=excluded.pinned,
            last_used_at=excluded.last_used_at, search_text=excluded.search_text
        """

    private let directoryURL: URL
    private var connectionBox: SQLiteConnectionBox?
    private var walHardened = false
    private var cachedDiskUsageBytes: Int64?
    private var pendingBlobCleanup = false
    private var needsSummaryBackfill = true
    private var handle: OpaquePointer? { connectionBox?.pointer }
    private var blobsURL: URL { directoryURL.appendingPathComponent("blobs", isDirectory: true) }
    private let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    private enum StoreError: Error {
        case sqlite(String)
        case invalidImage
        case invalidItem
        case restoreNotPersisted
        case blobDirectoryUnreadable(String)
    }

    enum SQLValue {
        case text(String?)
        case int(Int64)
        case double(Double)
        case blob(Data?)
    }

    public static func defaultStorageDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Saum/Clipboard", isDirectory: true)
    }

    public init(directoryURL: URL = ClipboardHistoryStore.defaultStorageDirectory()) {
        self.directoryURL = directoryURL
    }

    public func openIfNeeded() throws {
        guard handle == nil else { return }
        let manager = FileManager.default
        for directory in [directoryURL, blobsURL] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        let path = directoryURL.appendingPathComponent("history.sqlite3").path
        if !manager.fileExists(atPath: path) {
            guard manager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw StoreError.invalidItem }
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let connection { sqlite3_close_v2(connection) }
            throw StoreError.sqlite(message)
        }
        connectionBox = SQLiteConnectionBox(connection)
        do {
            sqlite3_busy_timeout(connection, 2_000)
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=NORMAL")
            try execute("PRAGMA foreign_keys = ON")
            try execute("""
                CREATE TABLE IF NOT EXISTS items (
                    id TEXT PRIMARY KEY, content_hash TEXT NOT NULL UNIQUE, last_used_at REAL NOT NULL,
                    pinned INTEGER NOT NULL, blob_filename TEXT, payload BLOB NOT NULL
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS items_content_hash ON items(content_hash)")
            for column in ["rtf_data", "html_data", "summary_payload"] {
                let exists = try withStatement(
                    "SELECT name FROM pragma_table_info('items') WHERE name = ?",
                    values: [.text(column)]
                ) { sqlite3_step($0) == SQLITE_ROW }
                if !exists { try execute("ALTER TABLE items ADD COLUMN \(column) BLOB") }
            }
            try execute("CREATE INDEX IF NOT EXISTS items_last_used_at ON items(last_used_at DESC)")
            // Let background reads stop at the first page without sorting the entire history.
            try execute("CREATE INDEX IF NOT EXISTS items_panel_order ON items(pinned DESC, last_used_at DESC, id)")
            try execute("""
                CREATE TABLE IF NOT EXISTS item_search (
                    item_id TEXT PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL, pinned INTEGER NOT NULL, last_used_at REAL NOT NULL, search_text TEXT NOT NULL
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS item_search_kind ON item_search(kind, pinned DESC, last_used_at DESC, item_id)")
            try synchronizeSearchIndexIfNeeded()
            try backfillSummaryPayloadBatch()
            hardenDatabasePermissions()
            do {
                try removeOrphanBlobsAndMeasure()
                pendingBlobCleanup = false
            } catch {
                // Keep the database usable when orphan cleanup must be retried.
                pendingBlobCleanup = true
                cachedDiskUsageBytes = nil
            }
        } catch {
            close()
            throw error
        }
    }

    public func loadRecent(limit: Int = 500) throws -> [ClipboardItem] {
        try openIfNeeded()
        return try rows("SELECT payload, rtf_data, html_data FROM items ORDER BY pinned DESC, last_used_at DESC, id LIMIT ?",
                        values: [.int(Int64(max(0, limit)))])
    }

    public func loadRecentSummaries(limit: Int = 500) throws -> [ClipboardItem] {
        try openIfNeeded()
        try backfillSummaryPayloadBatch()
        let sql = "\(Self.summarySelectPrefix) ORDER BY pinned DESC, last_used_at DESC, id LIMIT ?"
        return try rows(sql, values: [.int(Int64(max(0, limit)))], summariesOnly: true)
    }

    public func loadPanelSummaries(unpinnedLimit: Int) throws -> [ClipboardItem] {
        try openIfNeeded()
        try backfillSummaryPayloadBatch()
        let pinnedRows = try rows("\(Self.summarySelectPrefix) WHERE pinned = 1 ORDER BY last_used_at DESC, id", summariesOnly: true)
        let clampedUnpinned = max(0, unpinnedLimit)
        guard clampedUnpinned > 0 else { return pinnedRows }
        let unpinnedRows = try rows(
            "\(Self.summarySelectPrefix) WHERE pinned = 0 ORDER BY last_used_at DESC, id LIMIT ?",
            values: [.int(Int64(clampedUnpinned))],
            summariesOnly: true
        )
        return pinnedRows + unpinnedRows
    }

    public func loadFullItem(id: UUID) throws -> ClipboardItem? {
        try openIfNeeded()
        return try rows("SELECT payload, rtf_data, html_data FROM items WHERE id = ? LIMIT 1",
                        values: [.text(id.uuidString)]).first
    }

    @discardableResult
    public func upsert(
        _ item: ClipboardItem, imageData: Data? = nil, maxUnpinnedCount: Int = 200,
        maxImageDiskBytes: Int = ClipboardCaptureLimits.maxTotalImageDiskBytes
    ) throws -> ClipboardItem {
        try persist(item, imageData: imageData, maxUnpinnedCount: maxUnpinnedCount, maxImageDiskBytes: maxImageDiskBytes, restoring: false)
    }

    private func persist(
        _ item: ClipboardItem, imageData: Data?, maxUnpinnedCount: Int, maxImageDiskBytes: Int, restoring: Bool
    ) throws -> ClipboardItem {
        let item = item.withRichFormatting(rtfData: item.rtfData, htmlData: item.htmlData)
        try openIfNeeded()
        try execute("BEGIN IMMEDIATE")
        var newlyWritten: URL?
        let persisted: ClipboardItem
        let pruned: BlobPruneResult
        do {
            let existingSQL = "SELECT payload, (rtf_data IS NOT NULL), (html_data IS NOT NULL) FROM items WHERE content_hash = ?"
            let existing = try rows(existingSQL, values: [.text(item.contentHash)], booleanRichFlags: true).first
            let stored = existing.map { previous in
                let searchText: String
                if previous.sourceAppName == item.sourceAppName && previous.sourceAppBundleID == item.sourceAppBundleID {
                    searchText = previous.normalizedSearchText
                } else {
                    let previewSource = previous.kind == .file
                        ? previous.filePaths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
                        : previous.previewText
                    searchText = ClipboardItem.makeNormalizedSearchText(
                        textContent: previous.textContent,
                        previewText: previewSource,
                        filePaths: previous.filePaths,
                        sourceAppName: item.sourceAppName,
                        sourceAppBundleID: item.sourceAppBundleID
                    )
                }
                let lastUsedAt = restoring ? max(previous.lastUsedAt, item.lastUsedAt) : item.lastUsedAt
                return ClipboardItem(id: previous.id, kind: previous.kind, createdAt: previous.createdAt, lastUsedAt: lastUsedAt,
                              isPinned: restoring ? item.isPinned : previous.isPinned,
                              sourceAppName: item.sourceAppName, sourceAppBundleID: item.sourceAppBundleID,
                              textContent: previous.textContent, previewText: previous.previewText,
                              normalizedSearchText: searchText, filePaths: previous.filePaths,
                              imageBlobFilename: previous.imageBlobFilename, imageWidth: previous.imageWidth,
                              imageHeight: previous.imageHeight, imageByteCount: previous.imageByteCount,
                              contentHash: previous.contentHash, characterCount: previous.characterCount, colorHex: previous.colorHex,
                              hasStoredRichFormatting: previous.hasStoredRichFormatting)
                    .withRichFormatting(rtfData: item.rtfData, htmlData: item.htmlData)
            } ?? item
            if stored.kind == .image {
                guard let name = stored.imageBlobFilename, validFilename(name), name.hasPrefix(stored.contentHash + ".") else {
                    throw StoreError.invalidImage
                }
                let destination = blobsURL.appendingPathComponent(name)
                if let imageData {
                    let hash = SHA256.hash(data: imageData).map { String(format: "%02x", $0) }.joined()
                    guard !imageData.isEmpty, imageData.count <= ClipboardCaptureLimits.maxImageBytes,
                          hash == stored.contentHash, stored.imageByteCount == imageData.count else { throw StoreError.invalidImage }
                    if !FileManager.default.fileExists(atPath: destination.path) {
                        try imageData.write(to: destination, options: [.atomic])
                        newlyWritten = destination
                    }
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                } else if !FileManager.default.fileExists(atPath: destination.path) {
                    throw StoreError.invalidImage
                }
            } else if stored.imageBlobFilename != nil {
                throw StoreError.invalidItem
            }
            try save(stored)
            pruned = try prune(
                maxUnpinnedCount: maxUnpinnedCount, maxImageDiskBytes: maxImageDiskBytes,
                forceImageCheck: stored.kind == .image, protecting: restoring ? stored.id : nil
            )
            if restoring {
                guard let confirmed = try loadFullItem(id: stored.id),
                      confirmed.contentHash == item.contentHash, confirmed.isPinned == item.isPinned else {
                    throw StoreError.restoreNotPersisted
                }
                persisted = confirmed
            } else {
                persisted = stored
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            if let newlyWritten { try? FileManager.default.removeItem(at: newlyWritten) }
            cachedDiskUsageBytes = nil
            throw error
        }
        if !walHardened { hardenDatabasePermissions() }
        if pruned.scanned != nil || pruned.evictedBlobs {
            try finishBlobCleanup(preScanned: pruned.scanned, restoredItemID: restoring ? persisted.id : nil)
        }
        return persisted
    }

    @discardableResult
    public func togglePin(id: UUID, maxUnpinnedCount: Int = Int.max) throws -> Bool {
        try openIfNeeded()
        let sql = "SELECT payload, (rtf_data IS NOT NULL), (html_data IS NOT NULL) FROM items WHERE id = ?"
        guard var item = try rows(sql, values: [.text(id.uuidString)], booleanRichFlags: true).first else { return false }
        item.isPinned.toggle()
        try updateMetadata(item, maxUnpinnedCount: item.isPinned ? nil : max(0, maxUnpinnedCount))
        return item.isPinned
    }

    public func touchUsed(id: UUID, at date: Date = Date()) throws {
        try openIfNeeded()
        let sql = "SELECT payload, (rtf_data IS NOT NULL), (html_data IS NOT NULL) FROM items WHERE id = ?"
        guard var item = try rows(sql, values: [.text(id.uuidString)], booleanRichFlags: true).first else { return }
        item.lastUsedAt = date
        try updateMetadata(item)
    }

    public func delete(id: UUID) throws {
        try openIfNeeded()
        try execute("DELETE FROM items WHERE id = ?", values: [.text(id.uuidString)])
        try finishBlobCleanup()
    }

    public func clearUnpinned() throws {
        try openIfNeeded()
        try execute("DELETE FROM items WHERE pinned = 0")
        try finishBlobCleanup()
    }

    public func clearAll() throws {
        try openIfNeeded()
        try execute("DELETE FROM items")
        try finishBlobCleanup()
    }

    public func restoreDeletedItem(
        _ item: ClipboardItem, imageData: Data?, maxUnpinnedCount: Int,
        maxImageDiskBytes: Int = ClipboardCaptureLimits.maxTotalImageDiskBytes, before deadline: ContinuousClock.Instant? = nil
    ) throws -> ClipboardItem {
        try Task.checkCancellation()
        if let deadline, ContinuousClock.now >= deadline { throw CancellationError() }
        guard item.isPinned || maxUnpinnedCount > 0 else { throw StoreError.restoreNotPersisted }
        return try persist(
            item, imageData: imageData, maxUnpinnedCount: maxUnpinnedCount, maxImageDiskBytes: maxImageDiskBytes, restoring: true
        )
    }

    public func retryPendingBlobCleanup() async throws {
        guard pendingBlobCleanup else { return }
        try openIfNeeded()
        try removeOrphanBlobsAndMeasure()
        pendingBlobCleanup = false
    }

    public func pruneToLimits(
        maxUnpinnedCount: Int,
        maxImageDiskBytes: Int = ClipboardCaptureLimits.maxTotalImageDiskBytes
    ) throws {
        try openIfNeeded()
        try execute("BEGIN IMMEDIATE")
        var databaseCommitted = false
        do {
            let pruned = try prune(maxUnpinnedCount: max(0, maxUnpinnedCount),
                                   maxImageDiskBytes: max(0, maxImageDiskBytes), forceImageCheck: true)
            try execute("COMMIT")
            databaseCommitted = true
            try finishBlobCleanup(preScanned: pruned.scanned)
        } catch {
            if databaseCommitted {
                pendingBlobCleanup = true
                cachedDiskUsageBytes = nil
                throw ClipboardCommittedMutationError()
            }
            try? execute("ROLLBACK")
            cachedDiskUsageBytes = nil
            throw error
        }
    }

    public func loadImageData(blobFilename: String) -> Data? {
        guard validFilename(blobFilename) else { return nil }
        let url = blobsURL.appendingPathComponent(blobFilename)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= ClipboardCaptureLimits.maxImageBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    public func diskUsageBytes() -> Int64 {
        if let cachedDiskUsageBytes { return cachedDiskUsageBytes }
        let total: Int64
        do {
            total = try scanBlobSizes().values.reduce(0, +)
        } catch {
            pendingBlobCleanup = true
            return 0
        }
        cachedDiskUsageBytes = total
        return total
    }

    public func close() {
        connectionBox?.close()
        connectionBox = nil
        walHardened = false
        cachedDiskUsageBytes = nil
        needsSummaryBackfill = true
    }

    private func hardenDatabasePermissions() {
        let manager = FileManager.default
        let basePath = directoryURL.appendingPathComponent("history.sqlite3").path
        let walPath = basePath + "-wal"
        let shmPath = basePath + "-shm"
        for path in [basePath, walPath, shmPath] where manager.fileExists(atPath: path) {
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
        if manager.fileExists(atPath: walPath) {
            walHardened = true
        }
    }

    private func validFilename(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("..") && !name.contains("\0")
    }

    private func save(_ item: ClipboardItem) throws {
        let bounded = item.withRichFormatting(rtfData: item.rtfData, htmlData: item.htmlData)
        let payload = try encoder.encode(bounded.withRichFormatting(rtfData: nil, htmlData: nil))
        let summary = try encoder.encode(bounded.lightweightSummary())
        let sql = """
            INSERT INTO items (id, content_hash, last_used_at, pinned, blob_filename, payload, summary_payload, rtf_data, html_data)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET last_used_at=excluded.last_used_at, pinned=excluded.pinned,
                payload=excluded.payload, summary_payload=excluded.summary_payload,
                rtf_data=excluded.rtf_data, html_data=excluded.html_data
            """
        let lastUsedAt = bounded.lastUsedAt.timeIntervalSince1970
        let pinnedFlag: Int64 = bounded.isPinned ? 1 : 0
        try execute(sql, values: [
            .text(bounded.id.uuidString), .text(bounded.contentHash),
            .double(lastUsedAt), .int(pinnedFlag),
            .text(bounded.imageBlobFilename), .blob(payload), .blob(summary),
            .blob(bounded.rtfData), .blob(bounded.htmlData)
        ])
        try execute(Self.upsertSearchSQL, values: [
            .text(bounded.id.uuidString), .text(bounded.kind.rawValue),
            .int(pinnedFlag), .double(lastUsedAt), .text(bounded.normalizedSearchText)
        ])
    }

    private func updateMetadata(_ item: ClipboardItem, maxUnpinnedCount: Int? = nil) throws {
        let payload = try encoder.encode(item.withRichFormatting(rtfData: nil, htmlData: nil))
        let summary = try encoder.encode(item.lightweightSummary())
        let lastUsedAt = item.lastUsedAt.timeIntervalSince1970
        let pinnedFlag: Int64 = item.isPinned ? 1 : 0
        try execute("BEGIN IMMEDIATE")
        var databaseCommitted = false
        do {
            try execute(
                "UPDATE items SET last_used_at = ?, pinned = ?, payload = ?, summary_payload = ? WHERE id = ?",
                values: [.double(lastUsedAt), .int(pinnedFlag), .blob(payload), .blob(summary), .text(item.id.uuidString)]
            )
            try execute(
                "UPDATE item_search SET pinned = ?, last_used_at = ? WHERE item_id = ?",
                values: [.int(pinnedFlag), .double(lastUsedAt), .text(item.id.uuidString)]
            )
            let pruned = try maxUnpinnedCount.map {
                try prune(
                    maxUnpinnedCount: max(0, $0), maxImageDiskBytes: ClipboardCaptureLimits.maxTotalImageDiskBytes,
                    forceImageCheck: false
                )
            }
            try execute("COMMIT")
            databaseCommitted = true
            if let scanned = pruned?.scanned {
                try finishBlobCleanup(preScanned: scanned)
            } else if pruned?.evictedBlobs == true {
                try finishBlobCleanup()
            }
        } catch {
            if databaseCommitted {
                pendingBlobCleanup = true
                cachedDiskUsageBytes = nil
                throw ClipboardCommittedMutationError()
            }
            try? execute("ROLLBACK")
            throw error
        }
    }

    private typealias BlobPruneResult = (scanned: [URL: Int64]?, evictedBlobs: Bool)

    private func prune(
        maxUnpinnedCount: Int, maxImageDiskBytes: Int, forceImageCheck: Bool, protecting itemID: UUID? = nil
    ) throws -> BlobPruneResult {
        let maximumCount = Int64(max(0, maxUnpinnedCount))
        guard let unpinnedCount = try queryRows("SELECT COUNT(*) FROM items WHERE pinned = 0", map: {
            sqlite3_column_int64($0, 0)
        }).first else { throw failure() }
        let excessCount = max(0, unpinnedCount - maximumCount)
        var evictedBlobs = false
        if excessCount > 0 {
            let sql = "SELECT id, blob_filename FROM items WHERE pinned = 0 AND id IS NOT ? ORDER BY last_used_at ASC, id ASC LIMIT ?"
            let ids = try queryRows(sql, values: [.text(itemID?.uuidString), .int(excessCount)]) { statement in
                evictedBlobs = sqlite3_column_type(statement, 1) != SQLITE_NULL || evictedBlobs
                return try stringColumn(0, from: statement)
            }
            for id in ids { try execute("DELETE FROM items WHERE id = ?", values: [.text(id)]) }
        }

        let maximumImageBytes = Int64(max(0, maxImageDiskBytes))
        let shouldCheckImages = forceImageCheck || cachedDiskUsageBytes == nil
            || (cachedDiskUsageBytes ?? 0) > maximumImageBytes
        guard shouldCheckImages else { return (nil, evictedBlobs) }

        let sql = "SELECT id, pinned, blob_filename FROM items WHERE blob_filename IS NOT NULL ORDER BY last_used_at ASC, id ASC"
        let imageItems = try queryRows(sql) { statement in
            (
                id: try stringColumn(0, from: statement),
                isPinned: sqlite3_column_int(statement, 1) != 0,
                filename: try stringColumn(2, from: statement)
            )
        }

        let scanned = try scanBlobSizes()
        var sizes: [String: Int64] = [:]
        sizes.reserveCapacity(scanned.count)
        for (url, size) in scanned { sizes[url.lastPathComponent] = size }
        var references = Dictionary(grouping: imageItems.map(\.filename), by: { $0 }).mapValues(\.count)
        var bytes = references.reduce(Int64(0)) { $0 + (sizes[$1.key] ?? 0) }
        for item in imageItems where bytes > maximumImageBytes && !item.isPinned && item.id != itemID?.uuidString {
            try execute("DELETE FROM items WHERE id = ?", values: [.text(item.id)])
            evictedBlobs = true
            references[item.filename, default: 0] -= 1
            if references[item.filename] == 0 { bytes -= sizes[item.filename] ?? 0 }
        }
        if bytes > maximumImageBytes,
           imageItems.contains(where: { !$0.isPinned && $0.id == itemID?.uuidString }) {
            throw StoreError.restoreNotPersisted
        }
        return (scanned, evictedBlobs)
    }

    private func scanBlobSizes() throws -> [URL: Int64] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: blobsURL, includingPropertiesForKeys: keys)
        } catch {
            throw StoreError.blobDirectoryUnreadable(error.localizedDescription)
        }
        var sizes: [URL: Int64] = [:]
        sizes.reserveCapacity(urls.count)
        for url in urls {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: Set(keys))
            } catch {
                throw StoreError.blobDirectoryUnreadable(error.localizedDescription)
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            sizes[url] = Int64(values.fileSize ?? 0)
        }
        return sizes
    }

    private func removeOrphanBlobsAndMeasure(preScanned: [URL: Int64]? = nil) throws {
        let files: [URL: Int64]
        if let preScanned {
            files = preScanned
        } else {
            files = try scanBlobSizes()
        }
        guard !files.isEmpty else {
            cachedDiskUsageBytes = 0
            return
        }
        let references = Set(try queryRows(
            "SELECT DISTINCT blob_filename FROM items WHERE blob_filename IS NOT NULL"
        ) { try stringColumn(0, from: $0) })
        var remainingBytes: Int64 = 0
        for (url, size) in files {
            if references.contains(url.lastPathComponent) {
                remainingBytes += size
            } else {
                try FileManager.default.removeItem(at: url)
            }
        }
        cachedDiskUsageBytes = remainingBytes
    }

    private func finishBlobCleanup(preScanned: [URL: Int64]? = nil, restoredItemID: UUID? = nil) throws {
        do {
            try removeOrphanBlobsAndMeasure(preScanned: preScanned)
            pendingBlobCleanup = false
        } catch {
            pendingBlobCleanup = true
            cachedDiskUsageBytes = nil
            throw ClipboardCommittedMutationError(restoredItemID: restoredItemID)
        }
    }

    func backfillSummaryPayloadBatch() throws {
        guard needsSummaryBackfill else { return }
        let limit = 64
        let byteBudget = 2 * 1024 * 1024
        let sql = "SELECT id, payload, rtf_data IS NOT NULL OR html_data IS NOT NULL FROM items WHERE summary_payload IS NULL LIMIT ?"
        var summaries: [(id: String, payload: Data)] = []
        var hasMore = true
        try withStatement(sql, values: [.int(Int64(limit))]) { statement in
            var bytes = 0
            while summaries.count < limit {
                switch sqlite3_step(statement) {
                case SQLITE_DONE:
                    hasMore = false
                    return
                case SQLITE_ROW:
                    let size = Int(sqlite3_column_bytes(statement, 1))
                    if !summaries.isEmpty, bytes + size > byteBudget { return }
                    guard let payload = dataColumn(1, from: statement) else { throw failure() }
                    let item = try decoder.decode(ClipboardItem.self, from: payload)
                    let hasRich = item.hasRichFormatting || sqlite3_column_int(statement, 2) != 0
                    let summary = try encoder.encode(item.withStoredRichFormatting(hasRich).lightweightSummary())
                    summaries.append((id: try stringColumn(0, from: statement), payload: summary))
                    bytes += size
                default:
                    throw failure()
                }
            }
        }
        guard !summaries.isEmpty else {
            needsSummaryBackfill = false
            return
        }
        try execute("BEGIN IMMEDIATE")
        do {
            for row in summaries {
                try execute(
                    "UPDATE items SET summary_payload = ? WHERE id = ? AND summary_payload IS NULL",
                    values: [.blob(row.payload), .text(row.id)]
                )
            }
            try execute("COMMIT")
            needsSummaryBackfill = hasMore
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func rows(
        _ sql: String,
        values: [SQLValue] = [],
        summariesOnly: Bool = false,
        booleanRichFlags: Bool = false
    ) throws -> [ClipboardItem] {
        try queryRows(sql, values: values) { statement in
            guard let data = dataColumn(0, from: statement) else { throw failure() }
            let decoded = try decoder.decode(ClipboardItem.self, from: data)
            let item: ClipboardItem
            if summariesOnly || booleanRichFlags {
                let hasRich = sqlite3_column_int(statement, 1) != 0 || sqlite3_column_int(statement, 2) != 0
                item = decoded.withStoredRichFormatting(decoded.hasRichFormatting || hasRich)
            } else {
                let rtfData = dataColumn(
                    1, from: statement, maximumBytes: ClipboardCaptureLimits.maxRichRepresentationBytes
                )
                let htmlData = dataColumn(
                    2, from: statement, maximumBytes: ClipboardCaptureLimits.maxRichRepresentationBytes
                )
                item = decoded.withRichFormatting(rtfData: rtfData, htmlData: htmlData)
            }
            return summariesOnly ? item.lightweightSummary() : item
        }
    }

    func execute(_ sql: String, values: [SQLValue] = []) throws {
        try withStatement(sql, values: values) { statement in
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW { result = sqlite3_step(statement) }
            guard result == SQLITE_DONE else { throw failure() }
        }
    }

    /// Maps one prepared statement so row order and the single-query fetch path stay intact.
    private func queryRows<Value>(
        _ sql: String,
        values: [SQLValue] = [],
        map: (OpaquePointer) throws -> Value
    ) throws -> [Value] {
        try withStatement(sql, values: values) { statement in
            var rows: [Value] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: rows.append(try map(statement))
                case SQLITE_DONE: return rows
                default: throw failure()
                }
            }
        }
    }

    func withStatement<Value>(
        _ sql: String,
        values: [SQLValue] = [],
        perform: (OpaquePointer) throws -> Value
    ) throws -> Value {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        return try perform(statement)
    }

    func stringColumn(_ index: Int32, from statement: OpaquePointer) throws -> String {
        guard let value = sqlite3_column_text(statement, index) else { throw failure() }
        return String(cString: value)
    }

    func dataColumn(
        _ index: Int32,
        from statement: OpaquePointer,
        maximumBytes: Int? = nil
    ) -> Data? {
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count > 0, maximumBytes.map({ count <= $0 }) ?? true,
              let value = sqlite3_column_blob(statement, index) else { return nil }
        return Data(bytes: value, count: count)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return statement
    }

    func bind(_ values: [SQLValue], to statement: OpaquePointer) throws {
        for (offset, value) in values.enumerated() {
            let result = switch value {
            case let .text(value):
                if let value {
                    bindText(value, at: Int32(offset + 1), to: statement)
                } else {
                    sqlite3_bind_null(statement, Int32(offset + 1))
                }
            case let .int(value):
                sqlite3_bind_int64(statement, Int32(offset + 1), value)
            case let .double(value):
                sqlite3_bind_double(statement, Int32(offset + 1), value)
            case let .blob(data):
                if let data {
                    data.withUnsafeBytes {
                        sqlite3_bind_blob(statement, Int32(offset + 1), $0.baseAddress, Int32($0.count), Self.sqliteTransient)
                    }
                } else {
                    sqlite3_bind_null(statement, Int32(offset + 1))
                }
            }
            guard result == SQLITE_OK else { throw failure() }
        }
    }

    private func bindText(_ value: String, at index: Int32, to statement: OpaquePointer) -> Int32 {
        let utf8 = Array(value.utf8)
        if utf8.isEmpty {
            var emptyByte: CChar = 0
            return sqlite3_bind_text(statement, index, &emptyByte, 0, Self.sqliteTransient)
        }
        return utf8.withUnsafeBytes { raw in
            let pointer = raw.baseAddress?.assumingMemoryBound(to: CChar.self)
            return sqlite3_bind_text(statement, index, pointer, Int32(raw.count), Self.sqliteTransient)
        }
    }

    func failure() -> any Error {
        StoreError.sqlite(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "database closed")
    }
}
