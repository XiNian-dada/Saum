import AppKit

/// Transparent overlay placed over `NSStatusBarButton` to distinguish:
/// - Stage-1 click (normal light press -> opens/closes Saum popover),
/// - Stage-2 Force Touch deep press (or right-click -> yields menu bar space or opens Bartender-style overflow shelf),
/// while passing `⌘`-drag straight through so native macOS menu bar icon reordering works untouched.
@MainActor
final class StatusBarForceTouchOverlayView: NSView {
    weak var hostButton: NSStatusBarButton? {
        didSet {
            hostButton?.pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        }
    }
    var isSecondaryActionEnabled: Bool = true
    var onPrimaryClick: ((Int) -> Void)?
    var onForceOrSecondaryClick: (() -> Void)?

    private var trackedPress: Int?
    private var activePressMonitor: Any?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            tearDownActivePressMonitor()
            trackedPress = nil
            hostButton?.highlight(false)
        }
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
        if event.modifierFlags.contains(.option) {
            AppDelegate.sharedDelegate.showStatusQuickMenu()
            return
        }
        if event.modifierFlags.contains(.command) {
            super.mouseDown(with: event)
            return
        }
        if event.modifierFlags.contains(.control) {
            performSecondaryClick()
            return
        }
        guard isSecondaryActionEnabled else {
            onPrimaryClick?(event.eventNumber)
            return
        }

        trackedPress = event.eventNumber
        hostButton?.highlight(true)
        installActivePressMonitor()
    }

    override func pressureChange(with event: NSEvent) {
        super.pressureChange(with: event)
        handlePressureStage(event.stage)
    }

    override func mouseUp(with event: NSEvent) {
        finishPrimaryTracking(upLocationInWindow: event.locationInWindow, eventWindow: event.window)
    }

    override func rightMouseDown(with event: NSEvent) {
        tearDownActivePressMonitor()
        trackedPress = nil

        performSecondaryClick()
    }

    private func performSecondaryClick() {
        if AppDelegate.sharedDelegate.appState?.prefs.menuBarShelfMode == .off {
            AppDelegate.sharedDelegate.showStatusQuickMenu()
        } else {
            onForceOrSecondaryClick?()
        }
    }

    private func handlePressureStage(_ stage: Int) {
        guard isSecondaryActionEnabled, trackedPress != nil else { return }
        if stage >= 2 {
            trackedPress = nil
            tearDownActivePressMonitor()
            hostButton?.highlight(false)
            performNotchHaptic(.levelChange, enabled: true)
            onForceOrSecondaryClick?()
        }
    }

    private func finishPrimaryTracking(upLocationInWindow: NSPoint, eventWindow: NSWindow?) {
        guard let press = trackedPress else { return }
        tearDownActivePressMonitor()
        trackedPress = nil
        hostButton?.highlight(AppDelegate.sharedDelegate.isStatusPanelShown)

        guard let window else { return }
        let location = eventWindow === window ? upLocationInWindow : window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPoint = convert(location, from: nil)
        if bounds.insetBy(dx: -12, dy: -12).contains(localPoint) {
            onPrimaryClick?(press)
        }
    }

    private func installActivePressMonitor() {
        tearDownActivePressMonitor()
        // Local event monitor guarantees Force Touch Stage-2 events are delivered reliably even when
        // the accessory app isn't active or another floating panel (like Notch Island) exists.
        activePressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.pressure, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .pressure {
                self.handlePressureStage(event.stage)
            } else if event.type == .leftMouseUp && self.trackedPress != nil {
                self.finishPrimaryTracking(upLocationInWindow: event.locationInWindow, eventWindow: event.window)
            }
            return event
        }
    }

    private func tearDownActivePressMonitor() {
        if let monitor = activePressMonitor {
            NSEvent.removeMonitor(monitor)
            activePressMonitor = nil
        }
    }
}
