import CoreGraphics
import XCTest
@testable import SaumCore

final class MenuBarOverflowSystemItemTests: XCTestCase {
    func testBuiltInSystemStatusItemClassificationAndHiddenDetection() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let ccPID: Int32 = 68880

        let wifi = StatusBarWindowSnapshot(windowID: 15189, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "WiFi", bounds: CGRect(x: -3811, y: 0, width: 38, height: 33), isOnscreen: false)
        let inputPrimary = StatusBarWindowSnapshot(
            windowID: 15200,
            ownerPID: ccPID,
            ownerName: "控制中心",
            windowTitle: "Item-0",
            bounds: CGRect(x: -3855, y: 0, width: 44, height: 33),
            isOnscreen: false,
        )
        let clashPrimary = StatusBarWindowSnapshot(
            windowID: 15210,
            ownerPID: ccPID,
            ownerName: "控制中心",
            windowTitle: "Item-0",
            bounds: CGRect(x: -3889, y: 0, width: 34, height: 33),
            isOnscreen: false,
        )
        let primary = StatusBarWindowSnapshot(
            windowID: 23480,
            ownerPID: ccPID,
            ownerName: "控制中心",
            windowTitle: "Saum.Primary",
            bounds: CGRect(x: 1243, y: 0, width: 286, height: 33),
            isOnscreen: true,
        )
        let barrier = StatusBarWindowSnapshot(
            windowID: 23482,
            ownerPID: ccPID,
            ownerName: "控制中心",
            windowTitle: "Saum.Barrier",
            bounds: CGRect(x: -3773, y: 0, width: 5016, height: 33),
            isOnscreen: false,
        )
        let clock = StatusBarWindowSnapshot(
            windowID: 15187, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Clock",
            bounds: CGRect(x: 1571, y: 0, width: 159, height: 33), isOnscreen: true
        )
        let bento = StatusBarWindowSnapshot(
            windowID: 15190, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "BentoBox-0",
            bounds: CGRect(x: 1529, y: 0, width: 42, height: 33), isOnscreen: true
        )

        let secClock = StatusBarWindowSnapshot(
            windowID: 23571, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "",
            bounds: CGRect(x: 1729, y: -1152, width: 159, height: 30), isOnscreen: true
        )
        let secInput = StatusBarWindowSnapshot(
            windowID: 23620,
            ownerPID: ccPID,
            ownerName: "控制中心",
            windowTitle: "com.apple.TextInputMenuAgent",
            bounds: CGRect(x: -3697, y: -1152, width: 44, height: 30),
            isOnscreen: false,
        )
        let secClash = StatusBarWindowSnapshot(
            windowID: 23634,
            ownerPID: ccPID,
            ownerName: "控制中心",
            windowTitle: "io.github.clash-verge-rev.clash-verge-rev",
            bounds: CGRect(x: -3731, y: -1152, width: 34, height: 30),
            isOnscreen: false,
        )

        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(wifi))
        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(clock))
        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(bento))
        let screenCapture = StatusBarWindowSnapshot(
            windowID: 15195,
            ownerPID: ccPID,
            ownerName: "控制中心",
            windowTitle: "ScreenCapture",
            bounds: CGRect(x: 1480, y: 0, width: 32, height: 33),
            isOnscreen: true,
        )
        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(screenCapture))
        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(inputPrimary, resolvedBundleID: "com.apple.TextInputMenuAgent"))
        XCTAssertFalse(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(clashPrimary, resolvedBundleID: "io.github.clash-verge-rev.clash-verge-rev"))
        XCTAssertFalse(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(primary))
        XCTAssertFalse(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(barrier))

        let hidden = MenuBarOverflowPlanner.hiddenBuiltInSystemItems(
            in: [clock, bento, primary, barrier, wifi, inputPrimary, clashPrimary, secClock, secInput, secClash],
            displayBounds: display,
            barrierBounds: barrier.bounds,
            primaryBounds: primary.bounds
        )
        XCTAssertEqual(Set(hidden.map(\.windowID)), Set([15189, 15200]))

        // Barrier adjustment when Control Center normalizes Primary AND system suites together
        let normalizedBarrier = MenuBarOverflowPlanner.barrierPreferredPositionAfterPrimaryPlaced(
            seededPrimary: 5400.0,
            currentPrimaryPreferredPosition: 283.0,
            primaryWidth: 28.0,
            freshSystemPrimaryBoundary: 277.0
        )
        XCTAssertGreaterThan(normalizedBarrier, 283.0 + 14.0)
        XCTAssertLessThan(normalizedBarrier, 283.0 + 28.0)

        // If Control Center normalized Primary (283) while Wi-Fi/Input suites are still at 5400,
        // Barrier MUST NOT drop to 305 (which would jump right of Wi-Fi)!
        let guardedBarrier = MenuBarOverflowPlanner.barrierPreferredPositionAfterPrimaryPlaced(
            seededPrimary: 5400.0,
            currentPrimaryPreferredPosition: 283.0,
            primaryWidth: 28.0,
            freshSystemPrimaryBoundary: 5400.0
        )
        XCTAssertEqual(guardedBarrier, 5402.0, accuracy: 0.01)

        let unnormalizedBarrier = MenuBarOverflowPlanner.barrierPreferredPositionAfterPrimaryPlaced(
            seededPrimary: 5400.0,
            currentPrimaryPreferredPosition: 5400.0,
            primaryWidth: 28.0,
            freshSystemPrimaryBoundary: 5400.0
        )
        XCTAssertEqual(unnormalizedBarrier, 5402.0, accuracy: 0.01)
    }
}
