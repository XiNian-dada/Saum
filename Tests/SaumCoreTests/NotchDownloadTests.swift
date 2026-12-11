import Foundation
import XCTest
@testable import SaumCore

final class NotchDownloadTests: XCTestCase {
    func testRecognizesChromeDownloadAndCompletesWithStableIdentity() {
        var tracker = DownloadDirectoryDiffTracker()
        let root = URL(fileURLWithPath: "/tmp/Downloads")
        tracker.seed(entries: [], now: Date(timeIntervalSince1970: 1))
        let start = Date(timeIntervalSince1970: 2)
        _ = tracker.update(entries: [DownloadEntrySnapshot(
            fileName: "archive.zip.crdownload",
            url: root.appendingPathComponent("archive.zip.crdownload"),
            byteSize: 500,
            modifiedAt: start
        )], now: start)
        XCTAssertEqual(tracker.activeItems.first?.id, "archive.zip")
        let completed = tracker.update(entries: [DownloadEntrySnapshot(
            fileName: "archive.zip",
            url: root.appendingPathComponent("archive.zip"),
            byteSize: 900,
            modifiedAt: start
        )], now: start.addingTimeInterval(1))
        XCTAssertEqual(completed.first?.id, "archive.zip")
        XCTAssertEqual(completed.first?.phase, .completed)
    }

    func testSeedIsSilentAndSafariProgressIsExact() {
        var tracker = DownloadDirectoryDiffTracker()
        let now = Date(timeIntervalSince1970: 1)
        let entry = DownloadEntrySnapshot(
            fileName: "movie.mov.download",
            url: URL(fileURLWithPath: "/tmp/movie.mov.download"),
            byteSize: 0,
            isDirectory: true,
            modifiedAt: now,
            safariBytesSoFar: 50,
            safariTotalBytes: 100
        )
        tracker.seed(entries: [entry], now: now)
        XCTAssertTrue(tracker.newlyCompleted.isEmpty)
        _ = tracker.update(entries: [entry], now: now)
        XCTAssertEqual(tracker.activeItems.first?.fraction, 0.5)
        XCTAssertEqual(tracker.activeItems.first?.percentInt, 50)
        let completed = tracker.update(entries: [DownloadEntrySnapshot(
            fileName: "movie.mov",
            url: URL(fileURLWithPath: "/tmp/movie.mov"),
            byteSize: 100,
            modifiedAt: now
        )], now: now.addingTimeInterval(1))
        XCTAssertEqual(completed.first?.id, "movie.mov")
        XCTAssertEqual(completed.first?.startedAt, now)
        XCTAssertTrue(tracker.activeItems.isEmpty)
    }

    private func entry(_ name: String, bytes: Int64 = 0, directory: Bool = false) -> DownloadEntrySnapshot {
        DownloadEntrySnapshot(
            fileName: name,
            url: URL(fileURLWithPath: "/tmp/Downloads/\(name)"),
            byteSize: bytes,
            isDirectory: directory,
            modifiedAt: Date(timeIntervalSince1970: 1)
        )
    }

