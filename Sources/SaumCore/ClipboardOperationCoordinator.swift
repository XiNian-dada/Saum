import Foundation
import SQLite3

public struct ClipboardIngestionBoundary: Sendable {
    public private(set) var generation: UInt64 = 0

    public init() {}

    @discardableResult
    public mutating func advance() -> UInt64 {
        generation &+= 1
        return generation
    }

    public func accepts(_ generation: UInt64) -> Bool {
        self.generation == generation
    }
}

/// Architecture: coordinates actor-backed clipboard mutations with UI-facing state and retry intent.
/// Invariants: mutation errors survive refreshes, and verified contents can remain after a failed reload.
/// Troubleshooting: inspect mutation and reload results separately because a committed change can outlive a failed refresh.
public protocol ClipboardHistoryStoring: Sendable {
    func loadRecentSummaries(limit: Int) async throws -> [ClipboardItem]
    func loadPanelSummaries(unpinnedLimit: Int) async throws -> [ClipboardItem]
    func searchSummaries(query: String, category: ClipboardFilterCategory) async throws -> [ClipboardItem]
    func delete(id: UUID) async throws
    func clearUnpinned() async throws
    func clearAll() async throws
}

/// A mutation committed its SQLite transaction, but the follow-up blob sweep failed.
/// Retrying this error must never execute the original DELETE again.
public struct ClipboardCommittedMutationError: Error, Equatable, Sendable {
    public let restoredItemID: UUID?

    public init(restoredItemID: UUID? = nil) { self.restoredItemID = restoredItemID }
}

/// Stores that keep image blobs separately can expose a safe, idempotent cleanup retry.
public protocol ClipboardBlobCleanupRetrying: Sendable {
    func retryPendingBlobCleanup() async throws
}

public enum ClipboardStoreFailure: String, CaseIterable, Equatable, Sendable {
    case loadFailed
    case deleteFailed
    case clearUnpinnedFailed
    case clearAllFailed
    case writeFailed
    case blobCleanupFailed

    public var localizationKey: String {
        "clipboard.store_error.\(rawValue.snakeCase)"
    }

    var isMutationFailure: Bool {
        self != .loadFailed
    }
}

public struct ClipboardHistoryOperationState: Equatable, Sendable {
    public private(set) var items: [ClipboardItem] = []
    public private(set) var storeError: ClipboardStoreFailure?
    public private(set) var hasVerifiedStoreContents = false

    // Keep a contiguous prefix so a pinned or oversized row can never be silently
    // skipped and replaced by a different keyboard shortcut target during opening.
    static let residentCount = 12
    static let residentByteLimit = 64 * 1024

    mutating func retainFirstPage() {
        var remaining = Self.residentByteLimit
        var page: [ClipboardItem] = []
        for item in items.prefix(Self.residentCount) {
            let summary = item.lightweightSummary()
            let strings = [summary.textContent, summary.normalizedSearchText, summary.previewText,
                           summary.sourceAppName, summary.sourceAppBundleID, summary.contentHash,
                           summary.imageBlobFilename, summary.colorHex]
            let bytes = strings.reduce(MemoryLayout<ClipboardItem>.stride) { $0 + ($1?.utf8.count ?? 0) }
                + summary.filePaths.reduce(0) { $0 + MemoryLayout<String>.stride + $1.utf8.count }
            guard bytes <= remaining else { break }
            remaining -= bytes
            page.append(summary)
        }
        if page.count != items.count { hasVerifiedStoreContents = false }
        items = page
    }

    mutating func discardItems() {
        items = []
        hasVerifiedStoreContents = false
    }

    mutating func loadSucceeded(_ items: [ClipboardItem], preservingError: Bool = false) {
        self.items = items
        if !preservingError {
            storeError = nil
        }
        hasVerifiedStoreContents = true
    }

    mutating func loadFailed(preservingVerifiedContents: Bool = false) {
        if storeError?.isMutationFailure != true {
            storeError = .loadFailed
        }
        if !preservingVerifiedContents {
            hasVerifiedStoreContents = false
        }
    }

    mutating func mutationFailed(_ failure: ClipboardStoreFailure, preservingVerifiedContents: Bool = false) {
        storeError = failure
        if !preservingVerifiedContents { hasVerifiedStoreContents = false }
    }

    mutating func deleteSucceeded(id: UUID) {
        items.removeAll { $0.id == id }
        storeError = nil
    }

    mutating func clearUnpinnedSucceeded() {
        items.removeAll { !$0.isPinned }
        storeError = nil
    }

