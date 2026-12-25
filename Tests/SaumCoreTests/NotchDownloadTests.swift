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
        XCTAssertEqual(tracker.activeItems.first?.displayName, "archive.zip")
        let downloadID = tracker.activeItems.first?.id
        let completed = tracker.update(entries: [DownloadEntrySnapshot(
            fileName: "archive.zip",
            url: root.appendingPathComponent("archive.zip"),
            byteSize: 900,
            modifiedAt: start
        )], now: start.addingTimeInterval(1))
        XCTAssertEqual(completed.first?.id, downloadID)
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
        let rewritingMetadata = self.entry("movie.mov.download", directory: true)
        XCTAssertTrue(tracker.sampleActive(entries: [rewritingMetadata], now: now.addingTimeInterval(0.5)))
        XCTAssertEqual(tracker.activeItems.first?.percentInt, 50)
        let completed = tracker.update(entries: [DownloadEntrySnapshot(
            fileName: "movie.mov",
            url: URL(fileURLWithPath: "/tmp/movie.mov"),
            byteSize: 100,
            modifiedAt: now
        )], now: now.addingTimeInterval(1))
        XCTAssertEqual(completed.first?.displayName, "movie.mov")
        XCTAssertEqual(completed.first?.startedAt, now)
        XCTAssertTrue(tracker.activeItems.isEmpty)
    }

    private func entry(_ name: String, bytes: Int64 = 0, directory: Bool = false, inode: UInt64? = nil) -> DownloadEntrySnapshot {
        DownloadEntrySnapshot(
            fileName: name,
            url: URL(fileURLWithPath: "/tmp/Downloads/\(name)"),
            byteSize: bytes,
            isDirectory: directory,
            modifiedAt: Date(timeIntervalSince1970: 1), fileIdentifier: inode
        )
    }

    func testChromeSpeedUsesEMAAndConcurrentItemsSortByActivity() {
        var tracker = DownloadDirectoryDiffTracker()
        let now = Date(timeIntervalSince1970: 10)
        tracker.seed(entries: [], now: now)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 100), entry("b.part", bytes: 100)], now: now)
        XCTAssertEqual(tracker.activeItems.count, 2)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 200), entry("b.part", bytes: 100)], now: now.addingTimeInterval(1))
        XCTAssertEqual(tracker.activeItems.first?.displayName, "a")
        let speed = tracker.activeItems.first?.bytesPerSecond ?? 0
        XCTAssertTrue(speed > 0 && speed < 100)
        _ = tracker.update(entries: [entry("a.crdownload", bytes: 400), entry("b.part", bytes: 500)], now: now.addingTimeInterval(2))
        XCTAssertGreaterThan(tracker.activeItems.first(where: { $0.displayName == "a" })?.bytesPerSecond ?? 0, speed)
        let completed = tracker.update(entries: [entry("a", bytes: 400), entry("b.part", bytes: 500)], now: now.addingTimeInterval(3))
        XCTAssertEqual(completed.first?.displayName, "a")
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
        XCTAssertEqual(tracker.activeItems.first?.displayName, "archive.zip")
        XCTAssertEqual(tracker.activeItems.first?.bytesReceived, 900)
        XCTAssertTrue(tracker.update(entries: [entry("archive.zip", bytes: 900)]).isEmpty)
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

    func testConcurrentSameNameTransfersHaveIndependentIdentitySelectionAndCompletion() throws {
        var tracker = DownloadDirectoryDiffTracker()
        var selection = DownloadSelectionState()
        let start = Date(timeIntervalSince1970: 10)
        let chrome = entry("archive.zip.crdownload", bytes: 50, inode: 15)
        let firefox = entry("archive.zip.part", bytes: 100, inode: 16)
        tracker.seed(entries: [chrome, firefox, chrome], now: start)
        XCTAssertEqual(Set(tracker.activeItems.map(\.id)).count, 2)
        let picked = try XCTUnwrap(tracker.activeItems.first { $0.sourceKind == .firefox })
        selection.update(active: tracker.activeItems, completed: [], displayed: nil)
        XCTAssertEqual(selection.select(id: picked.id), picked)
        let advancing = entry("archive.zip.crdownload", bytes: 300, inode: 15)
        XCTAssertTrue(tracker.sampleActive(entries: [advancing, firefox], now: start.addingTimeInterval(1)))
        let displayed = selection.update(active: tracker.activeItems, completed: [], displayed: picked)
        XCTAssertEqual(displayed?.bytesReceived, 100)
        XCTAssertEqual(displayed?.bytesPerSecond, 0)
        XCTAssertGreaterThan(tracker.activeItems.first?.bytesPerSecond ?? 0, 0)
        let file = entry("archive.zip", bytes: 300, inode: 15)
        let completed = tracker.update(entries: [file, firefox], now: start.addingTimeInterval(2))
        XCTAssertEqual(completed.map(\.sourceKind), [.chromium])
        XCTAssertEqual(selection.update(active: tracker.activeItems, completed: completed, displayed: displayed)?.id, picked.id)
        XCTAssertTrue(tracker.update(entries: [file]).isEmpty)
    }

    func testSimultaneousRemovalsOnlyAnnounceTransferMatchingFinalFile() {
        var tracker = DownloadDirectoryDiffTracker()
        tracker.seed(entries: [entry("same.part", inode: 101), entry("same.crdownload", inode: 102)])
        let completed = tracker.update(entries: [entry("same", bytes: 400, inode: 101)])
        XCTAssertEqual(completed.map(\.sourceKind), [.firefox])
        XCTAssertNil(completed.first?.bytesPerSecond)
    }

    func testSeededExistingDestinationAndCancellationAreSilentButReplacementAtSameSizeIsReported() {
        var tracker = DownloadDirectoryDiffTracker()
        let existing = entry("a", bytes: 600, inode: 30)
        let partial = entry("a.part", bytes: 300, inode: 32)
        tracker.seed(entries: [existing, partial])
        XCTAssertTrue(tracker.update(entries: [existing]).isEmpty)
        tracker.update(entries: [existing, partial])
        XCTAssertEqual(tracker.update(entries: [entry("a", bytes: 600, inode: 32)]).count, 1)
    }

    func testActiveSamplingOnlyNeedsTrackedPathsAndDefersRestartToFullScan() {
        var tracker = DownloadDirectoryDiffTracker()
        let marker = entry("item.part", bytes: 800, inode: 101)
        tracker.seed(entries: [marker, entry("unrelated", bytes: 42)])
        XCTAssertEqual(tracker.activeFileNames, ["item.part", "item"])
        let original = tracker.activeItems.first
        let replacement = entry("item.part", bytes: 100, inode: 102)
        XCTAssertFalse(tracker.sampleActive(entries: [replacement]))
        XCTAssertEqual(tracker.activeItems.first, original)
        XCTAssertTrue(tracker.update(entries: [replacement]).isEmpty)
        XCTAssertNotEqual(tracker.activeItems.first?.id, original?.id)
        XCTAssertNil(tracker.activeItems.first?.bytesPerSecond)
        XCTAssertFalse(tracker.sampleActive(entries: []))
    }

    func testFilteredActiveSamplingPreservesTransfersOutsideTheUncoveredBatch() {
        var tracker = DownloadDirectoryDiffTracker()
        let start = Date(timeIntervalSince1970: 20)
        tracker.seed(entries: [entry("first.part", bytes: 100, inode: 10),
                               entry("second.crdownload", bytes: 200, inode: 20)], now: start)
        let groups = tracker.activeFilePathGroups
        XCTAssertEqual(groups.count, 2)
        let selectedMarker = "first.part"
        let untouched = tracker.activeItems.first { $0.displayName == "second" }
        XCTAssertNotNil(untouched)

        XCTAssertTrue(tracker.sampleActive(entries: [entry(selectedMarker, bytes: 400, inode: 10)],
                                           matchingMarkers: [selectedMarker], now: start.addingTimeInterval(1)))

        XCTAssertEqual(tracker.activeItems.first { $0.displayName == "first" }?.bytesReceived, 400)
        XCTAssertEqual(tracker.activeItems.first { $0.displayName == "second" }, untouched)
    }

    func testAriaRewritingControlFileDoesNotRestartTransferOrClaimAnotherBrowserCompletion() {
        var tracker = DownloadDirectoryDiffTracker()
        let destination = entry("archive.zip", bytes: 100, inode: 5)
        tracker.seed(entries: [destination, entry("archive.zip.aria2", inode: 6), entry("archive.zip.part", inode: 7)])
        let ariaID = tracker.activeItems.first(where: { $0.sourceKind == .generic })?.id
        XCTAssertTrue(tracker.update(entries: [destination, entry("archive.zip.aria2", inode: 8)]).isEmpty)
        XCTAssertEqual(tracker.activeItems.first?.id, ariaID)
        XCTAssertTrue(tracker.update(entries: [destination]).isEmpty)
    }

    func testExistingAriaDestinationIsCapturedAsBaselineBeforeControlFileDisappears() {
        var tracker = DownloadDirectoryDiffTracker()
        let original = entry("archive.zip", bytes: 900, inode: 15)
        tracker.seed(entries: [original, entry("archive.zip.aria2", inode: 16)])
        XCTAssertEqual(tracker.activeItems.first?.displayName, "archive.zip")

        XCTAssertTrue(tracker.update(entries: [original]).isEmpty)
        XCTAssertTrue(tracker.activeItems.isEmpty)

        tracker.seed(entries: [original, entry("archive.zip.aria2", inode: 17)])
        let replacement = entry("archive.zip", bytes: 900, inode: 18)
        XCTAssertEqual(tracker.update(entries: [replacement]).first?.phase, .completed)
    }

    func testAriaGrowthRetainsInitialDestinationBaselineAcrossActiveSamples() {
        var tracker = DownloadDirectoryDiffTracker()
        let original = entry("archive.zip", bytes: 100, inode: 25)
        let control = entry("archive.zip.aria2", inode: 26)
        tracker.seed(entries: [original, control])
        let downloadID = tracker.activeItems.first?.id
        let grown = entry("archive.zip", bytes: 900, inode: 25)

        XCTAssertTrue(tracker.sampleActive(entries: [grown, control]))
        XCTAssertEqual(tracker.activeItems.first?.bytesReceived, 900)
        let completed = tracker.update(entries: [grown])
        XCTAssertEqual(completed.count, 1)
        XCTAssertEqual(completed.first?.id, downloadID)
        XCTAssertEqual(completed.first?.phase, .completed)
        XCTAssertTrue(tracker.activeItems.isEmpty)
    }

    func testDownloadWingStatusSummaryCoversEnglishAndChineseStates() throws {
        let now = Date(timeIntervalSince1970: 42)
        let folder = URL(fileURLWithPath: "/tmp/Downloads")
        func makeItem(
            bytes: Int64,
            total: Int64?,
            speed: Double?,
            phase: DownloadPhase = .downloading
        ) -> DownloadProgressItem {
            DownloadProgressItem(
                id: "item",
                displayName: "Saum.dmg",
                destinationURL: folder.appendingPathComponent("Saum.dmg"),
                folderURL: folder,
                bytesReceived: bytes,
                totalBytes: total,
                bytesPerSecond: speed,
                phase: phase,
                startedAt: now,
                updatedAt: now,
                completedAt: phase == .completed ? now : nil,
                sourceKind: .safari
            )
        }

        let percentOnly = makeItem(bytes: 500, total: 1000, speed: nil)
        XCTAssertEqual(percentOnly.wingAccessibilityValue(language: .en), "50% downloaded")
        XCTAssertEqual(percentOnly.wingAccessibilityValue(language: .zhHans), "已下载 50%")
        XCTAssertEqual(percentOnly.wingHelpText(language: .en), "Saum.dmg · 50% downloaded")
        XCTAssertEqual(percentOnly.wingHelpText(language: .zhHans), "Saum.dmg · 已下载 50%")

        let percentWithSpeed = makeItem(bytes: 500, total: 1000, speed: 5_000_000)
        let speedString = try XCTUnwrap(percentWithSpeed.formattedSpeed)
        XCTAssertEqual(percentWithSpeed.wingAccessibilityValue(language: .en), "50% downloaded · \(speedString)")
        XCTAssertEqual(percentWithSpeed.wingAccessibilityValue(language: .zhHans), "已下载 50% · \(speedString)")

        let indeterminateWithSpeed = makeItem(bytes: 2_000_000, total: nil, speed: 5_000_000)
        XCTAssertEqual(indeterminateWithSpeed.wingAccessibilityValue(language: .en), "Downloading · \(speedString)")
        XCTAssertEqual(indeterminateWithSpeed.wingAccessibilityValue(language: .zhHans), "正在下载 · \(speedString)")

        let indeterminateWithBytes = makeItem(bytes: 2_000_000, total: nil, speed: nil)
        let sizeString = indeterminateWithBytes.formattedSizeSummary
        XCTAssertEqual(indeterminateWithBytes.wingAccessibilityValue(language: .en), "Downloading · \(sizeString)")
        XCTAssertEqual(indeterminateWithBytes.wingAccessibilityValue(language: .zhHans), "正在下载 · \(sizeString)")

        let indeterminateZero = makeItem(bytes: 0, total: nil, speed: nil)
        XCTAssertEqual(indeterminateZero.wingAccessibilityValue(language: .en), "Downloading")
        XCTAssertEqual(indeterminateZero.wingAccessibilityValue(language: .zhHans), "正在下载")

        let completed = makeItem(bytes: 1000, total: 1000, speed: nil, phase: .completed)
        XCTAssertEqual(completed.wingAccessibilityValue(language: .en), "Download complete")
        XCTAssertEqual(completed.wingAccessibilityValue(language: .zhHans), "下载完成")
        XCTAssertEqual(completed.wingHelpText(language: .en), "Saum.dmg · Download complete")
        XCTAssertEqual(completed.wingHelpText(language: .zhHans), "Saum.dmg · 下载完成")
    }
}
