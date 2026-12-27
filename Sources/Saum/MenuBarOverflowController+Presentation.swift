import AppKit
import Foundation
import SwiftUI
import SaumCore

/// Architecture: Owns the shelf panel and presentation transaction, separate from discovery and activation.
/// Performance: Reuses the panel and animates its layer without rebuilding window ownership.
/// Troubleshooting: Inspect visibility, screen selection, and reversal state when presentation stalls.
extension MenuBarOverflowController {
    // MARK: - Panel Layout & Presentation

    func presentOrUpdatePanel(reversingDismissal: Bool, takingKeyboardFocus: Bool) {
        let panel = ensurePanel()
        let firstShow = !panel.isVisible
        panel.prepareForPresentation(takingKeyboardFocus: takingKeyboardFocus)
        updatePanelContent()
        guard panel.contentViewController != nil else {
            removePanel(panel)
            return
        }
        panel.ignoresMouseEvents = false
        if firstShow || reversingDismissal, let layer = panel.contentView?.layer {
            animatePanel(panel, layer: layer, showing: true, firstShow: firstShow)
        }
        panel.orderFrontRegardless()
        if takingKeyboardFocus { panel.makeKey() }
        installDismissalMonitors()
    }

    /// Transform the same live surface in both directions. Keep the NSPanel frame still
    /// so that native menu anchors, pointer tracking and the status item never jump.
    func animatePanel(_ panel: NSPanel, layer: CALayer, showing: Bool, firstShow: Bool = false,
                      completion: (@MainActor () -> Void)? = nil) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scaleX: CGFloat = reduced ? 1 : 0.96
        let scaleY: CGFloat = reduced ? 1 : 0.94
        let anchorX = min(layer.bounds.width, max(0, (shelfAnchorX ?? panel.frame.midX) - panel.frame.minX))
        let pivotX = layer.bounds.width * layer.anchorPoint.x
        // A layer's own geometryFlipped describes its children. Its transform is
        // applied in its parent's coordinate system (window-base coordinates at the root).
        let up: CGFloat = layer.superlayer?.isGeometryFlipped == true ? -1 : 1
        let topOffset = (up < 0 ? -layer.anchorPoint.y : 1 - layer.anchorPoint.y) * layer.bounds.height
        var folded = CATransform3DMakeScale(scaleX, scaleY, 1)
        folded.m41 = (1 - scaleX) * (anchorX - pivotX)
        folded.m42 = (1 - scaleY) * topOffset + (reduced ? 0 : up * (SaumSpace.md + SaumSpace.xxs))

