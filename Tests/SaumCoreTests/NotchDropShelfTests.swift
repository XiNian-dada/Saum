import XCTest
@testable import SaumCore

final class NotchDropShelfTests: XCTestCase {
    func testDropShelfQueueDeduplicatesAndCapsItems() {
        var queue = NotchDropShelfQueue()
        XCTAssertTrue(queue.isEmpty)

        let a = NotchDropItem(url: URL(fileURLWithPath: "/tmp/report.pdf"), fileSizeBytes: 2048)
        let b = NotchDropItem(url: URL(fileURLWithPath: "/tmp/mockup.png"), fileSizeBytes: 4096)
        let dupA = NotchDropItem(url: URL(fileURLWithPath: "/tmp/./report.pdf"), fileSizeBytes: 2048)

        XCTAssertEqual(queue.add([a, b, dupA]), 2)
        XCTAssertEqual(queue.count, 2)
        XCTAssertEqual(queue.items.map(\.fileName), ["report.pdf", "mockup.png"])

        // Re-dropping mockup.png promotes it to front without creating a duplicate
        let bAgain = NotchDropItem(url: URL(fileURLWithPath: "/tmp/mockup.png"))
        XCTAssertEqual(queue.add([bAgain]), 1)
        XCTAssertEqual(queue.count, 2)
        XCTAssertEqual(queue.items.first?.fileName, "mockup.png")

        // Cap enforced at maxItems (12)
        let batch = (1...15).map { NotchDropItem(url: URL(fileURLWithPath: "/tmp/file-\($0).txt")) }
        queue.add(batch)
        XCTAssertEqual(queue.count, NotchDropShelfQueue.maxItems)

        queue.remove(urls: [URL(fileURLWithPath: "/tmp/file-1.txt")])
        XCTAssertEqual(queue.count, NotchDropShelfQueue.maxItems - 1)

        queue.clear()
        XCTAssertTrue(queue.isEmpty)
    }

    func testEffectiveIncomingURLsMatchesFrontInsertionCapAndPathDeduplication() {
        let urls = [
            URL(fileURLWithPath: "/tmp/first.txt"),
            URL(fileURLWithPath: "/tmp/./first.txt"),
            URL(fileURLWithPath: "/tmp/second.txt")
        ] + (3...15).map { URL(fileURLWithPath: "/tmp/file-\($0).txt") }

        let effective = NotchDropShelfQueue.effectiveIncomingURLs(urls)

        XCTAssertEqual(effective.count, NotchDropShelfQueue.maxItems)
        XCTAssertEqual(effective.first?.path, "/tmp/first.txt")
        XCTAssertEqual(effective.last?.path, "/tmp/file-12.txt")
        XCTAssertEqual(Set(effective.map(\.path)).count, effective.count)
    }

    func testDropShelfPreferenceDefaultsOnAndRespectsExplicitOff() throws {
        let legacyJSON = #"{"notchIslandEnabled":true}"#
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(prefs.notchDropShelfEnabled)

        let offJSON = #"{"notchDropShelfEnabled":false}"#
        let offPrefs = try JSONDecoder().decode(UserPreferences.self, from: Data(offJSON.utf8))
        XCTAssertFalse(offPrefs.notchDropShelfEnabled)
    }

    func testDropShelfQueueDeduplicatesClipboardImagesByContentHashAndReturnsEvicted() {
        var queue = NotchDropShelfQueue()
        let img1 = NotchDropItem(
            url: URL(fileURLWithPath: "/tmp/SaumDropShelfClipboard/Clipboard_10-00-01.png"),
            isManagedTempFile: true,
            contentHash: "deadbeef00112233"
        )
        let img2 = NotchDropItem(
            url: URL(fileURLWithPath: "/tmp/SaumDropShelfClipboard/Clipboard_10-00-02.png"),
            isManagedTempFile: true,
            contentHash: "cafebabe44556677"
        )
        let dupHash = NotchDropItem(
            url: URL(fileURLWithPath: "/tmp/SaumDropShelfClipboard/Clipboard_10-00-09.png"),
            isManagedTempFile: true,
            contentHash: "deadbeef00112233"
        )

        XCTAssertEqual(queue.addReturningEvicted([img1, img2]).addedCount, 2)
        XCTAssertEqual(queue.existingItem(matchingContentHash: "deadbeef00112233")?.id, img1.id)

        // Adding another item with the same contentHash promotes without leaving duplicates.
        let r = queue.addReturningEvicted([dupHash])
        XCTAssertEqual(r.addedCount, 1)
        XCTAssertEqual(queue.count, 2)
        XCTAssertEqual(queue.items.first?.id, dupHash.id)

        // Overflow beyond maxItems (12) returns evicted items so managed temp files can be cleaned up.
        let overflowBatch = (1...12).map {
            NotchDropItem(url: URL(fileURLWithPath: "/tmp/SaumDropShelfClipboard/item-\($0).png"), isManagedTempFile: true)
        }
        let overflowResult = queue.addReturningEvicted(overflowBatch)
        XCTAssertEqual(queue.count, NotchDropShelfQueue.maxItems)
        XCTAssertEqual(overflowResult.evicted.count, 2)
        XCTAssertTrue(overflowResult.evicted.allSatisfy(\.isManagedTempFile))
    }

