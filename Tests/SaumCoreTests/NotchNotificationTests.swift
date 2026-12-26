import Foundation
import XCTest
@testable import SaumCore

final class NotchNotificationTests: XCTestCase {
    func testOnlyActiveSelectedNotificationSourceIsProbed() {
        var axProbes = 0
        var dbProbes = 0
        var axGranted = false
        var dbPath: String?

        func probe(_ selected: NotchNotificationMode, isEnabled: Bool = true, hasSurface: Bool = true) -> NotchNotificationMode.Access {
            selected.activeMode(isIslandEnabled: isEnabled, isSurfaceActive: hasSurface).probeAccess(
                accessibility: {
                    axProbes += 1
                    return axGranted
                },
                database: {
                    dbProbes += 1
                    return dbPath
                }
            )
        }

        // Opening settings while disabled or in clamshell leaves both sources untouched, even with a saved opt-in.
        for mode in NotchNotificationMode.allCases {
            guard case .none = probe(mode, isEnabled: false), case .none = probe(mode, hasSurface: false) else {
                return XCTFail("Inactive surface probed \(mode)")
            }
        }
        guard case .none = probe(.off), case .none = probe(.saumOnly) else {
            return XCTFail("A local-only mode probed an external source")
        }
        XCTAssertEqual(axProbes, 0)
        XCTAssertEqual(dbProbes, 0)

        guard case .accessibility(false) = probe(.accessibilityBanner) else { return XCTFail("Missing AX denial") }
        axGranted = true
        guard case .accessibility(true) = probe(.accessibilityBanner) else { return XCTFail("Missing AX permission recovery") }
        XCTAssertEqual(axProbes, 2)
        XCTAssertEqual(dbProbes, 0)

        guard case .database(path: nil) = probe(.notificationDatabase) else { return XCTFail("Missing database denial") }
        dbPath = "/test/db"
        guard case .database(path: "/test/db") = probe(.notificationDatabase) else { return XCTFail("Missing database permission recovery") }
        XCTAssertEqual(axProbes, 2)
        XCTAssertEqual(dbProbes, 2)
    }

    func testUserPreferencesNotchNotificationDefaultsAndRoundTrip() throws {
        // Legacy JSON without new keys must decode cleanly with safe defaults
        let legacyJSON = #"{"notchIslandEnabled": true}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.notchIslandEnabled)
        XCTAssertEqual(decodedLegacy.notchNotificationMode, .off)
        XCTAssertFalse(decodedLegacy.notchNotificationHidePreview)
        XCTAssertTrue(decodedLegacy.notchNotificationMuteInFocus)
        XCTAssertTrue(decodedLegacy.notchNotificationIncludeMirroredDevices)

        // Round-trip every notification mode
        for mode in NotchNotificationMode.allCases {
            var prefs = UserPreferences()
            prefs.notchNotificationMode = mode
            prefs.notchNotificationHidePreview = true
            prefs.notchNotificationMuteInFocus = false
            prefs.notchNotificationIncludeMirroredDevices = false
            let data = try JSONEncoder().encode(prefs)
            let roundTripped = try JSONDecoder().decode(UserPreferences.self, from: data)
            XCTAssertEqual(roundTripped.notchNotificationMode, mode)
            XCTAssertTrue(roundTripped.notchNotificationHidePreview)
            XCTAssertFalse(roundTripped.notchNotificationMuteInFocus)
            XCTAssertFalse(roundTripped.notchNotificationIncludeMirroredDevices)
        }
    }

