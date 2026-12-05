import CoreGraphics
import XCTest
@testable import SaumCore

final class MenuBarOverflowTests: XCTestCase {
    func testBarrierSafetyPreventsSelfHiding() {
        XCTAssertTrue(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: 980, mainItemMinX: 1014))
        XCTAssertFalse(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: 1014, mainItemMinX: 1014))
        XCTAssertFalse(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: 1100, mainItemMinX: 1014))
        XCTAssertFalse(MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: .nan, mainItemMinX: 1014))
    }

    func testBarrierStripGuardRejectsCrossDisplaySplits() {
        let builtInMain = CGRect(x: 1128, y: 1084, width: 289, height: 33)
        let builtInBarrier = CGRect(x: 900, y: 1084, width: 22, height: 33)
        let externalMain = CGRect(x: 1286, y: 2239, width: 289, height: 30)

        XCTAssertTrue(MenuBarOverflowPlanner.areOnSameMenuBarStrip(barrierFrame: builtInBarrier, mainFrame: builtInMain))
        XCTAssertFalse(MenuBarOverflowPlanner.areOnSameMenuBarStrip(barrierFrame: builtInBarrier, mainFrame: externalMain))
        XCTAssertFalse(MenuBarOverflowPlanner.areOnSameMenuBarStrip(
            barrierFrame: CGRect(x: 0, y: CGFloat.nan, width: 22, height: 33),
            mainFrame: builtInMain
        ))
    }

    func testYieldVisibilityTracksOnlyOffscreenOverflowItems() {
        let visible = StatusBarWindowSnapshot(
            windowID: 1, ownerPID: 10, ownerName: "Visible",
            bounds: CGRect(x: 1200, y: 0, width: 32, height: 33), isOnscreen: true
        )
        let hidden = StatusBarWindowSnapshot(
            windowID: 2, ownerPID: 20, ownerName: "Hidden",
            bounds: CGRect(x: -40, y: 0, width: 32, height: 33), isOnscreen: false
        )
        XCTAssertEqual(
            MenuBarOverflowPlanner.offscreenOverflowItemsToReveal([visible, hidden]).map(\.windowID),
            [2]
        )
    }

    func testYieldVisibilityRequiresWindowServerAndOnDisplayBounds() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let expected = [
            StatusBarWindowSnapshot(windowID: 1, ownerPID: 10, ownerName: "First",
                                   bounds: CGRect(x: -40, y: 0, width: 32, height: 33), isOnscreen: false),
            StatusBarWindowSnapshot(windowID: 2, ownerPID: 20, ownerName: "Second",
                                   bounds: CGRect(x: -80, y: 0, width: 32, height: 33), isOnscreen: false)
        ]
        let firstVisible = StatusBarWindowSnapshot(windowID: 1, ownerPID: 10, ownerName: "First",
                                                   bounds: CGRect(x: 1200, y: 0, width: 32, height: 33), isOnscreen: true)
        let wrongOwner = StatusBarWindowSnapshot(windowID: 2, ownerPID: 99, ownerName: "Second",
                                                  bounds: CGRect(x: 1240, y: 0, width: 32, height: 33), isOnscreen: true)
        XCTAssertEqual(
            MenuBarOverflowPlanner.unrevealedStatusItemIDs(
                expected: expected, current: [firstVisible, wrongOwner], displayBounds: display
            ),
            [2]
        )

        let clipped = StatusBarWindowSnapshot(windowID: 2, ownerPID: 20, ownerName: "Second",
                                               bounds: CGRect(x: -2, y: 0, width: 32, height: 33), isOnscreen: true)
        XCTAssertEqual(
            MenuBarOverflowPlanner.unrevealedStatusItemIDs(
                expected: expected, current: [firstVisible, clipped], displayBounds: display
            ),
            [2]
        )

        let bothVisible = StatusBarWindowSnapshot(windowID: 2, ownerPID: 20, ownerName: "Second",
                                                   bounds: CGRect(x: 1240, y: 0, width: 32, height: 33), isOnscreen: true)
        XCTAssertTrue(MenuBarOverflowPlanner.unrevealedStatusItemIDs(
            expected: expected, current: [firstVisible, bothVisible], displayBounds: display
        ).isEmpty)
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

        let saumRect = CGRect(x: 1014, y: 0, width: 253, height: 33)

        let candidates: [StatusBarWindowSnapshot] = [
            // Popover window (wrong height/y) -> must be ignored
            StatusBarWindowSnapshot(windowID: 5443, ownerPID: ownPID, ownerName: "Saum", bounds: CGRect(x: 887, y: 28, width: 506, height: 636), isOnscreen: false),
            // Ultra-wide collapsed barrier window -> must be ignored
            StatusBarWindowSnapshot(windowID: 9999, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: CGRect(x: -8980, y: 0, width: 10000, height: 33), isOnscreen: true),
            // Saum itself hosted by macOS 26 ControlCenter -> excluded via rect match
            StatusBarWindowSnapshot(windowID: 5440, ownerPID: controlCenterPID, ownerName: "ControlCenter", bounds: saumRect, isOnscreen: true),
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
            excludedRects: [saumRect]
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

        // Anchors must clear the leftmost system item's midpoint (default +24pt / +26pt) so Control Center
        // never snaps Saum to the right of Wi-Fi or Input Source.
        let anchors = MenuBarOverflowPlanner.cleanMinimalAnchorPositions(systemLeftBoundary: boundary)
        XCTAssertEqual(anchors.primary, 452.0, accuracy: 0.01)
        XCTAssertEqual(anchors.barrier, 454.0, accuracy: 0.01)
        XCTAssertGreaterThan(anchors.barrier, anchors.primary)

        // Empty suites gracefully fall back to 360pt
        XCTAssertEqual(MenuBarOverflowPlanner.systemLeftBoundaryPreferredPosition(fromSuites: []), 360.0, accuracy: 0.01)
    }

    func testCleanMinimalKeepsBarrierDisplacedWiFiAndInputSourceVisible() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let ccPID: Int32 = 68880

        // Real macOS 26 multi-display state after a 5,016pt barrier previously pushed WiFi (5324) and
        // TextInputMenuAgent (5362) offscreen while Clash sat directly left of TextInputMenuAgent at 5406.
        let suites: [(domain: String, values: [String: Any])] = [
            (
                domain: "com.apple.controlcenter",
                values: [
                    "NSStatusItem Preferred Position BentoBox-0": 159.0,
                    "NSStatusItem VisibleCC BentoBox-0": 1,
                    "NSStatusItem Preferred Position WiFi": 5324.0,
                    "NSStatusItem VisibleCC WiFi": 1
                ]
            ),
            (
                domain: "com.apple.TextInputMenuAgent",
                values: [
                    "NSStatusItem Preferred Position Item-0": 5362.0,
                    "NSStatusItem VisibleCC Item-0": 1
                ]
            )
        ]

        // After barrier removal, icons slide back onscreen on Display 0; Display 1 exposes peer bundle IDs.
        let liveWindows: [StatusBarWindowSnapshot] = [
            // Primary display (y = 0)
            StatusBarWindowSnapshot(windowID: 15187, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Clock", bounds: CGRect(x: 1571, y: 0, width: 159, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 15190, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "BentoBox-0", bounds: CGRect(x: 1529, y: 0, width: 42, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 15189, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "WiFi", bounds: CGRect(x: 1491, y: 0, width: 38, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 15200, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Item-0", bounds: CGRect(x: 1447, y: 0, width: 44, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 15210, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Item-0", bounds: CGRect(x: 1413, y: 0, width: 34, height: 33), isOnscreen: true),
            // Secondary display (y = -1152)
            StatusBarWindowSnapshot(windowID: 23571, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "", bounds: CGRect(x: 1729, y: -1152, width: 159, height: 30), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 23596, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "", bounds: CGRect(x: 1687, y: -1152, width: 42, height: 30), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 23585, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "", bounds: CGRect(x: 1649, y: -1152, width: 38, height: 30), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 23620, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "com.apple.TextInputMenuAgent", bounds: CGRect(x: 1605, y: -1152, width: 44, height: 30), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 23634, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "io.github.clash-verge-rev.clash-verge-rev", bounds: CGRect(x: 1571, y: -1152, width: 34, height: 30), isOnscreen: true)
        ]

        let anchors = MenuBarOverflowPlanner.cleanMinimalAnchorPositions(
            fromSuites: suites,
            liveWindows: liveWindows,
            primaryDisplayBounds: display
        )
        // TextInputMenuAgent spans [5362, 5406] (midpoint 5384), Clash starts at 5406.
        // Anchors must land strictly past TextInputMenuAgent's midpoint AND strictly before Clash!
        XCTAssertGreaterThan(anchors.primary, 5384.0)
        XCTAssertLessThan(anchors.barrier, 5406.0)
        XCTAssertEqual(anchors.barrier - anchors.primary, 2.0, accuracy: 0.01)

        // Fresh Mac case: WiFi and wide Battery+percentage have no plist key yet, only BentoBox-0 = 159.
        let freshSuites: [(domain: String, values: [String: Any])] = [
            (
                domain: "com.apple.controlcenter",
                values: [
                    "NSStatusItem Preferred Position BentoBox-0": 159.0,
                    "NSStatusItem VisibleCC BentoBox-0": 1
                ]
            )
        ]
        let freshWindows: [StatusBarWindowSnapshot] = [
            StatusBarWindowSnapshot(windowID: 1, ownerPID: ccPID, ownerName: "Control Center", windowTitle: "Clock", bounds: CGRect(x: 1571, y: 0, width: 159, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 2, ownerPID: ccPID, ownerName: "Control Center", windowTitle: "BentoBox-0", bounds: CGRect(x: 1529, y: 0, width: 42, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 3, ownerPID: ccPID, ownerName: "Control Center", windowTitle: "WiFi", bounds: CGRect(x: 1491, y: 0, width: 38, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 4, ownerPID: ccPID, ownerName: "Control Center", windowTitle: "Battery", bounds: CGRect(x: 1419, y: 0, width: 72, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 5, ownerPID: ccPID, ownerName: "Control Center", windowTitle: "Item-0", bounds: CGRect(x: 1385, y: 0, width: 34, height: 33), isOnscreen: true)
        ]
        let freshAnchors = MenuBarOverflowPlanner.cleanMinimalAnchorPositions(
            fromSuites: freshSuites,
            liveWindows: freshWindows,
            primaryDisplayBounds: display
        )
        // Battery occupies right-distance [239, 311] (midpoint 275); first 3rd-party Item-0 starts at 311.
        XCTAssertGreaterThan(freshAnchors.primary, 275.0)
        XCTAssertLessThan(freshAnchors.barrier, 311.0)
    }

    func testBuiltInSystemStatusItemClassificationAndHiddenDetection() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let ccPID: Int32 = 68880

        let wifi = StatusBarWindowSnapshot(windowID: 15189, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "WiFi", bounds: CGRect(x: -3811, y: 0, width: 38, height: 33), isOnscreen: false)
        let inputPrimary = StatusBarWindowSnapshot(windowID: 15200, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Item-0", bounds: CGRect(x: -3855, y: 0, width: 44, height: 33), isOnscreen: false)
        let clashPrimary = StatusBarWindowSnapshot(windowID: 15210, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Item-0", bounds: CGRect(x: -3889, y: 0, width: 34, height: 33), isOnscreen: false)
        let primary = StatusBarWindowSnapshot(windowID: 23480, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Saum.Primary", bounds: CGRect(x: 1243, y: 0, width: 286, height: 33), isOnscreen: true)
        let barrier = StatusBarWindowSnapshot(windowID: 23482, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Saum.Barrier", bounds: CGRect(x: -3773, y: 0, width: 5016, height: 33), isOnscreen: false)
        let clock = StatusBarWindowSnapshot(windowID: 15187, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Clock", bounds: CGRect(x: 1571, y: 0, width: 159, height: 33), isOnscreen: true)
        let bento = StatusBarWindowSnapshot(windowID: 15190, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "BentoBox-0", bounds: CGRect(x: 1529, y: 0, width: 42, height: 33), isOnscreen: true)

        let secClock = StatusBarWindowSnapshot(windowID: 23571, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "", bounds: CGRect(x: 1729, y: -1152, width: 159, height: 30), isOnscreen: true)
        let secInput = StatusBarWindowSnapshot(windowID: 23620, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "com.apple.TextInputMenuAgent", bounds: CGRect(x: -3697, y: -1152, width: 44, height: 30), isOnscreen: false)
        let secClash = StatusBarWindowSnapshot(windowID: 23634, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "io.github.clash-verge-rev.clash-verge-rev", bounds: CGRect(x: -3731, y: -1152, width: 34, height: 30), isOnscreen: false)

        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(wifi))
        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(clock))
        XCTAssertTrue(MenuBarOverflowPlanner.isBuiltInSystemStatusItem(bento))
        let screenCapture = StatusBarWindowSnapshot(windowID: 15195, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "ScreenCapture", bounds: CGRect(x: 1480, y: 0, width: 32, height: 33), isOnscreen: true)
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

    func testAccessibilityMatchAcceptsHiddenItemsOnASecondaryDisplay() {
        let window = CGRect(x: -10_000, y: -300, width: 28, height: 33)
        let ax = CGRect(x: -9_998, y: -298, width: 24, height: 32)

        XCTAssertTrue(MenuBarOverflowPlanner.matchesAccessibilityFrame(ax, windowFrame: window))
    }

    func testAccessibilityMatchRejectsAdjacentItemsAndOtherMenuBars() {
        let window = CGRect(x: 1_040, y: 0, width: 28, height: 33)

        XCTAssertFalse(MenuBarOverflowPlanner.matchesAccessibilityFrame(
            window.offsetBy(dx: 28, dy: 0), windowFrame: window
        ))
        XCTAssertFalse(MenuBarOverflowPlanner.matchesAccessibilityFrame(
            window.offsetBy(dx: 0, dy: -300), windowFrame: window
        ))
        XCTAssertFalse(MenuBarOverflowPlanner.matchesAccessibilityFrame(
            CGRect(x: window.midX, y: window.minY, width: 0, height: window.height), windowFrame: window
        ))
    }

    func testMenuBarCopiesUseTheMatchingDisplayAnchorAndRejectAmbiguity() {
        func window(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> StatusBarWindowSnapshot {
            StatusBarWindowSnapshot(
                windowID: id, ownerPID: 71, ownerName: "Control Center",
                bounds: CGRect(x: x, y: y, width: width, height: 33), isOnscreen: false
            )
        }

        let item = window(1, -4_189, 0, 34)
        let anchor = window(2, -3_943, 0, 5_016)
        let peerAnchor = window(3, -3_737, -1_152, 5_016)
        let peer = window(4, -3_983, -1_152, 34)
        let neighbor = window(5, -3_949, -1_152, 36)
        XCTAssertEqual(MenuBarOverflowPlanner.menuBarCopies(
            of: item, relativeTo: anchor, otherAnchors: [peerAnchor], windows: [peer, neighbor]
        ), [peer])

        let ambiguous = window(6, -3_984, -1_152, 34)
        XCTAssertTrue(MenuBarOverflowPlanner.menuBarCopies(
            of: item, relativeTo: anchor, otherAnchors: [peerAnchor], windows: [peer, ambiguous]
        ).isEmpty)
    }

    func testUserPreferencesMenuBarShelfBackwardCompatibility() throws {
        let legacyJSON = #"{"menuBarDotOnly":false,"showMenuBarCPU":true}"#
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.menuBarShelfMode, .yieldSpace)
        XCTAssertEqual(decodedLegacy.menuBarLayoutStyle, .append)
        XCTAssertEqual(decodedLegacy.menuBarOverflowIdleSeconds, 8)
        XCTAssertEqual(decodedLegacy.menuBarYieldAutoRestoreSeconds, 8)
        XCTAssertFalse(decodedLegacy.menuBarUseHideBarrier)
        XCTAssertEqual(decodedLegacy.menuBarOverflowRightZonePt, 640)

        var prefs = UserPreferences()
        prefs.menuBarShelfMode = .bartenderBar
        prefs.menuBarLayoutStyle = .cleanMinimal
        prefs.menuBarOverflowIdleSeconds = 0
        prefs.menuBarYieldAutoRestoreSeconds = 15
        prefs.menuBarUseHideBarrier = true
        prefs.menuBarOverflowRightZonePt = 580

        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertEqual(roundTrip.menuBarShelfMode, .bartenderBar)
        XCTAssertEqual(roundTrip.menuBarLayoutStyle, .cleanMinimal)
        XCTAssertEqual(roundTrip.menuBarOverflowIdleSeconds, 0)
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

    func testNativeClickPointValidatesDisplayAndNotchClearance() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let original = StatusBarWindowSnapshot(
            windowID: 90, ownerPID: 34, ownerName: "ControlCenter",
            bounds: CGRect(x: -4040, y: 0, width: 34, height: 33), isOnscreen: false
        )
        let revealed = StatusBarWindowSnapshot(
            windowID: 90, ownerPID: 34, ownerName: "ControlCenter",
            bounds: CGRect(x: 1040, y: 0, width: 34, height: 33), isOnscreen: true
        )
        XCTAssertEqual(
            MenuBarOverflowPlanner.nativeClickPoint(
                original: original, current: revealed, displayBounds: display, notchRightEdge: 956
            ),
            CGPoint(x: 1057, y: 16.5)
        )

        let behindNotch = StatusBarWindowSnapshot(
            windowID: 90, ownerPID: 34, ownerName: "ControlCenter",
            bounds: CGRect(x: 940, y: 0, width: 34, height: 33), isOnscreen: true
        )
        XCTAssertNil(MenuBarOverflowPlanner.nativeClickPoint(
            original: original, current: behindNotch, displayBounds: display, notchRightEdge: 956
        ))
        XCTAssertNil(MenuBarOverflowPlanner.nativeClickPoint(
            original: original, current: original, displayBounds: display, notchRightEdge: 956
        ))
    }

    func testNativeMenuWaitsForVisibleProxyAndOwnerToAgreeAfterYield() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        func proxy(centerX: CGFloat, visible: Bool) -> StatusBarWindowSnapshot {
            StatusBarWindowSnapshot(windowID: 90, ownerPID: 34, ownerName: "Host",
                                    bounds: CGRect(x: centerX - 12, y: 0, width: 24, height: 33), isOnscreen: visible)
        }
        let hidden = proxy(centerX: -3979, visible: false)
        func point(_ current: StatusBarWindowSnapshot, ownerX: CGFloat) -> CGPoint? {
            let owner = CGRect(x: ownerX - 12, y: 4, width: 24, height: 25)
            return MenuBarOverflowPlanner.nativeClickPoint(original: hidden, current: current, displayBounds: display,
                                                          notchRightEdge: 956, ownerFrame: owner)
        }
        XCTAssertNil(point(proxy(centerX: 965, visible: false), ownerX: 965))
        XCTAssertNil(point(proxy(centerX: 1210, visible: true), ownerX: 965))
        XCTAssertEqual(point(proxy(centerX: 1210, visible: true), ownerX: 1210), CGPoint(x: 1210, y: 16.5))
    }

    func testNativeClickPointerToleratesRoundingAndRejectsUserMovement() {
        let point = CGPoint(x: -250.5, y: 16.5)
        XCTAssertTrue(MenuBarOverflowPlanner.isCursor(CGPoint(x: -251, y: 16), atNativeClickPoint: point))
        XCTAssertFalse(MenuBarOverflowPlanner.isCursor(CGPoint(x: -256, y: 16), atNativeClickPoint: point))
        XCTAssertFalse(MenuBarOverflowPlanner.isCursor(CGPoint(x: 0, y: 0), atNativeClickPoint: point))
    }

    func testShelfPanelClampsToClickedDisplay() {
        let display = CGRect(x: -1400, y: -875, width: 1400, height: 850)
        let size = CGSize(width: 320, height: 400)
        XCTAssertEqual(MenuBarOverflowPlanner.panelOrigin(at: CGPoint(x: -890, y: -820), size: size, visibleBounds: display),
                       CGPoint(x: -890, y: -820))
        XCTAssertEqual(MenuBarOverflowPlanner.panelOrigin(at: CGPoint(x: -10, y: -80), size: size, visibleBounds: display),
                       CGPoint(x: -320, y: -425))
    }

    func testPopoverCentersOnClickAndClampsAtEitherDisplayEdge() {
        let display = CGRect(x: -1440, y: -900, width: 1440, height: 900)
        let shelf = CGRect(x: -650, y: -863, width: 588, height: 46)
        let available = MenuBarOverflowPlanner.areaBelowShelf(shelf, on: display)
        let size = CGSize(width: 310, height: 187)
        for (clickX, expectedLeft) in [(-410.5, -565.5), (-1400, -1436), (-60, -314)] {
            let origin = MenuBarOverflowPlanner.panelOrigin(at: CGPoint(x: clickX, y: available.minY),
                                                           size: size, visibleBounds: available, centered: true)
            XCTAssertEqual(origin, CGPoint(x: expectedLeft, y: shelf.maxY + 4))
        }
    }

    func testWiFiPanelKeepsItsTopBelowTheWholeShelfOnAShortDisplay() {
        let display = CGRect(x: -1280, y: 24, width: 1280, height: 620)
        let shelf = CGRect(x: -620, y: 28, width: 600, height: 48)
        let available = MenuBarOverflowPlanner.areaBelowShelf(shelf, on: display)
        for height in [380.0, 740.0] {
            let origin = MenuBarOverflowPlanner.panelOrigin(at: CGPoint(x: -30, y: available.minY),
                                                           size: CGSize(width: 308, height: height),
                                                           visibleBounds: available)
            XCTAssertEqual(origin, CGPoint(x: -312, y: shelf.maxY + 4))
        }
    }

    func testSystemWiFiMatchesInsetAccessibilityButton() {
        XCTAssertTrue(MenuBarOverflowPlanner.matchesAccessibilityFrame(
            CGRect(x: -3853, y: 5.5, width: 22, height: 22),
            windowFrame: CGRect(x: -3861, y: 0, width: 38, height: 33)))
    }

    func testRevealTracksOnlyWindowsNearTheNativeItem() {
        let icon = CGRect(x: 1050, y: 0, width: 34, height: 33)
        let panel = CGRect(x: 800, y: 35, width: 310, height: 340)
        XCTAssertTrue(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 121, ownerPID: 839, layer: 1000, bounds: panel,
            baselineOnScreenIDs: [], primaryPIDs: [839], proxyPID: nil, anchoredTo: icon
        ))
        for unrelated in [panel.offsetBy(dx: 0, dy: 250), panel.offsetBy(dx: -400, dy: 0)] {
            XCTAssertFalse(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
                windowID: 122, ownerPID: 839, layer: 1000, bounds: unrelated,
                baselineOnScreenIDs: [], primaryPIDs: [839], proxyPID: nil, anchoredTo: icon
            ))
        }
    }

    func testIsOpenedInterfaceWindowDetectsAccessoryPopoversAcrossLayers() {
        let baseline: Set<UInt32> = [100]
        // Excludes baseline windows and 1x1 or menu-bar-height (<= 40pt) helper windows
        XCTAssertFalse(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 100, ownerPID: 839, layer: 1000, bounds: CGRect(x: 1048, y: 21, width: 310, height: 827),
            baselineOnScreenIDs: baseline, primaryPIDs: [839], proxyPID: 36845
        ))
        XCTAssertFalse(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 14109, ownerPID: 839, layer: 0, bounds: CGRect(x: 0, y: 1116, width: 1, height: 1),
            baselineOnScreenIDs: baseline, primaryPIDs: [839], proxyPID: 36845
        ))
        XCTAssertFalse(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 14110, ownerPID: 839, layer: 25, bounds: CGRect(x: 1040, y: 0, width: 34, height: 33),
            baselineOnScreenIDs: baseline, primaryPIDs: [839], proxyPID: 36845
        ))

        // BetterDisplay (layer=1000), OneDrive (layer=101), Maccy (layer=25), ControlCenter menu (proxy layer=101)
        XCTAssertTrue(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 14121, ownerPID: 839, layer: 1000, bounds: CGRect(x: 1048, y: 21, width: 310, height: 827),
            baselineOnScreenIDs: baseline, primaryPIDs: [839], proxyPID: 36845
        ))
        XCTAssertTrue(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 10818, ownerPID: 81986, layer: 101, bounds: CGRect(x: 1033, y: 35, width: 280, height: 144),
            baselineOnScreenIDs: baseline, primaryPIDs: [81986], proxyPID: 36845
        ))
        XCTAssertTrue(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 59, ownerPID: 850, layer: 25, bounds: CGRect(x: 523, y: 317, width: 450, height: 800),
            baselineOnScreenIDs: baseline, primaryPIDs: [850], proxyPID: 36845
        ))
        XCTAssertTrue(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 2001, ownerPID: 36845, layer: 101, bounds: CGRect(x: 1400, y: 35, width: 280, height: 220),
            baselineOnScreenIDs: baseline, primaryPIDs: [81986], proxyPID: 36845
        ))
        // Ignores proxy status-bar or non-menu windows (e.g. layer 25 or unrelated PID)
        XCTAssertFalse(MenuBarOverflowPlanner.isOpenedInterfaceWindow(
            windowID: 2002, ownerPID: 36845, layer: 25, bounds: CGRect(x: 1000, y: 0, width: 5000, height: 33),
            baselineOnScreenIDs: baseline, primaryPIDs: [81986], proxyPID: 36845
        ))
    }

    func testHiddenBuiltInSystemItemsIgnoresOnscreenAudioVideoModule() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let primary = CGRect(x: 1182, y: 0, width: 235, height: 33)
        let barrier = CGRect(x: -3866, y: 0, width: 5000, height: 33)
        let avOnscreen = StatusBarWindowSnapshot(
            windowID: 101, ownerPID: 1787, ownerName: "控制中心",
            windowTitle: "AudioVideoModule", bounds: CGRect(x: 1134, y: 0, width: 48, height: 33),
            isOnscreen: true
        )
        let avOffscreen = StatusBarWindowSnapshot(
            windowID: 102, ownerPID: 1787, ownerName: "控制中心",
            windowTitle: "AudioVideoModule", bounds: CGRect(x: -9100, y: 0, width: 48, height: 33),
            isOnscreen: false
        )
        let wifiHidden = StatusBarWindowSnapshot(
            windowID: 103, ownerPID: 1787, ownerName: "控制中心",
            windowTitle: "WiFi", bounds: CGRect(x: -9050, y: 0, width: 38, height: 33),
            isOnscreen: false
        )

        let onscreenOnly = MenuBarOverflowPlanner.hiddenBuiltInSystemItems(
            in: [avOnscreen], displayBounds: display, barrierBounds: barrier, primaryBounds: primary
        )
        XCTAssertTrue(onscreenOnly.isEmpty)

        let mixed = MenuBarOverflowPlanner.hiddenBuiltInSystemItems(
            in: [avOnscreen, avOffscreen, wifiHidden], displayBounds: display, barrierBounds: barrier, primaryBounds: primary
        )
        XCTAssertEqual(Set(mixed.map(\.windowID)), Set([102, 103]))
    }

    func testSelectOverflowWindowsExcludesBuiltInSystemComponentsEvenWhenOffscreen() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let ccPID: Int32 = 1787
        let ownPID: Int32 = 34685
        let saumRect = CGRect(x: 1131, y: 0, width: 286, height: 33)

        let candidates: [StatusBarWindowSnapshot] = [
            // Built-in system items pushed offscreen or past safe zone must NEVER enter the overflow shelf.
            StatusBarWindowSnapshot(windowID: 1, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "BentoBox-0", bounds: CGRect(x: -9100, y: 0, width: 42, height: 33), isOnscreen: false),
            StatusBarWindowSnapshot(windowID: 2, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Clock", bounds: CGRect(x: 900, y: 0, width: 151, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 3, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "WiFi", bounds: CGRect(x: -9150, y: 0, width: 38, height: 33), isOnscreen: false),
            StatusBarWindowSnapshot(windowID: 4, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "FocusModes", bounds: CGRect(x: -9200, y: 0, width: 38, height: 33), isOnscreen: false),
            // Input source identified via secondary display peer bundle ID must also be excluded.
            StatusBarWindowSnapshot(windowID: 5, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Item-0", bounds: CGRect(x: -9250, y: 0, width: 44, height: 33), isOnscreen: false),
            // Real onscreen Clock anchor on primary + secondary display so peer matching resolves windowID 5.
            StatusBarWindowSnapshot(windowID: 6, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Clock", bounds: CGRect(x: 1579, y: 0, width: 151, height: 33), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 7, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "", bounds: CGRect(x: 1579, y: -1080, width: 151, height: 30), isOnscreen: true),
            StatusBarWindowSnapshot(windowID: 8, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "com.apple.TextInputMenuAgent", bounds: CGRect(x: -9250, y: -1080, width: 44, height: 30), isOnscreen: false),
            // Third-party hidden apps MUST still be collected.
            StatusBarWindowSnapshot(windowID: 10, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Item-0", bounds: CGRect(x: -9300, y: 0, width: 34, height: 33), isOnscreen: false),
            StatusBarWindowSnapshot(windowID: 11, ownerPID: ccPID, ownerName: "控制中心", windowTitle: "Item-0", bounds: CGRect(x: -9340, y: 0, width: 40, height: 33), isOnscreen: false)
        ]

        let selected = MenuBarOverflowPlanner.selectOverflowWindows(
            from: candidates,
            displayBounds: display,
            rightSafeZoneWidth: 600,
            ownPID: ownPID,
            excludedRects: [saumRect]
        )
        XCTAssertEqual(selected.map(\.windowID), [11, 10])
    }

    func testOrphanedControlCenterProxyDetection() {
        let ghost = StatusBarWindowSnapshot(
            windowID: 47739, ownerPID: 1787, ownerName: "控制中心",
            windowTitle: "Item-0", bounds: CGRect(x: -4120, y: 0, width: 235, height: 33),
            isOnscreen: false
        )
        // Transparent backing store + no live external owner -> orphan ghost (drop!)
        XCTAssertTrue(MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
            ghost, isControlCenterHost: true, hasCapturedImage: false, canCaptureImages: true,
            hasResolvedExternalOwner: false, canResolveOwners: true
        ))
        // Screen Recording disabled, Accessibility enabled, no live external owner -> orphan ghost (drop!)
        XCTAssertTrue(MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
            ghost, isControlCenterHost: true, hasCapturedImage: false, canCaptureImages: false,
            hasResolvedExternalOwner: false, canResolveOwners: true
        ))
        // Neither permission granted -> keep conservatively (cannot prove ghost)
        XCTAssertFalse(MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
            ghost, isControlCenterHost: true, hasCapturedImage: false, canCaptureImages: false,
            hasResolvedExternalOwner: false, canResolveOwners: false
        ))
        // Live third-party app with visible pixels -> keep!
        XCTAssertFalse(MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
            ghost, isControlCenterHost: true, hasCapturedImage: true, canCaptureImages: true,
            hasResolvedExternalOwner: false, canResolveOwners: true
        ))
        // Live third-party app with resolved external owner (even without Screen Recording) -> keep!
        XCTAssertFalse(MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
            ghost, isControlCenterHost: true, hasCapturedImage: false, canCaptureImages: false,
            hasResolvedExternalOwner: true, canResolveOwners: true
        ))
        // Non-ControlCenter direct app window (macOS 14/15) -> keep!
        XCTAssertFalse(MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
            ghost, isControlCenterHost: false, hasCapturedImage: false, canCaptureImages: true,
            hasResolvedExternalOwner: false, canResolveOwners: true
        ))
    }

    func testShelfDismissalAfterNativeInterfaceRules() {
        // Opening a normal app window always dismisses the shelf cleanly.
        XCTAssertTrue(MenuBarOverflowPlanner.shouldDismissShelfAfterNativeInterface(
            interfaceClosed: false,
            openedNormalAppWindow: true,
            mouseDownCountChanged: false,
            pointerInsideShelf: true
        ))

        // Transient popover/menu closed after a user click outside the shelf -> dismiss.
        XCTAssertTrue(MenuBarOverflowPlanner.shouldDismissShelfAfterNativeInterface(
            interfaceClosed: true,
            openedNormalAppWindow: false,
            mouseDownCountChanged: true,
            pointerInsideShelf: false
        ))

        // Closed without any click action -> keep open.
        XCTAssertFalse(MenuBarOverflowPlanner.shouldDismissShelfAfterNativeInterface(
            interfaceClosed: true,
            openedNormalAppWindow: false,
            mouseDownCountChanged: false,
            pointerInsideShelf: false
        ))

        // Click occurred on the shelf itself (e.g. switching to another shelf item) -> keep open.
        XCTAssertFalse(MenuBarOverflowPlanner.shouldDismissShelfAfterNativeInterface(
            interfaceClosed: true,
            openedNormalAppWindow: false,
            mouseDownCountChanged: true,
            pointerInsideShelf: true
        ))
    }
}