    func testDropClipboardPlannerNamingFingerprintingAndSafeDeletionGuard() {
        let fixedDate = Date(timeIntervalSince1970: 1_764_682_542) // deterministic timestamp
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let zhName = NotchDropClipboardPlanner.suggestedFileName(format: .png, at: fixedDate, language: .zhHans, timeZone: tz)
        let enName = NotchDropClipboardPlanner.suggestedFileName(format: .jpeg, at: fixedDate, language: .en, collisionSuffix: "ab12cd", timeZone: tz)
        XCTAssertTrue(zhName.hasPrefix("剪贴板图片_"))
        XCTAssertTrue(zhName.hasSuffix(".png"))
        XCTAssertFalse(zhName.contains(":"))
        XCTAssertTrue(enName.hasPrefix("Clipboard_"))
        XCTAssertTrue(enName.hasSuffix("_ab12cd.jpg"))

        let h1 = NotchDropClipboardPlanner.contentFingerprint(for: Data([1, 2, 3, 4]))
        let h2 = NotchDropClipboardPlanner.contentFingerprint(for: Data([1, 2, 3, 4]))
        let h3 = NotchDropClipboardPlanner.contentFingerprint(for: Data([1, 2, 3, 5]))
        XCTAssertEqual(h1, h2)
        XCTAssertNotEqual(h1, h3)
        XCTAssertEqual(h1.count, 16)

        let staging = URL(fileURLWithPath: "/tmp/SaumDropShelfClipboard", isDirectory: true)
        let validManaged = staging.appendingPathComponent("Clipboard_21-35-42.png")
        let userFile = URL(fileURLWithPath: "/Users/bernard/Desktop/photo.png")
        let traversal = staging.appendingPathComponent("../photo.png")

        XCTAssertTrue(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(url: validManaged, stagingDirectory: staging, isManagedTempFile: true))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(url: validManaged, stagingDirectory: staging, isManagedTempFile: false))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(url: userFile, stagingDirectory: staging, isManagedTempFile: true))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(url: traversal, stagingDirectory: staging, isManagedTempFile: true))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(url: staging, stagingDirectory: staging, isManagedTempFile: true))
    }

    func testDropShelfHitPolicyStaysStrictlyTightToPhysicalNotchAndOpenCard() {
        let centerX: CGFloat = 756
        let topY: CGFloat = 982
        let notchW: CGFloat = 186
        let notchH: CGFloat = 32

        // Directly over the physical notch triggers cleanly.
        XCTAssertTrue(NotchDropShelfHitPolicy.isPointerInCollapsedTriggerZone(
            point: CGPoint(x: centerX, y: topY - 18),
            notchCenterX: centerX,
            screenTopY: topY,
            notchWidth: notchW,
            notchHeight: notchH
        ))
        // Dragging near top browser tabs / window title bars (e.g. 60pt or 120pt below top) MUST NOT trigger.
        XCTAssertFalse(NotchDropShelfHitPolicy.isPointerInCollapsedTriggerZone(
            point: CGPoint(x: centerX, y: topY - 60),
            notchCenterX: centerX,
            screenTopY: topY,
            notchWidth: notchW,
            notchHeight: notchH
        ))
        XCTAssertFalse(NotchDropShelfHitPolicy.isPointerInCollapsedTriggerZone(
            point: CGPoint(x: centerX, y: topY - 120),
            notchCenterX: centerX,
            screenTopY: topY,
            notchWidth: notchW,
            notchHeight: notchH
        ))
        // Dragging horizontally away from the physical notch in the menu bar MUST NOT trigger.
        XCTAssertFalse(NotchDropShelfHitPolicy.isPointerInCollapsedTriggerZone(
            point: CGPoint(x: centerX + 150, y: topY - 16),
            notchCenterX: centerX,
            screenTopY: topY,
            notchWidth: notchW,
            notchHeight: notchH
        ))

        // Once open in `.dropShelf` (380x170 card), inside the card accepts, while transparent canvas below rejects.
        XCTAssertTrue(NotchDropShelfHitPolicy.isPointerInsideOpenDropShelf(
            point: CGPoint(x: centerX + 120, y: topY - 120),
            centerX: centerX,
            screenTopY: topY,
            islandWidth: 380,
            islandHeight: 170
        ))
        XCTAssertFalse(NotchDropShelfHitPolicy.isPointerInsideOpenDropShelf(
            point: CGPoint(x: centerX, y: topY - 210),
            centerX: centerX,
            screenTopY: topY,
            islandWidth: 380,
            islandHeight: 170
        ))
        XCTAssertFalse(NotchDropShelfHitPolicy.isPointerInsideOpenDropShelf(
            point: CGPoint(x: centerX + 230, y: topY - 80),
            centerX: centerX,
            screenTopY: topY,
            islandWidth: 380,
            islandHeight: 170
        ))
    }
}