    func testQueueStacksVerticallyUpToThreeAndAcceleratesBurstDismissal() {
        var queue = NotchNotificationQueue()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let n1 = NotchNotificationItem(
            id: "n1",
            source: .accessibilityBanner,
            appName: "Antigravity",
            title: "Antigravity",
            body: "Agent finished",
            receivedAt: t0
        )
        XCTAssertTrue(queue.enqueue(n1, now: t0))
        XCTAssertEqual(queue.visibleItems.map(\.id), ["n1"])
        XCTAssertEqual(queue.items[0].expiresAt.timeIntervalSince(t0), NotchNotificationQueue.singleItemLifetime, accuracy: 0.01)

        // Rapid duplicate within 4s must be suppressed
        XCTAssertFalse(queue.enqueue(n1, now: t0.addingTimeInterval(0.5)))
        XCTAssertEqual(queue.visibleItems.count, 1)

        // Second notification arrives 0.4s later -> newest on top, older item compressed to <= 1.7s remaining
        let t1 = t0.addingTimeInterval(0.4)
        let n2 = NotchNotificationItem(
            id: "n2",
            source: .accessibilityBanner,
            appName: "bilibili",
            title: "HOMOLAB",
            body: "发了视频",
            isMirroredFromPhone: true,
            receivedAt: t1
        )
        XCTAssertTrue(queue.enqueue(n2, now: t1))
        XCTAssertEqual(queue.visibleItems.map(\.id), ["n2", "n1"])
        XCTAssertEqual(queue.items[0].expiresAt.timeIntervalSince(t1), NotchNotificationQueue.twoItemNewLifetime, accuracy: 0.01)
        XCTAssertLessThanOrEqual(queue.items[1].expiresAt.timeIntervalSince(t1), NotchNotificationQueue.twoItemOlderCap + 0.01)

        // Third & fourth burst arrivals -> visible capped at 3, overflowCount == 1, older compressed to <= 1.25s
        let t2 = t1.addingTimeInterval(0.3)
        let n3 = NotchNotificationItem(id: "n3", source: .notificationDatabase, appName: "Mail", title: "Invoice", body: "Ready", receivedAt: t2)
        let n4 = NotchNotificationItem(id: "n4", source: .notificationDatabase, appName: "Slack", title: "Team", body: "Deploy green", receivedAt: t2)
        XCTAssertTrue(queue.enqueue(n3, now: t2))
        XCTAssertTrue(queue.enqueue(n4, now: t2))
        XCTAssertEqual(queue.visibleItems.map(\.id), ["n4", "n3", "n2"])
        XCTAssertEqual(queue.overflowCount, 1)
        XCTAssertLessThanOrEqual(queue.items[1].expiresAt.timeIntervalSince(t2), NotchNotificationQueue.burstOlderCap + 0.01)

        // Older items expire briskly before the newest item
        let tAfterOlder = t2.addingTimeInterval(NotchNotificationQueue.burstOlderCap + 0.05)
        let expired = queue.pruneExpired(now: tAfterOlder)
        XCTAssertTrue(expired.contains("n1"))
        XCTAssertTrue(expired.contains("n2"))
        XCTAssertTrue(expired.contains("n3"))
        XCTAssertEqual(queue.visibleItems.map(\.id), ["n4"])
    }

    func testQueueHoverPauseFreezesAndExitClampsToSnappyDismiss() {
        var queue = NotchNotificationQueue()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let n1 = NotchNotificationItem(id: "n1", source: .saum, appName: "Saum", title: "CPU Alert", body: "High load", receivedAt: t0)
        queue.enqueue(n1, now: t0)

        queue.pauseForHover(at: t0.addingTimeInterval(1.0))
        XCTAssertNil(queue.nextExpirationDate)
        XCTAssertTrue(queue.pruneExpired(now: t0.addingTimeInterval(10.0)).isEmpty)
        XCTAssertEqual(queue.visibleItems.count, 1)

        let exitTime = t0.addingTimeInterval(10.0)
        queue.resumeAfterHoverExit(at: exitTime)
        XCTAssertNotNil(queue.nextExpirationDate)
        XCTAssertLessThanOrEqual(queue.items[0].expiresAt.timeIntervalSince(exitTime), NotchNotificationQueue.postHoverExitCap + 0.01)
    }