        let animationKey = "shelfVisibility"
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let previous = layer.animation(forKey: animationKey) as? CAAnimationGroup
        let elapsed = previous.map { max(0, now - $0.beginTime) } ?? 0
        let active = previous.flatMap { elapsed < $0.duration ? $0.animations : nil }
        let previousSpring = active?.first as? CASpringAnimation
        let current = layer.presentation()
        // A replacement before the first rendered frame resumes from the previous start values.
        let unrenderedTransform = (previousSpring?.fromValue as? NSValue)?.caTransform3DValue
        let unrenderedOpacity = (active?.last as? CABasicAnimation)?.fromValue as? Float
        let startTransform = firstShow ? folded : (current?.transform ?? unrenderedTransform ?? layer.transform)
        let startOpacity = firstShow ? 0 : (current?.opacity ?? unrenderedOpacity ?? layer.opacity)
        let endTransform = showing ? CATransform3DIdentity : folded
        let endOpacity: Float = showing ? 1 : 0
        let scaleVelocity = !firstShow && !reduced && current != nil
            ? shelfScaleVelocity(previousSpring, elapsed: elapsed) : 0
        let transition = shelfVisibilityTransition(
            showing: showing, reduced: reduced, startOpacity: startOpacity, endOpacity: endOpacity,
            startTransform: startTransform, endTransform: endTransform, scaleVelocity: scaleVelocity
        )
        transition.beginTime = now

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let completion {
            CATransaction.setCompletionBlock { Task { @MainActor in completion() } }
        }
        layer.transform = endTransform
        layer.opacity = endOpacity
        layer.add(transition, forKey: animationKey)
        CATransaction.commit()
    }

    private func shelfVisibilityTransition(
        showing: Bool, reduced: Bool, startOpacity: Float, endOpacity: Float,
        startTransform: CATransform3D, endTransform: CATransform3D, scaleVelocity: CGFloat
    ) -> CAAnimationGroup {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = startOpacity
        fade.toValue = endOpacity
        // Use the shared 150 ms ease-out for the Core Animation Reduce Motion fade.
        fade.duration = SaumMotion.hoverDuration(entering: reduced || showing)
        fade.timingFunction = reduced || showing ? SaumMotion.hoverCurve : CAMediaTimingFunction(controlPoints: 0.36, 0.0, 0.78, 1.0)

        let transition = CAAnimationGroup()
        transition.timingFunction = CAMediaTimingFunction(name: .linear)
        if reduced {
            transition.duration = fade.duration
            transition.animations = [fade]
            return transition
        }

        // Use the panel entrance budget. The shared fade can finish while the geometry settles.
        transition.duration = showing ? min(2 * fade.duration, 0.25) : fade.duration
        let response = Spring(settlingDuration: transition.duration, dampingRatio: 1)
        let move = CASpringAnimation(keyPath: "transform")
        move.mass = response.mass
        move.stiffness = response.stiffness
        move.damping = response.damping
        move.duration = transition.duration
        move.timingFunction = transition.timingFunction
        let scaleDelta = endTransform.m22 - startTransform.m22
        if abs(scaleDelta) > CGFloat.ulpOfOne {
            // A critical spring crosses the destination only if it starts toward it faster than its natural frequency.
            move.initialVelocity = min(scaleVelocity / scaleDelta, sqrt(move.stiffness / move.mass))
        }

        move.fromValue = NSValue(caTransform3D: startTransform)
        move.toValue = NSValue(caTransform3D: endTransform)
        transition.animations = [move, fade]
        return transition
    }

    private func shelfScaleVelocity(_ animation: CASpringAnimation?, elapsed: CFTimeInterval) -> CGFloat {
        guard let animation,
              let from = (animation.fromValue as? NSValue)?.caTransform3DValue,
              let to = (animation.toValue as? NSValue)?.caTransform3DValue else { return 0 }
        let response = Spring(mass: animation.mass, stiffness: animation.stiffness, damping: animation.damping)
        let velocity = response.velocity(target: 1.0, initialVelocity: animation.initialVelocity, time: elapsed)
        return (to.m22 - from.m22) * velocity
    }
}

