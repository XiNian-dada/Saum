import Foundation
import SQLite3
import XCTest
@testable import SaumCore

@MainActor
final class ClipboardPolishTests: XCTestCase {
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
                XCTAssertFalse(try JSONDecoder().decode(ClipboardItem.self, from: encoded).hasRichFormatting)
            } else {
                XCTFail("Missing payload")
            }
        }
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

    private func withDatabase(_ directory: URL, perform: (OpaquePointer) throws -> Void) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("history.sqlite3").path, &database), SQLITE_OK)
        let connection = try XCTUnwrap(database)
        defer { sqlite3_close(connection) }
        try perform(connection)
    }
}
