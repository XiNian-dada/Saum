import CoreGraphics
import XCTest
@testable import SaumCore

final class NotchIslandTests: XCTestCase {



    func testUSBWingsUseEqualSpaceOnBothSidesOfTheActiveNotch() {
        let bar = CGRect(x: 0, y: -1117, width: 1728, height: 32)
        let cutout = CGRect(x: 771, y: -1117, width: 185, height: 32)
        let right = CGRect(x: 1205, y: -1117, width: 286, height: 33)
        let otherScreen = CGRect(x: 956, y: 0, width: 40, height: 33)
        let barrier = CGRect(x: -8800, y: -1117, width: 10000, height: 33)
        let roomy = NotchUSBLayout(cutout: cutout, menuBar: bar, statusFrames: [right, otherScreen, barrier])
        XCTAssertEqual(roomy.wing, 86)
        XCTAssertTrue(roomy.usesWings)
        let left = CGRect(x: 675, y: -1117, width: 40, height: 33)
        XCTAssertEqual(NotchUSBLayout(cutout: cutout, menuBar: bar, statusFrames: [left, right]).wing, 52)
        let crowded = CGRect(x: 979, y: -1117, width: 286, height: 33)
        let narrow = NotchUSBLayout(cutout: cutout, menuBar: bar, statusFrames: [crowded])
        XCTAssertEqual(narrow.wing, 19)
        XCTAssertFalse(narrow.usesWings)
    }





    func testNotchGeometryMatchesMacBookCutoutAndNonNotchFallback() {
        let mbp16 = NotchSchedulePlanner.notchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            auxiliaryTopLeft: CGRect(x: 0, y: 1085, width: 771, height: 32),
            auxiliaryTopRight: CGRect(x: 956, y: 1085, width: 772, height: 32)
        )
        XCTAssertTrue(mbp16.hasHardwareNotch)
        XCTAssertEqual(mbp16.notchWidth, 185, accuracy: 0.5)
        XCTAssertEqual(mbp16.notchHeight, 32, accuracy: 0.5)

