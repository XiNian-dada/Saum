import Foundation
import XCTest
@testable import SaumCore

final class NotchDownloadSelectionTests: XCTestCase {
    private func item(_ name: String, phase: DownloadPhase = .downloading, start: TimeInterval = 1,
                      bytes: Int64 = 10, preview: Bool = false) -> DownloadProgressItem {
        let folder = URL(fileURLWithPath: "/tmp/SaumDownloadSelectionTests")
        return DownloadProgressItem(id: name, displayName: name, destinationURL: folder.appendingPathComponent(name),
            folderURL: folder, bytesReceived: bytes, totalBytes: 100, bytesPerSecond: nil, phase: phase,
            startedAt: Date(timeIntervalSince1970: start), updatedAt: Date(timeIntervalSince1970: start + 1),
            completedAt: phase == .completed ? Date(timeIntervalSince1970: start + 1) : nil, sourceKind: .chromium, isPreview: preview)
    }

    func testExplicitSelectionSurvivesActivityReorderingAndReceivesLatestProgress() {
        var state = DownloadSelectionState()
        let first = item("first.zip")
        let selected = item("selected.zip")
        state.update(active: [first, selected], completed: [], displayed: nil)
        XCTAssertEqual(state.select(id: selected.id), selected)
        let progress = item("selected.zip", bytes: 70)
        XCTAssertEqual(state.update(active: [first, progress], completed: [], displayed: selected), progress)
        XCTAssertEqual(state.selectedItem, progress)
        state.update(active: [progress, first], completed: [], displayed: progress)
        XCTAssertEqual(state.selectedItem, progress)
    }

    func testStaleMenuSelectionDoesNotReplaceCurrentDownload() {
        var state = DownloadSelectionState()
        let first = item("first.zip")
        state.update(active: [first], completed: [], displayed: nil)
        XCTAssertNil(state.select(id: "removed.zip"))
        XCTAssertEqual(state.selectedItem, first)
    }

    func testSelectedCompletionWinsOverOtherSimultaneousCompletions() {
        var state = DownloadSelectionState()
        let selected = item("selected.zip")
        let other = item("other.zip")
        state.update(active: [selected, other], completed: [], displayed: nil)
        let finished = item("selected.zip", phase: .completed, bytes: 100)
        XCTAssertEqual(state.update(active: [], completed: [finished, item("other.zip", phase: .completed)], displayed: selected), finished)
        XCTAssertNil(state.selectedItem)
        XCTAssertTrue(state.activeItems.isEmpty)
    }

    func testUnrelatedCompletionDoesNotHijackDisplayedDownload() {
        var state = DownloadSelectionState()
        let selected = item("selected.zip")
        state.update(active: [selected, item("other.zip")], completed: [], displayed: nil)
        XCTAssertEqual(state.update(active: [selected], completed: [item("other.zip", phase: .completed)], displayed: selected), selected)
    }

    func testCancellationFallsBackToAnotherActiveDownloadThenClears() {
        var state = DownloadSelectionState()
        let selected = item("selected.zip")
        let other = item("other.zip")
        state.update(active: [selected, other], completed: [], displayed: nil)
        XCTAssertEqual(state.update(active: [other], completed: [], displayed: selected), other)
        XCTAssertEqual(state.selectedItem, other)
        XCTAssertNil(state.update(active: [], completed: [], displayed: other))
        XCTAssertNil(state.selectedID)
    }

    func testCompletedCardStaysAvailableWhileOtherDownloadsUpdateOrEnd() {
        var state = DownloadSelectionState()
        let completed = item("finished.zip", phase: .completed)
        XCTAssertEqual(state.update(active: [item("other.zip")], completed: [], displayed: completed), completed)
        XCTAssertEqual(state.update(active: [], completed: [item("other.zip", phase: .completed)], displayed: completed), completed)
    }

    func testSameNameRestartDoesNotConfuseDownloadSessions() {
        var state = DownloadSelectionState()
        let old = item("same.zip")
        let restarted = item("same.zip", start: 20)
        let finished = item("same.zip", phase: .completed)
        XCTAssertEqual(state.update(active: [restarted], completed: [finished], displayed: old), finished)
        XCTAssertEqual(state.selectedItem, restarted)
        XCTAssertEqual(state.update(active: [restarted], completed: [], displayed: finished), finished)
        XCTAssertEqual(state.update(active: [restarted], completed: [], displayed: old), restarted)
    }

    func testDisabledStateResetsSelectionAndFiltersCompletedEntries() {
        var state = DownloadSelectionState()
        state.update(active: [item("active.zip"), item("finished.zip", phase: .completed)], completed: [], displayed: nil)
        XCTAssertEqual(state.activeItems.count, 1)
        state = DownloadSelectionState()
        XCTAssertTrue(state.activeItems.isEmpty)
        XCTAssertNil(state.selectedID)
    }

    func testHoverRecallsLatestCompletionOnceWithinThirtySeconds() {
        var state = DownloadSelectionState()
        let first = item("first.zip", phase: .completed)
        let latest = item("latest.zip", phase: .completed, start: 5)
        state.update(active: [], completed: [first], displayed: nil)
        state.update(active: [], completed: [latest], displayed: first)
        state.update(active: [], completed: [], displayed: nil)
        let deadline = latest.updatedAt.addingTimeInterval(30)
        XCTAssertEqual(state.takeRecentCompletion(at: deadline, fileExists: { $0 == latest.destinationURL }), latest)
        XCTAssertNil(state.takeRecentCompletion(at: deadline, fileExists: { _ in true }))
    }