    func testQueueClearRestoresHoverPauseState() {
        var queue = NotchNotificationQueue()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let item = NotchNotificationItem(
            id: "hover-clear",
            source: .saum,
            appName: "Saum",
            title: "Alert",
            body: "Read me",
            receivedAt: now
        )
        XCTAssertTrue(queue.enqueue(item, now: now))
        queue.pauseForHover(at: now.addingTimeInterval(0.5))
        XCTAssertTrue(queue.isPausedForHover)

        queue.clearAll()

        XCTAssertFalse(queue.isPausedForHover)
        XCTAssertTrue(queue.isEmpty)
        XCTAssertNil(queue.nextExpirationDate)
    }

    func testAXParserFiltersChromeAndDetectsPhoneMirroring() {
        let banner = NotificationCenterAXParser.ExtractedBanner(
            texts: ["关闭", "选项", "刚刚", "HOMOLAB [你的关注]", "发了视频：SK Hynix 评测报告"],
            axDescriptions: ["来自 iPhone 的通知"],
            appHint: "bilibili"
        )
        let item = NotificationCenterAXParser.parse(banner)
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.appName, "bilibili")
        XCTAssertEqual(item?.title, "HOMOLAB [你的关注]")
        XCTAssertEqual(item?.body, "发了视频：SK Hynix 评测报告")
        XCTAssertTrue(item?.isMirroredFromPhone ?? false)

