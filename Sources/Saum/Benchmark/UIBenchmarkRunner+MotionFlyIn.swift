import AppKit
import QuartzCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionFlyIn() async {
        let size = NSSize(width: 800, height: 480)
        let panel = NSPanel(contentRect: NSRect(origin: NSPoint(x: 240, y: 240), size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = true
        panel.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 1)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        panel.contentView = host
        guard let root = host.layer else {
            recordAssertionFailure("fly-in missing host layer")
            panel.close()
            return
        }
        let sourceRect = NSRect(x: 70, y: 62, width: 288, height: 180)
        let targetRect = NSRect(x: 584, y: 372, width: 64, height: 40)
        // Entirely synthetic content. The recorder captures only this opaque window.
        let image = NSImage(size: sourceRect.size, flipped: false) { rect in
            NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
            NSBezierPath(rect: rect).fill()
            NSColor(calibratedWhite: 0.23, alpha: 1).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 150, width: 288, height: 30)).fill()
            for (index, height) in [44, 72, 56, 96, 80, 108].enumerated() {
                NSColor.systemTeal.setFill()
                NSBezierPath(roundedRect: NSRect(x: CGFloat(24 + index * 42), y: 22, width: 24, height: CGFloat(height)),
                             xRadius: 4, yRadius: 4).fill()
            }
            return true
        }
        let source = CALayer()
        source.frame = sourceRect
        source.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        source.cornerRadius = 6
        source.masksToBounds = true
        let destination = CALayer()
        destination.frame = targetRect
        destination.cornerRadius = 10
        destination.masksToBounds = true
        destination.borderWidth = 1
        destination.borderColor = NSColor.secondaryLabelColor.cgColor
        let pointer = CAShapeLayer()
        let arrow = CGMutablePath()
        arrow.move(to: .zero)
        for point in [CGPoint(x: 0, y: -25), CGPoint(x: 6, y: -19), CGPoint(x: 11, y: -30),
                      CGPoint(x: 16, y: -28), CGPoint(x: 11, y: -17), CGPoint(x: 20, y: -17)] {
            arrow.addLine(to: point)
        }
        arrow.closeSubpath()
        pointer.path = arrow
        pointer.fillColor = NSColor.white.cgColor
        pointer.strokeColor = NSColor.black.cgColor
        pointer.lineWidth = 1.5
        pointer.position = CGPoint(x: 590, y: 170)
        pointer.isHidden = true
        root.addSublayer(source)
        root.addSublayer(destination)
        root.addSublayer(pointer)
        let baselineLayers = root.sublayers?.count ?? 0
        var animator: ScreenshotFlyInAnimator?
        weak var releasedAnimator: ScreenshotFlyInAnimator?
        var completions = 0
        var completedScene: String?
        var handoffPrepared = false
        defer {
            animator?.cancelForBenchmark()
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        func start(_ followsPointer: Bool, reduceMotion: Bool = false) {
            let scene = reduceMotion ? "fade" : (followsPointer ? "cursor" : "arc")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            source.isHidden = true
            destination.isHidden = true
            pointer.isHidden = !followsPointer
            var cursorProvider: (@MainActor () -> CGPoint)?
            if followsPointer { cursorProvider = { pointer.position } }
            animator = ScreenshotFlyInAnimator.animateForBenchmark(
                image: image, from: sourceRect, to: targetRect, in: host,
                cursorLocation: cursorProvider, reduceMotion: reduceMotion
            ) {
                completions += 1
                completedScene = scene
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if followsPointer {
                    pointer.fillColor = NSColor.systemGreen.cgColor
                } else if !reduceMotion {
                    destination.contents = source.contents
                    destination.isHidden = destination.contents == nil
                    handoffPrepared = destination.contents != nil && !destination.isHidden
                }
                CATransaction.commit()
            }
            releasedAnimator = animator
            CATransaction.commit()
        }
        func checkTerminal(_ scene: String, expected: Int) {
            let finished = animator?.isCleanedUpForBenchmark == true
            animator = nil
            let released = releasedAnimator == nil
            let layersClean = root.sublayers?.count == baselineLayers
            let handoffReady = scene == "arc" ? handoffPrepared : true
            let passed = finished && released && layersClean && completions == expected
                && completedScene == scene && handoffReady
            if !passed {
                self.recordAssertionFailure(
                    "fly-in \(scene) finished=\(finished) released=\(released) layersClean=\(layersClean)"
                    + " completedScene=\(completedScene ?? "none") completions=\(completions) handoffReady=\(handoffReady)"
                )
                releasedAnimator?.cancelForBenchmark()
            }
            self.log("MOTION_TERMINAL fly-in \(scene) passed=\(passed) completions=\(completions)")
        }
        func movePointer(_ point: CGPoint) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pointer.position = point
            CATransaction.commit()
        }
        panel.orderFrontRegardless()
        await motionPause(250)
        log("MOTION_FIXTURE fly-in synthetic=true pointer=controlled scenes=arc,cursor,fade")
        await recordMotion("fly-in", panel, [
            (400, "arc", { start(false) }),
            (700, "arc-terminal", { checkTerminal("arc", expected: 1) }),
            (350, "cursor-prepare", { source.isHidden = false }),
            (400, "cursor", { start(true) }),
            (80, "cursor-move-1", { movePointer(CGPoint(x: 640, y: 230)) }),
            (80, "cursor-move-2", { movePointer(CGPoint(x: 610, y: 310)) }),
            (80, "cursor-move-3", { movePointer(CGPoint(x: 540, y: 350)) }),
            (600, "cursor-terminal", { checkTerminal("cursor", expected: 2) }),
            (350, "fade-prepare", {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                source.isHidden = false
                pointer.isHidden = true
                destination.isHidden = true
                CATransaction.commit()
            }),
            (400, "fade", { start(false, reduceMotion: true) }),
            (500, "fade-terminal", { checkTerminal("fade", expected: 3) })
        ])
        if completions != 3 { recordAssertionFailure("fly-in expected three scenes to complete, got \(completions)") }
    }
}
