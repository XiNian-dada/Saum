import AppKit
import CoreGraphics
import QuartzCore

/// Renders a non-activating CoreAnimation fly-in from a screenshot region to the Drop Shelf.
/// Architecture: retains active animators until the layer tree and overlay window are fully released.
/// Lifecycle: cancel chase timers and remove the overlay only after completion handoff.
/// Troubleshooting: source and destination rectangles are global AppKit points while layer positions are host-local.
@MainActor
final class ScreenshotFlyInAnimator {
    private static var activeAnimators: [ObjectIdentifier: ScreenshotFlyInAnimator] = [:]

    private let window: FlyInOverlayWindow?
    private let onCompletion: @MainActor () -> Void
    private let cursorLocation: @MainActor () -> CGPoint
    private var containerLayer: CALayer?
    private var chaseTimer: DispatchSourceTimer?
    private var didFinish = false
    private var didNotifyCompletion = false

    private init(
        window: FlyInOverlayWindow? = nil,
        containerLayer: CALayer,
        cursorLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        onCompletion: @escaping @MainActor () -> Void
    ) {
        self.window = window
        self.containerLayer = containerLayer
        self.cursorLocation = cursorLocation
        self.onCompletion = onCompletion
    }

    /// Animates a captured screenshot thumbnail flying dynamically into the live mouse cursor,
    /// chasing pointer movement smoothly at up to 120Hz until it catches the cursor tip.
    static func animateFlyInToLiveCursor(
        image: NSImage,
        from sourceRect: NSRect,
        onCompletion: @escaping @MainActor () -> Void = {}
    ) {
        guard sourceRect.width >= 1, sourceRect.height >= 1 else {
            onCompletion()
            return
        }

        let initialMouse = NSEvent.mouseLocation
        let sourceScreen = NSScreen.screens.first { $0.frame.intersects(sourceRect) }
        let hostScreen = NSScreen.screens.first { $0.frame.contains(initialMouse) } ?? sourceScreen ?? NSScreen.main
        let canvasFrame = sourceScreen.map { $0.frame.union(hostScreen?.frame ?? $0.frame) }
            ?? hostScreen?.frame ?? sourceRect.insetBy(dx: -120, dy: -120)
        let backingScale = hostScreen?.backingScaleFactor ?? 2.0

        let window = makeOverlayWindow(frame: canvasFrame)
        let (containerLayer, imageLayer) = attachLayers(
            to: window,
            canvasFrame: canvasFrame,
            sourceRect: sourceRect,
            image: image,
            backingScale: backingScale
        )

        let animator = ScreenshotFlyInAnimator(window: window, containerLayer: containerLayer, onCompletion: onCompletion)
        retainAndPresent(animator)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            animator.runReducedMotionFade(containerLayer: containerLayer)
        } else {
            animator.runMouseChasingFlyIn(
                containerLayer: containerLayer,
                imageLayer: imageLayer,
                sourceRect: sourceRect
            )
        }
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

        let sourceScreen = NSScreen.screens.first { $0.frame.intersects(sourceRect) }
        let targetScreen = NSScreen.screens.first { $0.frame.intersects(targetRect) }
        let canvasFrame: CGRect
        if let sourceScreen, let targetScreen, sourceScreen.frame != targetScreen.frame {
            canvasFrame = sourceScreen.frame.union(targetScreen.frame).insetBy(dx: -48, dy: -48)
        } else {
            canvasFrame = sourceRect.union(targetRect).insetBy(dx: -48, dy: -48)
        }
        let hostScreen = targetScreen ?? sourceScreen ?? NSScreen.main
        let backingScale = hostScreen?.backingScaleFactor ?? 2.0

        let window = makeOverlayWindow(frame: canvasFrame)
        let (containerLayer, imageLayer) = attachLayers(
            to: window,
            canvasFrame: canvasFrame,
            sourceRect: sourceRect,
            image: image,
            backingScale: backingScale
        )

        let startCenter = CGPoint(
            x: sourceRect.midX - canvasFrame.minX,
            y: sourceRect.midY - canvasFrame.minY
        )
        let endCenter = CGPoint(
            x: targetRect.midX - canvasFrame.minX,
            y: targetRect.midY - canvasFrame.minY
        )

