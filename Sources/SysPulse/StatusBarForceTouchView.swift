import AppKit

/// Transparent overlay placed over `NSStatusBarButton` to distinguish:
/// - Stage-1 click (normal light press -> opens/closes SysPulse popover),
/// - Stage-2 Force Touch deep press (or right-click -> yields menu bar space or opens Bartender-style overflow shelf),
/// while passing `⌘`-drag straight through so native macOS menu bar icon reordering works untouched.
@MainActor
final class StatusBarForceTouchOverlayView: NSView {
    weak var hostButton: NSStatusBarButton?
    var isSecondaryActionEnabled: Bool = true
    var onPrimaryClick: (() -> Void)?
    var onForceOrSecondaryClick: (() -> Void)?

    private var isTrackingPrimary = false
    private var didTriggerDeepPress = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Preserve native Command-drag menu bar reordering.
        if NSEvent.modifierFlags.contains(.command) {
            return nil
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            super.mouseDown(with: event)
            return
        }
        if event.modifierFlags.contains(.control) && isSecondaryActionEnabled {
            onForceOrSecondaryClick?()
            return
        }
        guard isSecondaryActionEnabled else {
            onPrimaryClick?()
            return
        }

        isTrackingPrimary = true
        didTriggerDeepPress = false
        hostButton?.highlight(true)
    }

    override func pressureChange(with event: NSEvent) {
        super.pressureChange(with: event)
        guard isSecondaryActionEnabled, isTrackingPrimary, !didTriggerDeepPress else { return }
        if event.stage >= 2 {
            didTriggerDeepPress = true
            isTrackingPrimary = false
            hostButton?.highlight(false)
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            onForceOrSecondaryClick?()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasTracking = isTrackingPrimary
        let triggeredDeep = didTriggerDeepPress
        isTrackingPrimary = false
        didTriggerDeepPress = false
        hostButton?.highlight(false)

        guard wasTracking, !triggeredDeep else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        if bounds.insetBy(dx: -10, dy: -10).contains(localPoint) {
            onPrimaryClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        isTrackingPrimary = false
        didTriggerDeepPress = false
        hostButton?.highlight(false)

        if isSecondaryActionEnabled {
            onForceOrSecondaryClick?()
        } else {
            onPrimaryClick?()
        }
    }
}