    func testChromeSpeedUsesEMAAndConcurrentItemsSortByActivity() {
        var tracker = DownloadDirectoryDiffTracker()
        let now = Date(timeIntervalSince1970: 10)
        tracker.seed(entries: [], now: now)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 100), entry("b.part", bytes: 100)], now: now)
        XCTAssertEqual(tracker.activeItems.count, 2)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 200), entry("b.part", bytes: 100)], now: now.addingTimeInterval(1))
        XCTAssertEqual(tracker.activeItems.first?.id, "a")
        let speed = tracker.activeItems.first?.bytesPerSecond ?? 0
        XCTAssertTrue(speed > 0 && speed < 100)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 400), entry("b.part", bytes: 500)], now: now.addingTimeInterval(2))
        XCTAssertGreaterThan(tracker.activeItems.first(where: { $0.id == "a" })?.bytesPerSecond ?? 0, speed)
        let completed = tracker.update(entries: [entry("a", bytes: 400), entry("b.part", bytes: 500)], now: now.addingTimeInterval(3))
        XCTAssertEqual(completed.first?.id, "a")
        XCTAssertEqual(tracker.activeItems.count, 1)
    }

    func testFirefoxPlaceholderDoesNotCompleteUntilPartDisappearsAndCancellationIsSilent() {
        var tracker = DownloadDirectoryDiffTracker()
        _ = tracker.update(entries: [entry("file.zip.part", bytes: 400), entry("file.zip")])
        XCTAssertEqual(tracker.activeItems.count, 1)
        XCTAssertTrue(tracker.update(entries: [entry("file.zip.part", bytes: 500), entry("file.zip")]).isEmpty)
        XCTAssertTrue(tracker.update(entries: []).isEmpty)
        XCTAssertTrue(tracker.activeItems.isEmpty)
        _ = tracker.update(entries: [entry("next.zip.part", bytes: 500), entry("next.zip")])
        XCTAssertEqual(tracker.update(entries: [entry("next.zip", bytes: 500)]).first?.phase, .completed)
    }

    func testAriaCompanionUsesDestinationBytesAndDirectoryCompletionWorks() {
        var tracker = DownloadDirectoryDiffTracker()
        XCTAssertTrue(tracker.update(entries: [entry("orphan.aria2", bytes: 12)]).isEmpty)
        _ = tracker.update(entries: [entry("archive.zip.aria2", bytes: 12), entry("archive.zip", bytes: 900)])
        XCTAssertEqual(tracker.activeItems.first?.id, "archive.zip")
        XCTAssertEqual(tracker.activeItems.first?.bytesReceived, 900)
        XCTAssertEqual(tracker.update(entries: [entry("archive.zip", bytes: 900)]).first?.id, "archive.zip")
        _ = tracker.update(entries: [entry("Saum.app.crdownload", bytes: 500)])
        XCTAssertEqual(tracker.update(entries: [entry("Saum.app", directory: true)]).first?.phase, .completed)
    }

    func testExistingOrdinaryFilesNeverGenerateCompletionsAndFractionsClamp() {
        var tracker = DownloadDirectoryDiffTracker()
        tracker.seed(entries: [entry("old.zip", bytes: 500)])
        XCTAssertTrue(tracker.update(entries: [entry("old.zip", bytes: 800), entry("new.zip", bytes: 900)]).isEmpty)
        let safari = DownloadEntrySnapshot(
            fileName: "sample.download",
            url: URL(fileURLWithPath: "/tmp/sample.download"),
            byteSize: 0,
            isDirectory: true,
            modifiedAt: .now,
            safariBytesSoFar: 120,
            safariTotalBytes: 100
        )
        _ = tracker.update(entries: [safari])
        XCTAssertEqual(tracker.activeItems.first?.fraction, 1)
        XCTAssertEqual(tracker.activeItems.first?.percentInt, 100)
    }

    func testCancellingReplacementOverExistingFileDoesNotAnnounceCompletion() {
        var tracker = DownloadDirectoryDiffTracker()
        let oldTime = Date(timeIntervalSince1970: 100)
        let existing = DownloadEntrySnapshot(
            fileName: "archive.zip",
            url: URL(fileURLWithPath: "/tmp/Downloads/archive.zip"),
            byteSize: 2048,
            modifiedAt: oldTime
        )
        tracker.seed(entries: [existing], now: oldTime)
        _ = tracker.update(entries: [existing, entry("archive.zip.crdownload", bytes: 512)], now: oldTime.addingTimeInterval(5))
        XCTAssertEqual(tracker.activeItems.count, 1)
        // Partial disappears while original file is untouched -> cancelled replacement, NOT a new completion.
        let cancelled = tracker.update(entries: [existing], now: oldTime.addingTimeInterval(10))
        XCTAssertTrue(cancelled.isEmpty)
        XCTAssertTrue(tracker.activeItems.isEmpty)
    }
}
