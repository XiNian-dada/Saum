import XCTest
@testable import SysPulseCore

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

    func testDropShelfPreferenceDefaultsOnAndRespectsExplicitOff() throws {
        let legacyJSON = #"{"notchIslandEnabled":true}"#
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(prefs.notchDropShelfEnabled)

        let offJSON = #"{"notchDropShelfEnabled":false}"#
        let offPrefs = try JSONDecoder().decode(UserPreferences.self, from: Data(offJSON.utf8))
        XCTAssertFalse(offPrefs.notchDropShelfEnabled)
    }
}
