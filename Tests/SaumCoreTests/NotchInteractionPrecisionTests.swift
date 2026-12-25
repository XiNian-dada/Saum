import XCTest
@testable import SaumCore

final class NotchInteractionPrecisionTests: XCTestCase {
    func testRestingTapsPreferVisibleWingsOnlyInsideBadgeBand() {
        func target(_ x: CGFloat, _ y: CGFloat, clearance: CGFloat = 60, left: IslandTapTarget? = .overview) -> IslandTapTarget {
            let layout = NotchRestingLayout(notchWidth: 180, hasSchedule: true, hasSystemHint: true,
                                            isHovering: true, sideClearance: clearance)
            return IslandTapTarget.resolve(offset: CGPoint(x: x, y: y), notchWidth: 180, bandHeight: 32,
                                           layout: layout, left: left, right: .music, center: .music)
        }
        XCTAssertEqual(target(-110, 15), .overview)
        XCTAssertEqual(target(110, 15), .music)
        XCTAssertEqual(target(-110, 15, left: .download), .download)
        XCTAssertEqual(target(-110, 15, left: nil), .music)
        XCTAssertEqual(target(0, 15), .music)
        XCTAssertEqual(target(-110, 41), .music)
        XCTAssertEqual(target(-93, 15, clearance: 24), .music)
    }

    func testDiagonalSwipeCannotChangeTracksAndDismissInOneGesture() {
        var gesture = IslandScrollGesture()
        func move(_ x: CGFloat, _ y: CGFloat) -> IslandScrollGesture.Action? {
            gesture.update(dx: x, dy: y, horizontalEnabled: true, precise: true, continuous: true)
        }
        XCTAssertNil(move(-15, 4))
        XCTAssertEqual(move(-13, 3), .horizontal(1))
        XCTAssertNil(move(1, -20))
        XCTAssertNil(move(30, 0))
        gesture = IslandScrollGesture()
        XCTAssertEqual(move(0, -18), .vertical(-18))
        XCTAssertNil(move(29, 1))
    }

    func testDiscreteWheelCanStepAgainAndRespectsHorizontalOptOut() {
        var gesture = IslandScrollGesture()
        XCTAssertNil(gesture.update(dx: -3, dy: 0, horizontalEnabled: false, precise: false, continuous: false))
        for _ in 0..<2 {
            XCTAssertEqual(gesture.update(dx: 3, dy: 0, horizontalEnabled: true, precise: false, continuous: false), .horizontal(-1))
        }
    }

    func testSpeedChangePreservesPositionAndClampsAtEdges() {
        var scrub = MusicScrubPosition()
        func move(_ position: Double, down: Double = 0, option: Bool = false) -> Double {
            scrub.update(startX: 40, x: position, width: 100, drop: down, option: option)
        }
        XCTAssertEqual(move(60), 0.6, accuracy: 0.0001)
        XCTAssertEqual(move(60, down: 90), 0.6, accuracy: 0.0001)
        XCTAssertEqual(move(80, down: 90), 0.62, accuracy: 0.0001)
        XCTAssertEqual(move(60, option: true), 0.6, accuracy: 0.0001)
        XCTAssertEqual(move(80, down: 40), 0.67, accuracy: 0.0001)
        XCTAssertEqual(move(130), 1)
        XCTAssertEqual(move(120), 0.9, accuracy: 0.0001)
        XCTAssertEqual(move(-10), 0)
    }

    func testHoverTimesAlwaysAddUpToDisplayedDuration() {
        for elapsed in [0.0, 0.2, 10.7, 239.99, 240.1] {
            XCTAssertEqual(floor(elapsed) + MusicScrubPosition.remaining(duration: 240.1, elapsed: elapsed), 240)
        }
        XCTAssertEqual(MusicScrubPosition.remaining(duration: 240, elapsed: 250), 0)
    }

    func testOnlyRecentMovementTowardCardDelaysDismissal() {
        let card = CGRect(x: 100, y: 300, width: 200, height: 50)
        var approach = IslandPointerApproach()
        approach.record(CGPoint(x: 150, y: 200), toward: card, at: 0)
        approach.record(CGPoint(x: 150, y: 250), toward: card, at: 0.05)
        XCTAssertTrue(approach.shouldWait(at: 0.1))
        XCTAssertFalse(approach.shouldWait(at: 0.2))
        approach.record(CGPoint(x: 175, y: 250), toward: card, at: 0.21)
        XCTAssertFalse(approach.shouldWait(at: 0.22))
        approach.record(CGPoint(x: 175, y: 230), toward: card, at: 0.24)
        XCTAssertFalse(approach.shouldWait(at: 0.25))
        approach.record(CGPoint(x: 175, y: 290), toward: card, at: 0.26)
        XCTAssertTrue(approach.shouldWait(at: 0.27))
        approach.record(CGPoint(x: 175, y: 315), toward: card, at: 0.28)
        XCTAssertFalse(approach.shouldWait(at: 0.29))
    }