        let externalMonitor = NotchSchedulePlanner.notchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            auxiliaryTopLeft: nil,
            auxiliaryTopRight: nil
        )
        XCTAssertFalse(externalMonitor.hasHardwareNotch)
        XCTAssertEqual(externalMonitor.notchWidth, 136, accuracy: 0.5)
        XCTAssertEqual(externalMonitor.notchHeight, 28, accuracy: 0.5)
    }

    func testUserPreferencesNotchIslandBackwardCompatibility() throws {
        let legacyJSON = #"{"menuBarDotOnly":false}"#
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decodedLegacy.notchIslandEnabled)
        XCTAssertFalse(decodedLegacy.notchHoverToExpand)
        XCTAssertTrue(decodedLegacy.notchShowFocusPrompts)
        XCTAssertTrue(decodedLegacy.notchShowCalendar)
        XCTAssertTrue(decodedLegacy.notchShowSystemPulse)
        XCTAssertTrue(decodedLegacy.notchShowUSBConnections)
        XCTAssertTrue(decodedLegacy.notchShowDisplayConnections)

        var prefs = UserPreferences()
        prefs.notchIslandEnabled = true
        prefs.notchHoverToExpand = true
        prefs.notchShowUSBConnections = false
        prefs.notchShowDisplayConnections = false
        prefs.notchShowCalendar = false

        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertTrue(roundTrip.notchIslandEnabled)
        XCTAssertTrue(roundTrip.notchHoverToExpand)
        XCTAssertFalse(roundTrip.notchShowUSBConnections)
        XCTAssertFalse(roundTrip.notchShowDisplayConnections)
        XCTAssertFalse(roundTrip.notchShowCalendar)
    }



    func testPointerHitTestingIncludesTopScreenBezelAndEnforcesHysteresis() {
        // 16" MacBook Pro geometry: 1728x1117, notch centered at x=864, topY=1117, collapsed 186x32
        let midX: CGFloat = 864
        let topY: CGFloat = 1117
        let w: CGFloat = 186
        let h: CGFloat = 32

        // Exact top screen edge (NSEvent.mouseLocation.y == screen.frame.maxY) MUST be inside!
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 864, y: 1117.0),
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: false, isCollapsed: true
            ),
            "Pointer pinned at exact top bezel (y == screen.maxY) must trigger hover"
        )

        // Subpixel top overshoot MUST also stay inside (prevents top-edge jitter)
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 864, y: 1117.5),
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: true, isCollapsed: false
            )
        )

        // Menu bar status items far to the right (Saum button at x=1050) MUST remain outside (Force Touch passthrough!)
        XCTAssertFalse(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 1050, y: 1105),
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: false, isCollapsed: true
            )
        )

        // Strict enter vs stay hysteresis: a point 8pt below the collapsed notch does not enter,
        // but once inside it remains inside (prevents boundary oscillation / jitter).
        let borderPoint = CGPoint(x: 864, y: topY - h - 8)
        XCTAssertFalse(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: borderPoint,
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: false, isCollapsed: true
            )
        )
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: borderPoint,
                panelMidX: midX, panelTopY: topY, islandWidth: w, islandHeight: h,
                currentlyInside: true, isCollapsed: false
            )
        )
    }

    func testRestingNotchIsSymmetricAroundActualCameraCenterForAllBadgeCombinations() {
        // 16-inch MacBook Pro with unequal safe areas. The 0.5 pt offset survives panel-origin rounding.
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let left = CGRect(x: 0, y: 1085, width: 771, height: 32)
        let right = CGRect(x: 956, y: 1085, width: 772, height: 32)
        let center = NotchSchedulePlanner.notchCenterX(screenFrame: screen, auxiliaryTopLeft: left, auxiliaryTopRight: right)
        let notchWidth = right.minX - left.maxX
        XCTAssertEqual(center, 863.5)
        XCTAssertNotEqual(center, screen.midX)

        let states = [(false, false, 0.0), (true, false, 40.0), (false, true, 30.0), (true, true, 40.0)]
        for (schedule, systemHint, baseWing) in states {
            for isHovering in [false, true] {
                let layout = NotchRestingLayout(
                    notchWidth: notchWidth, hasSchedule: schedule, hasSystemHint: systemHint,
                    isHovering: isHovering, sideClearance: 210
                )
                let expected = baseWing + (isHovering ? 6 : 0)
                XCTAssertFalse(layout.hidesEarBadges)
                XCTAssertEqual(layout.wingWidth, expected)
                XCTAssertEqual(layout.earRadius, isHovering ? 7 : 6)
                let leftWall = center - layout.bodyWidth / 2
                let rightWall = center + layout.bodyWidth / 2
                XCTAssertEqual(left.maxX - leftWall, expected, accuracy: 0.001)
                XCTAssertEqual(rightWall - right.minX, expected, accuracy: 0.001)
                XCTAssertEqual(layout.shapeWidth, notchWidth + 2 * (expected + layout.earRadius))
            }
        }
    }

    func testRestingNotchRespectsTheNarrowerMenuBarSide() {
        // Asymmetric display origin and placements, with a 43 pt right-side gap and more room on the left.
        let bar = CGRect(x: 2048, y: 0, width: 1728, height: 32)
        let cutout = CGRect(x: 2819, y: 0, width: 185, height: 32)
        let leftItem = CGRect(x: 2640, y: 0, width: 67, height: 32)
        let rightItem = CGRect(x: 3047, y: 0, width: 78, height: 32)
        let hideBarrier = CGRect(x: cutout.minX, y: 0, width: 10000, height: 32)
        let clearance = NotchRestingLayout.sideClearance(
            cutout: cutout, menuBar: bar, statusFrames: [leftItem, rightItem, hideBarrier]
        )
        XCTAssertEqual(clearance, 39)
        for isHovering in [false, true] {
            let layout = NotchRestingLayout(
                notchWidth: cutout.width, hasSchedule: true, hasSystemHint: true,
                isHovering: isHovering, sideClearance: clearance
            )
            XCTAssertFalse(layout.hidesEarBadges)
            XCTAssertEqual(layout.wingWidth, isHovering ? 32 : 33)
            XCTAssertEqual(cutout.midX + layout.shapeWidth / 2, rightItem.minX - 4)
        }
    }

    func testRestingNotchTucksEarBadgesWhenTheMenuBarIsCrowded() {
        for clearance: CGFloat in [0, 21, 36] {
            for isHovering in [false, true] {
                let layout = NotchRestingLayout(
                    notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: isHovering, sideClearance: clearance
                )
                XCTAssertTrue(layout.hidesEarBadges)
                if !isHovering {
                    XCTAssertEqual(layout.wingWidth, 0)
                    XCTAssertEqual(layout.bodyWidth, 185)
                }
                XCTAssertLessThanOrEqual((layout.shapeWidth - 185) / 2, clearance)
            }
        }
        let noBadges = NotchRestingLayout(notchWidth: 185, hasSchedule: false, hasSystemHint: false, isHovering: false, sideClearance: 0)
        XCTAssertFalse(noBadges.hidesEarBadges)
        XCTAssertEqual(noBadges.shapeWidth, 185)

        // Music album cover requires concentric >= 30pt wing clearance (tucks into notch if tighter).
        let crowdedMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 32, compactLeftBadge: true
        )
        XCTAssertTrue(crowdedMusic.hidesEarBadges)
        XCTAssertEqual(crowdedMusic.wingWidth, 0)
        let compactMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 38, compactLeftBadge: true
        )
        XCTAssertFalse(compactMusic.hidesEarBadges)
        XCTAssertEqual(compactMusic.wingWidth, 32)
        let spaciousMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 60, compactLeftBadge: true, notchHeight: 32
        )
        XCTAssertFalse(spaciousMusic.hidesEarBadges)
        XCTAssertEqual(spaciousMusic.wingWidth, 38)
        let tallNotchMusic = NotchRestingLayout(
            notchWidth: 185, hasSchedule: true, hasSystemHint: true, isHovering: false, sideClearance: 60, compactLeftBadge: true, notchHeight: 37
        )
        XCTAssertFalse(tallNotchMusic.hidesEarBadges)
        XCTAssertEqual(tallNotchMusic.wingWidth, 42)
    }



    func testMultiScreenNotchSelectionAndClamshellSuppression() {
        let externalPrimary = DisplayScreenDescriptor(
            id: "ext-4k",
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            auxiliaryTopLeft: nil,
            auxiliaryTopRight: nil,
            safeAreaTop: 0,
            isBuiltIn: false
        )
        let externalZeroRects = DisplayScreenDescriptor(
            id: "ext-zero",
            frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            auxiliaryTopLeft: .zero,
            auxiliaryTopRight: .zero,
            safeAreaTop: 0,
            isBuiltIn: false
        )
        let letterboxedBuiltIn = DisplayScreenDescriptor(
            id: "mbp-letterboxed",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1080),
            auxiliaryTopLeft: CGRect(x: 0, y: 1048, width: 771, height: 32),
            auxiliaryTopRight: CGRect(x: 956, y: 1048, width: 772, height: 32),
            safeAreaTop: 0,
            isBuiltIn: true
        )
        let builtInNotchedSecondary = DisplayScreenDescriptor(
            id: "mbp-16",
            frame: CGRect(x: 2560, y: 0, width: 1728, height: 1117),
            auxiliaryTopLeft: CGRect(x: 2560, y: 1085, width: 771, height: 32),
            auxiliaryTopRight: CGRect(x: 3516, y: 1085, width: 772, height: 32),
            safeAreaTop: 32,
            isBuiltIn: true
        )

        // 1. Clamshell / external-only / letterboxed displays: MUST return nil (never show floating island on non-notched monitors).
        XCTAssertNil(NotchSchedulePlanner.selectNotchedScreen(from: [externalPrimary, externalZeroRects]))
        XCTAssertNil(NotchSchedulePlanner.selectNotchedScreen(from: [letterboxedBuiltIn]))
        XCTAssertNil(NotchSchedulePlanner.selectNotchedScreen(from: []))

        // 2. Multi-display where external 4K monitor is primary (index 0) and built-in notched MBP is secondary (index 1):
        // MUST pick ONLY the notched MBP and compute accurate secondary-display coordinates.
        let picked = NotchSchedulePlanner.selectNotchedScreen(from: [externalPrimary, builtInNotchedSecondary])
        XCTAssertEqual(picked?.id, "mbp-16")
        let secondaryCenterX = NotchSchedulePlanner.notchCenterX(
            screenFrame: builtInNotchedSecondary.frame,
            auxiliaryTopLeft: builtInNotchedSecondary.auxiliaryTopLeft,
            auxiliaryTopRight: builtInNotchedSecondary.auxiliaryTopRight
        )
        XCTAssertEqual(secondaryCenterX, 3423.5, accuracy: 0.001)

        // 3. Upper stacked external display directly above the notched MBP (`y in [1117..2557)`):
        // Cursor near the bottom of the upper monitor (y=1122, inside topOverhang=16) MUST NOT trigger MBP notch hover,
        // while cursor at the MBP top bezel (y=1116.5) STILL triggers cleanly.
        let upperExternalFrame = CGRect(x: 0, y: 1117, width: 2560, height: 1440)
        XCTAssertFalse(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 863.5, y: 1122),
                panelMidX: 863.5, panelTopY: 1117, islandWidth: 197, islandHeight: 32,
                currentlyInside: false, isCollapsed: true,
                otherScreenFrames: [upperExternalFrame]
            )
        )
        XCTAssertTrue(
            NotchSchedulePlanner.isPointerInsideIsland(
                point: CGPoint(x: 863.5, y: 1116.5),
                panelMidX: 863.5, panelTopY: 1117, islandWidth: 197, islandHeight: 32,
                currentlyInside: false, isCollapsed: true,
                otherScreenFrames: [upperExternalFrame]
            )
        )
    }





    func testHideBarrierWindowTitleFilterMatchesCurrentAndLegacyBarrierNames() {
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Saum.Barrier"))
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Saum.HideBarrier"))
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("SysPulse.Barrier"))
        XCTAssertTrue(MenuBarOverflowPlanner.isHideBarrierWindowTitle("SysPulse.HideBarrier"))
        XCTAssertFalse(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Saum.Primary"))
        XCTAssertFalse(MenuBarOverflowPlanner.isHideBarrierWindowTitle("Clock"))
        XCTAssertFalse(MenuBarOverflowPlanner.isHideBarrierWindowTitle(""))
    }

    func testLegacySysPulsePreferencesDecodeAndMigrateIntoSaumDefaults() throws {
        let legacySuite = "com.leeinx.saum.test.legacy.\(UUID().uuidString)"
        let targetSuite = "com.leeinx.saum.test.target.\(UUID().uuidString)"
        guard let legacy = UserDefaults(suiteName: legacySuite),
              let target = UserDefaults(suiteName: targetSuite) else {
            XCTFail("Failed to allocate isolated UserDefaults suites")
            return
        }
        defer {
            legacy.removePersistentDomain(forName: legacySuite)
            target.removePersistentDomain(forName: targetSuite)
        }

        let legacyJSON = #"{"notchNotificationMode":"sysPulseOnly","notchShowWeatherGreeting":true,"chargeLimitPercent":85}"#
        legacy.set(Data(legacyJSON.utf8), forKey: "SysPulse.preferences")
        legacy.set("zh-Hans", forKey: "SysPulse.language")

        XCTAssertTrue(UserPreferences.migrateLegacyDefaultsIfNeeded(target: target, legacySuiteNames: [legacySuite]))
        let migrated = UserPreferences.load(from: target)
        XCTAssertEqual(migrated.notchNotificationMode, .saumOnly)
        XCTAssertTrue(migrated.notchShowWeatherGreeting)
        XCTAssertEqual(migrated.chargeLimitPercent, 85)
        XCTAssertEqual(target.string(forKey: "Saum.language"), "zh-Hans")

        // Second migration call is a no-op and never overwrites newer Saum preferences.
        var updated = migrated
        updated.chargeLimitPercent = 90
        updated.save(to: target)
        XCTAssertFalse(UserPreferences.migrateLegacyDefaultsIfNeeded(target: target, legacySuiteNames: [legacySuite]))
        XCTAssertEqual(UserPreferences.load(from: target).chargeLimitPercent, 90)
    }

    func testTransientOverlayGeometryUsesFullWingsOnMacBookDisplaysAndFallsBackOnNarrowCutouts() {
        // 16-inch MacBook Pro cutout with empty statusFrames (transient overlay floats on statusWindow + 3)
        let mbp16Bar = CGRect(x: 0, y: 0, width: 1728, height: 32)
        let mbp16Cutout = CGRect(x: 771, y: 0, width: 185, height: 32)
        let mbp16USB = NotchUSBLayout(cutout: mbp16Cutout, menuBar: mbp16Bar, statusFrames: [])
        XCTAssertTrue(mbp16USB.usesWings)
        XCTAssertEqual(mbp16USB.wing, 86)
        XCTAssertEqual(NotchRestingLayout.sideClearance(cutout: mbp16Cutout, menuBar: mbp16Bar, statusFrames: []), 767)

        // Physically constrained virtual display with only 36pt on the right of the cutout still falls back below notch
        let narrowBar = CGRect(x: 0, y: 0, width: 320, height: 32)
        let narrowCutout = CGRect(x: 99, y: 0, width: 185, height: 32)
        let narrowUSB = NotchUSBLayout(cutout: narrowCutout, menuBar: narrowBar, statusFrames: [])
        XCTAssertFalse(narrowUSB.usesWings)
        XCTAssertEqual(narrowUSB.wing, 32)

        // Solo right-ear Focus moon stays tucked beside the notch whenever >= 31pt of clearance exists,
        // and tucks into the flush notch silhouette when a visible status item crowds closer than 31pt.
        let focusWithRoom = NotchRestingLayout(
            notchWidth: 185, hasSchedule: false, hasSystemHint: true, isHovering: false, sideClearance: 96
        )
        XCTAssertFalse(focusWithRoom.hidesEarBadges)
        XCTAssertEqual(focusWithRoom.wingWidth, 30)

        let focusTight = NotchRestingLayout(
            notchWidth: 185, hasSchedule: false, hasSystemHint: true, isHovering: false, sideClearance: 24
        )
        XCTAssertTrue(focusTight.hidesEarBadges)
        XCTAssertEqual(focusTight.wingWidth, 0)
    }

    func testCardShrinkHoverKeepsCardOpenUntilPointerMovesIntoShrunkCardOrExits() {
        let oldExpandedFootprint = CGRect(x: 600, y: 800, width: 520, height: 300)
        let stationaryClickPoint = CGPoint(x: 860, y: 825) // below shrunk Now Playing card, inside old footer

        let held = NotchSchedulePlanner.resolveCardShrinkHover(
            pointer: stationaryClickPoint,
            isInsideCurrentIsland: false,
            shrinkAnchorRect: oldExpandedFootprint
        )
        XCTAssertTrue(held.effectiveInside)
        XCTAssertEqual(held.nextAnchorRect, oldExpandedFootprint)

        // Moving up into the shrunk card clears the anchor while staying hovered.
        let enteredShrunk = NotchSchedulePlanner.resolveCardShrinkHover(
            pointer: CGPoint(x: 860, y: 980),
            isInsideCurrentIsland: true,
            shrinkAnchorRect: held.nextAnchorRect
        )
        XCTAssertTrue(enteredShrunk.effectiveInside)
        XCTAssertNil(enteredShrunk.nextAnchorRect)

        // Moving completely outside the previous card closes immediately and clears the anchor.
        let exitedBoth = NotchSchedulePlanner.resolveCardShrinkHover(
            pointer: CGPoint(x: 300, y: 700),
            isInsideCurrentIsland: false,
            shrinkAnchorRect: held.nextAnchorRect
        )
        XCTAssertFalse(exitedBoth.effectiveInside)
        XCTAssertNil(exitedBoth.nextAnchorRect)
    }

    func testNotchWidthTiersAreMonotonicAndClampedToCanvas() {
        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 180, maxWidth: 544), 372)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 180, maxWidth: 544), 418)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 180, maxWidth: 544), 492)

        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 194, maxWidth: 544), 386)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 194, maxWidth: 544), 422)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 194, maxWidth: 544), 492)

        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 0, maxWidth: 544), 368)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 0, maxWidth: 544), 418)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 0, maxWidth: 544), 492)

        XCTAssertEqual(NotchWidthTier.compact.width(forNotchWidth: 185, maxWidth: 360), 360)
        XCTAssertEqual(NotchWidthTier.regular.width(forNotchWidth: 185, maxWidth: 360), 360)
        XCTAssertEqual(NotchWidthTier.wide.width(forNotchWidth: 185, maxWidth: 360), 360)

        for notchWidth in [CGFloat(0), 160, 185, 200, 220] {
            let compact = NotchWidthTier.compact.width(forNotchWidth: notchWidth, maxWidth: 544)
            let regular = NotchWidthTier.regular.width(forNotchWidth: notchWidth, maxWidth: 544)
            let wide = NotchWidthTier.wide.width(forNotchWidth: notchWidth, maxWidth: 544)
            XCTAssertLessThan(compact, regular)
            XCTAssertLessThan(regular, wide)
        }
    }

    func testNotchElevationShadowProgressionIsStrictlyMonotonic() {
        let levels: [NotchElevation] = [.flush, .resting, .peek, .card, .sheet]
        XCTAssertEqual(NotchElevation.flush.shadowOpacity, 0)
        XCTAssertEqual(NotchElevation.flush.shadowRadius, 0)
        XCTAssertEqual(NotchElevation.flush.shadowY, 0)
        XCTAssertEqual(NotchElevation.flush.rimOpacity, 0)

        for i in 0..<(levels.count - 1) {
            XCTAssertLessThan(levels[i].shadowRadius, levels[i + 1].shadowRadius)
            XCTAssertLessThan(levels[i].shadowY, levels[i + 1].shadowY)
            XCTAssertLessThan(levels[i].rimOpacity, levels[i + 1].rimOpacity)
        }
        XCTAssertEqual(NotchElevation.sheet.rimOpacity, 0.14, accuracy: 0.0001)
    }

    func testRubberBandDamperIsMonotonicAsymptoticAndGuardsInvalidInput() {
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: 0), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: -25), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: .nan), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: .infinity), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: 40, maxStretch: 0), 0)
        XCTAssertEqual(NotchRubberBand.stretch(forAccumulatedPull: 40, resistance: -1), 0)

        let s10 = NotchRubberBand.stretch(forAccumulatedPull: 10)
        let s40 = NotchRubberBand.stretch(forAccumulatedPull: 40)
        let s120 = NotchRubberBand.stretch(forAccumulatedPull: 120)
        let s1000 = NotchRubberBand.stretch(forAccumulatedPull: 1000)

        XCTAssertGreaterThan(s10, 0)
        XCTAssertLessThan(s10, s40)
        XCTAssertLessThan(s40, s120)
        XCTAssertLessThan(s120, s1000)
        XCTAssertLessThanOrEqual(s1000, NotchRubberBand.defaultMaxStretch)
        XCTAssertGreaterThan(s1000, NotchRubberBand.defaultMaxStretch * 0.99)
    }
}
