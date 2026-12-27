import XCTest
import CryptoKit
@testable import SaumCore

@MainActor
final class ClipboardCoreTests: XCTestCase {
    func testColorFormatsAndInvalidValues() {
        let samples = ["#abc": "#AABBCC", " #a1b2c3 ": "#A1B2C3", "#12345678": "#123456",
                       "rgb(255, 0, 128)": "#FF0080", "rgba(0, 128, 255, 0.5)": "#0080FF",
                       "hsl(120, 100%, 50%)": "#00FF00", "hsl(360, 100%, 50%)": "#FF0000",
                       "hsl(0, 0%, 50%)": "#808080"]
        for (input, expected) in samples { XCTAssertEqual(ClipboardColorParser.normalizedHex(from: input), expected) }
        for input in ["#12", "#gggggg", "red #ffffff", "rgb(256,0,0)", "rgb(-1,0,0)", "rgba(0,0,0,2)",
                      "rgb(0.5,0,0)", "hsl(361,50%,50%)", "hsl(0,101%,0%)", "hsl(0,50,50)", "rgb(0,0,0) extra", "rgb(nan,0,0)"] {
            XCTAssertNil(ClipboardColorParser.normalizedHex(from: input), input)
        }
        let components = ClipboardColorParser.rgbComponents(fromHex: "#123456")
        XCTAssertEqual(components?.r, 18)
        XCTAssertEqual(components?.g, 52)
        XCTAssertEqual(components?.b, 86)
        XCTAssertNil(ClipboardColorParser.rgbComponents(fromHex: "invalid"))
    }

