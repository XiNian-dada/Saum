import AppKit
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionPointer(_ c: NotchIslandController, _ island: NSWindow) async {
        let originalHover = appState.prefs.notchHoverToExpand
        appState.prefs.notchHoverToExpand = true
        let originalCalendarVisibility = c.model.showCalendarSection
        defer {
            c.isPointerInsideIsland = false
            c.previewCollapse()
            c.model.showCalendarSection = originalCalendarVisibility
            appState.prefs.notchHoverToExpand = originalHover
        }

        c.previewCollapse()
        c.isPointerInsideIsland = false
        c.model.showCalendarSection = false
        await motionPause(240)
        guard c.model.phase == .collapsed else {
            recordAssertionFailure("pointer motion needs a collapsed island baseline")
            return
        }

        await recordMotion("pointer", island, [
            (120, "check-collapsed-baseline", {
                if c.model.phase != .collapsed { self.recordAssertionFailure("pointer baseline changed") }
            }),
            (450, "hover-enter", {
                c.isPointerInsideIsland = true
                c.handlePointerEnteredIsland()
            }),
            (180, "check-hover-peek", {
                if c.model.phase != .hoverPeek { self.recordAssertionFailure("pointer hover peek did not appear") }
            }),
            (360, "check-auto-expand", {
                if c.model.phase != .expanded { self.recordAssertionFailure("pointer auto-expand did not appear") }
            }),
            (350, "pointer-leave", {
                c.isPointerInsideIsland = false
                c.handlePointerExitedIsland(isControlledBenchmarkEvent: true)
            }),
            (440, "check-leave-collapse", {
                if c.model.phase != .collapsed { self.recordAssertionFailure("pointer leave did not collapse") }
            }),
            (350, "hover-reenter", {
                c.isPointerInsideIsland = true
                c.handlePointerEnteredIsland()
            }),
            (180, "check-reentered-peek", {
                if c.model.phase != .hoverPeek { self.recordAssertionFailure("pointer re-entry did not show hover peek") }
            }),
            (360, "check-reentered-expand", {
                if c.model.phase != .expanded { self.recordAssertionFailure("pointer re-entry did not auto-expand") }
            }),
            (100, "wheel-stretch", {
                guard let panel = c.panel as? NotchGesturePanel,
                      let event = CGEvent(
                        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                        wheel1: -10, wheel2: 0, wheel3: 0
                      ) else {
                    self.recordAssertionFailure("pointer scroll event could not be created")
                    return
                }
                event.location = CGPoint(x: island.frame.midX, y: island.frame.midY)
                guard let scrollEvent = NSEvent(cgEvent: event) else {
                    self.recordAssertionFailure("pointer scroll NSEvent could not be created")
                    return
                }
                panel.scrollWheel(with: scrollEvent)
                if c.model.rubberBandStretch <= 0 { self.recordAssertionFailure("wheel did not stretch the island") }
            }),
            (550, "check-wheel-rebound", {
                if c.model.rubberBandStretch != 0 { self.recordAssertionFailure("wheel stretch did not rebound") }
            }),
            (120, "pointer-leave-again", {
                c.isPointerInsideIsland = false
                c.handlePointerExitedIsland(isControlledBenchmarkEvent: true)
            }),
            (440, "check-final-collapse", {
                if c.model.phase != .collapsed { self.recordAssertionFailure("final pointer leave did not collapse") }
            })
        ])
    }
}