    func testEscapeHotkeySuspendsWithWorkspaceObserverAliveAndResumesOnOwnAppOrClick() {
        var state = NotchEscapeHotkeyState()
        XCTAssertFalse(state.shouldRegisterHotkey)
        XCTAssertFalse(state.shouldObserveWorkspace)

        // Activating another app while inactive must not poison a subsequent session.
        state.applicationDidActivate(isOwnApplication: false)
        XCTAssertFalse(state.isSuspended)

        state.sync(active: true, pointerInside: true)
        XCTAssertTrue(state.shouldRegisterHotkey)
        XCTAssertTrue(state.shouldObserveWorkspace)
        XCTAssertFalse(state.isSuspended)

        // Another app becomes frontmost -> hotkey unregisters, workspace observer stays alive.
        state.applicationDidActivate(isOwnApplication: false)
        XCTAssertTrue(state.isSuspended)
        XCTAssertFalse(state.shouldRegisterHotkey)
        XCTAssertTrue(state.shouldObserveWorkspace)

        // Re-syncing while pointer stays inside preserves suspension.
        state.sync(active: true, pointerInside: true)
        XCTAssertTrue(state.isSuspended)
        XCTAssertFalse(state.shouldRegisterHotkey)
        XCTAssertTrue(state.shouldObserveWorkspace)

        // Reactivating Saum resumes Esc immediately.
        state.applicationDidActivate(isOwnApplication: true)
        XCTAssertFalse(state.isSuspended)
        XCTAssertTrue(state.shouldRegisterHotkey)
        XCTAssertTrue(state.shouldObserveWorkspace)

        // Direct panel click / key focus also resumes from suspension.
        state.applicationDidActivate(isOwnApplication: false)
        XCTAssertFalse(state.shouldRegisterHotkey)
        state.resumeIfSuspended()
        XCTAssertFalse(state.isSuspended)
        XCTAssertTrue(state.shouldRegisterHotkey)

        // Pointer exit clears suspension and stops observing workspace.
        state.applicationDidActivate(isOwnApplication: false)
        state.sync(active: true, pointerInside: false)
        XCTAssertFalse(state.isSuspended)
        XCTAssertFalse(state.shouldRegisterHotkey)
        XCTAssertFalse(state.shouldObserveWorkspace)

        // Re-entering registers cleanly again.
        state.sync(active: true, pointerInside: true)
        XCTAssertTrue(state.shouldRegisterHotkey)

        // Deactivating eligibility or calling reset clears everything.
        state.applicationDidActivate(isOwnApplication: false)
        state.sync(active: false, pointerInside: true)
        XCTAssertFalse(state.isSuspended)
        XCTAssertFalse(state.shouldRegisterHotkey)
        XCTAssertFalse(state.shouldObserveWorkspace)

        state.sync(active: true, pointerInside: true)
        state.applicationDidActivate(isOwnApplication: false)
        state.reset()
        XCTAssertEqual(state, NotchEscapeHotkeyState())
    }

    func testRightClickDismissPolicyCoversAllSixteenPhasesAndGuards() {
        XCTAssertEqual(NotchRightClickPhase.allCases.count, 16)

        XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: .collapsed), .ignore)
        for simplePhase in [
            NotchRightClickPhase.hoverPeek, .focusHUD, .volumeHUD,
            .usbConnection, .audioConnection, .weatherGreeting, .systemEvent
        ] {
            XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: simplePhase), .collapse)
        }
        XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: .schedulePeek), .dismissSchedulePeek)
        XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: .notificationStack), .dismissAllNotifications)
        XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: .airPodsShowcase), .dismissAirPodsShowcase)

        XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: .downloadProgress), .collapse)
        XCTAssertEqual(
            NotchRightClickDismissAction.resolve(
                phase: .downloadProgress,
                context: NotchRightClickDismissContext(isDownloadInteractionActive: true)
            ),
            .ignore
        )

        for audioGuardedPhase in [NotchRightClickPhase.expanded, .nowPlaying] {
            XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: audioGuardedPhase), .collapse)
            XCTAssertEqual(
                NotchRightClickDismissAction.resolve(
                    phase: audioGuardedPhase,
                    context: NotchRightClickDismissContext(isAudioOutputMenuPresented: true)
                ),
                .ignore
            )
        }

        XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: .dropShelf), .collapse)
        XCTAssertEqual(
            NotchRightClickDismissAction.resolve(
                phase: .dropShelf,
                context: NotchRightClickDismissContext(isDropShelfPreviewing: true)
            ),
            .dismissDropShelfPreview
        )

        XCTAssertEqual(NotchRightClickDismissAction.resolve(phase: .mirror), .collapse)
        XCTAssertEqual(
            NotchRightClickDismissAction.resolve(
                phase: .mirror,
                context: NotchRightClickDismissContext(isMirrorRequestingPermission: true)
            ),
            .ignore
        )
    }
}