    func testFactoriesAndContentHashes() throws {
        XCTAssertNil(ClipboardItem.makeText(" \n\t"))
        XCTAssertNil(ClipboardItem.makeText(String(repeating: "😀", count: ClipboardCaptureLimits.maxTextBytes / 4 + 1)))
        let text = try XCTUnwrap(ClipboardItem.makeText("hello\nworld"))
        XCTAssertEqual(text.kind, .text)
        XCTAssertEqual(text.previewText, "hello world")
        XCTAssertEqual(text.contentHash, SHA256.hash(data: Data("hello\nworld".utf8)).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(text.contentHash, ClipboardItem.makeText("hello\nworld")?.contentHash)
        XCTAssertEqual(ClipboardItem.makeText("HTTPS://example.com/a")?.kind, .link)
        XCTAssertEqual(ClipboardItem.makeText("#abc")?.colorHex, "#AABBCC")
        XCTAssertEqual(ClipboardItem.makeText("#abc")?.kind, .color)
        XCTAssertEqual(ClipboardItem.makeText("https://example.com some text")?.kind, .text)
        XCTAssertLessThanOrEqual(try XCTUnwrap(ClipboardItem.makeText(String(repeating: "x", count: 400))).previewText.count, 240)
        let files = try XCTUnwrap(ClipboardItem.makeFiles(["/tmp/a/../b", "/tmp/b", "/tmp/a"]))
        XCTAssertEqual(files.filePaths, ["/tmp/a", "/tmp/b"])
        XCTAssertEqual(files.contentHash, ClipboardItem.makeFiles(["/tmp/b", "/tmp/a"])?.contentHash)
        XCTAssertNil(ClipboardItem.makeFiles(["", "  "]))
        XCTAssertNil(ClipboardItem.makeImage(pngOrCompressedData: Data(), width: 1, height: 1))
        XCTAssertNil(ClipboardItem.makeImage(pngOrCompressedData: Data([1]), width: 0, height: 1))
        XCTAssertNil(ClipboardItem.makeImage(pngOrCompressedData: Data([1]), width: 1, height: 1, blobExtension: "../png"))
        XCTAssertNil(ClipboardItem.makeImage(pngOrCompressedData: Data(repeating: 1, count: ClipboardCaptureLimits.maxImageBytes + 1), width: 1, height: 1))
    }

    func testPrivacyPolicy() {
        for type in ClipboardPrivacyPolicy.concealedPasteboardTypes {
            XCTAssertTrue(ClipboardPrivacyPolicy.shouldIgnore(pasteboardTypes: [type], sourceBundleID: nil,
                                                            excludedBundleIDs: [], ignoreConcealed: true))
            XCTAssertFalse(ClipboardPrivacyPolicy.shouldIgnore(pasteboardTypes: [type], sourceBundleID: nil,
                                                             excludedBundleIDs: [], ignoreConcealed: false))
        }
        for bundle in ClipboardPrivacyPolicy.defaultSensitiveBundleIDs {
            XCTAssertTrue(ClipboardPrivacyPolicy.shouldIgnore(pasteboardTypes: [], sourceBundleID: bundle.uppercased(),
                                                            excludedBundleIDs: [], ignoreConcealed: true))
        }
        XCTAssertTrue(ClipboardPrivacyPolicy.shouldIgnore(pasteboardTypes: [], sourceBundleID: "COM.EXAMPLE.APP",
                                                        excludedBundleIDs: ["com.example.app"], ignoreConcealed: false))
        XCTAssertTrue(ClipboardPrivacyPolicy.shouldIgnore(pasteboardTypes: [ClipboardPrivacyPolicy.internalMarkerType],
                                                        sourceBundleID: nil, excludedBundleIDs: [], ignoreConcealed: false))
        XCTAssertFalse(ClipboardPrivacyPolicy.shouldIgnore(pasteboardTypes: [], sourceBundleID: "com.apple.Passwords",
                                                         excludedBundleIDs: [], ignoreConcealed: false))
    }

    func testSensitivePatternFilterIsOptInAndRecognizesPrivateKeyHeaders() {
        XCTAssertFalse(UserPreferences().clipboardSkipSensitivePatterns)
        for label in ["", "RSA ", "EC ", "DSA ", "OPENSSH ", "ENCRYPTED "] {
            let header = "-----BEGIN " + label + "PRIVATE KEY-----"
            XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("配置\n" + header + "\n"))
        }
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive("-----BEGIN " + "PUBLIC KEY-----"))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive("-----BEGIN " + "CERTIFICATE-----"))
    }

    func testSensitivePatternProviderTokensRequireBoundariesAndExpectedLengths() {
        let cloud = "AKIA" + String(repeating: "0", count: 16)
        let classic = "ghp_" + String(repeating: "x", count: 36)
        let scoped = "github_pat_" + String(repeating: "0", count: 22) + "_" + String(repeating: "x", count: 59)
        let gitLab = "glpat-" + String(repeating: "x", count: 20)
        let google = "AIza" + String(repeating: "0", count: 35)
        for token in [cloud, classic, scoped, gitLab, google] {
            XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("token=\"" + token + "\""))
            XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive("prefix" + token))
            XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(String(token.dropLast())))
            XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(token + "x"))
        }
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive("ASIA" + String(repeating: "a", count: 16)))
    }

    func testSensitivePatternPreservesTokenCaseAndTextBoundaries() {
        let body = String(repeating: "0", count: 16)
        let cloud = "ASIA" + body
        for context in ["\t\r\n  ", "line one\nAuthorization: Bearer ", "bearer ", "https://example.org/?id=1&token="] {
            XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(context + cloud + "&end=1"))
        }
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(cloud.lowercased()))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive("GHP_" + String(repeating: "0", count: 36)))
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("ghp_" + String(repeating: "Xy", count: 18)))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive("-----begin " + "private key-----"))
    }

    func testSensitivePatternHandlesInvisibleBoundariesAndEmbeddedCharacters() {
        let body = String(repeating: "0", count: 16)
        let cloud = "AKIA" + body
        for marker in ["\u{FEFF}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}"] {
            XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("label" + marker + cloud))
            XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("AK" + marker + "IA" + body))
            XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("-----BEGIN " + "PRI" + marker + "VATE KEY-----"))
            XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive("Hello" + marker + "world"))
        }
    }

    func testSensitivePatternRequiresStructuredSignedJWT() {
        func segment(_ json: String) -> String {
            Data(json.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = segment(#"{"alg":"test"}"#)
        let payload = segment(#"{"sample":true}"#)
        let signature = String(repeating: "0", count: 43)
        let body = "." + payload + "." + signature
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("Bearer " + header + body))
        let spaced = segment("{\n \"alg\": \"test\" }") + "." + segment(#"{ "sample": true }"#) + "." + signature
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive("https://example.org/?t=" + spaced + "&page=1"))
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(header + "\u{200B}" + body))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(payload + body))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(segment(#"{"alg":"none"}"#) + body))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(header + "." + payload + "."))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(header + ".example.com"))
    }

    func testSensitivePatternAllowsOrdinaryClipboardText() {
        for sample in [
            "", UUID().uuidString, "https://example.org/docs/guide.html?q=hello#section",
            "787779c", String(repeating: "0123456789abcdef", count: 2) + "01234567",
            "data:image/png;base64,iVBORw0KGgo" + String(repeating: "A", count: 2048),
            "https://example.org/?token=" + UUID().uuidString + "&ref=main&format=1.2.3",
            "https://example.org/?sha=" + String(repeating: "deadbeef", count: 5),
            "Bearer " + String(repeating: "abc123", count: 24),
            "👩‍💻 开发笔记\n\u{FEFF}示例文本",
            "Please review the meeting notes before Friday.",
            "let token = configuration.apiToken ?? \"\"", "普通文本和表情 👋"
        ] {
            XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(sample))
        }
    }

    func testSensitivePatternBoundsWorkByUTF8BytesOnLargeInputs() {
        let header = "-----BEGIN " + "PRIVATE KEY-----"
        let limit = ClipboardCaptureLimits.maxTextBytes
        let padding = String(repeating: " ", count: limit - header.utf8.count)
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(padding + header))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(" " + padding + header))
        let beyondEightKB = String(repeating: " ", count: 9 * 1024) + header
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(beyondEightKB))
        let multByteBeyondLimit = String(repeating: "中", count: (limit / 3) + 10) + header
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(multByteBeyondLimit))
        for end in ["é", "中", "🧪"] {
            for cut in 1..<end.utf8.count {
                let prefix = String(repeating: " ", count: limit - cut)
                XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(prefix + end + header))
                let inside = "-----BEGIN " + "PRI\u{200B}VATE KEY-----"
                let gap = String(repeating: " ", count: limit - inside.utf8.count - cut)
                XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(inside + gap + end))
            }
        }
        let invisible = String(repeating: "\u{200B}", count: 3000)
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(invisible + header))
        let oversized = String(repeating: " ", count: limit + 1024)
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(oversized + header))
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(header + "\n" + oversized))
    }

    func testSensitivePatternWhitespaceAndStrictCharsets() {
        let multiSpaceHeader = "-----BEGIN" + "  \t\n" + "PRIVATE KEY-----"
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(multiSpaceHeader))
        let badGitLab = "glpat-" + String(repeating: "!", count: 20)
        let badGoogle = "AIza" + String(repeating: ".", count: 35)
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(badGitLab))
        XCTAssertFalse(ClipboardSensitivePatternDetector.looksSensitive(badGoogle))
        let okGitLab = "glpat-" + String(repeating: "a", count: 20)
        let okGoogle = "AIza" + String(repeating: "b", count: 35)
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(okGitLab))
        XCTAssertTrue(ClipboardSensitivePatternDetector.looksSensitive(okGoogle))
    }

    func testExplicitCopySourcesUseTheSameAppExclusionsAsPolling() {
        let source = "COM.LEEINX.SAUM"
        let excluded: Set<String> = ["com.leeinx.saum"]
        XCTAssertTrue(ClipboardPrivacyPolicy.shouldIgnoreSource(source, excludedBundleIDs: excluded, ignoreConcealed: false))
        XCTAssertTrue(ClipboardPrivacyPolicy.shouldIgnore(
            pasteboardTypes: [], sourceBundleID: source, excludedBundleIDs: excluded, ignoreConcealed: false
        ))
        XCTAssertFalse(ClipboardPrivacyPolicy.shouldIgnoreSource(source, excludedBundleIDs: [], ignoreConcealed: true))
        XCTAssertTrue(ClipboardPrivacyPolicy.shouldIgnore(
            pasteboardTypes: ["org.nspasteboard.TransientType"], sourceBundleID: source, excludedBundleIDs: [], ignoreConcealed: true
        ))
    }

    func testSearchCategoriesMultipleWordsAndFuzzyScores() throws {
        var pinned = try XCTUnwrap(ClipboardItem.makeText("older", now: Date(timeIntervalSince1970: 1)))
        pinned.isPinned = true
        let plain = try XCTUnwrap(ClipboardItem.makeText("Hello wonderful world", now: Date(timeIntervalSince1970: 2)))
        let recent = try XCTUnwrap(ClipboardItem.makeText("newest", now: Date(timeIntervalSince1970: 3)))
        let link = try XCTUnwrap(ClipboardItem.makeText("https://example.com"))
        let items = [plain, pinned, recent, link]
        XCTAssertEqual(ClipboardSearchEngine.filter(items, query: "", category: .all).first?.id, pinned.id)
        XCTAssertEqual(ClipboardSearchEngine.filter([plain, recent], query: " ", category: .all).first?.id, recent.id)
        XCTAssertEqual(ClipboardSearchEngine.filter(items, query: "HELLO world", category: .text), [plain])
        XCTAssertEqual(ClipboardSearchEngine.filter(items, query: "hlw", category: .all), [plain])
        XCTAssertTrue(ClipboardSearchEngine.filter(items, query: "hello missing", category: .all).isEmpty)
        XCTAssertEqual(ClipboardSearchEngine.filter(items, query: "", category: .pinned), [pinned])
        XCTAssertEqual(ClipboardSearchEngine.filter(items, query: "", category: .link), [link])
        XCTAssertTrue(ClipboardSearchEngine.filter(items, query: "", category: .image).isEmpty)
        let prefix = try XCTUnwrap(ClipboardItem.makeText("world start"))
        let substring = try XCTUnwrap(ClipboardItem.makeText("a world"))
        XCTAssertEqual(ClipboardSearchEngine.filter([substring, prefix], query: "world", category: .all), [prefix, substring])
    }

    func testSQLitePersistenceDedupPinAndTouch() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let first = try XCTUnwrap(ClipboardItem.makeText("persist", sourceAppName: "Original", now: Date(timeIntervalSince1970: 1)))
        try await store.upsert(first)
        let pinned = try await store.togglePin(id: first.id)
        XCTAssertTrue(pinned)
        let duplicate = try XCTUnwrap(ClipboardItem.makeText("persist", sourceAppName: "Updated", now: Date(timeIntervalSince1970: 5)))
        let merged = try await store.upsert(duplicate)
        XCTAssertEqual(merged.id, first.id)
        XCTAssertTrue(merged.isPinned)
        XCTAssertEqual(merged.sourceAppName, "Updated")
        XCTAssertEqual(merged.createdAt, first.createdAt)
        XCTAssertEqual(merged.lastUsedAt, duplicate.lastUsedAt)
        await store.close()
        let loaded = try await store.loadRecent()
        XCTAssertEqual(loaded, [merged])
        let unpinned = try await store.togglePin(id: first.id)
        XCTAssertFalse(unpinned)
        try await store.touchUsed(id: first.id, at: Date(timeIntervalSince1970: 10))
        let touched = try await store.loadRecent(limit: 1)
        XCTAssertEqual(touched.first?.lastUsedAt, Date(timeIntervalSince1970: 10))
        for (url, mode) in [(directory, 0o700), (directory.appendingPathComponent("blobs"), 0o700),
                            (directory.appendingPathComponent("history.sqlite3"), 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, mode)
        }
        try await store.clearAll()
        let empty = try await store.loadRecent()
        XCTAssertTrue(empty.isEmpty)
        await store.close()
    }

    func testMultiFileDedupPersistsAcrossReopen() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let first = try XCTUnwrap(ClipboardItem.makeFiles(["/tmp/first", "/tmp/second"]))
        try await store.upsert(first)
        let duplicate = try XCTUnwrap(ClipboardItem.makeFiles(["/tmp/second", "/tmp/first"]))
        let merged = try await store.upsert(duplicate)
        XCTAssertEqual(merged.id, first.id)
        XCTAssertEqual(merged.filePaths, ["/tmp/first", "/tmp/second"])
        await store.close()

        let reopened = try await store.loadRecent()
        XCTAssertEqual(reopened.count, 1)
        XCTAssertEqual(reopened.first?.id, first.id)
        XCTAssertEqual(reopened.first?.filePaths, ["/tmp/first", "/tmp/second"])
        await store.close()
    }

    func testImageBlobsDeletionClearAndPathTraversal() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let data = Data([1, 2, 3])
        let image = try XCTUnwrap(ClipboardItem.makeImage(pngOrCompressedData: data, width: 2, height: 2))
        let name = try XCTUnwrap(image.imageBlobFilename)
        try await store.upsert(image, imageData: data)
        let loadedData = await store.loadImageData(blobFilename: name)
        XCTAssertEqual(loadedData, data)
        let blobAttributes = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("blobs/" + name).path)
        XCTAssertEqual((blobAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let traversal = await store.loadImageData(blobFilename: "../history.sqlite3")
        let absolute = await store.loadImageData(blobFilename: "/etc/passwd")
        XCTAssertNil(traversal)
        XCTAssertNil(absolute)
        let pinResult = try await store.togglePin(id: image.id)
        XCTAssertTrue(pinResult)
        let text = try XCTUnwrap(ClipboardItem.makeText("remove me"))
        try await store.upsert(text)
        let orphan = directory.appendingPathComponent("blobs/orphan.png")
        try Data([9]).write(to: orphan)
        try await store.clearUnpinned()
        let remaining = try await store.loadRecent()
        XCTAssertEqual(remaining.map(\.id), [image.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        try await store.delete(id: image.id)
        let deleted = await store.loadImageData(blobFilename: name)
        let bytes = await store.diskUsageBytes()
        XCTAssertNil(deleted)
        XCTAssertEqual(bytes, 0)
        await store.close()
    }

    func testCountAndDiskEvictionPreservePinned() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        var pinned = try XCTUnwrap(ClipboardItem.makeText("pinned", now: Date(timeIntervalSince1970: 0)))
        pinned.isPinned = true
        try await store.upsert(pinned)
        for index in 1...3 {
            let item = try XCTUnwrap(ClipboardItem.makeText("text \(index)", now: Date(timeIntervalSince1970: Double(index))))
            try await store.upsert(item, maxUnpinnedCount: 2)
        }
        let counted = try await store.loadRecent()
        XCTAssertEqual(counted.count, 3)
        XCTAssertFalse(counted.contains { $0.textContent == "text 1" })
        try await store.clearUnpinned()
        let firstData = Data([1, 2, 3])
        let secondData = Data([4, 5, 6])
        let first = try XCTUnwrap(ClipboardItem.makeImage(pngOrCompressedData: firstData, width: 1, height: 1, now: Date(timeIntervalSince1970: 4)))
        let second = try XCTUnwrap(ClipboardItem.makeImage(pngOrCompressedData: secondData, width: 1, height: 1, now: Date(timeIntervalSince1970: 5)))
        try await store.upsert(first, imageData: firstData, maxImageDiskBytes: 4)
        try await store.upsert(second, imageData: secondData, maxImageDiskBytes: 4)
        let evicted = try await store.loadRecent()
        XCTAssertEqual(Set(evicted.map(\.id)), [pinned.id, second.id])
        let bytes = await store.diskUsageBytes()
        XCTAssertEqual(bytes, 3)
        let oldBlob = await store.loadImageData(blobFilename: try XCTUnwrap(first.imageBlobFilename))
        XCTAssertNil(oldBlob)
        _ = try await store.togglePin(id: second.id)
        try await store.upsert(pinned, maxUnpinnedCount: 0, maxImageDiskBytes: 0)
        let preserved = try await store.loadRecent()
        XCTAssertEqual(preserved.count, 2)
        await store.close()
    }

    func testUnpinPrunesImmediatelyAtCurrentUnpinnedLimit() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let old = try XCTUnwrap(ClipboardItem.makeText("old", now: Date(timeIntervalSince1970: 1)))
        let middle = try XCTUnwrap(ClipboardItem.makeText("middle", now: Date(timeIntervalSince1970: 2)))
        let newest = try XCTUnwrap(ClipboardItem.makeText("newest", now: Date(timeIntervalSince1970: 3)))
        try await store.upsert(old, maxUnpinnedCount: 10)
        try await store.upsert(middle, maxUnpinnedCount: 10)
        try await store.upsert(newest, maxUnpinnedCount: 10)
        let pinned = try await store.togglePin(id: old.id)
        XCTAssertTrue(pinned)
        let unpinned = try await store.togglePin(id: old.id, maxUnpinnedCount: 1)
        XCTAssertFalse(unpinned)

        let remaining = try await store.loadRecent()
        XCTAssertEqual(remaining.map(\.id), [newest.id])
        await store.close()
    }

    func testRestoreDeletedItemPreservesPinAndMakesRoomBeforeReportingSuccess() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let snapshot = try XCTUnwrap(ClipboardItem.makeText("snapshot", now: Date(timeIntervalSince1970: 1)))
        let current = try XCTUnwrap(ClipboardItem.makeText("current", now: Date(timeIntervalSince1970: 2)))
        try await store.upsert(snapshot, maxUnpinnedCount: 10)
        try await store.delete(id: snapshot.id)
        try await store.upsert(current, maxUnpinnedCount: 1)

        let restored = try await store.restoreDeletedItem(snapshot, imageData: nil, maxUnpinnedCount: 1)
        XCTAssertEqual(restored.id, snapshot.id)
        XCTAssertFalse(restored.isPinned)
        let restoredLookup = try await store.loadFullItem(id: snapshot.id)
        XCTAssertNotNil(restoredLookup)
        let evictedLookup = try await store.loadFullItem(id: current.id)
        XCTAssertNil(evictedLookup)

        var pinnedSnapshot = try XCTUnwrap(ClipboardItem.makeText("pinned snapshot"))
        pinnedSnapshot.isPinned = true
        try await store.delete(id: snapshot.id)
        try await store.upsert(pinnedSnapshot)
        try await store.delete(id: pinnedSnapshot.id)
        let newCopy = try XCTUnwrap(ClipboardItem.makeText("pinned snapshot"))
        try await store.upsert(newCopy)
        let pinnedRestore = try await store.restoreDeletedItem(pinnedSnapshot, imageData: nil, maxUnpinnedCount: 0)
        XCTAssertEqual(pinnedRestore.id, newCopy.id)
        let pinnedLookup = try await store.loadFullItem(id: pinnedRestore.id)
        XCTAssertTrue(pinnedLookup?.isPinned == true)
        await store.close()
    }

    func testRestoreDeletedImageRollsBackCapacityEvictionOnFailure() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let data = Data([1, 2, 3])
        let snapshot = try XCTUnwrap(ClipboardItem.makeImage(pngOrCompressedData: data, width: 1, height: 1))
        try await store.upsert(snapshot, imageData: data)
        try await store.delete(id: snapshot.id)
        let laterCopy = try XCTUnwrap(ClipboardItem.makeText("occupies the only slot"))
        try await store.upsert(laterCopy, maxUnpinnedCount: 1)

        do {
            _ = try await store.restoreDeletedItem(snapshot, imageData: data, maxUnpinnedCount: 1, maxImageDiskBytes: 0)
            XCTFail("Restoring an unpinned image beyond the disk limit must fail")
        } catch {
            let remaining = try await store.loadRecent()
            XCTAssertEqual(remaining.map(\.id), [laterCopy.id])
            let filename = try XCTUnwrap(snapshot.imageBlobFilename)
            let orphan = await store.loadImageData(blobFilename: filename)
            XCTAssertNil(orphan)
        }
        let restored = try await store.restoreDeletedItem(snapshot, imageData: data, maxUnpinnedCount: 1, maxImageDiskBytes: data.count)
        XCTAssertEqual(restored.id, snapshot.id)
        let remaining = try await store.loadRecent()
        XCTAssertEqual(remaining.map(\.id), [snapshot.id])
        await store.close()
    }

    func testImageDiskEvictionPreservesOlderUnpinnedText() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let oldText = try XCTUnwrap(ClipboardItem.makeText("older text", now: Date(timeIntervalSince1970: 1)))
        let newerImageData = Data([1, 2, 3])
        let newerImage = try XCTUnwrap(ClipboardItem.makeImage(
            pngOrCompressedData: newerImageData, width: 1, height: 1,
            now: Date(timeIntervalSince1970: 2)
        ))
        try await store.upsert(oldText, maxUnpinnedCount: 10, maxImageDiskBytes: 10)
        try await store.upsert(newerImage, imageData: newerImageData, maxUnpinnedCount: 10, maxImageDiskBytes: 0)
        let remaining = try await store.loadRecent()
        XCTAssertEqual(remaining.map(\.id), [oldText.id])
        XCTAssertEqual(remaining.first?.textContent, "older text")
        let diskUsage = await store.diskUsageBytes()
        XCTAssertEqual(diskUsage, 0)
        await store.close()
    }

    func testInvalidImageRollsBackAndStoreRemainsUsable() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let image = try XCTUnwrap(ClipboardItem.makeImage(pngOrCompressedData: Data([1]), width: 1, height: 1))
        do {
            try await store.upsert(image, imageData: Data([2]))
            XCTFail("Mismatched content must be rejected")
        } catch {
            XCTAssertTrue(String(reflecting: error).contains("invalidImage"), "Unexpected error: \(error)")
        }
        let empty = try await store.loadRecent()
        XCTAssertTrue(empty.isEmpty)
        try await store.upsert(image, imageData: Data([1]))
        let items = try await store.loadRecent()
        XCTAssertEqual(items.count, 1)
        await store.close()
    }

    func testPruneToLimitsAndDatabaseSidecarPermissions() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let first = try XCTUnwrap(ClipboardItem.makeText("one", now: Date(timeIntervalSince1970: 1)))
        let second = try XCTUnwrap(ClipboardItem.makeText("two", now: Date(timeIntervalSince1970: 2)))
        let pinned = try XCTUnwrap(ClipboardItem.makeText("pinned", now: Date(timeIntervalSince1970: 3)))
        try await store.upsert(first, maxUnpinnedCount: 10)
        try await store.upsert(second, maxUnpinnedCount: 10)
        try await store.upsert(pinned, maxUnpinnedCount: 10)
        _ = try await store.togglePin(id: pinned.id)

        try await store.pruneToLimits(maxUnpinnedCount: 1)
        let remaining = try await store.loadRecent()
        XCTAssertEqual(Set(remaining.map(\.id)), Set([pinned.id, second.id]))

        let basePath = directory.appendingPathComponent("history.sqlite3").path
        for path in [basePath, basePath + "-wal", basePath + "-shm"] where FileManager.default.fileExists(atPath: path) {
            let perms = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(perms?.intValue, 0o600, "Expected 0600 on \(path)")
        }
        await store.close()
    }

    func testAccessibilityRectConversionAcrossMultiMonitorLayouts() {
        let primaryMaxY: CGFloat = 1000
        // Primary display (AX y = 100..120 -> AppKit y = 880..900)
        let primary = ClipboardPanelPlacement.appKitRect(
            fromAccessibilityRect: CGRect(x: 200, y: 100, width: 2, height: 20),
            primaryScreenMaxY: primaryMaxY
        )
        XCTAssertEqual(primary, CGRect(x: 200, y: 880, width: 2, height: 20))

        // Secondary display stacked ABOVE primary (AX y = -400..-380 -> AppKit y = 1380..1400)
        let upper = ClipboardPanelPlacement.appKitRect(
            fromAccessibilityRect: CGRect(x: 50, y: -400, width: 2, height: 20),
            primaryScreenMaxY: primaryMaxY
        )
        XCTAssertEqual(upper, CGRect(x: 50, y: 1380, width: 2, height: 20))

        // Secondary display stacked BELOW primary (AX y = 1050..1070 -> AppKit y = -70..-50)
        let lower = ClipboardPanelPlacement.appKitRect(
            fromAccessibilityRect: CGRect(x: 50, y: 1050, width: 2, height: 20),
            primaryScreenMaxY: primaryMaxY
        )
        XCTAssertEqual(lower, CGRect(x: 50, y: -70, width: 2, height: 20))
    }

    func testClipboardPanelPlacementPrefersBelowCaretFlipsAboveAndClampsEdges() {
        let visibleFrame = CGRect(x: 0, y: 40, width: 1440, height: 860)
        let panelSize = CGSize(width: 580, height: 440)

        // Caret near top-left: places cleanly below caret with 10pt gap and 24pt left lead-in.
        let topCaret = ClipboardPanelAnchor(rect: CGRect(x: 300, y: 760, width: 2, height: 20), kind: .textCaret)
        let below = ClipboardPanelPlacement.placement(panelSize: panelSize, anchor: topCaret, visibleFrame: visibleFrame)
        XCTAssertTrue(below.placedBelowAnchor)
        XCTAssertEqual(below.origin.x, 276)
        XCTAssertEqual(below.origin.y, 760 - 10 - 440)

        // Caret near bottom-right: flips above caret and clamps inside right edgeInset (12pt).
        let bottomCaret = ClipboardPanelAnchor(rect: CGRect(x: 1380, y: 120, width: 2, height: 20), kind: .textCaret)
        let above = ClipboardPanelPlacement.placement(panelSize: panelSize, anchor: bottomCaret, visibleFrame: visibleFrame)
        XCTAssertFalse(above.placedBelowAnchor)
        XCTAssertEqual(above.origin.x, 1440 - 12 - 580)
        XCTAssertEqual(above.origin.y, 140 + 10)

        // Usable caret / focused input guards reject zero and giant container frames.
        let screenFrames = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        XCTAssertFalse(ClipboardPanelPlacement.isUsableCaretRect(.zero, screenFrames: screenFrames))
        XCTAssertTrue(ClipboardPanelPlacement.isUsableCaretRect(topCaret.rect, screenFrames: screenFrames))
        XCTAssertFalse(ClipboardPanelPlacement.isUsableFocusedInputRect(CGRect(x: 0, y: 0, width: 1200, height: 800), screenFrames: screenFrames))
        XCTAssertTrue(ClipboardPanelPlacement.isUsableFocusedInputRect(CGRect(x: 100, y: 300, width: 420, height: 32), screenFrames: screenFrames))
    }

    func testSearchSummariesMatchesBeyond2048CharsCJKFuzzyAndDedupMetadata() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)

        let deepPayload = String(repeating: "prefix-line ", count: 400)
            + "needle-token-4500 剪贴板深层检索 fuzzyTarget"
        XCTAssertGreaterThan(deepPayload.count, 4_500)
        let item = try XCTUnwrap(ClipboardItem.makeText(deepPayload, sourceAppName: "OldAppZ99", now: Date(timeIntervalSince1970: 10)))
        let stored = try await store.upsert(item)

        let panelSummaries = try await store.loadPanelSummaries(unpinnedLimit: 200)
        let summary = try XCTUnwrap(panelSummaries.first)
        XCTAssertNil(summary.textContent)
        XCTAssertLessThanOrEqual(summary.normalizedSearchText.count, 2_048)
        XCTAssertTrue(ClipboardSearchEngine.filter(panelSummaries, query: "needle-token-4500", category: .all).isEmpty)

        let exactHits = try await store.searchSummaries(query: "needle-token-4500", category: .all)
        XCTAssertEqual(exactHits.map(\.id), [stored.id])
        XCTAssertNil(exactHits.first?.textContent)

        let cjkHits = try await store.searchSummaries(query: "深层检索", category: .text)
        XCTAssertEqual(cjkHits.map(\.id), [stored.id])

        let fuzzyHits = try await store.searchSummaries(query: "fzytgt", category: .all)
        XCTAssertEqual(fuzzyHits.map(\.id), [stored.id])

        let unpinnedFilter = try await store.searchSummaries(query: "needle-token-4500", category: .pinned)
        XCTAssertTrue(unpinnedFilter.isEmpty)

        _ = try await store.togglePin(id: stored.id)
        let pinnedHits = try await store.searchSummaries(query: "needle-token-4500", category: .pinned)
        XCTAssertEqual(pinnedHits.map(\.id), [stored.id])
        XCTAssertEqual(pinnedHits.first?.isPinned, true)

        let duplicate = try XCTUnwrap(ClipboardItem.makeText(deepPayload, sourceAppName: "XcodeBeta", now: Date(timeIntervalSince1970: 20)))
        _ = try await store.upsert(duplicate)
        let updatedSourceHits = try await store.searchSummaries(query: "xcodebeta", category: .all)
        XCTAssertEqual(updatedSourceHits.map(\.id), [stored.id])
        let staleSourceHits = try await store.searchSummaries(query: "oldappz99", category: .all)
        XCTAssertTrue(staleSourceHits.isEmpty)

        try await store.delete(id: stored.id)
        let afterDelete = try await store.searchSummaries(query: "needle-token-4500", category: .all)
        XCTAssertTrue(afterDelete.isEmpty)
        await store.close()
    }

    func testPanelSummariesAndSearchReach250PinnedAnd200UnpinnedWhileFirstPageStaysBounded() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)

        for index in 0..<250 {
            var pinned = try XCTUnwrap(ClipboardItem.makeText(
                "pinned-record-\(index)",
                now: Date(timeIntervalSince1970: Double(index + 1))
            ))
            pinned.isPinned = true
            _ = try await store.upsert(pinned, maxUnpinnedCount: 200)
        }
        for index in 0..<200 {
            let label = index == 0 ? "oldest-unpinned-sentinel-qzx" : "unpinned-record-\(index)"
            let unpinned = try XCTUnwrap(ClipboardItem.makeText(
                label,
                now: Date(timeIntervalSince1970: Double(1_000 + index))
            ))
            _ = try await store.upsert(unpinned, maxUnpinnedCount: 200)
        }

        let panelRows = try await store.loadPanelSummaries(unpinnedLimit: 200)
        XCTAssertEqual(panelRows.count, 450)
        XCTAssertEqual(panelRows.prefix(250).allSatisfy(\.isPinned), true)
        XCTAssertEqual(panelRows.dropFirst(250).allSatisfy { !$0.isPinned }, true)

        let oldestUnpinnedHits = try await store.searchSummaries(query: "oldest-unpinned-sentinel-qzx", category: .all)
        XCTAssertEqual(oldestUnpinnedHits.count, 1)
        XCTAssertEqual(oldestUnpinnedHits.first?.previewText, "oldest-unpinned-sentinel-qzx")

        let coordinator = ClipboardOperationCoordinator(store: store)
        coordinator.setHistoryScope(.panel)
        let panelLoaded = await coordinator.load(limit: 200)
        XCTAssertTrue(panelLoaded)
        XCTAssertEqual(coordinator.state.items.count, 450)
        XCTAssertTrue(coordinator.state.hasVerifiedStoreContents)

        coordinator.setHistoryScope(.firstPage)
        XCTAssertLessThanOrEqual(coordinator.state.items.count, 12)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
        let firstPageLoaded = await coordinator.load(limit: 200)
        XCTAssertTrue(firstPageLoaded)
        XCTAssertLessThanOrEqual(coordinator.state.items.count, 12)
        XCTAssertFalse(coordinator.state.hasVerifiedStoreContents)
        await store.close()
    }

    func testSQLiteTextBindingPreservesEmbeddedNul() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardHistoryStore(directoryURL: directory)
        let payload = "alpha\u{0000}omega-sentinel"
        let item = try XCTUnwrap(ClipboardItem.makeText(payload, now: Date(timeIntervalSince1970: 42)))
        _ = try await store.upsert(item)

        let loaded = try await store.loadFullItem(id: item.id)
        XCTAssertEqual(loaded?.textContent, payload)

        let hits = try await store.searchSummaries(query: "omega-sentinel", category: .all)
        XCTAssertEqual(hits.map(\.id), [item.id])
        await store.close()
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SaumClipboardTests-" + UUID().uuidString, isDirectory: true)
    }
}
