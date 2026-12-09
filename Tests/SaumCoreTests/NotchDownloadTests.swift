import Foundation
import Testing
@testable import SaumCore

struct NotchDownloadTests {
    @Test func recognizesChromeDownloadAndCompletesWithStableIdentity() {
        var tracker = DownloadDirectoryDiffTracker()
        let root = URL(fileURLWithPath: "/tmp/Downloads")
        tracker.seed(entries: [], now: Date(timeIntervalSince1970: 1))
        let start = Date(timeIntervalSince1970: 2)
        _ = tracker.update(entries: [DownloadEntrySnapshot(fileName: "archive.zip.crdownload",
            url: root.appendingPathComponent("archive.zip.crdownload"), byteSize: 500, modifiedAt: start)], now: start)
        #expect(tracker.activeItems.first?.id == "archive.zip")
        let completed = tracker.update(entries: [DownloadEntrySnapshot(fileName: "archive.zip",
            url: root.appendingPathComponent("archive.zip"), byteSize: 900, modifiedAt: start)],
            now: start.addingTimeInterval(1))
        #expect(completed.first?.id == "archive.zip")
        #expect(completed.first?.phase == .completed)
    }

    @Test func seedIsSilentAndSafariProgressIsExact() {
        var tracker = DownloadDirectoryDiffTracker()
        let now = Date(timeIntervalSince1970: 1)
        let entry = DownloadEntrySnapshot(fileName: "movie.mov.download",
            url: URL(fileURLWithPath: "/tmp/movie.mov.download"), byteSize: 0,
            isDirectory: true, modifiedAt: now, safariBytesSoFar: 50, safariTotalBytes: 100)
        tracker.seed(entries: [entry], now: now)
        #expect(tracker.newlyCompleted.isEmpty)
        _ = tracker.update(entries: [entry], now: now)
        #expect(tracker.activeItems.first?.fraction == 0.5)
        #expect(tracker.activeItems.first?.percentInt == 50)
        let completed = tracker.update(entries: [DownloadEntrySnapshot(fileName: "movie.mov",
            url: URL(fileURLWithPath: "/tmp/movie.mov"), byteSize: 100, modifiedAt: now)], now: now.addingTimeInterval(1))
        #expect(completed.first?.id == "movie.mov")
        #expect(completed.first?.startedAt == now)
        #expect(tracker.activeItems.isEmpty)
    }

    private func entry(_ name: String, bytes: Int64 = 0, directory: Bool = false) -> DownloadEntrySnapshot {
        DownloadEntrySnapshot(fileName: name, url: URL(fileURLWithPath: "/tmp/Downloads/\(name)"),
            byteSize: bytes, isDirectory: directory, modifiedAt: Date(timeIntervalSince1970: 1))
    }

    @Test func chromeSpeedUsesEMAAndConcurrentItemsSortByActivity() {
        var tracker = DownloadDirectoryDiffTracker()
        let now = Date(timeIntervalSince1970: 10)
        tracker.seed(entries: [], now: now)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 100), entry("b.part", bytes: 100)], now: now)
        #expect(tracker.activeItems.count == 2)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 200), entry("b.part", bytes: 100)], now: now.addingTimeInterval(1))
        #expect(tracker.activeItems.first?.id == "a")
        let speed = tracker.activeItems.first?.bytesPerSecond ?? 0
        #expect(speed > 0 && speed < 100)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 400), entry("b.part", bytes: 500)], now: now.addingTimeInterval(2))
        #expect((tracker.activeItems.first(where: { $0.id == "a" })?.bytesPerSecond ?? 0) > speed)
        let completed = tracker.update(entries: [entry("a", bytes: 400), entry("b.part", bytes: 500)], now: now.addingTimeInterval(3))
        #expect(completed.first?.id == "a")
        #expect(tracker.activeItems.count == 1)
    }

    @Test func firefoxPlaceholderDoesNotCompleteUntilPartDisappearsAndCancellationIsSilent() {
        var tracker = DownloadDirectoryDiffTracker()
        _ = tracker.update(entries: [entry("file.zip.part", bytes: 400), entry("file.zip")])
        #expect(tracker.activeItems.count == 1)
        #expect(tracker.update(entries: [entry("file.zip.part", bytes: 500), entry("file.zip")]).isEmpty)
        #expect(tracker.update(entries: []).isEmpty)
        #expect(tracker.activeItems.isEmpty)
        _ = tracker.update(entries: [entry("next.zip.part", bytes: 500), entry("next.zip")])
        #expect(tracker.update(entries: [entry("next.zip", bytes: 500)]).first?.phase == .completed)
    }

    @Test func ariaCompanionUsesDestinationBytesAndDirectoryCompletionWorks() {
        var tracker = DownloadDirectoryDiffTracker()
        #expect(tracker.update(entries: [entry("orphan.aria2", bytes: 12)]).isEmpty)
        _ = tracker.update(entries: [entry("archive.zip.aria2", bytes: 12), entry("archive.zip", bytes: 900)])
        #expect(tracker.activeItems.first?.id == "archive.zip")
        #expect(tracker.activeItems.first?.bytesReceived == 900)
        #expect(tracker.update(entries: [entry("archive.zip", bytes: 900)]).first?.id == "archive.zip")
        _ = tracker.update(entries: [entry("Saum.app.crdownload", bytes: 500)])
        #expect(tracker.update(entries: [entry("Saum.app", directory: true)]).first?.phase == .completed)
    }

    @Test func existingOrdinaryFilesNeverGenerateCompletionsAndFractionsClamp() {
        var tracker = DownloadDirectoryDiffTracker()
        tracker.seed(entries: [entry("old.zip", bytes: 500)])
        #expect(tracker.update(entries: [entry("old.zip", bytes: 800), entry("new.zip", bytes: 900)]).isEmpty)
        let safari = DownloadEntrySnapshot(fileName: "sample.download", url: URL(fileURLWithPath: "/tmp/sample.download"),
            byteSize: 0, isDirectory: true, modifiedAt: .now, safariBytesSoFar: 120, safariTotalBytes: 100)
        _ = tracker.update(entries: [safari])
        #expect(tracker.activeItems.first?.fraction == 1)
        #expect(tracker.activeItems.first?.percentInt == 100)
    }

    @Test func cancellingReplacementOverExistingFileDoesNotAnnounceCompletion() {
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
        #expect(tracker.activeItems.count == 1)
        // Partial disappears while original file is untouched -> cancelled replacement, NOT a new completion.
        let cancelled = tracker.update(entries: [existing], now: oldTime.addingTimeInterval(10))
        #expect(cancelled.isEmpty)
        #expect(tracker.activeItems.isEmpty)
    }
}