    mutating func clearAllSucceeded() {
        items = []
        storeError = nil
        hasVerifiedStoreContents = true
    }

    mutating func dismissStoreError() {
        storeError = nil
    }
}

public struct ClipboardHistoryOperationResult: Equatable, Sendable {
    public let mutationSucceeded: Bool
    public let loadSucceeded: Bool
    public let blobCleanupPending: Bool

    public init(mutationSucceeded: Bool, loadSucceeded: Bool, blobCleanupPending: Bool = false) {
        self.mutationSucceeded = mutationSucceeded
        self.loadSucceeded = loadSucceeded
        self.blobCleanupPending = blobCleanupPending
    }
}

@MainActor
public final class ClipboardOperationCoordinator {
    public enum HistoryScope { case stopped, firstPage, panel }

    private enum FailedMutation: Equatable {
        case delete(UUID)
        case clearUnpinned
        case clearAll
        case cleanupPending

        var failure: ClipboardStoreFailure {
            switch self {
            case .delete: .deleteFailed
            case .clearUnpinned: .clearUnpinnedFailed
            case .clearAll: .clearAllFailed
            case .cleanupPending: .blobCleanupFailed
            }
        }
    }

    private let store: any ClipboardHistoryStoring
    private var lastFailedMutation: FailedMutation?
    private var scope: HistoryScope = .panel
    private var loadGeneration: UInt64 = 0
    public private(set) var state = ClipboardHistoryOperationState()

    public init(store: any ClipboardHistoryStoring) {
        self.store = store
    }

    public func setHistoryScope(_ next: HistoryScope) {
        guard scope != next else { return }
        scope = next
        switch next {
        case .stopped:
            loadGeneration &+= 1
            state.discardItems()
        case .firstPage:
            state.retainFirstPage()
        case .panel:
            break
        }
    }

    @discardableResult
    public func load(
        limit: Int = 500,
        preservingVerifiedContentsOnFailure: Bool = false,
        preservingErrorOnSuccess: Bool = false
    ) async -> Bool {
        guard scope != .stopped else {
            state.discardItems()
            return false
        }
        loadGeneration &+= 1
        let generation = loadGeneration
        let loadedFirstPage = scope == .firstPage
        do {
            let rows: [ClipboardItem]
            if loadedFirstPage {
                // One lookahead row distinguishes a complete short history from a prefix.
                rows = try await store.loadRecentSummaries(
                    limit: ClipboardHistoryOperationState.residentCount + 1
                )
            } else {
                rows = try await store.loadPanelSummaries(unpinnedLimit: max(0, limit))
            }
            guard generation == loadGeneration else { return false }
            state.loadSucceeded(rows, preservingError: preservingErrorOnSuccess || lastFailedMutation != nil)
            if scope == .firstPage || loadedFirstPage { state.retainFirstPage() }
            return true
        } catch {
            guard generation == loadGeneration else { return false }
            state.loadFailed(preservingVerifiedContents: preservingVerifiedContentsOnFailure)
            return false
        }
    }

    public func recordLoadFailure(preservingVerifiedContents: Bool = false) {
        state.loadFailed(preservingVerifiedContents: preservingVerifiedContents)
    }

    public func recordWriteFailure() {
        guard lastFailedMutation == nil else { return }
        loadGeneration &+= 1
        state.mutationFailed(.writeFailed, preservingVerifiedContents: true)
    }

    public func recordPendingBlobCleanup() {
        guard lastFailedMutation == nil else { return }
        lastFailedMutation = .cleanupPending
        state.mutationFailed(.blobCleanupFailed, preservingVerifiedContents: true)
    }

    public var retryRequiresClearBoundary: Bool {
        lastFailedMutation == .clearAll || lastFailedMutation == .clearUnpinned
    }

    @discardableResult
    public func delete(id: UUID, limit: Int = 500) async -> ClipboardHistoryOperationResult {
        await performMutation(.delete(id), limit: limit)
    }

    @discardableResult
    public func clearUnpinned(limit: Int = 500) async -> ClipboardHistoryOperationResult {
        await performMutation(.clearUnpinned, limit: limit)
    }

    @discardableResult
    public func clearAll(limit: Int = 500) async -> ClipboardHistoryOperationResult {
        await performMutation(.clearAll, limit: limit)
    }

    @discardableResult
    public func retryFailedOperation(limit: Int = 500) async -> ClipboardHistoryOperationResult {
        switch lastFailedMutation {
        case .delete(let id):
            return await delete(id: id, limit: limit)
        case .clearUnpinned:
            return await clearUnpinned(limit: limit)
        case .clearAll:
            return await clearAll(limit: limit)
        case .cleanupPending:
            return await retryPendingCleanup(limit: limit)
        case nil:
            return ClipboardHistoryOperationResult(
                mutationSucceeded: true,
                loadSucceeded: await load(limit: limit)
            )
        }
    }

