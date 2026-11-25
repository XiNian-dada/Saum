import CoreGraphics
import XCTest
@testable import SysPulseCore

final class MenuBarOverflowTests: XCTestCase {
    func testBarrierSafetyPreventsSelfHiding() {
        XCTAssertTrue(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: 980, mainItemMinX: 1014))
        XCTAssertFalse(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: 1014, mainItemMinX: 1014))
        XCTAssertFalse(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: 1100, mainItemMinX: 1014))
        XCTAssertFalse(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: .nan, mainItemMinX: 1014))
    }

    func testRecommendedRightZoneWidthRespectsNotchAndClamps() {
        // Real 16" MBP geometry: width 1728, aux top-right starts at 956 (772pt clear of notch) -> 772 - 120 = 652 -> 650pt
        let mbp16 = MenuBarOverflowPlanner.recommendedRightZoneWidth(
            screenMaxX: 1728,
            auxiliaryTopRightMinX: 956,
            extraNotchClearance: 120
        )
        XCTAssertEqual(mbp16, 650, accuracy: 0.01)

        // Non-notched screen falls back to sensible 640pt default
        let nonNotch = MenuBarOverflowPlanner.recommendedRightZoneWidth(
            screenMaxX: 1920,
            auxiliaryTopRightMinX: nil
        )
        XCTAssertEqual(nonNotch, 640, accuracy: 0.01)

        // Small screen clamps to minimum 360pt
        let narrow = MenuBarOverflowPlanner.recommendedRightZoneWidth(
            screenMaxX: 1024,
            auxiliaryTopRightMinX: 700,
            extraNotchClearance: 120
        )
        XCTAssertEqual(narrow, 360, accuracy: 0.01)
    }

    func testSelectOverflowWindowsHandlesMacOS26ControlCenterProxiesAndSafeZone() {
        let displayBounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let ownPID: Int32 = 69392
        let controlCenterPID: Int32 = 634

        let sysPulseRect = CGRect(x: 1014, y: 0, width: 253, height: 33)

        let candidates: [StatusBarWindowSnapshot] = [
            // Popover window (wrong height/y) -> must be ignored
            StatusBarWindowSnapshot(windowID: 5443, ownerPID: ownPID, ownerName: "SysPulse", bounds: CGRect(x: 887, y: 28, width: 506, height: 636), isOnscreen: false),
            // Ultra-wide collapsed barrier window -> must be ignored
            StatusBarWindowSnapshot(windowID: 9999, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: -8980, y: 0, width: 10000, height: 33), isOnscreen: true),
            // SysPulse itself hosted by macOS 26 ControlCenter -> excluded via rect match
            StatusBarWindowSnapshot(windowID: 5440, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: sysPulseRect, isOnscreen: true),
            // Visible inside right safe zone (distance from right = 1728 - 1345 = 383 <= 600) -> NOT overflow
            StatusBarWindowSnapshot(windowID: 27, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: 1345, y: 0, width: 38, height: 33), isOnscreen: true),
            // Visible clock inside right safe zone -> NOT overflow
            StatusBarWindowSnapshot(windowID: 25, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: 1571, y: 0, width: 159, height: 33), isOnscreen: true),
            // Visible on screen, BUT extends past rightSafeZoneWidth (1728 - 980 = 748 > 600, would collide with Atoll) -> INCLUDED
            StatusBarWindowSnapshot(windowID: 2400, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: 980, y: 0, width: 34, height: 33), isOnscreen: true),
            // Offscreen behind notch (onscreen = false) -> INCLUDED
            StatusBarWindowSnapshot(windowID: 2308, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: 936, y: 0, width: 38, height: 33), isOnscreen: false),
            StatusBarWindowSnapshot(windowID: 90, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: 802, y: 0, width: 34, height: 33), isOnscreen: false),
            // Far-left offscreen behind a 10,000pt Clean Bar divider (x = -9120) -> INCLUDED
            StatusBarWindowSnapshot(windowID: 44, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: -9120, y: 0, width: 36, height: 33), isOnscreen: false)
        ]

        let selected = MenuBarOverflowPlanner.selectOverflowWindows(
            from: candidates,
            displayBounds: displayBounds,
            rightSafeZoneWidth: 600,
            ownPID: ownPID,
            excludedRects: [sysPulseRect]
        )

        // Sorted left-to-right: 44 (x=-9120), 90 (x=802), 2308 (x=936), 2400 (x=980)
        XCTAssertEqual(selected.map(\.windowID), [44, 90, 2308, 2400])
    }

    func testCleanMinimalSystemBoundaryAndAnchorPositions() {
        let suites: [[String: Any]] = [
            [
                "NSStatusItem Preferred Position BentoBox-0": 151.0,
                "NSStatusItem VisibleCC BentoBox-0": 1,
                "NSStatusItem Preferred Position WiFi": 339.0,
                "NSStatusItem VisibleCC WiFi": 1,
                "NSStatusItem Preferred Position HiddenIcon": 620.0,
                "NSStatusItem VisibleCC HiddenIcon": 0
            ],
            [
                "NSStatusItem Preferred Position Item-0": 428.0,
                "NSStatusItem VisibleCC Item-0": 1
            ]
        ]

        let boundary = MenuBarOverflowPlanner.systemLeftBoundaryPreferredPosition(fromSuites: suites)
        XCTAssertEqual(boundary, 428.0, accuracy: 0.01)

        let anchors = MenuBarOverflowPlanner.cleanMinimalAnchorPositions(systemLeftBoundary: boundary)
        XCTAssertEqual(anchors.primary, 431.0, accuracy: 0.01)
        XCTAssertEqual(anchors.barrier, 433.0, accuracy: 0.01)
        XCTAssertGreaterThan(anchors.barrier, anchors.primary)

        // Empty suites gracefully fall back to 360pt
        XCTAssertEqual(MenuBarOverflowPlanner.systemLeftBoundaryPreferredPosition(fromSuites: []), 360.0, accuracy: 0.01)
    }

    func testNativeClickUsesTheRefreshedWindowOnTheCorrectDisplay() {
        let display = CGRect(x: -1440, y: -300, width: 1440, height: 900)
        let hidden = statusWindow(at: CGRect(x: -10_000, y: -300, width: 28, height: 33), onscreen: false)
        let revealed = statusWindow(at: CGRect(x: -420, y: -300, width: 28, height: 33))

        XCTAssertEqual(
            MenuBarOverflowPlanner.nativeClickPoint(
                original: hidden, current: revealed, displayBounds: display, notchRightEdge: -500
            ),
            CGPoint(x: -406, y: -283.5)
        )
    }

    func testNativeClickRejectsMissingHiddenAndWrongWindows() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let frame = CGRect(x: 1040, y: 0, width: 28, height: 33)
        let original = statusWindow(at: frame)
        let candidates: [StatusBarWindowSnapshot?] = [
            nil,
            statusWindow(at: frame, onscreen: false),
            statusWindow(at: frame, id: 91),
            statusWindow(at: frame, ownerPID: 12),
            statusWindow(at: frame, layer: 0)
        ]

        for candidate in candidates {
            XCTAssertNil(MenuBarOverflowPlanner.nativeClickPoint(
                original: original, current: candidate, displayBounds: display, notchRightEdge: 956
            ))
        }
    }

    func testNativeClickRejectsOffscreenNotchAndNonMenuBarFramesEvenWhenMarkedVisible() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let original = statusWindow(at: CGRect(x: 1040, y: 0, width: 28, height: 33))
        let frames = [
            CGRect(x: -10_000, y: 0, width: 28, height: 33),
            CGRect(x: 0, y: 0, width: 28, height: 33),
            CGRect(x: 950, y: 0, width: 28, height: 33),
            CGRect(x: 1710, y: 0, width: 28, height: 33),
            CGRect(x: 1040, y: 65, width: 28, height: 33),
            CGRect(x: 1040, y: 0, width: 0, height: 33)
        ]

        for frame in frames {
            XCTAssertNil(MenuBarOverflowPlanner.nativeClickPoint(
                original: original, current: statusWindow(at: frame), displayBounds: display, notchRightEdge: 956
            ), "Unexpected click in \(frame)")
        }
        XCTAssertNil(MenuBarOverflowPlanner.nativeClickPoint(
            original: original, current: statusWindow(at: frames[1]), displayBounds: display, notchRightEdge: nil
        ))
    }

    private func statusWindow(
        at bounds: CGRect,
        id: UInt32 = 90,
        ownerPID: Int32 = 34,
        onscreen: Bool = true,
        layer: Int = MenuBarOverflowPlanner.statusWindowLayer
    ) -> StatusBarWindowSnapshot {
        StatusBarWindowSnapshot(
            windowID: id, ownerPID: ownerPID, ownerName: "Test status item",
            bounds: bounds, isOnscreen: onscreen, layer: layer
        )
    }

    func testUserPreferencesMenuBarShelfBackwardCompatibility() throws {
        let legacyJSON = #"{"menuBarDotOnly":false,"showMenuBarCPU":true}"#
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.menuBarShelfMode, .yieldSpace)
        XCTAssertEqual(decodedLegacy.menuBarLayoutStyle, .append)
        XCTAssertEqual(decodedLegacy.menuBarYieldAutoRestoreSeconds, 8)
        XCTAssertFalse(decodedLegacy.menuBarUseHideBarrier)
        XCTAssertEqual(decodedLegacy.menuBarOverflowRightZonePt, 640)

        var prefs = UserPreferences()
        prefs.menuBarShelfMode = .bartenderBar
        prefs.menuBarLayoutStyle = .cleanMinimal
        prefs.menuBarYieldAutoRestoreSeconds = 15
        prefs.menuBarUseHideBarrier = true
        prefs.menuBarOverflowRightZonePt = 580

        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertEqual(roundTrip.menuBarShelfMode, .bartenderBar)
        XCTAssertEqual(roundTrip.menuBarLayoutStyle, .cleanMinimal)
        XCTAssertEqual(roundTrip.menuBarYieldAutoRestoreSeconds, 15)
        XCTAssertTrue(roundTrip.menuBarUseHideBarrier)
        XCTAssertEqual(roundTrip.menuBarOverflowRightZonePt, 580)
    }

    func testOffscreenCaptureBoundsValidation() {
        XCTAssertTrue(
            MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(
                CGRect(x: -4176, y: 0, width: 322, height: 33),
                scale: 2.0
            )
        )
        XCTAssertFalse(
            MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(
                CGRect(x: 0, y: 0, width: 10_000, height: 33),
                scale: 2.0
            )
        )
        XCTAssertFalse(MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(.null, scale: 2.0))
        XCTAssertFalse(MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(.zero, scale: 2.0))
        XCTAssertFalse(
            MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(
                CGRect(x: 0, y: 0, width: CGFloat.nan, height: 33),
                scale: 2.0
            )
        )
        XCTAssertFalse(
            MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(
                CGRect(x: 0, y: 0, width: 24, height: 33),
                scale: 0
            )
        )
    }
}
