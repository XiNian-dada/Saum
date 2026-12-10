import XCTest
@testable import SaumCore

final class NotchPerformanceTests: XCTestCase {
    func testNotificationBurstDeduplicatesForFourSecondsAndPrunes() {
        var queue = NotchNotificationQueue()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let notifications = (0..<200).map { index in
            NotchNotificationItem(
                id: "burst-\(index)",
                source: .saum,
                appName: "Burst",
                title: "Notification \(index)",
                body: "Body \(index)",
                receivedAt: start.addingTimeInterval(Double(index) / 200),
                fingerprint: "burst-\(index)"
            )
        }

        for (index, notification) in notifications.enumerated() {
            XCTAssertTrue(queue.enqueue(notification, now: start.addingTimeInterval(Double(index) / 200)))
        }
        XCTAssertEqual(queue.items.count, 12)
        XCTAssertEqual(queue.recentFingerprintCount, 200)

        for notification in notifications {
            XCTAssertFalse(queue.enqueue(notification, now: start.addingTimeInterval(1)))
        }

        XCTAssertTrue(queue.enqueue(notifications[0], now: start.addingTimeInterval(5)))
        XCTAssertEqual(queue.recentFingerprintCount, 1)
        for (index, notification) in notifications.dropFirst().enumerated() {
            XCTAssertTrue(queue.enqueue(notification, now: start.addingTimeInterval(5 + Double(index) / 200)))
        }
    }

    func testPrecompiledOTPPatternsPreserveChineseEnglishAndNegativeCases() {
        XCTAssertEqual(NotchOTPExtractor.extract(from: "【银行】您的验证码是482910，请勿泄露。"), "482910")
        XCTAssertEqual(NotchOTPExtractor.extract(from: "Your verification code is 482910."), "482910")
        XCTAssertNil(NotchOTPExtractor.extract(from: "verification call 13800138000"))
        XCTAssertNil(NotchOTPExtractor.extract(from: "Your code costs $1234"))
    }

    func testCrowdedRestingBelowNotchChinHeightMatchesCompactLyricStrip() {
        XCTAssertEqual(NotchRestingLayout.belowNotchChinHeight, 24)
        let soloFocusCrowded = NotchRestingLayout(
            notchWidth: 185,
            hasSchedule: false,
            hasSystemHint: true,
            isHovering: false,
            sideClearance: 0
        )
        XCTAssertTrue(soloFocusCrowded.showsBadgesBelowNotch)
        XCTAssertEqual(soloFocusCrowded.wingWidth, 0)
        XCTAssertEqual(soloFocusCrowded.bodyWidth, 185)
    }
}