    public func dismissStoreError() {
        lastFailedMutation = nil
        state.dismissStoreError()
    }

    private func mutationFailed(
        _ failure: ClipboardStoreFailure,
        limit: Int
    ) async -> ClipboardHistoryOperationResult {
        state.mutationFailed(failure)
        let loadSucceeded = await load(limit: limit, preservingErrorOnSuccess: true)
        return ClipboardHistoryOperationResult(mutationSucceeded: false, loadSucceeded: loadSucceeded)
    }

    private func performMutation(
        _ mutation: FailedMutation,
        limit: Int
    ) async -> ClipboardHistoryOperationResult {
        do {
            switch mutation {
            case .delete(let id):
                try await store.delete(id: id)
            case .clearUnpinned:
                try await store.clearUnpinned()
            case .clearAll:
                try await store.clearAll()
            case .cleanupPending:
                return await retryPendingCleanup(limit: limit)
            }
            applyCommittedMutation(mutation)
            lastFailedMutation = nil
            let loadSucceeded = await load(limit: limit, preservingVerifiedContentsOnFailure: true)
            return ClipboardHistoryOperationResult(mutationSucceeded: true, loadSucceeded: loadSucceeded)
        } catch {
            if error is ClipboardCommittedMutationError {
                applyCommittedMutation(mutation)
                lastFailedMutation = .cleanupPending
                state.mutationFailed(.blobCleanupFailed, preservingVerifiedContents: true)
                let loadSucceeded = await load(limit: limit, preservingVerifiedContentsOnFailure: true)
                return ClipboardHistoryOperationResult(mutationSucceeded: true, loadSucceeded: loadSucceeded, blobCleanupPending: true)
            }
            lastFailedMutation = mutation
            return await mutationFailed(mutation.failure, limit: limit)
        }
    }

    private func applyCommittedMutation(_ mutation: FailedMutation) {
        switch mutation {
        case .delete(let id): state.deleteSucceeded(id: id)
        case .clearUnpinned: state.clearUnpinnedSucceeded()
        case .clearAll: state.clearAllSucceeded()
        case .cleanupPending: break
        }
    }

    private func retryPendingCleanup(limit: Int) async -> ClipboardHistoryOperationResult {
        do {
            guard let retryingStore = store as? any ClipboardBlobCleanupRetrying else { throw ClipboardCommittedMutationError() }
            try await retryingStore.retryPendingBlobCleanup()
            lastFailedMutation = nil
            state.dismissStoreError()
            let loadSucceeded = await load(limit: limit)
            return ClipboardHistoryOperationResult(mutationSucceeded: true, loadSucceeded: loadSucceeded)
        } catch {
            lastFailedMutation = .cleanupPending
            state.mutationFailed(.blobCleanupFailed, preservingVerifiedContents: true)
            let loadSucceeded = await load(limit: limit, preservingVerifiedContentsOnFailure: true)
            return ClipboardHistoryOperationResult(mutationSucceeded: true, loadSucceeded: loadSucceeded, blobCleanupPending: true)
        }
    }
}

private extension String {
    var snakeCase: String {
        reduce(into: "") { result, character in
            if character.isUppercase {
                result.append("_")
                result.append(character.lowercased())
            } else {
                result.append(character)
            }
        }
    }
}

// Full-payload search and index repair share the history store actor.
extension ClipboardHistoryStore {
    private struct SearchHit {
        let id: UUID
        let isPinned: Bool
        let score: Int
        let lastUsedAt: Double
    }

    public func searchSummaries(query: String, category: ClipboardFilterCategory) throws -> [ClipboardItem] {
        try Task.checkCancellation()
        try openIfNeeded()
        try backfillSummaryPayloadBatch()
        let words = ClipboardSearchEngine.searchWords(from: query)
        let columns = words.isEmpty ? "item_id, pinned, last_used_at" : "item_id, pinned, last_used_at, search_text"
        let (whereClause, values): (String, [SQLValue]) = switch category {
        case .all: ("", [])
        case .pinned: (" WHERE pinned = 1", [])
        case .text, .image, .link, .color, .file: (" WHERE kind = ?", [.text(category.rawValue)])
        }

        var hits: [SearchHit] = []
        try withStatement("SELECT \(columns) FROM item_search\(whereClause)", values: values) { statement in
            var scanned = 0
            while true {
                if scanned & 31 == 0 { try Task.checkCancellation() }
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    scanned += 1
                    guard let id = UUID(uuidString: try stringColumn(0, from: statement)) else { continue }
                    let score: Int
                    if words.isEmpty {
                        score = 0
                    } else {
                        let searchText = try utf8StringColumn(3, from: statement)
                        guard let matched = ClipboardSearchEngine.matchScore(words: words, in: searchText) else { continue }
                        score = matched
                    }
                    hits.append(SearchHit(
                        id: id,
                        isPinned: sqlite3_column_int(statement, 1) != 0,
                        score: score,
                        lastUsedAt: sqlite3_column_double(statement, 2)
                    ))
                case SQLITE_DONE:
                    return
                default:
                    throw failure()
                }
            }
        }

