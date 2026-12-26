import Foundation
import SQLite3
import XCTest
@testable import SaumCore

@MainActor
final class ClipboardPolishTests: XCTestCase {
    func testTimedPauseSurvivesUnlockAndExpiresWhileAsleep() {
        let now = Date.now
        let deadline = now.addingTimeInterval(900)
        var state = ClipboardRecordingState()
        state.handle(.pause(.until(deadline)), now: now)
        state.handle(.lock, now: now)
        state.handle(.unlock, now: now)
        XCTAssertFalse(state.canRecord)
        state.handle(.sleep, now: now)
        state.handle(.lock, now: deadline)
        XCTAssertNil(state.manualPause)
        state.handle(.wake, now: deadline)
        XCTAssertFalse(state.canRecord)
        state.handle(.unlock, now: deadline)
        XCTAssertTrue(state.canRecord)
    }

    func testPauseUntilUnlockAndManualResumeRespectSystemPause() {
        var state = ClipboardRecordingState()
        state.handle(.pause(.untilUnlock))
        state.handle(.sleep)
        state.handle(.wake)
        XCTAssertFalse(state.canRecord)
        state.handle(.unlock)
        XCTAssertTrue(state.canRecord)
        state.handle(.pause(.untilUnlock))
        state.handle(.lock)
        state.handle(.resume)
        XCTAssertFalse(state.canRecord)
        state.handle(.unlock)
        XCTAssertTrue(state.canRecord)
    }

    func testProgressiveBufferLoadsShortTextInInitialPass() {
        var buffer = ClipboardProgressiveTextBuffer(fullText: "short clipboard text")
        XCTAssertEqual(buffer.loadInitial(), "short clipboard text")
        XCTAssertTrue(buffer.isComplete)
        XCTAssertEqual(buffer.loadedUTF8Bytes, "short clipboard text".utf8.count)
        XCTAssertNil(buffer.loadNextChunk())
    }

    func testProgressiveBufferPreservesNewlineBoundariesAndBytes() {
        let source = String(repeating: String(repeating: "log line ", count: 12) + "\n", count: 5_000)
        XCTAssertGreaterThanOrEqual(source.utf8.count, 512 * 1_024)
        var buffer = ClipboardProgressiveTextBuffer(fullText: source)
        var output = buffer.loadInitial()
        XCTAssertLessThanOrEqual(output.count, ClipboardProgressiveTextBuffer.initialChunkLimit)
        XCTAssertTrue(output.hasSuffix("\n"))
        while let chunk = buffer.loadNextChunk() { output += chunk }
        XCTAssertTrue(buffer.isComplete)
        XCTAssertEqual(output, source)
        XCTAssertEqual(buffer.loadedUTF8Bytes, source.utf8.count)
    }

    func testProgressiveBufferPreservesSingleLineGraphemesAndBytes() {
        let pattern = "漢👩🏽‍💻e\u{301}"
        let source = "{\"value\":\"" + String(repeating: pattern, count: 40_000) + "\"}"
        XCTAssertGreaterThanOrEqual(source.utf8.count, 512 * 1_024)
        var buffer = ClipboardProgressiveTextBuffer(fullText: source)
        var output = buffer.loadInitial()
        XCTAssertLessThanOrEqual(output.count, ClipboardProgressiveTextBuffer.initialChunkLimit)
        while let chunk = buffer.loadNextChunk() { output += chunk }
        XCTAssertTrue(buffer.isComplete)
        XCTAssertEqual(output, source)
        XCTAssertEqual(buffer.loadedUTF8Bytes, source.utf8.count)
        XCTAssertTrue(output.count < source.utf8.count)
    }

