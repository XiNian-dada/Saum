import XCTest
@testable import SaumCore

final class NotchQueueAndDropShelfRegressionTests: XCTestCase {
    func testAutomaticCollapseContinuesEitherTransientQueueButExplicitCloseDoesNot() {
        for queue in [NotchTransientQueuePolicy.Queue.systemEvent, .weatherGreeting] {
            XCTAssertTrue(NotchTransientQueuePolicy.shouldDeliverPending(from: queue, userInitiated: false))
            XCTAssertFalse(NotchTransientQueuePolicy.shouldDeliverPending(from: queue, userInitiated: true))
        }
    }

    func testSystemEventAndWeatherPendingValidityWindows() {
        let now = ContinuousClock.now

        XCTAssertTrue(NotchTransientQueuePolicy.isFresh(
            receivedAt: now.advanced(by: .seconds(-12)),
            now: now,
            maxAge: NotchTransientQueuePolicy.systemEventMaxAge
        ))
        XCTAssertFalse(NotchTransientQueuePolicy.isFresh(
            receivedAt: now.advanced(by: .milliseconds(-12_001)),
            now: now,
            maxAge: NotchTransientQueuePolicy.systemEventMaxAge
        ))
        XCTAssertTrue(NotchTransientQueuePolicy.isFresh(
            receivedAt: now.advanced(by: .seconds(-90)),
            now: now,
            maxAge: NotchTransientQueuePolicy.weatherGreetingMaxAge
        ))
        XCTAssertFalse(NotchTransientQueuePolicy.isFresh(
            receivedAt: now.advanced(by: .milliseconds(-90_001)),
            now: now,
            maxAge: NotchTransientQueuePolicy.weatherGreetingMaxAge
        ))
        // Timer-complete notices intentionally retain their existing extended window.
        XCTAssertTrue(NotchTransientQueuePolicy.isFresh(
            receivedAt: now.advanced(by: .seconds(-60)),
            now: now,
            maxAge: NotchTransientQueuePolicy.timerCompleteMaxAge
        ))
    }

    func testClearingDropShelfOnlyAllowsDeletingManagedFilesInsideStagingDirectory() {
        let staging = URL(fileURLWithPath: "/tmp/SaumDropShelfClipboard", isDirectory: true)
        let managed = NotchDropItem(
            url: staging.appendingPathComponent("clipboard.png"),
            isManagedTempFile: true
        )
        let userFileInStaging = NotchDropItem(url: managed.url, isManagedTempFile: false)
        let externalUserFile = NotchDropItem(
            url: URL(fileURLWithPath: "/Users/test/Desktop/photo.png"),
            isManagedTempFile: true
        )
        var queue = NotchDropShelfQueue(items: [managed, userFileInStaging, externalUserFile])

        let removed = queue.clear()

        XCTAssertEqual(Set(removed.map(\.id)), Set([managed.id, userFileInStaging.id, externalUserFile.id]))
        XCTAssertTrue(queue.isEmpty)
        XCTAssertTrue(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
            url: managed.url,
            stagingDirectory: staging,
            isManagedTempFile: managed.isManagedTempFile
        ))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
            url: userFileInStaging.url,
            stagingDirectory: staging,
            isManagedTempFile: userFileInStaging.isManagedTempFile
        ))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
            url: externalUserFile.url,
            stagingDirectory: staging,
            isManagedTempFile: externalUserFile.isManagedTempFile
        ))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
            url: staging,
            stagingDirectory: staging,
            isManagedTempFile: true
        ))
        XCTAssertFalse(NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
            url: staging.appendingPathComponent("../photo.png"),
            stagingDirectory: staging,
            isManagedTempFile: true
        ))
    }
}
