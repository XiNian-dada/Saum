import AppKit
import QuartzCore

/// Renders a non-activating, GPU-accelerated CoreAnimation fly-in thumbnail that arcs from a captured
/// screenshot region into the Notch Island Drop Shelf.
@MainActor
final class ScreenshotFlyInAnimator {
    private static var activeAnimators: [ObjectIdentifier: ScreenshotFlyInAnimator] = [:]

    private let window: FlyInOverlayWindow
    private let onCompletion: @MainActor () -> Void
    private var didFinish = false

    private init(window: FlyInOverlayWindow, onCompletion: @escaping @MainActor () -> Void) {
        self.window = window
        self.onCompletion = onCompletion
    }

    static func animateFlyIn(
        image: NSImage,
        from sourceRect: NSRect,
        to targetRect: NSRect,
        onCompletion: @escaping @MainActor () -> Void
    ) {
        guard sourceRect.width >= 1,
              sourceRect.height >= 1,
              targetRect.width >= 1,
              targetRect.height >= 1 else {
            onCompletion()
            return
        }

        let canvasFrame = sourceRect.union(targetRect).insetBy(dx: -48, dy: -48)
        let hostScreen = NSScreen.screens.first { $0.frame.intersects(targetRect) }
            ?? NSScreen.screens.first { $0.frame.intersects(sourceRect) }
            ?? NSScreen.main
        let backingScale = hostScreen?.backingScaleFactor ?? 2.0

        let window = FlyInOverlayWindow(
            contentRect: canvasFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 4)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.setFrame(canvasFrame, display: false)

        let hostView = NSView(frame: NSRect(origin: .zero, size: canvasFrame.size))
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        hostView.layer?.contentsScale = backingScale
        window.contentView = hostView

        let startCenter = CGPoint(
            x: sourceRect.midX - canvasFrame.minX,
            y: sourceRect.midY - canvasFrame.minY
        )
        let endCenter = CGPoint(
            x: targetRect.midX - canvasFrame.minX,
            y: targetRect.midY - canvasFrame.minY
        )

        let containerLayer = CALayer()
        containerLayer.bounds = .zero
        containerLayer.position = startCenter
        containerLayer.shadowColor = NSColor.black.cgColor
        containerLayer.shadowOpacity = 0.38
        containerLayer.shadowOffset = CGSize(width: 0, height: -4)
        containerLayer.shadowRadius = 12
        containerLayer.contentsScale = backingScale

        let imageLayer = CALayer()
        imageLayer.position = .zero
        imageLayer.bounds = CGRect(origin: .zero, size: sourceRect.size)
        imageLayer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.contentsScale = backingScale
        imageLayer.masksToBounds = true
        imageLayer.cornerRadius = 6
        imageLayer.borderWidth = 1
        imageLayer.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor

        containerLayer.addSublayer(imageLayer)
        hostView.layer?.addSublayer(containerLayer)

        let animator = ScreenshotFlyInAnimator(window: window, onCompletion: onCompletion)
        activeAnimators[ObjectIdentifier(animator)] = animator

        window.orderFrontRegardless()

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            animator.runReducedMotionFade(containerLayer: containerLayer)
        } else {
            animator.runArcFlyIn(
                containerLayer: containerLayer,
                imageLayer: imageLayer,
                startCenter: startCenter,
                endCenter: endCenter,
                startSize: sourceRect.size,
                endSize: targetRect.size
            )
        }
    }

    private func runReducedMotionFade(containerLayer: CALayer) {
        let duration: CFTimeInterval = 0.14
        let endTransform = CATransform3DMakeScale(0.96, 0.96, 1.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.opacity = 0
        containerLayer.transform = endTransform
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                self?.finish()
            }
        }

        let timing = CAMediaTimingFunction(name: .easeOut)

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = Float(1.0)
        opacityAnim.toValue = Float(0.0)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = timing

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        scaleAnim.toValue = NSValue(caTransform3D: endTransform)
        scaleAnim.duration = duration
        scaleAnim.timingFunction = timing

        containerLayer.add(opacityAnim, forKey: "flyInReducedOpacity")
        containerLayer.add(scaleAnim, forKey: "flyInReducedScale")
        CATransaction.commit()
    }

    private func runArcFlyIn(
        containerLayer: CALayer,
        imageLayer: CALayer,
        startCenter: CGPoint,
        endCenter: CGPoint,
        startSize: CGSize,
        endSize: CGSize
    ) {
        let duration: CFTimeInterval = 0.32
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

        let dx = endCenter.x - startCenter.x
        let dy = endCenter.y - startCenter.y
        let cp1: CGPoint
        let cp2: CGPoint
        if dy > 40 {
            cp1 = CGPoint(x: startCenter.x + dx * 0.20, y: startCenter.y + dy * 0.55)
            cp2 = CGPoint(x: endCenter.x - dx * 0.15, y: endCenter.y - 12)
        } else {
            let dip = min(28, max(14, abs(dx) * 0.06))
            cp1 = CGPoint(x: startCenter.x + dx * 0.30, y: startCenter.y - dip)
            cp2 = CGPoint(x: endCenter.x - dx * 0.22, y: endCenter.y - dip * 0.6)
        }

        let arcPath = CGMutablePath()
        arcPath.move(to: startCenter)
        arcPath.addCurve(to: endCenter, control1: cp1, control2: cp2)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.position = endCenter
        containerLayer.opacity = 0
        imageLayer.bounds = CGRect(origin: .zero, size: endSize)
        imageLayer.cornerRadius = 10
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                self?.finish()
            }
        }

        let positionAnim = CAKeyframeAnimation(keyPath: "position")
        positionAnim.path = arcPath
        positionAnim.calculationMode = .paced
        positionAnim.duration = duration
        positionAnim.timingFunction = timing

        let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
        opacityAnim.values = [Float(1.0), Float(1.0), Float(0.0)]
        opacityAnim.keyTimes = [0.0, 0.72, 1.0]
        opacityAnim.timingFunctions = [
            CAMediaTimingFunction(name: .linear),
            CAMediaTimingFunction(name: .easeIn)
        ]
        opacityAnim.duration = duration

        let boundsAnim = CABasicAnimation(keyPath: "bounds.size")
        boundsAnim.fromValue = NSValue(size: startSize)
        boundsAnim.toValue = NSValue(size: endSize)
        boundsAnim.duration = duration
        boundsAnim.timingFunction = timing

        let cornerAnim = CABasicAnimation(keyPath: "cornerRadius")
        cornerAnim.fromValue = CGFloat(6)
        cornerAnim.toValue = CGFloat(10)
        cornerAnim.duration = duration
        cornerAnim.timingFunction = timing

        containerLayer.add(positionAnim, forKey: "flyInPosition")
        containerLayer.add(opacityAnim, forKey: "flyInOpacity")
        imageLayer.add(boundsAnim, forKey: "flyInBoundsSize")
        imageLayer.add(cornerAnim, forKey: "flyInCornerRadius")
        CATransaction.commit()
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        Self.activeAnimators.removeValue(forKey: ObjectIdentifier(self))
        onCompletion()
    }
}

@MainActor
private final class FlyInOverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
