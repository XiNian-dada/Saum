import XCTest
@testable import SaumCore

final class MenuBarOverflowAXMirrorTests: XCTestCase {
    func testClashVergeMenuAlwaysRevealsNativeIcon() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: true,
                supportsPressAction: true,
                title: "Clash Verge 2.5.2",
                description: nil,
                fallbackHeader: "Clash Verge"
            ),
            .revealNativeIcon
        )
    }

    func testRealMenuTakesPriorityOverPassiveMultilineDescription() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: true,
                supportsPressAction: false,
                title: nil,
                description: "Clash Verge 2.5.2\n系统代理: off\nTUN: on\n订阅: config.yaml",
                fallbackHeader: "Clash Verge"
            ),
            .revealNativeIcon
        )
    }

    func testCustomPopoverIgnoresMultilineDescription() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: false,
                supportsPressAction: true,
                title: nil,
                description: "magpie\n220M tokens",
                fallbackHeader: "magpie"
            ),
            .openAccessiblePanel
        )
    }

    func testControlCenterTakesPriorityOverMenuAndPassiveSummary() {
        for hasMenu in [false, true] {
            XCTAssertEqual(
                OverflowAXMirrorPolicy.fallbackDisposition(
                    isControlCenter: true,
                    hasAXMenuChild: hasMenu,
                    supportsPressAction: false,
                    title: "Control Center\nWi-Fi",
                    description: nil,
                    fallbackHeader: "Control Center"
                ),
                .openAccessiblePanel
            )
        }
    }

    func testPassiveMultilineDescriptionBecomesStatusSummary() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: false,
                supportsPressAction: false,
                title: nil,
                description: "UPS\nBattery 98%",
                fallbackHeader: "Status"
            ),
            .presentPassiveStatusSummary(header: "UPS", detail: "Battery 98%")
        )
    }

    func testPassiveSingleLineStillOpensAccessiblePanel() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: false,
                supportsPressAction: false,
                title: "UPS",
                description: "Battery 98%",
                fallbackHeader: "Status"
            ),
            .openAccessiblePanel
        )
    }

    func testPassiveTitleTakesPriorityAndCombinesDetailLines() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: false,
                supportsPressAction: false,
                title: "UPS\r\nBattery 98%\r\nOnline",
                description: "Other\nStatus",
                fallbackHeader: "Status"
            ),
            .presentPassiveStatusSummary(header: "UPS", detail: "Battery 98% Online")
        )
    }

    func testPassiveNewlinesOnlyUseFallbackHeader() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: false,
                supportsPressAction: false,
                title: "\n\r\n",
                description: nil,
                fallbackHeader: "Status"
            ),
            .presentPassiveStatusSummary(header: "Status", detail: nil)
        )
    }

    func testPassiveTitleWithOneNonemptyLineHasNoDetail() {
        XCTAssertEqual(
            OverflowAXMirrorPolicy.fallbackDisposition(
                isControlCenter: false,
                hasAXMenuChild: false,
                supportsPressAction: false,
                title: "\nUPS\n",
                description: nil,
                fallbackHeader: "Status"
            ),
            .presentPassiveStatusSummary(header: "UPS", detail: nil)
        )
    }

    func testRetryRequiresTransientFailureAndAtLeastEightyMilliseconds() {
        XCTAssertTrue(OverflowAXMirrorPolicy.shouldRetryMirrorCapture(outcomeIsTransientFailure: true, remainingMilliseconds: 80))
        XCTAssertTrue(OverflowAXMirrorPolicy.shouldRetryMirrorCapture(outcomeIsTransientFailure: true, remainingMilliseconds: 450))
        XCTAssertFalse(OverflowAXMirrorPolicy.shouldRetryMirrorCapture(outcomeIsTransientFailure: true, remainingMilliseconds: 79.999))
        XCTAssertFalse(OverflowAXMirrorPolicy.shouldRetryMirrorCapture(outcomeIsTransientFailure: true, remainingMilliseconds: 0))
        XCTAssertFalse(OverflowAXMirrorPolicy.shouldRetryMirrorCapture(outcomeIsTransientFailure: true, remainingMilliseconds: -1))
        XCTAssertFalse(OverflowAXMirrorPolicy.shouldRetryMirrorCapture(outcomeIsTransientFailure: false, remainingMilliseconds: 80))
        XCTAssertFalse(OverflowAXMirrorPolicy.shouldRetryMirrorCapture(outcomeIsTransientFailure: false, remainingMilliseconds: 450))
    }

    func testMessagingTimeoutClampsToFiftyThroughOneHundredTwentyMilliseconds() {
        for remaining in [-1.0, 0, 0.049, 0.05] {
            XCTAssertEqual(OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining), 0.05, accuracy: 0.000001)
        }
        XCTAssertEqual(OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: 0.08), 0.08, accuracy: 0.000001)
        for remaining in [0.12, 0.121, 0.45] {
            XCTAssertEqual(OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining), 0.12, accuracy: 0.000001)
        }
    }
}