    func testHoverSkipsExpiredDismissedPreviewAndMissingDownloads() {
        var state = DownloadSelectionState()
        let finished = item("file.zip", phase: .completed)
        let probe: (URL) -> Bool = { _ in
            XCTFail("Ineligible downloads should not access the filesystem")
            return true
        }
        state.update(active: [], completed: [finished], displayed: nil)
        XCTAssertNil(state.takeRecentCompletion(at: finished.updatedAt.addingTimeInterval(31), fileExists: probe))
        state.update(active: [], completed: [finished], displayed: nil)
        state.dismissRecentCompletion()
        XCTAssertNil(state.takeRecentCompletion(at: finished.updatedAt, fileExists: probe))
        state.update(active: [], completed: [item("preview.zip", phase: .completed, preview: true)], displayed: nil)
        XCTAssertNil(state.takeRecentCompletion(at: finished.updatedAt, fileExists: probe))
        state.update(active: [], completed: [finished], displayed: nil)
        XCTAssertNil(state.takeRecentCompletion(at: finished.updatedAt, fileExists: { _ in false }))
        XCTAssertNil(state.takeRecentCompletion(at: finished.updatedAt, fileExists: probe))
    }

    func testActiveDownloadTakesPriorityAndSameNameRestartRemovesRecall() {
        var state = DownloadSelectionState()
        let finished = item("file.zip", phase: .completed)
        state.update(active: [item("other.zip")], completed: [finished], displayed: nil)
        XCTAssertNil(state.takeRecentCompletion(at: finished.updatedAt, fileExists: { _ in true }))
        XCTAssertEqual(state.recentCompletion, finished)
        state.update(active: [item("file.zip", start: 3)], completed: [], displayed: nil)
        state.update(active: [], completed: [], displayed: nil)
        XCTAssertNil(state.recentCompletion)
    }

    func testDifferentBrowserReusingSameDestinationInvalidatesRecall() {
        var state = DownloadSelectionState()
        let finished = item("file.zip", phase: .completed)
        var sibling = item("file.zip.part", start: 3)
        sibling.destinationURL = finished.destinationURL
        state.update(active: [], completed: [finished], displayed: nil)
        state.update(active: [sibling], completed: [], displayed: nil)
        XCTAssertNil(state.recentCompletion)
    }

    func testOnlyRealCompletedLocalFileCanBeExported() {
        let completed = item("real.zip", phase: .completed)
        XCTAssertEqual(DownloadFileAccess.completedFileURL(for: completed, allowsFileAccess: true, fileExists: { _ in true }), completed.destinationURL)
        XCTAssertNil(DownloadFileAccess.completedFileURL(for: item("partial.zip"), allowsFileAccess: true, fileExists: { _ in true }))
        XCTAssertNil(DownloadFileAccess.completedFileURL(for: completed, allowsFileAccess: true, fileExists: { _ in false }))
        var remote = completed
        remote.destinationURL = URL(string: "https://example.invalid/download.zip")!
        XCTAssertNil(DownloadFileAccess.completedFileURL(for: remote, allowsFileAccess: true, fileExists: { _ in true }))
    }

    func testPreviewAndBenchmarkNeverEvenProbeRealFileExistence() {
        let real = item("real.zip", phase: .completed)
        let preview = item("real.zip", phase: .completed, preview: true)
        var probeCount = 0
        let probe: (URL) -> Bool = { _ in
            probeCount += 1
            return true
        }
        XCTAssertNil(DownloadFileAccess.completedFileURL(for: real, allowsFileAccess: false, fileExists: probe))
        XCTAssertNil(DownloadFileAccess.completedFileURL(for: preview, allowsFileAccess: true, fileExists: probe))
        XCTAssertNil(DownloadFileAccess.folderURL(for: real, allowsFileAccess: false))
        XCTAssertNil(DownloadFileAccess.folderURL(for: preview, allowsFileAccess: true))
        XCTAssertEqual(probeCount, 0)
    }

    func testFolderActionRequiresLocalURLAndAllowsActiveDownload() {
        var active = item("active.zip")
        XCTAssertEqual(DownloadFileAccess.folderURL(for: active, allowsFileAccess: true), active.folderURL)
        active.folderURL = URL(string: "https://example.invalid/")!
        XCTAssertNil(DownloadFileAccess.folderURL(for: active, allowsFileAccess: true))
    }

    func testFileDeletedBetweenRenderingAndDragIsRejectedOnRevalidation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var completed = item("real.zip", phase: .completed)
        completed.destinationURL = folder.appendingPathComponent("real.zip")
        try Data([1, 2, 3]).write(to: completed.destinationURL)
        let exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
        XCTAssertNotNil(DownloadFileAccess.completedFileURL(for: completed, allowsFileAccess: true, fileExists: exists))
        try FileManager.default.removeItem(at: completed.destinationURL)
        XCTAssertNil(DownloadFileAccess.completedFileURL(for: completed, allowsFileAccess: true, fileExists: exists))
    }
}