        let animator = ScreenshotFlyInAnimator(window: window, containerLayer: containerLayer, onCompletion: onCompletion)
        retainAndPresent(animator)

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

    /// Uses the production layers and motion in a controlled, unflipped host. All geometry is host-local.
    /// A supplied pointer selects the chasing path without reading or moving the system cursor.
    static func animateForBenchmark(
        image: NSImage,
        from sourceRect: NSRect,
        to targetRect: NSRect,
        in hostView: NSView,
        cursorLocation: (@MainActor () -> CGPoint)? = nil,
        reduceMotion: Bool,
        onCompletion: @escaping @MainActor () -> Void
    ) -> ScreenshotFlyInAnimator {
        let (containerLayer, imageLayer) = attachLayers(
            to: hostView, canvasFrame: hostView.bounds, sourceRect: sourceRect, image: image,
            backingScale: hostView.window?.backingScaleFactor ?? 2
        )
        let animator = ScreenshotFlyInAnimator(
            containerLayer: containerLayer, cursorLocation: cursorLocation ?? { .zero }, onCompletion: onCompletion
        )
        activeAnimators[ObjectIdentifier(animator)] = animator
        if reduceMotion {
            animator.runReducedMotionFade(containerLayer: containerLayer)
        } else if cursorLocation != nil {
            animator.runMouseChasingFlyIn(containerLayer: containerLayer, imageLayer: imageLayer, sourceRect: sourceRect)
        } else {
            animator.runArcFlyIn(
                containerLayer: containerLayer, imageLayer: imageLayer,
                startCenter: containerLayer.position,
                endCenter: CGPoint(x: targetRect.midX - hostView.bounds.minX, y: targetRect.midY - hostView.bounds.minY),
                startSize: sourceRect.size, endSize: targetRect.size
            )
        }
        return animator
    }

    var isCleanedUpForBenchmark: Bool {
        didFinish && chaseTimer == nil && containerLayer == nil && Self.activeAnimators[ObjectIdentifier(self)] == nil
    }

    func cancelForBenchmark() {
        finish()
    }

    private static func makeOverlayWindow(frame canvasFrame: NSRect) -> FlyInOverlayWindow {
        let window = FlyInOverlayWindow(
            contentRect: canvasFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        ScreenshotHUDChrome.configureWindow(
            window,
            level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 4),
            collectionBehavior: [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary],
            hasShadow: false,
            ignoresMouseEvents: true
        )
        window.hidesOnDeactivate = false
        window.setFrame(canvasFrame, display: false)
        return window
    }

    private static func retainAndPresent(_ animator: ScreenshotFlyInAnimator) {
        activeAnimators[ObjectIdentifier(animator)] = animator
        animator.window?.orderFrontRegardless()
    }

    private static func attachLayers(
        to window: FlyInOverlayWindow,
        canvasFrame: NSRect,
        sourceRect: NSRect,
        image: NSImage,
        backingScale: CGFloat
    ) -> (container: CALayer, image: CALayer) {
        let hostView = NSView(frame: NSRect(origin: .zero, size: canvasFrame.size))
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        hostView.layer?.contentsScale = backingScale
        window.contentView = hostView
        return attachLayers(to: hostView, canvasFrame: canvasFrame, sourceRect: sourceRect, image: image, backingScale: backingScale)
    }

    private static func attachLayers(
        to hostView: NSView,
        canvasFrame: NSRect,
        sourceRect: NSRect,
        image: NSImage,
        backingScale: CGFloat
    ) -> (container: CALayer, image: CALayer) {
        hostView.wantsLayer = true

        let startCenter = CGPoint(
            x: sourceRect.midX - canvasFrame.minX,
            y: sourceRect.midY - canvasFrame.minY
        )

        let containerLayer = CALayer()
        containerLayer.bounds = .zero
        containerLayer.position = startCenter
        containerLayer.shadowColor = NSColor.black.cgColor
        containerLayer.shadowOpacity = 0.36
        containerLayer.shadowOffset = CGSize(width: 0, height: -4)
        containerLayer.shadowRadius = 12
        containerLayer.contentsScale = backingScale

        let imageLayer = CALayer()
        imageLayer.position = .zero
        imageLayer.bounds = CGRect(origin: .zero, size: sourceRect.size)
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            imageLayer.contents = Self.thumbnailImage(cgImage)
        }
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.contentsScale = backingScale
        ScreenshotHUDChrome.styleLayer(
            imageLayer,
            cornerRadius: SaumRadius.insetRow,
            borderColor: .white.withAlphaComponent(0.28),
            borderWidth: SaumStroke.regular,
            masksToBounds: true
        )