    func testProgressiveBufferUpgradeFromSummaryStaysChunkedWhenNotPreservingFullLoad() {
        let largeText = String(repeating: "deferred clipboard line content\n", count: 1_500)
        XCTAssertGreaterThan(largeText.utf8.count, 32 * 1_024)
        let summary = String(largeText.prefix(240))
        var buffer = ClipboardProgressiveTextBuffer(fullText: summary)
        XCTAssertEqual(buffer.loadInitial(), summary)
        XCTAssertTrue(buffer.isComplete)

        let upgraded = buffer.upgrade(to: largeText, preserveFullLoad: false)
        XCTAssertFalse(buffer.isComplete)
        XCTAssertNil(upgraded.remaining)
        XCTAssertLessThanOrEqual(upgraded.initial.count, ClipboardProgressiveTextBuffer.initialChunkLimit)
        XCTAssertEqual(buffer.loadedUTF8Bytes, upgraded.initial.utf8.count)
        XCTAssertEqual(buffer.totalUTF8Bytes, largeText.utf8.count)

        let remaining = buffer.loadAllRemaining()
        XCTAssertNotNil(remaining)
        XCTAssertTrue(buffer.isComplete)
        XCTAssertEqual(upgraded.initial + (remaining ?? ""), largeText)
        XCTAssertEqual(buffer.loadedUTF8Bytes, largeText.utf8.count)
    }

    func testProgressiveBufferUpgradePreservesFullLoadWhenRequested() {
        let largeText = String(repeating: "deferred clipboard line content\n", count: 1_500)
        XCTAssertGreaterThan(largeText.utf8.count, 32 * 1_024)
        let summary = String(largeText.prefix(240))
        var buffer = ClipboardProgressiveTextBuffer(fullText: summary)
        _ = buffer.loadInitial()
        XCTAssertTrue(buffer.isComplete)

        let upgraded = buffer.upgrade(to: largeText, preserveFullLoad: true)
        XCTAssertTrue(buffer.isComplete)
        XCTAssertNotNil(upgraded.remaining)
        XCTAssertEqual(upgraded.initial + (upgraded.remaining ?? ""), largeText)
        XCTAssertEqual(buffer.loadedUTF8Bytes, largeText.utf8.count)
        XCTAssertNil(buffer.loadAllRemaining())
    }

    func testLargeTextPreviewIsBounded() throws {
        let source = String(repeating: "x", count: 500 * 1_024)
        let item = try XCTUnwrap(ClipboardItem.makeText(source))
        XCTAssertLessThanOrEqual(item.previewText.count, 240)
        XCTAssertFalse(item.previewText.contains("\n"))
    }

    func testSearchKeepsMultiwordRankingAndEmptyQueryOrdering() throws {
        let now = Date()
        let old = try XCTUnwrap(ClipboardItem.makeText("alpha beta", now: now.addingTimeInterval(-20)))
        let recent = try XCTUnwrap(ClipboardItem.makeText("alphabet beta", now: now))
        let pinned = try XCTUnwrap(ClipboardItem.makeText("unrelated", now: now.addingTimeInterval(-40)))
        var pinnedItem = pinned
        pinnedItem.isPinned = true

        XCTAssertEqual(
            ClipboardSearchEngine.filter([old, recent, pinnedItem], query: "alpha beta", category: .all),
            [recent, old]
        )
        XCTAssertEqual(
            ClipboardSearchEngine.filter([old, recent, pinnedItem], query: "", category: .all),
            [pinnedItem, recent, old]
        )
        let corpus = (0..<256).compactMap { index in
            ClipboardItem.makeText("alpha result \(index) beta", now: now.addingTimeInterval(Double(index)))
        }
        measure {
            _ = ClipboardSearchEngine.filter(corpus, query: "alpha beta", category: .all)
        }
    }