        try Task.checkCancellation()
        hits.sort { left, right in
            if left.isPinned != right.isPinned { return left.isPinned }
            if left.score != right.score { return left.score > right.score }
            if left.lastUsedAt != right.lastUsedAt { return left.lastUsedAt > right.lastUsedAt }
            return ClipboardSearchEngine.uuidPrecedes(left.id, right.id)
        }
        return try fetchSummaries(orderedIDs: hits.map(\.id))
    }

    func synchronizeSearchIndexIfNeeded() throws {
        let hasOrphans = try withStatement(
            "SELECT 1 FROM item_search s WHERE NOT EXISTS (SELECT 1 FROM items i WHERE i.id = s.item_id) LIMIT 1"
        ) { sqlite3_step($0) == SQLITE_ROW }
        let hasMissing = try withStatement(
            "SELECT 1 FROM items i WHERE NOT EXISTS (SELECT 1 FROM item_search s WHERE s.item_id = i.id) LIMIT 1"
        ) { sqlite3_step($0) == SQLITE_ROW }
        guard hasOrphans || hasMissing else { return }

        try execute("BEGIN IMMEDIATE")
        do {
            if hasOrphans {
                try execute("DELETE FROM item_search WHERE NOT EXISTS (SELECT 1 FROM items i WHERE i.id = item_search.item_id)")
            }
            if hasMissing {
                let selectSQL = "SELECT id, last_used_at, pinned, payload FROM items i WHERE NOT EXISTS (SELECT 1 FROM item_search s WHERE s.item_id = i.id)"
                try withStatement(selectSQL) { selectStatement in
                    try withStatement(Self.upsertSearchSQL) { insertStatement in
                        while true {
                            switch sqlite3_step(selectStatement) {
                            case SQLITE_ROW:
                                let itemID = try stringColumn(0, from: selectStatement)
                                let lastUsedAt = sqlite3_column_double(selectStatement, 1)
                                let pinned = sqlite3_column_int64(selectStatement, 2)
                                guard let payload = dataColumn(3, from: selectStatement) else { throw failure() }
                                let decoded = try decoder.decode(ClipboardItem.self, from: payload)
                                try bind([
                                    .text(itemID), .text(decoded.kind.rawValue),
                                    .int(pinned), .double(lastUsedAt), .text(decoded.normalizedSearchText)
                                ], to: insertStatement)
                                guard sqlite3_step(insertStatement) == SQLITE_DONE else { throw failure() }
                                sqlite3_reset(insertStatement)
                                sqlite3_clear_bindings(insertStatement)
                            case SQLITE_DONE:
                                return
                            default:
                                throw failure()
                            }
                        }
                    }
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func fetchSummaries(orderedIDs: [UUID]) throws -> [ClipboardItem] {
        guard !orderedIDs.isEmpty else { return [] }
        let batchSize = 250
        var byID: [UUID: ClipboardItem] = [:]
        byID.reserveCapacity(orderedIDs.count)
        var start = 0
        while start < orderedIDs.count {
            try Task.checkCancellation()
            let end = min(start + batchSize, orderedIDs.count)
            let slice = orderedIDs[start..<end]
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
            let fetched = try rows(
                "\(Self.summarySelectPrefix) WHERE id IN (\(placeholders))",
                values: slice.map { .text($0.uuidString) },
                summariesOnly: true
            )
            for item in fetched { byID[item.id] = item }
            start = end
        }
        return orderedIDs.compactMap { byID[$0] }
    }

    private func utf8StringColumn(_ index: Int32, from statement: OpaquePointer) throws -> String {
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count > 0 else {
            guard sqlite3_column_type(statement, index) != SQLITE_NULL else { throw failure() }
            return ""
        }
        guard let pointer = sqlite3_column_text(statement, index) else { throw failure() }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }
}
