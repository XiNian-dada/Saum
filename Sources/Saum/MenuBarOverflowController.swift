import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Captured overflow menu bar item ready to render inside the Bartender-style floating bar.
struct CapturedOverflowItem: Identifiable {
    var id: UInt32 { snapshot.windowID }
    let snapshot: StatusBarWindowSnapshot
    let image: NSImage?
    let fallbackAppIcon: NSImage?
    let fallbackSymbolName: String?
    let resolvedAppName: String?
    let resolvedPID: pid_t?
    let axMenuBarItem: AXUIElement?

    var displayTitle: String {
        if let name = resolvedAppName, !name.isEmpty { return name }
        return snapshot.displayName
    }
}

/// Bridges native `NSMenuItem` clicks directly to the target third-party app's live `AXMenuItem`
/// so standard status bar menus pop up in-place directly beneath our floating bar without collapsing the top bar.
@MainActor
final class OverflowAXMenuActionProxy: NSObject, NSMenuDelegate {
    var mapping: [ObjectIdentifier: AXUIElement] = [:]
    private(set) var selectedElement: AXUIElement?
    private(set) var requestedNativeMenu = false
    var submenuLoaders: [ObjectIdentifier: (NSMenu) -> Bool] = [:]
    let nativeMenuTitle: String

    init(nativeMenuTitle: String) {
        self.nativeMenuTitle = nativeMenuTitle
    }

    func populateOnOpen(_ menu: NSMenu, using load: @escaping (NSMenu) -> Bool) {
        submenuLoaders[ObjectIdentifier(menu)] = load
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let load = submenuLoaders.removeValue(forKey: ObjectIdentifier(menu)) else { return }
        if load(menu) { return }
        menu.removeAllItems()
        addOriginalMenuItem(to: menu)
    }

    func addOriginalMenuItem(to menu: NSMenu) {
        let open = menu.addItem(withTitle: nativeMenuTitle, action: #selector(openNativeMenu), keyEquivalent: "")
        open.target = self
    }

    @objc private func openNativeMenu() {
        requestedNativeMenu = true
    }

    func register(_ menuItem: NSMenuItem, axElement: AXUIElement) {
        mapping[ObjectIdentifier(menuItem)] = axElement
    }

    @objc func select(_ sender: NSMenuItem) {
        selectedElement = mapping[ObjectIdentifier(sender)]
    }
}

/// Manages macOS status bar overflow discovery, ScreenCaptureKit icon snapshots, the floating Liquid Glass
/// Bartender-style overflow bar (`NSPanel`), and Accessibility click forwarding.
@MainActor
final class MenuBarOverflowController {
    static let shelfSurfaceInset: CGFloat = 4

    enum ForwardingReveal {
        case barrier
        case full
    }

    let state: AppState
    weak var statusItem: NSStatusItem?
    weak var barrierStatusItem: NSStatusItem?

    /// `(active, useFixedTimerAutoRestore)`
    var onRequestYieldSpace: ((Bool, Bool) -> Void)?
    /// Temporarily unfolds ONLY the `10_000pt` hide barrier without collapsing Saum into `>>`.
    var onRequestBarrierOnlyUnfold: ((Bool) -> Void)?
    var onOpenOverflowSettings: (() -> Void)?
    var shelfScreenID: CGDirectDisplayID?
    var shelfAnchorX: CGFloat?
    var closeButtonFrame: CGRect = .zero
    var isSettingsPreview = false

    var requiresVisibleIcon: Set<UInt32> = []
    var panel: NSPanel?
    var dismissalLocalMonitor: Any?
    var dismissalGlobalMonitor: Any?
    var idleTask: Task<Void, Never>?
    var idleReclaimTask: Task<Void, Never>?
    var yieldVisibilityTask: Task<Void, Never>?
    var nativeInterfaceIsOpen: (() -> Bool)?
    var nativeInterfaceWatchTask: Task<Void, Never>?
    var forwardingTask: Task<Void, Never>? {
        didSet { resetIdleCountdown() }
    }
    var postClickRestoreTask: Task<Void, Never>?
    var forwardingReveal: ForwardingReveal?
    var forwardingFeedback: String?
    var activeLoadTask: Task<Void, Never>?
    var dismissalID: UUID?
    var lastScan: ContinuousClock.Instant?
    var lastScanScale: CGFloat?
    var lastScanAppearance: NSAppearance.Name?
    var lastRawSnapshots: [StatusBarWindowSnapshot] = []
    var isLoading = false
    var inlineMenu: NSMenu? { didSet { resetIdleCountdown() } }
    var panelNeedsContentUpdate = false
    var capturedItems: [CapturedOverflowItem] = []