    func testRichFormattingAndPlainTextRepresentations() throws {
        let rtf = Data("{\\rtf1 hello}".utf8)
        let html = Data("<b>hello</b>".utf8)
        let plain = try XCTUnwrap(ClipboardItem.makeText("hello"))
        let rich = try XCTUnwrap(ClipboardItem.makeText("hello", rtfData: rtf, htmlData: html))
        XCTAssertFalse(plain.hasRichFormatting)
        XCTAssertTrue(rich.hasRichFormatting)
        XCTAssertEqual(rich.richRepresentations(plainTextOnly: false).rtf, rtf)
        XCTAssertEqual(rich.richRepresentations(plainTextOnly: false).html, html)
        XCTAssertNil(rich.richRepresentations(plainTextOnly: true).rtf)
        XCTAssertNil(rich.richRepresentations(plainTextOnly: true).html)
        XCTAssertEqual(rich.textContent, plain.textContent)
        XCTAssertNotEqual(rich.contentHash, plain.contentHash)
        XCTAssertTrue(try XCTUnwrap(ClipboardItem.makeText("hello", htmlData: html)).hasRichFormatting)
        XCTAssertFalse(try XCTUnwrap(ClipboardItem.makeText("hello", rtfData: Data())).hasRichFormatting)
    }

