import Foundation
import CryptoKit
import SQLite3

private final class SQLiteConnectionBox {
    var pointer: OpaquePointer?

    init(_ pointer: OpaquePointer) {
        self.pointer = pointer
    }

    func close() {
        if let pointer {
            sqlite3_close_v2(pointer)
            self.pointer = nil
        }
    }

    deinit {
        close()
    }
}

public actor ClipboardHistoryStore: ClipboardHistoryStoring {
    // Standard Swift mapping for C SQLITE_TRANSIENT ((sqlite3_destructor_type)-1).
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let directoryURL: URL
    private var connectionBox: SQLiteConnectionBox?
    private var walHardened = false
    private var handle: OpaquePointer? { connectionBox?.pointer }
    private var blobsURL: URL { directoryURL.appendingPathComponent("blobs", isDirectory: true) }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private enum StoreError: Error {
        case sqlite(String)
        case invalidImage
        case invalidItem
    }

    private enum SQLValue {
        case text(String?)
        case int(Int64)
        case double(Double)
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
            try execute("""
                CREATE TABLE IF NOT EXISTS items (
                    id TEXT PRIMARY KEY, content_hash TEXT NOT NULL UNIQUE, last_used_at REAL NOT NULL,
                    pinned INTEGER NOT NULL, blob_filename TEXT, payload BLOB NOT NULL
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS items_content_hash ON items(content_hash)")
            for column in ["rtf_data", "html_data"] {
                let statement = try prepare("SELECT name FROM pragma_table_info('items') WHERE name = ?")
                try bind([.text(column)], to: statement)
                let exists = sqlite3_step(statement) == SQLITE_ROW
                sqlite3_finalize(statement)
                if !exists { try execute("ALTER TABLE items ADD COLUMN \(column) BLOB") }
            }
            try execute("CREATE INDEX IF NOT EXISTS items_last_used_at ON items(last_used_at DESC)")
            hardenDatabasePermissions()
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
        return try rows("SELECT payload, rtf_data, html_data FROM items ORDER BY pinned DESC, last_used_at DESC, id LIMIT ?",
                        values: [.int(Int64(max(0, limit)))], summariesOnly: true)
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
        let item = item.withRichFormatting(rtfData: item.rtfData, htmlData: item.htmlData)
        try openIfNeeded()
        try execute("BEGIN IMMEDIATE")
        var newlyWritten: URL?
        do {
        let existing = try rows("SELECT payload, rtf_data, html_data FROM items WHERE content_hash = ?", values: [.text(item.contentHash)]).first
            let stored = existing.map { previous in
                ClipboardItem(id: previous.id, kind: previous.kind, createdAt: previous.createdAt, lastUsedAt: item.lastUsedAt,
                              isPinned: previous.isPinned, sourceAppName: item.sourceAppName, sourceAppBundleID: item.sourceAppBundleID,
                              textContent: previous.textContent, previewText: previous.previewText,
                              normalizedSearchText: previous.normalizedSearchText, filePaths: previous.filePaths,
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
            try prune(maxUnpinnedCount: max(0, maxUnpinnedCount), maxImageDiskBytes: max(0, maxImageDiskBytes))
            try execute("COMMIT")
            newlyWritten = nil
            if !walHardened {
                hardenDatabasePermissions()
            }
            try removeOrphanBlobs()
            return stored
        } catch {
            try? execute("ROLLBACK")
            if let newlyWritten { try? FileManager.default.removeItem(at: newlyWritten) }
            throw error
        }
    }

    @discardableResult
    public func togglePin(id: UUID) throws -> Bool {
        try openIfNeeded()
        guard var item = try rows("SELECT payload, rtf_data, html_data FROM items WHERE id = ?", values: [.text(id.uuidString)]).first else { return false }
        item.isPinned.toggle()
        try save(item)
        return item.isPinned
    }

    public func touchUsed(id: UUID, at date: Date = Date()) throws {
        try openIfNeeded()
        guard var item = try rows("SELECT payload, rtf_data, html_data FROM items WHERE id = ?", values: [.text(id.uuidString)]).first else { return }
        item.lastUsedAt = date
        try save(item)
    }

    public func delete(id: UUID) throws {
        try openIfNeeded()
        try execute("DELETE FROM items WHERE id = ?", values: [.text(id.uuidString)])
        try removeOrphanBlobs()
    }

    public func clearUnpinned() throws {
        try openIfNeeded()
        try execute("DELETE FROM items WHERE pinned = 0")
        try removeOrphanBlobs()
    }

    public func clearAll() throws {
        try openIfNeeded()
        try execute("DELETE FROM items")
        try removeOrphanBlobs()
    }

    public func pruneToLimits(
        maxUnpinnedCount: Int,
        maxImageDiskBytes: Int = ClipboardCaptureLimits.maxTotalImageDiskBytes
    ) throws {
        try openIfNeeded()
        try execute("BEGIN IMMEDIATE")
        do {
            try prune(maxUnpinnedCount: max(0, maxUnpinnedCount), maxImageDiskBytes: max(0, maxImageDiskBytes))
            try execute("COMMIT")
            try removeOrphanBlobs()
        } catch {
            try? execute("ROLLBACK")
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
        blobFiles().reduce(0) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    public func close() {
        connectionBox?.close()
        connectionBox = nil
        walHardened = false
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
        let payload = try encoder.encode(item.withRichFormatting(rtfData: nil, htmlData: nil))
        let statement = try prepare("""
            INSERT INTO items (id, content_hash, last_used_at, pinned, blob_filename, payload, rtf_data, html_data)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET last_used_at=excluded.last_used_at, pinned=excluded.pinned,
                payload=excluded.payload, rtf_data=excluded.rtf_data, html_data=excluded.html_data
            """)
        defer { sqlite3_finalize(statement) }
        try bind([.text(item.id.uuidString), .text(item.contentHash), .double(item.lastUsedAt.timeIntervalSince1970),
                  .int(item.isPinned ? 1 : 0), .text(item.imageBlobFilename)], to: statement)
        let result = payload.withUnsafeBytes { buffer in
            sqlite3_bind_blob(statement, 6, buffer.baseAddress, Int32(buffer.count), Self.sqliteTransient)
        }
        guard result == SQLITE_OK else { throw failure() }
        let bounded = item.withRichFormatting(rtfData: item.rtfData, htmlData: item.htmlData)
        for (offset, data) in [bounded.rtfData, bounded.htmlData].enumerated() {
            let index = Int32(offset + 7)
            let status = data.map { bytes in
                bytes.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), Self.sqliteTransient) }
            } ?? sqlite3_bind_null(statement, index)
            guard status == SQLITE_OK else { throw failure() }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
    }

    private func prune(maxUnpinnedCount: Int, maxImageDiskBytes: Int) throws {
        let maximumCount = Int64(max(0, maxUnpinnedCount))
        let countStatement = try prepare("SELECT COUNT(*) FROM items WHERE pinned = 0")
        guard sqlite3_step(countStatement) == SQLITE_ROW else {
            sqlite3_finalize(countStatement)
            throw failure()
        }
        let unpinnedCount = sqlite3_column_int64(countStatement, 0)
        sqlite3_finalize(countStatement)
        let excessCount = max(0, unpinnedCount - maximumCount)
        if excessCount > 0 {
            var ids: [String] = []
            do {
                let statement = try prepare(
                    "SELECT id FROM items WHERE pinned = 0 ORDER BY last_used_at ASC, id ASC LIMIT ?"
                )
                defer { sqlite3_finalize(statement) }
                try bind([.int(excessCount)], to: statement)
                while true {
                    let result = sqlite3_step(statement)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else {
                        throw failure()
                    }
                    ids.append(String(cString: value))
                }
            }
            for id in ids {
                try execute("DELETE FROM items WHERE id = ?", values: [.text(id)])
            }
        }

        var imageItems: [(id: String, isPinned: Bool, filename: String)] = []
        do {
            let imageStatement = try prepare("""
            SELECT id, pinned, blob_filename FROM items
            WHERE blob_filename IS NOT NULL
            ORDER BY last_used_at ASC, id ASC
            """)
            defer { sqlite3_finalize(imageStatement) }
            while true {
                let result = sqlite3_step(imageStatement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW,
                      let idValue = sqlite3_column_text(imageStatement, 0),
                      let filenameValue = sqlite3_column_text(imageStatement, 2) else {
                    throw failure()
                }
                imageItems.append((
                    id: String(cString: idValue),
                    isPinned: sqlite3_column_int(imageStatement, 1) != 0,
                    filename: String(cString: filenameValue)
                ))
            }
        }

        var sizes: [String: Int64] = [:]
        for url in blobFiles() {
            sizes[url.lastPathComponent] = Int64(
                (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            )
        }
        var references = Dictionary(grouping: imageItems.map(\.filename), by: { $0 })
            .mapValues(\.count)
        var bytes = references.reduce(Int64(0)) { total, entry in
            total + (sizes[entry.key] ?? 0)
        }
        let maximumImageBytes = Int64(max(0, maxImageDiskBytes))
        for item in imageItems where bytes > maximumImageBytes && !item.isPinned {
            try execute("DELETE FROM items WHERE id = ?", values: [.text(item.id)])
            references[item.filename, default: 0] -= 1
            if references[item.filename] == 0 {
                bytes -= sizes[item.filename] ?? 0
            }
        }
    }

    private func blobFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: blobsURL, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])) ?? [])
            .filter { url in
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
                return values.isRegularFile == true && values.isSymbolicLink != true
            }
    }

    private func removeOrphanBlobs() throws {
        let files = blobFiles()
        guard !files.isEmpty else { return }

        var references: Set<String> = []
        do {
            let statement = try prepare(
                "SELECT DISTINCT blob_filename FROM items WHERE blob_filename IS NOT NULL"
            )
            defer { sqlite3_finalize(statement) }
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else {
                    throw failure()
                }
                references.insert(String(cString: value))
            }
        }

        let orphanedFiles = files.filter { !references.contains($0.lastPathComponent) }
        guard !orphanedFiles.isEmpty else { return }
        for url in orphanedFiles {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func rows(_ sql: String, values: [SQLValue] = [], summariesOnly: Bool = false) throws -> [ClipboardItem] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        var items: [ClipboardItem] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return items }
            guard result == SQLITE_ROW, let pointer = sqlite3_column_blob(statement, 0) else { throw failure() }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
            func representation(_ index: Int32) -> Data? {
                let count = Int(sqlite3_column_bytes(statement, index))
                guard count > 0, count <= ClipboardCaptureLimits.maxRichRepresentationBytes,
                      let pointer = sqlite3_column_blob(statement, index) else { return nil }
                return Data(bytes: pointer, count: count)
            }
            let decoded = try decoder.decode(ClipboardItem.self, from: data)
            let item = summariesOnly
                ? decoded.withStoredRichFormatting(
                    sqlite3_column_type(statement, 1) != SQLITE_NULL || sqlite3_column_type(statement, 2) != SQLITE_NULL
                )
                : decoded.withRichFormatting(rtfData: representation(1), htmlData: representation(2))
            items.append(summariesOnly ? item.lightweightSummary() : item)
        }
    }

    private func execute(_ sql: String, values: [SQLValue] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW { result = sqlite3_step(statement) }
        guard result == SQLITE_DONE else { throw failure() }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return statement
    }

    private func bind(_ values: [SQLValue], to statement: OpaquePointer) throws {
        for (offset, value) in values.enumerated() {
            let result = switch value {
            case let .text(value):
                if let value {
                    value.withCString {
                        sqlite3_bind_text(statement, Int32(offset + 1), $0, -1, Self.sqliteTransient)
                    }
                } else {
                    sqlite3_bind_null(statement, Int32(offset + 1))
                }
            case let .int(value):
                sqlite3_bind_int64(statement, Int32(offset + 1), value)
            case let .double(value):
                sqlite3_bind_double(statement, Int32(offset + 1), value)
            }
            guard result == SQLITE_OK else { throw failure() }
        }
    }

    private func failure() -> StoreError {
        StoreError.sqlite(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "database closed")
    }
}