        // Chrome-only noise should be discarded cleanly
        let chromeOnly = NotificationCenterAXParser.ExtractedBanner(texts: ["关闭", "选项", "刚刚", "Clear All"])
        XCTAssertNil(NotificationCenterAXParser.parse(chromeOnly))
    }

    func testAXParserHandlesMacOS26StructuredBannerAndRejectsHistoricalSidebarRows() {
        // Real macOS 26 AXNotificationCenterBanner format (QQ message)
        let macOS26QQ = NotificationCenterAXParser.ExtractedBanner(
            texts: ["张三", "晚上一起打球吗？"],
            axDescriptions: ["QQ 张三, 晚上一起打球吗？"],
            windowSubrole: "AXNotificationCenterBanner",
            identifier: "3DE5B225-2A4C-4113-9B9C-31C0595B9FE3",
            explicitTitle: "张三",
            explicitBody: "晚上一起打球吗？",
            bannerDescription: "QQ 张三, 晚上一起打球吗？"
        )
        let parsed = NotificationCenterAXParser.parse(macOS26QQ)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.id, "ax-3DE5B225-2A4C-4113-9B9C-31C0595B9FE3")
        XCTAssertEqual(parsed?.appName, "QQ")
        XCTAssertEqual(parsed?.title, "张三")
        XCTAssertEqual(parsed?.body, "晚上一起打球吗？")
        XCTAssertFalse(parsed?.isMirroredFromPhone ?? true)

        // Real macOS 26 mirrored iPhone notification format
        let macOS26Mirrored = NotificationCenterAXParser.ExtractedBanner(
            texts: ["美团", "专享折扣待领取"],
            axDescriptions: ["美团 来自 iPhone 美团, 专享折扣待领取"],
            windowSubrole: "AXNotificationCenterBanner",
            identifier: "MIRROR-1234",
            explicitTitle: "专享折扣待领取",
            explicitBody: "韩式自助烤肉",
            bannerDescription: "美团 来自 iPhone 专享折扣待领取, 韩式自助烤肉"
        )
        let parsedMirrored = NotificationCenterAXParser.parse(macOS26Mirrored)
        XCTAssertNotNil(parsedMirrored)
        XCTAssertEqual(parsedMirrored?.appName, "美团")
        XCTAssertTrue(parsedMirrored?.isMirroredFromPhone ?? false)

        // Historical sidebar entry ("20分钟前") must be rejected so opening Notification Center never replays old items
        let historicalSidebar = NotificationCenterAXParser.ExtractedBanner(
            texts: ["20分钟前", "HOMOLAB", "发了视频"],
            windowSubrole: "AXNotificationCenterBanner",
            explicitTitle: "HOMOLAB",
            explicitBody: "发了视频"
        )
        XCTAssertNil(NotificationCenterAXParser.parse(historicalSidebar))
    }

    func testUserNotedRecordParserDecodesBinaryPlistPayload() throws {
        let payload: [String: Any] = [
            "app": "com.tencent.xinWeChat",
            "srce": "continuity.iphone",
            "req": [
                "titl": "海若青空",
                "subt": "工作群",
                "body": "消息机器人：消息通道配置提醒"
            ]
        ]
        let bplist = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        let item = UserNotedRecordParser.parseRecordPayload(
            recordID: 42,
            appIdentifier: "com.tencent.xinWeChat",
            data: bplist,
            deliveredTimestamp: Date(timeIntervalSince1970: 1_700_000_100).timeIntervalSinceReferenceDate
        )
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.id, "usernoted-42")
        XCTAssertEqual(item?.bundleIdentifier, "com.tencent.xinWeChat")
        XCTAssertEqual(item?.appName, "xinWeChat")
        XCTAssertEqual(item?.title, "海若青空")
        XCTAssertEqual(item?.subtitle, "工作群")
        XCTAssertEqual(item?.displayBody, "工作群 · 消息机器人：消息通道配置提醒")
        XCTAssertTrue(item?.isMirroredFromPhone ?? false)

        // Third-party bundle ID not installed on this Mac should also be recognized as mirrored from another device
        let iosOnlyPayload: [String: Any] = [
            "app": "com.meituan.imeituan",
            "req": [
                "titl": "烤肉自助优惠",
                "body": "专享折扣待领取"
            ]
        ]
        let iosOnlyData = try PropertyListSerialization.data(fromPropertyList: iosOnlyPayload, format: .binary, options: 0)
        let iosItem = UserNotedRecordParser.parseRecordPayload(
            recordID: 43,
            appIdentifier: "com.meituan.imeituan",
            data: iosOnlyData,
            deliveredTimestamp: nil,
            isInstalledLocally: false
        )
        XCTAssertTrue(iosItem?.isMirroredFromPhone ?? false)

        // Malformed payload degrades gracefully to nil
        XCTAssertNil(UserNotedRecordParser.parseRecordPayload(recordID: 99, appIdentifier: nil, data: Data("not-a-plist".utf8), deliveredTimestamp: nil))
    }

    func testCrossSourceDedupeBetweenInProcessSaumAlertUserNotedAndAXBanner() {
        let base = Date(timeIntervalSince1970: 1_700_005_000)
        let title = "sharingd 正在监听端口 8770"
        let body = "绑定 *:8770 (所有接口)"

        var q1 = NotchNotificationQueue()
        let saumAlert = NotchNotificationItem(
            id: "saum-alert-port-8770",
            source: .saum,
            bundleIdentifier: "com.leeinx.saum",
            appName: "Saum",
            title: title,
            body: body,
            severity: .warning,
            receivedAt: base
        )
        let dbEcho = NotchNotificationItem(
            id: "usernoted-88",
            source: .notificationDatabase,
            bundleIdentifier: "com.leeinx.saum",
            appName: "Saum",
            title: title,
            body: body,
            receivedAt: base.addingTimeInterval(0.15)
        )
        let axEcho = NotchNotificationItem(
            id: "ax-banner-88",
            source: .accessibilityBanner,
            bundleIdentifier: nil,
            appName: "Saum",
            title: title,
            body: body,
            receivedAt: base.addingTimeInterval(0.25)
        )

        XCTAssertTrue(q1.enqueue(saumAlert, now: base))
        XCTAssertFalse(q1.enqueue(dbEcho, now: base.addingTimeInterval(0.15)))
        XCTAssertFalse(q1.enqueue(axEcho, now: base.addingTimeInterval(0.25)))
        XCTAssertEqual(q1.items.count, 1)

        // Reverse arrival order (AX banner first, then in-process Saum alert within dedupe window) also deduplicates.
        var q2 = NotchNotificationQueue()
        XCTAssertTrue(q2.enqueue(axEcho, now: base))
        XCTAssertFalse(q2.enqueue(saumAlert, now: base.addingTimeInterval(0.10)))
        XCTAssertEqual(q2.items.count, 1)
    }
}