    var isShown: Bool {
        dismissalID == nil && panel?.isVisible == true
    }

    init(state: AppState) {
        self.state = state
        AXElementHelpers.ensureSystemWideTimeout()
    }

    func attach(statusItem: NSStatusItem?, barrierStatusItem: NSStatusItem?) {
        self.statusItem = statusItem
        self.barrierStatusItem = barrierStatusItem
    }

    // MARK: - Permissions

    static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    func refreshPermissionAndScreenInfo() {
        let screenRec = Self.hasScreenRecordingPermission
        let ax = Self.hasAccessibilityPermission
        if state.hasScreenRecordingPermission != screenRec {
            state.hasScreenRecordingPermission = screenRec
        }
        if state.hasAccessibilityPermission != ax {
            state.hasAccessibilityPermission = ax
        }

        if let screen = activeMenuBarScreen() {
            let rightWidth = screen.auxiliaryTopRightArea.map { Double($0.width) }
            if state.detectedRightSafeZonePt != rightWidth {
                state.detectedRightSafeZonePt = rightWidth
            }
        }
    }

    func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
        SystemActions.openScreenRecordingSettings()
        refreshPermissionAndScreenInfo()
    }

    func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue as Any] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            SystemActions.openAccessibilitySettings()
        }
        refreshPermissionAndScreenInfo()
    }

    func autoFitRightZoneWidth() {
        guard let screen = activeMenuBarScreen() else { return }
        let displayQuartz = cocoaToQuartz(screen.frame)
        let auxMinX = screen.auxiliaryTopRightArea.map { $0.minX }
        let recommended = MenuBarOverflowPlanner.recommendedRightZoneWidth(
            screenMaxX: displayQuartz.maxX,
            auxiliaryTopRightMinX: auxMinX,
            extraNotchClearance: 120
        )
        state.prefs.menuBarOverflowRightZonePt = recommended
    }

    // MARK: - Show / Hide Floating Overflow Bar

    func toggle(takingKeyboardFocus: Bool = false) {
        if isShown {
            close()
        } else {
            show(takingKeyboardFocus: takingKeyboardFocus)
        }
    }

    var panelContentViewForBench: NSView? {
        panel?.contentView
    }

    var shelfScanFinishedForBench: Bool { activeLoadTask == nil }
    // A benchmark can supply pointer coordinates without moving the real cursor or window.
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }

    func verifyUnavailableTargetForBench() async -> Bool {
        guard isShown else { return false }
        let item = CapturedOverflowItem(
            snapshot: StatusBarWindowSnapshot(
                windowID: .max, ownerPID: getpid(), ownerName: "Saum", bounds: .zero, isOnscreen: false
            ),
            image: nil, fallbackAppIcon: nil, fallbackSymbolName: nil,
            resolvedAppName: nil, resolvedPID: nil, axMenuBarItem: nil
        )
        let wasYielding = state.isYieldingMenuBarSpace
        activateItem(item, isRightClick: false, destination: nil)
        await forwardingTask?.value
        return isShown && state.isYieldingMenuBarSpace == wasYielding
            && forwardingFeedback == state.f("overflow.feedback.native_click_unavailable", item.displayTitle)
    }

    func show(takingKeyboardFocus: Bool = false, asSettingsPreview: Bool = false) {
        AXElementHelpers.ensureSystemWideTimeout()
        idleReclaimTask?.cancel()
        idleReclaimTask = nil
        statusItem?.button?.highlight(true)
        let wasClosing = dismissalID != nil
        dismissalID = nil
        cancelForwarding()
        nativeInterfaceIsOpen = nil
        inlineMenu?.cancelTracking()
        if panel == nil {
            shelfScreenID = activeMenuBarScreen()?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            shelfAnchorX = nil
            closeButtonFrame = .zero
        }
        isSettingsPreview = asSettingsPreview
        forwardingFeedback = nil
        refreshPermissionAndScreenInfo()
        if !state.hasScreenRecordingPermission && capturedItems.contains(where: { $0.image != nil })
            || !state.hasAccessibilityPermission && capturedItems.contains(where: { $0.axMenuBarItem != nil }) {
            capturedItems = []
            lastRawSnapshots = []
            lastScan = nil
        }
        isLoading = capturedItems.isEmpty
        presentOrUpdatePanel(reversingDismissal: wasClosing)
        if takingKeyboardFocus { panel?.makeKey() }
        reloadItems()
        resetIdleCountdown()
    }

    /// No polling while the pointer is on the shelf. Recheck the real screen position at
    /// expiry as a panel resize, menu tracking or Space switch can swallow an enter event.
    func resetIdleCountdown() {
        idleTask?.cancel()
        idleTask = nil
        guard isShown, let panel, !panel.frame.contains(pointerLocation()),
              inlineMenu == nil, forwardingTask == nil else { return }
        let delay = state.prefs.menuBarOverflowIdleSeconds
        guard delay.isFinite, delay > 0 else { return }
        idleTask = Task { [weak self, weak panel] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let panel, self.panel === panel, self.isShown,
                  !panel.frame.contains(self.pointerLocation()), self.inlineMenu == nil, self.forwardingTask == nil else { return }
            // A third-party menu tracks input in its owner's process. Look up just that
            // interface once per grace period and restart the delay after it disappears.
            if let isOpen = self.nativeInterfaceIsOpen {
                if !isOpen() { self.nativeInterfaceIsOpen = nil }
                self.resetIdleCountdown()
                return
            }
            self.close()
        }
    }

    func rememberNativeWindow(_ id: CGWindowID, pid: pid_t) {
        if Self.normalAppWindowIDs(for: pid).contains(id) {
            nativeInterfaceWatchTask?.cancel()
            nativeInterfaceWatchTask = nil
            nativeInterfaceIsOpen = nil
            if !isSettingsPreview, forwardingReveal == nil {
                close()
            }
            return
        }
        let isOpen: () -> Bool = {
            guard let window = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first else { return false }
            return window[kCGWindowOwnerPID as String] as? Int32 == pid && window[kCGWindowIsOnscreen as String] as? Bool == true
        }
        nativeInterfaceIsOpen = isOpen
        startNativeInterfaceCompletionWatch(ownerPID: pid, isOpen: isOpen)
    }

    func startNativeInterfaceCompletionWatch(ownerPID: pid_t, isOpen: @escaping () -> Bool) {
        guard isShown && !isSettingsPreview else { return }
        nativeInterfaceWatchTask?.cancel()
        let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        nativeInterfaceWatchTask = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled { self?.nativeInterfaceWatchTask = nil }
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            let baselineNormalWindows = await Task.detached(priority: .utility) {
                Self.normalAppWindowIDs(for: ownerPID)
            }.value
            guard !Task.isCancelled else { return }
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.isShown else { return }
                let currentWindows = await Task.detached(priority: .utility) {
                    Self.normalAppWindowIDs(for: ownerPID)
                }.value
                guard !Task.isCancelled, self.isShown else { return }
                let openedNormal = !currentWindows.subtracting(baselineNormalWindows).isEmpty
                let closed = !isOpen()
                if openedNormal || closed {
                    if closed { self.nativeInterfaceIsOpen = nil }
                    let clicked = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) != initialMouseDownCount
                    let pointerInside = self.panel?.frame.contains(self.pointerLocation()) ?? false
                    if MenuBarOverflowPlanner.shouldDismissShelfAfterNativeInterface(
                        interfaceClosed: closed,
                        openedNormalAppWindow: openedNormal,
                        mouseDownCountChanged: clicked,
                        pointerInsideShelf: pointerInside
                    ) {
                        self.close()
                    } else {
                        self.resetIdleCountdown()
                    }
                    return
                }
            }
        }
    }

    nonisolated static func normalAppWindowIDs(for pid: pid_t) -> Set<UInt32> {
        guard pid > 0,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else {
            return []
        }
        var ids: Set<UInt32> = []
        for window in windows {
            guard let ownerPID = window[kCGWindowOwnerPID as String] as? Int32, ownerPID == pid,
                  let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                  let wid = window[kCGWindowNumber as String] as? UInt32,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width >= 120, bounds.height >= 80 else {
                continue
            }
            ids.insert(wid)
        }
        return ids
    }

    func close(animated: Bool = true) {
        removeDismissalMonitors()
        guard let panel, !animated || dismissalID == nil else { return }
        let id = UUID()
        dismissalID = id
        cancelForwarding()
        nativeInterfaceWatchTask?.cancel()
        nativeInterfaceWatchTask = nil
        inlineMenu?.cancelTracking()
        idleTask?.cancel()
        idleTask = nil
        nativeInterfaceIsOpen = nil
        activeLoadTask?.cancel()
        activeLoadTask = nil

        guard animated, panel.isVisible, let layer = panel.contentView?.layer else {
            removePanel(panel)
            return
        }
        panel.ignoresMouseEvents = true
        animatePanel(panel, layer: layer, showing: false) { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, self.dismissalID == id else { return }
            self.removePanel(panel)
        }
    }

    /// Fades out and removes the overflow shelf without cancelling an active top-bar reveal or
    /// native-interface close watcher (used when handing off to a top-bar-anchored native menu).
    func dismissShelfForNativeReveal() {
        guard !isSettingsPreview else { return }
        removeDismissalMonitors()
        guard let panel, dismissalID == nil else { return }
        let id = UUID()
        dismissalID = id
        inlineMenu?.cancelTracking()
        idleTask?.cancel()
        idleTask = nil
        activeLoadTask?.cancel()
        activeLoadTask = nil
        guard panel.isVisible, let layer = panel.contentView?.layer else {
            removePanel(panel)
            return
        }
        panel.ignoresMouseEvents = true
        animatePanel(panel, layer: layer, showing: false) { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, self.dismissalID == id else { return }
            self.removePanel(panel)
        }
    }

    func removePanel(_ panel: NSPanel) {
        removeDismissalMonitors()
        panel.orderOut(nil)
        statusItem?.button?.highlight(false)
        panel.contentViewController = nil
        self.panel = nil
        shelfScreenID = nil
        dismissalID = nil
        scheduleIdleResourceReclaim()
    }

    func scheduleIdleResourceReclaim() {
        idleReclaimTask?.cancel()
        idleReclaimTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.releaseIdleResources()
        }
    }

    func releaseIdleResources() {
        idleReclaimTask?.cancel()
        idleReclaimTask = nil
        guard panel == nil, forwardingReveal == nil else { return }
        yieldVisibilityTask?.cancel()
        yieldVisibilityTask = nil
        nativeInterfaceWatchTask?.cancel()
        nativeInterfaceWatchTask = nil
        requiresVisibleIcon.removeAll()
        capturedItems.removeAll(keepingCapacity: false)
        lastRawSnapshots.removeAll(keepingCapacity: false)
        lastScan = nil
    }

    func tearDown() {
        close(animated: false)
        releaseIdleResources()
    }

    /// Confirms that items displaced by Clean Minimal's wide barrier really return after a yield.
    /// Control Center reorders status items asynchronously; if its first layout pass leaves them off-screen,
    /// remove the residual 20pt divider width and give it another bounded chance to settle.
    func verifyNativeItemsAfterYield(
        expected: [StatusBarWindowSnapshot],
        displayBounds: CGRect
    ) {
        yieldVisibilityTask?.cancel()
        guard !expected.isEmpty else { return }
        yieldVisibilityTask = Task { [weak self, weak barrierStatusItem] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, self.state.isYieldingMenuBarSpace else { return }

            let live = Self.scanRawStatusWindows()
            let missing = MenuBarOverflowPlanner.unrevealedStatusItemIDs(
                expected: expected, current: live, displayBounds: displayBounds
            )
            guard !missing.isEmpty, self.state.prefs.menuBarLayoutStyle == .cleanMinimal,
                  let barrierStatusItem else { return }

            // `20pt` still reserves space in the tightly packed clean layout. A zero-length divider
            // during the temporary yield forces a full Control Center reflow; SaumApp restores its
            // configured barrier length when the yield state returns to false.
            barrierStatusItem.length = 0
            barrierStatusItem.button?.image = nil
            barrierStatusItem.button?.toolTip = nil
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, self.state.isYieldingMenuBarSpace else { return }
                let current = Self.scanRawStatusWindows()
                if MenuBarOverflowPlanner.unrevealedStatusItemIDs(
                    expected: expected, current: current, displayBounds: displayBounds
                ).isEmpty { return }
            }
        }
    }

    // MARK: - Panel Layout & Presentation

    func presentOrUpdatePanel(reversingDismissal: Bool) {
        let panel = ensurePanel()
        let firstShow = !panel.isVisible
        updatePanelContent()
        panel.ignoresMouseEvents = false
        if firstShow || reversingDismissal, let layer = panel.contentView?.layer {
            animatePanel(panel, layer: layer, showing: true, firstShow: firstShow)
        }
        panel.orderFrontRegardless()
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
        folded.m42 = (1 - scaleY) * topOffset + (reduced ? 0 : up * 10)

        let current = layer.presentation() ?? layer
        let startTransform = firstShow ? folded : current.transform
        let startOpacity = firstShow ? Float(0) : current.opacity
        let endTransform = showing ? CATransform3DIdentity : folded
        let endOpacity: Float = showing ? 1 : 0

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = startOpacity
        fade.toValue = endOpacity

        let transition = CAAnimationGroup()
        if reduced {
            fade.duration = 0.15
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            transition.animations = [fade]
            transition.duration = 0.15
        } else if showing {
            fade.duration = 0.14
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = NSValue(caTransform3D: startTransform)
            spring.toValue = NSValue(caTransform3D: endTransform)
            spring.mass = 1.0
            spring.stiffness = 380.0
            spring.damping = 26.0
            spring.initialVelocity = 0.0
            spring.duration = spring.settlingDuration

            transition.animations = [spring, fade]
            transition.duration = max(spring.settlingDuration, fade.duration)
        } else {
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: startTransform)
            move.toValue = NSValue(caTransform3D: endTransform)
            transition.animations = [move, fade]
            transition.duration = 0.18
            transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.36, 0.0, 0.78, 1.0)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let completion {
            CATransaction.setCompletionBlock { Task { @MainActor in completion() } }
        }
        layer.transform = endTransform
        layer.opacity = endOpacity
        layer.add(transition, forKey: "shelfVisibility")
        CATransaction.commit()
    }

    func ensurePanel() -> NSPanel {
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
        p.isMovable = false
        self.panel = p
        return p
    }

    func updatePanelContent() {
        guard let p = panel else { return }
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
                guard let self else { return }
                self.activateItem(item, isRightClick: isRightClick, destination: self.panelAnchor(for: view, localX: localX))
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
                self.cancelForwarding()
                self.close()
                self.onRequestYieldSpace?(true, true)
                if self.state.prefs.menuBarLayoutStyle == .cleanMinimal {
                    self.verifyNativeItemsAfterYield(expected: expected, displayBounds: displayBounds)
                }
            },
            onRefresh: { [weak self] in
                guard let self else { return }
                self.forwardingFeedback = nil
                self.reloadItems(force: true)
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.close()
                self.onOpenOverflowSettings?()
            },
            onRequestScreenRecording: { [weak self] in self?.requestScreenRecordingPermission() },
            onRequestAccessibility: { [weak self] in self?.requestAccessibilityPermission() }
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
        p.recalculateKeyViewLoop()
        let fitting = hosting.view.fittingSize
        guard let screen = activeMenuBarScreen() else { return }
        let visible = screen.visibleFrame
        let size = NSSize(width: min(max(ceil(fitting.width), 200), min(760, visible.width - 20)),
                          height: min(max(ceil(fitting.height), 36), 170))
        let mouse = NSEvent.mouseLocation

        // Anchor horizontally under the cursor when invoked along the menu bar (matching Bartender 6 feel),
        // falling back cleanly to the Saum status item center when triggered from Settings/benchmarks.
        let anchorMidX: CGFloat
        if let shelfAnchorX {
            anchorMidX = shelfAnchorX
        } else if screen.frame.contains(mouse) && mouse.y >= visible.maxY - 12 {
            anchorMidX = mouse.x
        } else if let anchorFrame = statusItem?.button?.window?.frame {
            anchorMidX = anchorFrame.midX
        } else {
            anchorMidX = visible.maxX - size.width * 0.5 - 12
        }

        shelfAnchorX = anchorMidX
        let desiredX = anchorMidX - size.width * 0.5
        let clampedX = min(max(desiredX, visible.minX + 10), visible.maxX - size.width - 10)
        let topY = visible.maxY - size.height - 4
        // Commit the final top-anchored frame in one WindowServer update. An
        // intermediate content resize would move the bottom-attached panel first.
        let frame = NSRect(origin: NSPoint(x: clampedX, y: topY), size: size)
        if p.frame != frame {
            p.setFrame(frame, display: true, animate: false)
            resetIdleCountdown()
        }
    }

    // MARK: - Coordinate Helpers

    func activeMenuBarScreen() -> NSScreen? {
        if let shelfScreenID, let screen = NSScreen.screens.first(where: {
            $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == shelfScreenID
        }) { return screen }
        if let screen = statusItem?.button?.window?.screen {
            return screen
        }
        let mouse = NSEvent.mouseLocation
        if let underMouse = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return underMouse
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    func cocoaToQuartz(_ rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func hasOpenPopupMenuWindow(ownerPIDs: Set<pid_t>) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let popUpLayer = Int(NSWindow.Level.popUpMenu.rawValue)
        let mainMenuLayer = Int(NSWindow.Level.mainMenu.rawValue)
        let statusLayer = Int(NSWindow.Level.statusBar.rawValue)
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  ownerPIDs.contains(pid),
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer == popUpLayer || layer == mainMenuLayer || layer == statusLayer,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict),
                  frame.height > 28,
                  frame.width > 60 else { continue }
            return true
        }
        return false
    }
}