    func testSafeBrowserURLs() {
        for text in ["https://example.com/path?q=1", "HTTP://example.com", " https://example.com \n"] {
            XCTAssertNotNil(ClipboardItem.browserURL(from: text), text)
        }
        for text in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hello", "ftp://example.com",
                     "https://", "https:///", "https://user:password@example.com", "https://example.com/a b", "example.com"] {
            XCTAssertNil(ClipboardItem.browserURL(from: text), text)
        }
    }

    func testBackwardCompatibleMigrationAndRichRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SaumClipboardPolish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = try XCTUnwrap(ClipboardItem.makeText("legacy"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        object.removeValue(forKey: "rtfData")
        object.removeValue(forKey: "htmlData")
        let payload = try JSONSerialization.data(withJSONObject: object).map { String(format: "%02x", $0) }.joined()
        try withDatabase(directory) { database in
            let schema = """
                CREATE TABLE items (id TEXT PRIMARY KEY, content_hash TEXT NOT NULL UNIQUE, last_used_at REAL NOT NULL,
                    pinned INTEGER NOT NULL, blob_filename TEXT, payload BLOB NOT NULL);
                INSERT INTO items VALUES ('\(legacy.id.uuidString)', '\(legacy.contentHash)', 1, 0, NULL, X'\(payload)');
                """
            XCTAssertEqual(sqlite3_exec(database, schema, nil, nil, nil), SQLITE_OK)
        }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let initial = try await store.loadRecent()
        XCTAssertEqual(initial, [legacy])
        let rich = try XCTUnwrap(ClipboardItem.makeText("formatted", rtfData: Data("rtf".utf8), htmlData: Data("<b>formatted</b>".utf8)))
        let stored = try await store.upsert(rich)
        await store.close()
        let reopened = try await store.loadRecent()
        XCTAssertEqual(reopened.first(where: { $0.id == stored.id }), rich)
        try await store.touchUsed(id: rich.id, at: Date())
        _ = try await store.togglePin(id: rich.id)
        let updated = try await store.loadRecent()
        XCTAssertEqual(updated.first(where: { $0.id == rich.id })?.rtfData, rich.rtfData)
        await store.close()
        try withDatabase(directory) { database in
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT rtf_data, html_data, payload FROM items WHERE rtf_data IS NOT NULL", -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            XCTAssertEqual(sqlite3_column_bytes(statement, 0), 3)
            XCTAssertEqual(Int(sqlite3_column_bytes(statement, 1)), rich.htmlData?.count)
            if let pointer = sqlite3_column_blob(statement, 2) {
                let encoded = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 2)))
                let decoded = try JSONDecoder().decode(ClipboardItem.self, from: encoded)
                XCTAssertNil(decoded.rtfData)
                XCTAssertNil(decoded.htmlData)
                XCTAssertTrue(decoded.hasRichFormatting)
            } else {
                XCTFail("Missing payload")
            }
        }
    }

    func testRecentSummariesDeferLargeAndRichPayloads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SaumClipboardSummaries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let small = try XCTUnwrap(ClipboardItem.makeText("small"))
        let largeText = String(repeating: "large payload ", count: 500)
        let large = try XCTUnwrap(ClipboardItem.makeText(largeText))
        let rich = try XCTUnwrap(ClipboardItem.makeText("rich", rtfData: Data("{\\rtf1 rich}".utf8), htmlData: Data("<b>rich</b>".utf8)))
        _ = try await store.upsert(small)
        _ = try await store.upsert(large)
        _ = try await store.upsert(rich)

        let summaries = try await store.loadRecentSummaries()
        let smallSummary = try XCTUnwrap(summaries.first { $0.id == small.id })
        let largeSummary = try XCTUnwrap(summaries.first { $0.id == large.id })
        let richSummary = try XCTUnwrap(summaries.first { $0.id == rich.id })
        XCTAssertEqual(smallSummary.textContent, "small")
        XCTAssertNil(largeSummary.textContent)
        XCTAssertNil(largeSummary.rtfData)
        XCTAssertNil(largeSummary.htmlData)
        XCTAssertEqual(largeSummary.characterCount, large.characterCount)
        XCTAssertEqual(largeSummary.previewText, large.previewText)
        XCTAssertNil(richSummary.textContent)
        XCTAssertNil(richSummary.rtfData)
        XCTAssertNil(richSummary.htmlData)
        XCTAssertEqual(richSummary.characterCount, rich.characterCount)
        XCTAssertEqual(richSummary.previewText, rich.previewText)
        XCTAssertTrue(richSummary.hasRichFormatting)
        await store.close()
    }

    func testLoadFullItemRestoresExactTextAndRichRepresentations() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SaumClipboardFullItem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let text = String(repeating: "漢👩🏽‍💻clipboard ", count: 1_000)
        let rtf = Data(("{\\rtf1 " + text + "}").utf8)
        let html = Data(("<p>" + text + "</p>").utf8)
        let original = try XCTUnwrap(ClipboardItem.makeText(text, rtfData: rtf, htmlData: html))
        let stored = try await store.upsert(original)

        let loadedItem = try await store.loadFullItem(id: stored.id)
        let loaded = try XCTUnwrap(loadedItem)
        XCTAssertEqual(Data((loaded.textContent ?? "").utf8), Data((original.textContent ?? "").utf8))
        XCTAssertEqual(loaded.rtfData, rtf)
        XCTAssertEqual(loaded.htmlData, html)
        await store.close()
    }

    func testRichRepresentationSizeCapsPersisted() async throws {
        let limit = ClipboardCaptureLimits.maxRichRepresentationBytes
        let accepted = Data(repeating: 65, count: limit)
        let oversized = Data(repeating: 66, count: limit + 1)
        let item = try XCTUnwrap(ClipboardItem.makeText("bounded", rtfData: accepted, htmlData: oversized))
        XCTAssertEqual(item.rtfData, accepted)
        XCTAssertNil(item.htmlData)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SaumClipboardPolish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        _ = try await store.upsert(item)
        await store.close()
        let loaded = try await store.loadRecent()
        XCTAssertEqual(loaded.first?.rtfData, accepted)
        XCTAssertNil(loaded.first?.htmlData)
        await store.close()
    }

    func testLegacy6ColumnDatabaseBackfillsItemSearchHealsOrphansAndCascadesDeletes() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaumClipboardLegacySearch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let deepText = String(repeating: "legacy-body ", count: 400) + "legacy-token-4800"
        XCTAssertGreaterThan(deepText.count, 4_500)
        let legacy = try XCTUnwrap(ClipboardItem.makeText(deepText, now: Date(timeIntervalSince1970: 50)))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        object.removeValue(forKey: "rtfData")
        object.removeValue(forKey: "htmlData")
        let payload = try JSONSerialization.data(withJSONObject: object).map { String(format: "%02x", $0) }.joined()
        try withDatabase(directory) { database in
            let schema = """
                CREATE TABLE items (id TEXT PRIMARY KEY, content_hash TEXT NOT NULL UNIQUE, last_used_at REAL NOT NULL,
                    pinned INTEGER NOT NULL, blob_filename TEXT, payload BLOB NOT NULL);
                INSERT INTO items VALUES ('\(legacy.id.uuidString)', '\(legacy.contentHash)', 50, 0, NULL, X'\(payload)');
                """
            XCTAssertEqual(sqlite3_exec(database, schema, nil, nil, nil), SQLITE_OK)
        }

        let store = ClipboardHistoryStore(directoryURL: directory)
        let hits = try await store.searchSummaries(query: "legacy-token-4800", category: .all)
        XCTAssertEqual(hits.map(\.id), [legacy.id])
        XCTAssertNil(hits.first?.textContent)
        await store.close()

        // Inject an orphan into item_search with foreign_keys off, then reopen to verify self-healing.
        try withDatabase(directory) { database in
            let orphanSQL = """
                PRAGMA foreign_keys = OFF;
                INSERT INTO item_search (item_id, kind, pinned, last_used_at, search_text)
                VALUES ('\(UUID().uuidString)', 'text', 0, 1, 'orphan-ghost-token');
                """
            XCTAssertEqual(sqlite3_exec(database, orphanSQL, nil, nil, nil), SQLITE_OK)
        }

        let healed = try await store.searchSummaries(query: "orphan-ghost-token", category: .all)
        XCTAssertTrue(healed.isEmpty)

        try await store.delete(id: legacy.id)
        await store.close()

        try withDatabase(directory) { database in
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM item_search", -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            XCTAssertEqual(sqlite3_column_int64(statement, 0), 0)
        }
    }

    func testLegacyRowsBackfillSummaryPayloadInBatches() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaumClipboardSummaryBackfill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let items = try (0..<70).map { index in
            try XCTUnwrap(ClipboardItem.makeText("legacy-summary-\(index)"))
        }
        try withDatabase(directory) { database in
            let schema = """
                CREATE TABLE items (id TEXT PRIMARY KEY, content_hash TEXT NOT NULL UNIQUE, last_used_at REAL NOT NULL,
                    pinned INTEGER NOT NULL, blob_filename TEXT, payload BLOB NOT NULL);
                """
            XCTAssertEqual(sqlite3_exec(database, schema, nil, nil, nil), SQLITE_OK)
            for item in items {
                let payload = try JSONEncoder().encode(item).map { String(format: "%02x", $0) }.joined()
                let insert = "INSERT INTO items VALUES ('\(item.id.uuidString)', '\(item.contentHash)', \(item.lastUsedAt.timeIntervalSince1970), 0, NULL, X'\(payload)');"
                XCTAssertEqual(sqlite3_exec(database, insert, nil, nil, nil), SQLITE_OK)
            }
        }

        let store = ClipboardHistoryStore(directoryURL: directory)
        try await store.openIfNeeded()
        XCTAssertEqual(try storedSummaryCount(in: directory), 64)
        let summaries = try await store.loadRecentSummaries(limit: 70)
        XCTAssertEqual(Set(summaries.map(\.id)), Set(items.map(\.id)))
        XCTAssertEqual(try storedSummaryCount(in: directory), 70)
        await store.close()
    }

    private func storedSummaryCount(in directory: URL) throws -> Int64 {
        var count: Int64 = 0
        try withDatabase(directory) { database in
            var statement: OpaquePointer?
            XCTAssertEqual(
                sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM items WHERE summary_payload IS NOT NULL", -1, &statement, nil),
                SQLITE_OK
            )
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            count = sqlite3_column_int64(statement, 0)
        }
        return count
    }

    private func withDatabase(_ directory: URL, perform: (OpaquePointer) throws -> Void) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("history.sqlite3").path, &database), SQLITE_OK)
        let connection = try XCTUnwrap(database)
        defer { sqlite3_close(connection) }
        try perform(connection)
    }
}