extension MenuBarOverflowController {
    func ensurePanel() -> OverflowKeyboardPanel {
        if let existing = panel {
            return existing
        }
        let p = OverflowKeyboardPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.onCancel = { [weak self] in
            guard let self else { return }
            self.close()
            if self.isSettingsPreview { self.onOpenOverflowSettings?() }
        }
        p.onActivity = { [weak self] in self?.resetIdleCountdown() }
        p.barTitle = state.t("settings.section.shelf")
        p.setAccessibilityRole(.window)
        p.setAccessibilityIdentifier("SaumOverflowBar")
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        // Sit above the status bar (25) and Notch Island (28), while staying cleanly below native `NSMenu` (.popUpMenu = 101)
        // so in-place dropdown menus always render crisp in front of the floating Liquid Glass capsule.
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 4)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isMovable = false
        self.panel = p
        return p
    }

    func updatePanelContent() {
        guard let p = panel, dismissalID == nil, let screen = activeMenuBarScreen() else { return }
        let visible = screen.visibleFrame
        let safeTop = min(visible.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        let widthLimit = min(760, visible.width - 20)
        // Allow a wrapped permission hint and a forwarding banner to coexist at their fitting height.
        let heightLimit = safeTop - visible.minY - 4
        guard widthLimit > 0, heightLimit > 0 else { return }
        p.barTitle = state.t("settings.section.shelf")
        panelNeedsContentUpdate = inlineMenu != nil
        guard !panelNeedsContentUpdate else { return }
        let rootView = OverflowShelfPanelView(
            state: state,
            items: capturedItems,
            isLoading: isLoading,
            hasScreenRecording: state.hasScreenRecordingPermission,
            hasAccessibility: state.hasAccessibilityPermission,
            forwardingFeedback: forwardingFeedback,
            isSettingsPreview: isSettingsPreview,
            onClickItem: { [weak self] item, isRightClick, view, localX in
                self?.handleShelfClick(item, isRightClick: isRightClick, view: view, localX: localX)
            },
            onClose: { [weak self] in self?.close() },
            onCloseButtonFrameChange: { [weak self] frame in self?.closeButtonFrame = frame },
            onYieldNativeBar: { [weak self] in
                guard let self else { return }
                let screen = self.activeMenuBarScreen()
                let expected = screen.map { screen in
                    MenuBarOverflowPlanner.offscreenOverflowItemsToReveal(
                        self.scanOverflowSnapshots(
                            on: screen, windows: Self.scanRawStatusWindows()
                        )
                    )
                } ?? []
                let displayBounds = screen.map { self.cocoaToQuartz($0.frame) } ?? .zero
                self.close()
                self.onRequestYieldSpace?(true, true)
                if self.state.prefs.menuBarLayoutStyle == .cleanMinimal {
                    self.verifyNativeItemsAfterYield(expected: expected, displayBounds: displayBounds)
                }
            },
            onRefresh: { [weak self] in
                guard let self, self.isShown else { return }
                self.forwardingFeedback = nil
                self.refreshPermissionAndScreenInfo(reloadVisibleShelf: false)
                self.isLoading = self.capturedItems.isEmpty
                self.updatePanelContent()
                self.reloadItems(force: true)
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.close()
                self.onOpenOverflowSettings?()
            },
            onRequestScreenRecording: { [weak self] in self?.requestScreenRecordingPermission() },
            onRequestAccessibility: { [weak self] in self?.requestAccessibilityPermission() },
            maximumPanelWidth: widthLimit,
            interaction: p.interaction
        )

        let hosting: NSHostingController<OverflowShelfPanelView>
        if let existing = p.contentViewController as? NSHostingController<OverflowShelfPanelView> {
            existing.rootView = rootView
            hosting = existing
        } else {
            hosting = NSHostingController(rootView: rootView)
            hosting.view.wantsLayer = true
            p.contentViewController = hosting
            hosting.view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: p, userInfo: nil))
        }
        let fitting = hosting.view.fittingSize
        let size = NSSize(width: min(max(ceil(fitting.width), 200), widthLimit),
                          height: min(max(ceil(fitting.height), 36), heightLimit))
        let mouse = NSEvent.mouseLocation

        // Anchor horizontally under the cursor when invoked along the menu bar (matching Bartender 6 feel),
        // falling back cleanly to the Saum status item center when triggered from Settings/benchmarks.
        let anchorMidX: CGFloat
        if let shelfAnchorX {
            anchorMidX = shelfAnchorX
        } else if screen.frame.contains(mouse) && mouse.y >= visible.maxY - 12 {
            anchorMidX = mouse.x
        } else if let anchorFrame = statusItem?.button?.window?.frame, screen.frame.intersects(anchorFrame) {
            anchorMidX = anchorFrame.midX
        } else {
            anchorMidX = visible.maxX - size.width * 0.5 - 12
        }

        shelfAnchorX = anchorMidX
        let desiredX = anchorMidX - size.width * 0.5
        let clampedX = min(max(desiredX, visible.minX + 10), visible.maxX - size.width - 10)
        let topY = safeTop - size.height - 4
        // Commit the final top-anchored frame in one WindowServer update. An
        // intermediate content resize would move the bottom-attached panel first.
        let frame = NSRect(origin: NSPoint(x: clampedX, y: topY), size: size)
        if p.frame != frame {
            p.setFrame(frame, display: true, animate: false)
            resetIdleCountdown()
        }
        p.recalculateKeyViewLoop()
    }

}