        containerLayer.addSublayer(imageLayer)
        hostView.layer?.addSublayer(containerLayer)
        return (containerLayer, imageLayer)
    }

    private static func thumbnailImage(_ image: CGImage) -> CGImage {
        let maximumDimension = 320
        let longestSide = max(image.width, image.height)
        guard longestSide > maximumDimension else { return image }
        let scale = CGFloat(maximumDimension) / CGFloat(longestSide)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private func runMouseChasingFlyIn(
        containerLayer: CALayer,
        imageLayer: CALayer,
        sourceRect: NSRect
    ) {
        let startSize = sourceRect.size
        let aspect = max(0.35, min(2.8, startSize.width / max(startSize.height, 1)))
        let chaseMaxSide: CGFloat = 44
        let chaseSize = aspect >= 1
            ? CGSize(width: chaseMaxSide, height: max(18, chaseMaxSide / aspect))
            : CGSize(width: max(18, chaseMaxSide * aspect), height: chaseMaxSide)
        let vanishSize = CGSize(width: max(10, chaseSize.width * 0.32), height: max(10, chaseSize.height * 0.32))

        var position = CGPoint(x: sourceRect.midX, y: sourceRect.midY)
        var velocity = CGPoint(x: 0, y: 150)
        let startTime = CACurrentMediaTime()
        var lastStepTime = startTime
        var catchStartTime: CFTimeInterval?
        var catchStartSize = chaseSize

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, !self.didFinish else { return }
            let now = CACurrentMediaTime()
            let dt = min(max(now - lastStepTime, 1.0 / 240.0), 1.0 / 30.0)
            lastStepTime = now
            let elapsed = now - startTime
            let mouse = self.cursorLocation()

            if let window = self.window, !window.frame.contains(mouse),
               let nextScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
                window.setFrame(nextScreen.frame, display: false)
                window.contentView?.frame = NSRect(origin: .zero, size: nextScreen.frame.size)
            }

            let ramp = min(elapsed / 0.34, 1.0)
            let omega = 10.5 + 19.5 * ramp
            let accelX = omega * omega * (mouse.x - position.x) - 2.0 * omega * velocity.x
            let accelY = omega * omega * (mouse.y - position.y) - 2.0 * omega * velocity.y
            velocity.x += accelX * dt
            velocity.y += accelY * dt
            position.x += velocity.x * dt
            position.y += velocity.y * dt

            let distance = hypot(mouse.x - position.x, mouse.y - position.y)
            let shrinkT = min(elapsed / 0.30, 1.0)
            let easedShrink = 1.0 - pow(1.0 - shrinkT, 3.0)
            var currentSize = CGSize(
                width: startSize.width + (chaseSize.width - startSize.width) * easedShrink,
                height: startSize.height + (chaseSize.height - startSize.height) * easedShrink
            )
            var currentCorner = SaumRadius.insetRow
                + (SaumRadius.tile - SaumRadius.insetRow) * CGFloat(easedShrink)
            var currentOpacity: Float = 1.0
            var currentBorderAlpha: CGFloat = 0.28

            if catchStartTime == nil, (elapsed >= 0.24 && distance <= 24) || elapsed >= 0.40 {
                catchStartTime = now
                catchStartSize = currentSize
            }

            if let fadeStart = catchStartTime {
                let fadeT = min((now - fadeStart) / 0.08, 1.0)
                let easedFade = fadeT * fadeT
                position.x += (mouse.x - position.x) * min(1.0, 0.38 + 0.52 * fadeT)
                position.y += (mouse.y - position.y) * min(1.0, 0.38 + 0.52 * fadeT)
                currentSize = CGSize(
                    width: catchStartSize.width + (vanishSize.width - catchStartSize.width) * easedFade,
                    height: catchStartSize.height + (vanishSize.height - catchStartSize.height) * easedFade
                )
                currentCorner = SaumRadius.tile + 2 * CGFloat(easedFade)
                currentOpacity = Float(max(0.0, 1.0 - easedFade))
                currentBorderAlpha *= CGFloat(max(0.0, 1.0 - easedFade))
                if fadeT >= 1.0 {
                    self.finish()
                    return
                }
            }

            currentCorner = min(currentCorner, min(currentSize.width, currentSize.height) * 0.35)
            let localPos = CGPoint(
                x: position.x - (self.window?.frame.minX ?? 0),
                y: position.y - (self.window?.frame.minY ?? 0)
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            containerLayer.position = localPos
            containerLayer.opacity = currentOpacity
            imageLayer.bounds = CGRect(origin: .zero, size: currentSize)
            imageLayer.cornerRadius = currentCorner
            imageLayer.borderColor = NSColor.white.withAlphaComponent(currentBorderAlpha).cgColor
            // Hand over at contact, while the thumbnail still covers the cursor.
            // Keep tracking through the fade if the pointer starts moving again.
            if currentOpacity <= 0.75, hypot(mouse.x - position.x, mouse.y - position.y) <= 1 {
                self.notifyCompletion()
            }
            CATransaction.commit()
        }
        chaseTimer = timer
        timer.resume()
    }

    private func runReducedMotionFade(containerLayer: CALayer) {
        notifyCompletion()
        let duration: CFTimeInterval = 0.15

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.opacity = 0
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

        containerLayer.add(opacityAnim, forKey: "flyInReducedOpacity")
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
        let duration: CFTimeInterval = 0.30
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
        containerLayer.opacity = 1
        imageLayer.bounds = CGRect(origin: .zero, size: endSize)
        imageLayer.cornerRadius = SaumRadius.tile
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                self?.beginHandoff()
            }
        }

        let positionAnim = CAKeyframeAnimation(keyPath: "position")
        positionAnim.path = arcPath
        positionAnim.calculationMode = .paced
        positionAnim.duration = duration
        positionAnim.timingFunction = timing

        let boundsAnim = CABasicAnimation(keyPath: "bounds.size")
        boundsAnim.fromValue = NSValue(size: startSize)
        boundsAnim.toValue = NSValue(size: endSize)
        boundsAnim.duration = duration
        boundsAnim.timingFunction = timing

        let cornerAnim = CABasicAnimation(keyPath: "cornerRadius")
        cornerAnim.fromValue = SaumRadius.insetRow
        cornerAnim.toValue = SaumRadius.tile
        cornerAnim.duration = duration
        cornerAnim.timingFunction = timing

        containerLayer.add(positionAnim, forKey: "flyInPosition")
        imageLayer.add(boundsAnim, forKey: "flyInBoundsSize")
        imageLayer.add(cornerAnim, forKey: "flyInCornerRadius")
        CATransaction.commit()
    }

    private func beginHandoff() {
        guard !didFinish, !didNotifyCompletion, let containerLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Install the destination while the arrived thumbnail still covers it.
        notifyCompletion()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                self?.finish()
            }
        }

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(1)
        fade.toValue = Float(0)
        fade.duration = 0.055
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        containerLayer.opacity = 0
        containerLayer.add(fade, forKey: "flyInHandoffOpacity")
        CATransaction.commit()
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        chaseTimer?.cancel()
        chaseTimer = nil
        containerLayer?.removeAllAnimations()
        containerLayer?.sublayers?.forEach { $0.removeAllAnimations() }
        containerLayer?.removeFromSuperlayer()
        containerLayer = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        Self.activeAnimators.removeValue(forKey: ObjectIdentifier(self))
        notifyCompletion()
    }

    private func notifyCompletion() {
        guard !didNotifyCompletion else { return }
        didNotifyCompletion = true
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
