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

    /// A proxy may gain its resolved owner between the first and final scan.
    func matches(_ previous: CapturedOverflowItem) -> Bool {
        id == previous.id && snapshot.ownerPID == previous.snapshot.ownerPID
            && (resolvedPID == nil || previous.resolvedPID == nil || resolvedPID == previous.resolvedPID)
    }
}

/// Manages macOS status bar overflow discovery, `ScreenCaptureKit` icon snapshots, the floating Liquid Glass
/// Bartender-style overflow shelf (`NSPanel`), and Accessibility / CGEvent click forwarding.
///
/// Module Map:
/// - `MenuBarOverflowController.swift`: State, permissions, panel lifecycle and native interface watches.
/// - `+Scanning.swift`: Window discovery, icon capture and AX owner matching.
/// - `+Presentation.swift` and `+Dismissal.swift`: Placement, hosting, transitions and dismissal monitors.
/// - `+Activation.swift` & `MenuBarOverflowMenus.swift`: Mirrored AX menu construction, native menu-bar reveal
///   (`ForwardingReveal.barrier` vs `.full`), and post-click restoration once native popovers/menus close.
/// - `MenuBarOverflowAXMirror.swift`: Bounded-deadline Accessibility hierarchy traversal (`AXElementHelpers`).
///
/// Troubleshooting:
/// - Third-party icon click fails or hangs: check `MenuBarOverflowMenus.swift` (`activateItem`) and AX timeout
///   stamps (80ms–250ms). Unresponsive target apps fall back to a brief barrier unfold and synthetic click.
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
    /// Temporarily unfolds only the adaptive 1280–5120pt hide barrier while keeping the shelf interaction separate.
    var onRequestBarrierOnlyUnfold: ((Bool) -> Void)?
    var onOpenOverflowSettings: (() -> Void)?
    var shelfScreenID: CGDirectDisplayID?
    var shelfAnchorX: CGFloat?
    var closeButtonFrame: CGRect = .zero
    var isSettingsPreview = false

    var requiresVisibleIcon: Set<UInt32> = []
    var panel: OverflowKeyboardPanel?
    var dismissalLocalMonitor: Any?
    var dismissalGlobalMonitor: Any?
    var idleTask: Task<Void, Never>?
    var idleReclaimTask: Task<Void, Never>?
    var yieldVisibilityTask: Task<Void, Never>?
    var nativeInterfaceIsOpen: (() -> Bool)?
    var nativeInterfaceWatchTask: Task<Void, Never>? {
        didSet { if oldValue != nil, nativeInterfaceWatchTask == nil { finishActivationIfIdle() } }
    }
    var nativeInterfaceWatchGeneration: UInt64 = 0
    var activationGeneration: UInt64 = 0
    var isResolvingMenu = false
    var queuedMenuClick: (@MainActor () -> Void)?
    var forwardingTask: Task<Void, Never>? {
        didSet {
            isResolvingMenu = false
            resetIdleCountdown()
            if oldValue != nil, forwardingTask == nil { finishActivationIfIdle() }
        }
    }
    var postClickRestoreTask: Task<Void, Never>? {
        didSet { if oldValue != nil, postClickRestoreTask == nil { finishActivationIfIdle() } }
    }
    var forwardingReveal: ForwardingReveal?
    var forwardingFeedback: String?
    var activeLoadTask: Task<Void, Never>?
    var dismissalID: UUID?
    var lastScan: ContinuousClock.Instant?
    var lastScanScale: CGFloat?
    var lastScanAppearance: NSAppearance.Name?
    var lastRawSnapshots: [StatusBarWindowSnapshot] = []
    var isLoading = false
    var inlineMenu: NSMenu? {
        didSet {
            queuedMenuClick = nil
            resetIdleCountdown()
            if oldValue != nil, inlineMenu == nil { finishActivationIfIdle() }
        }
    }
    var panelNeedsContentUpdate = false
    var capturedItems: [CapturedOverflowItem] = [] {
        didSet { reconcileShelfInteraction(previous: oldValue) }
    }

    var isShown: Bool {
        dismissalID == nil && panel?.isVisible == true
    }

    private var activationInProgress: Bool {
        forwardingTask != nil || inlineMenu != nil || postClickRestoreTask != nil || nativeInterfaceWatchTask != nil
    }

    private func reconcileShelfInteraction(previous: [CapturedOverflowItem]) {
        guard let panel else { return }
        func removed(_ id: UInt32?) -> Bool {
            guard let id, let old = previous.first(where: { $0.id == id }) else { return false }
            return !capturedItems.contains { $0.matches(old) }
        }
        let focusedTile = panel.firstResponder as? OverflowClickCatcherNSView
        let lostFocus = removed(focusedTile?.itemID)
        let lostActivation = removed(panel.interaction.activeItemID)
        if removed(panel.pressedTile?.itemID) { panel.pressedTile?.cancelPress() }
        if lostFocus || lostActivation {
            panel.clearKeyboardFocus()
            if lostFocus { panel.makeFirstResponder(nil) }
        }
        if lostActivation {
            panel.interaction.activeItemID = nil
            inlineMenu?.cancelTracking()
            // A completed native handoff still owns its reveal and restoration watch.
            if isResolvingMenu { cancelForwarding() }
        }
    }

    private func finishActivationIfIdle() {
        guard !activationInProgress, let panel, let itemID = panel.interaction.activeItemID else { return }
        let generation = activationGeneration
        // AX discovery releases its task just before handing off to NSMenu, which may in
        // turn start a native reveal or a menu action. Let that synchronous handoff finish.
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, self.activationGeneration == generation,
                  panel.interaction.activeItemID == itemID,
                  !self.activationInProgress else { return }
            panel.interaction.activeItemID = nil
        }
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

    func refreshPermissionAndScreenInfo(reloadVisibleShelf: Bool = true) {
        let screenRec = Self.hasScreenRecordingPermission
        let ax = Self.hasAccessibilityPermission
        let permissionsChanged = state.hasScreenRecordingPermission != screenRec || state.hasAccessibilityPermission != ax
        if state.hasScreenRecordingPermission != screenRec {
            state.hasScreenRecordingPermission = screenRec
        }
        if state.hasAccessibilityPermission != ax {
            state.hasAccessibilityPermission = ax
        }
        if permissionsChanged || capturedItems.contains(where: { (!screenRec && $0.image != nil) || (!ax && $0.axMenuBarItem != nil) }) {
            activeLoadTask?.cancel()
            activeLoadTask = nil
            clearShelfSnapshots()
            if reloadVisibleShelf, isShown {
                isLoading = true
                updatePanelContent()
                reloadItems(force: true)
            }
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
        yieldVisibilityTask?.cancel()
        yieldVisibilityTask = nil
        cancelForwarding()
        idleReclaimTask?.cancel()
        idleReclaimTask = nil
        statusItem?.button?.highlight(true)
        let wasClosing = dismissalID != nil
        dismissalID = nil
        inlineMenu?.cancelTracking()
        inlineMenu = nil
        if panel == nil {
            let mouse = NSEvent.mouseLocation
            let clickedScreen = takingKeyboardFocus || asSettingsPreview ? nil : NSScreen.screens.first { screen in
                screen.frame.contains(mouse) && mouse.y >= screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
            }
            let screen = clickedScreen ?? activeMenuBarScreen()
            shelfScreenID = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            shelfAnchorX = nil
            closeButtonFrame = .zero
        }
        isSettingsPreview = asSettingsPreview
        forwardingFeedback = nil
        refreshPermissionAndScreenInfo(reloadVisibleShelf: false)
        isLoading = capturedItems.isEmpty
        presentOrUpdatePanel(reversingDismissal: wasClosing, takingKeyboardFocus: takingKeyboardFocus)
        guard panel != nil else { return }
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
            cancelNativeInterfaceWatch()
            nativeInterfaceIsOpen = nil
            if !isSettingsPreview, forwardingReveal == nil {
                close()
            }
            return
        }
        let isOpen: () -> Bool = { Self.isWindowOnScreen(id, ownerPID: pid) }
        nativeInterfaceIsOpen = isOpen
        startNativeInterfaceCompletionWatch(ownerPID: pid, isOpen: isOpen)
    }

    func startNativeInterfaceCompletionWatch(ownerPID: pid_t, isOpen: @escaping () -> Bool) {
        guard isShown && !isSettingsPreview else { return }
        let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        // A handoff can install a reveal-restoring watch while this baseline is in flight.
        cancelNativeInterfaceWatch()
        let generation = nativeInterfaceWatchGeneration
        nativeInterfaceWatchTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let baselineNormalWindows = await Task.detached(priority: .utility) {
                Self.normalAppWindowIDs(for: ownerPID)
            }.value
            guard let self, !Task.isCancelled, self.nativeInterfaceWatchGeneration == generation else { return }
            self.nativeInterfaceWatchTask = nil
            guard self.isShown, !self.isSettingsPreview else { return }
            var openedNormal = false
            self.watchNativeInterface(
                deadline: ContinuousClock.now.advanced(by: .seconds(60)),
                interval: { _ in .milliseconds(250) },
                isOpen: { [weak self] in
                    guard let self, self.isShown else { return false }
                    let currentWindows = await Task.detached(priority: .utility) {
                        Self.normalAppWindowIDs(for: ownerPID)
                    }.value
                    guard !Task.isCancelled, self.isShown else { return false }
                    openedNormal = !currentWindows.isSubset(of: baselineNormalWindows)
                    return !openedNormal && isOpen()
                },
                didClose: { [weak self] in
                    guard let self, self.isShown else { return }
                    self.finishNativeInterfaceWatch(
                        openedNormalWindow: openedNormal,
                        initialMouseDownCount: initialMouseDownCount
                    )
                },
                didExpire: { [weak self] in
                    guard let self, self.isShown else { return }
                    // Stop polling, but keep protecting a long-lived popup until the next dismissal or idle check.
                    self.nativeInterfaceIsOpen = isOpen
                    self.resetIdleCountdown()
                }
            )
        }
    }

    func cancelNativeInterfaceWatch() {
        nativeInterfaceWatchGeneration &+= 1
        nativeInterfaceWatchTask?.cancel()
        nativeInterfaceWatchTask = nil
    }

    func watchNativeInterface(
        deadline: ContinuousClock.Instant,
        interval: @escaping (ContinuousClock.Instant) -> Duration,
        isOpen: @escaping @MainActor () async -> Bool,
        didClose: @escaping @MainActor () -> Void,
        didExpire: @escaping @MainActor () -> Void
    ) {
        cancelNativeInterfaceWatch()
        let generation = nativeInterfaceWatchGeneration
        nativeInterfaceWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, ContinuousClock.now < deadline {
                try? await Task.sleep(for: interval(ContinuousClock.now))
                guard !Task.isCancelled, let self, self.nativeInterfaceWatchGeneration == generation else { return }
                let stillOpen = await isOpen()
                guard !Task.isCancelled, self.nativeInterfaceWatchGeneration == generation else { return }
                if !stillOpen {
                    self.nativeInterfaceWatchTask = nil
                    self.nativeInterfaceIsOpen = nil
                    didClose()
                    return
                }
            }
            guard !Task.isCancelled, let self, self.nativeInterfaceWatchGeneration == generation else { return }
            self.nativeInterfaceWatchTask = nil
            self.nativeInterfaceIsOpen = nil
            didExpire()
        }
    }

    func finishNativeInterfaceWatch(openedNormalWindow: Bool, initialMouseDownCount: UInt32) {
        let clicked = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) != initialMouseDownCount
        let pointerInside = panel?.frame.contains(pointerLocation()) ?? false
        if MenuBarOverflowPlanner.shouldDismissShelfAfterNativeInterface(
            interfaceClosed: true,
            openedNormalAppWindow: openedNormalWindow,
            mouseDownCountChanged: clicked,
            pointerInsideShelf: pointerInside
        ) {
            close()
        } else {
            resetIdleCountdown()
        }
    }

    /// Uses optionOnScreenOnly so opening a regular visible app window is distinguishable from a popup.
    /// Status-item discovery uses optionAll because hidden extras also need to remain available in the shelf.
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
        // A native handoff may already have removed the shelf while the menu bar is still revealed.
        cancelForwarding()
        dismissPanel(animated: animated)
    }

    /// Fades out and removes the overflow shelf without cancelling an active top-bar reveal or
    /// native-interface close watcher (used when handing off to a top-bar-anchored native menu).
    func dismissShelfForNativeReveal() {
        guard !isSettingsPreview else { return }
        dismissPanel(animated: true)
    }

    private func dismissPanel(animated: Bool) {
        removeDismissalMonitors()
        idleTask?.cancel()
        idleTask = nil
        activeLoadTask?.cancel()
        activeLoadTask = nil
        guard let panel, !animated || dismissalID == nil else { return }
        let id = UUID()
        dismissalID = id
        panel.resetInteraction()
        inlineMenu?.cancelTracking()
        inlineMenu = nil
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

    func removePanel(_ panel: NSPanel) {
        removeDismissalMonitors()
        panel.orderOut(nil)
        statusItem?.button?.highlight(state.isPopoverOpen)
        panel.contentViewController = nil
        self.panel = nil
        shelfScreenID = nil
        shelfAnchorX = nil
        closeButtonFrame = .zero
        panelNeedsContentUpdate = false
        forwardingFeedback = nil
        dismissalID = nil
        // Keep the live content through an interrupted exit, then drop all captured surfaces and AX items.
        clearShelfSnapshots()
        scheduleIdleResourceReclaim()
    }

    func clearShelfSnapshots() {
        capturedItems.removeAll(keepingCapacity: false)
        lastRawSnapshots.removeAll(keepingCapacity: false)
        lastScan = nil
        lastScanScale = nil
        lastScanAppearance = nil
        isLoading = false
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
        cancelNativeInterfaceWatch()
        nativeInterfaceIsOpen = nil
        requiresVisibleIcon.removeAll()
        clearShelfSnapshots()
    }

    func tearDown() {
        close(animated: false)
        releaseIdleResources()
    }

    /// Confirms that items displaced by Clean Minimal's wide barrier really return after a yield.
    /// Control Center reorders status items asynchronously. If its first layout pass leaves them off-screen,
    /// remove the residual 20pt divider width and give it another bounded chance to settle.
    func verifyNativeItemsAfterYield(
        expected: [StatusBarWindowSnapshot],
        displayBounds: CGRect
    ) {
        yieldVisibilityTask?.cancel()
        yieldVisibilityTask = nil
        guard !expected.isEmpty else { return }
        yieldVisibilityTask = Task { [weak self, weak barrierStatusItem] in
            defer { if !Task.isCancelled { self?.yieldVisibilityTask = nil } }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, self.state.isYieldingMenuBarSpace else { return }

            let live = Self.scanRawStatusWindows()
            let missing = MenuBarOverflowPlanner.unrevealedStatusItemIDs(
                expected: expected, current: live, displayBounds: displayBounds
            )
            guard !missing.isEmpty, self.state.prefs.menuBarLayoutStyle == .cleanMinimal,
                  let barrierStatusItem else { return }

            // `20pt` still reserves space in the tightly packed clean layout. A zero-length divider
            // during the temporary yield forces a full Control Center reflow. SaumApp restores its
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
