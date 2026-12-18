import AppKit
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionPointer(_ c: NotchIslandController, _ island: NSWindow) async {
        let restoreState = [
            benchmarkRestoration(c.model, \.showCalendarSection),
            benchmarkRestoration(appState, \.prefs.notchHoverToExpand)
        ]
        appState.prefs.notchHoverToExpand = true
        defer {
            c.isPointerInsideIsland = false
            c.previewCollapse()
            restoreState.forEach { $0() }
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
            motionCheck(120, "check-collapsed-baseline", c.model.phase == .collapsed, "pointer baseline changed"),
            (450, "hover-enter", {
                c.isPointerInsideIsland = true
                c.handlePointerEnteredIsland()
            }),
            motionCheck(180, "check-hover-peek", c.model.phase == .hoverPeek, "pointer hover peek did not appear"),
            motionCheck(360, "check-auto-expand", c.model.phase == .expanded, "pointer auto-expand did not appear"),
            (350, "pointer-leave", {
                c.isPointerInsideIsland = false
                c.handlePointerExitedIsland(isControlledBenchmarkEvent: true)
            }),
            motionCheck(440, "check-leave-collapse", c.model.phase == .collapsed, "pointer leave did not collapse"),
            (350, "hover-reenter", {
                c.isPointerInsideIsland = true
                c.handlePointerEnteredIsland()
            }),
            motionCheck(180, "check-reentered-peek", c.model.phase == .hoverPeek, "pointer re-entry did not show hover peek"),
            motionCheck(360, "check-reentered-expand", c.model.phase == .expanded, "pointer re-entry did not auto-expand"),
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
                self.checkBenchmark(c.model.rubberBandStretch > 0, "wheel did not stretch the island")
            }),
            motionCheck(550, "check-wheel-rebound", c.model.rubberBandStretch == 0, "wheel stretch did not rebound"),
            (120, "pointer-leave-again", {
                c.isPointerInsideIsland = false
                c.handlePointerExitedIsland(isControlledBenchmarkEvent: true)
            }),
            motionCheck(440, "check-final-collapse", c.model.phase == .collapsed, "final pointer leave did not collapse")
        ])
    }
}
