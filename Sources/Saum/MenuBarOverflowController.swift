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
        if let name = resolvedAppName, !name.isEmpty {
            return name
        }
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
    var idleTask: Task<Void, Never>?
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
            let rightWidth: Double?
            if let auxRight = screen.auxiliaryTopRightArea {
                rightWidth = Double(auxRight.width)
            } else {
                rightWidth = nil
            }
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
                windowID: .max, ownerPID: getpid(), ownerName: "Saum",
                bounds: .zero, isOnscreen: false
            ),
            image: nil,
            fallbackAppIcon: nil,
            fallbackSymbolName: nil,
            resolvedAppName: nil,
            resolvedPID: nil,
            axMenuBarItem: nil
        )
        let wasYielding = state.isYieldingMenuBarSpace
        activateItem(item, isRightClick: false, destination: nil)
        await forwardingTask?.value
        return isShown && state.isYieldingMenuBarSpace == wasYielding
            && forwardingFeedback == state.f("overflow.feedback.native_click_unavailable", item.displayTitle)
    }

    func show(takingKeyboardFocus: Bool = false, asSettingsPreview: Bool = false) {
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
        let baselineNormalWindows = Self.normalAppWindowIDs(for: ownerPID)
        nativeInterfaceWatchTask = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled { self?.nativeInterfaceWatchTask = nil }
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self, self.isShown else { return }
                let openedNormal = !Self.normalAppWindowIDs(for: ownerPID).subtracting(baselineNormalWindows).isEmpty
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

    func removePanel(_ panel: NSPanel) {
        panel.orderOut(nil)
        panel.contentViewController = nil
        self.panel = nil
        shelfScreenID = nil
        dismissalID = nil
    }

    func releaseIdleResources() {
        guard panel == nil else { return }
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

    // MARK: - Scanning & Offscreen SkyLight Composite Snapshot Pipeline

    func reloadItems(force: Bool = false) {
        activeLoadTask?.cancel()
        activeLoadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.activeLoadTask = nil } }
            guard let screen = self.activeMenuBarScreen() else {
                self.capturedItems = []
                self.lastRawSnapshots = []
                self.lastScan = nil
                self.isLoading = false
                self.updatePanelContent()
                return
            }
            let scale = screen.backingScaleFactor
            let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
            let windows = await Self.statusWindowsForShelf()
            guard !Task.isCancelled else { return }
            let snapshots = self.scanOverflowSnapshots(on: screen, windows: windows)
            self.requiresVisibleIcon.formIntersection(snapshots.map(\.windowID))
            let sameRendering = scale == self.lastScanScale && appearance == self.lastScanAppearance
            if !force, sameRendering, let lastScan = self.lastScan,
               lastScan.duration(to: .now) < .seconds(3), snapshots == self.lastRawSnapshots {
                self.isLoading = false
                if self.capturedItems.isEmpty { self.updatePanelContent() }
                return
            }
            let previous = self.capturedItems
            self.lastScan = nil
            let owners = snapshots.map { snapshot in
                Self.applicationIdentified(by: [snapshot] + self.menuBarCopies(of: snapshot, in: windows))
            }
            let canCapture = self.state.hasScreenRecordingPermission
            let canResolve = self.state.hasAccessibilityPermission
            async let extras = Self.discoverExtras(enabled: canResolve && !snapshots.isEmpty)
            let images = canCapture ? await Self.captureCGImages(for: snapshots, scale: scale) : [:]
            guard !Task.isCancelled else { return }

            struct CandidateEntry {
                let snapshot: StatusBarWindowSnapshot
                let owner: NSRunningApplication?
                let isControlCenterHost: Bool
                let item: CapturedOverflowItem
            }

            var candidateEntries: [CandidateEntry] = []
            candidateEntries.reserveCapacity(snapshots.count)
            var provisionalItems: [CapturedOverflowItem] = []
            provisionalItems.reserveCapacity(snapshots.count)

            for (snapshot, owner) in zip(snapshots, owners) {
                if let ownerBundle = owner?.bundleIdentifier,
                   MenuBarOverflowPlanner.isBuiltInSystemStatusItem(snapshot, resolvedBundleID: ownerBundle) {
                    continue
                }
                let hostBundle = NSRunningApplication(processIdentifier: snapshot.ownerPID)?.bundleIdentifier?.lowercased()
                let isControlCenterHost = hostBundle == "com.apple.controlcenter"
                let cached = previous.first {
                    $0.id == snapshot.windowID && $0.snapshot.ownerPID == snapshot.ownerPID
                        && $0.snapshot.windowTitle == snapshot.windowTitle && $0.snapshot.bounds.size == snapshot.bounds.size
                        && (owner == nil || owner?.processIdentifier == $0.resolvedPID)
                }
                let image = images[snapshot.windowID].map { NSImage(cgImage: $0, size: snapshot.bounds.size) }
                    ?? (sameRendering && canCapture ? cached?.image : nil)
                let fallback = image == nil ? Self.resolveFallbackBadge(for: snapshot) : (nil, nil)
                let ownerIsSystemHost = owner?.bundleIdentifier?.lowercased() == "com.apple.controlcenter"
                    || owner?.bundleIdentifier?.lowercased() == "com.apple.systemuiserver"
                let ownerIcon = ownerIsSystemHost ? nil : owner?.icon
                let item = CapturedOverflowItem(
                    snapshot: snapshot,
                    image: image,
                    fallbackAppIcon: image == nil ? (ownerIcon ?? cached?.fallbackAppIcon ?? fallback.0) : nil,
                    fallbackSymbolName: fallback.1,
                    resolvedAppName: cached?.resolvedAppName ?? (ownerIsSystemHost ? nil : owner?.localizedName),
                    resolvedPID: owner?.processIdentifier ?? cached?.resolvedPID,
                    axMenuBarItem: canResolve ? cached?.axMenuBarItem : nil
                )
                candidateEntries.append(CandidateEntry(
                    snapshot: snapshot,
                    owner: owner,
                    isControlCenterHost: isControlCenterHost,
                    item: item
                ))

                let hasExternalOwner = (owner != nil && owner?.processIdentifier != snapshot.ownerPID)
                    || (cached?.resolvedPID != nil && cached?.resolvedPID != snapshot.ownerPID)
                let hideProvisionally = MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
                    snapshot,
                    isControlCenterHost: isControlCenterHost,
                    hasCapturedImage: image != nil,
                    canCaptureImages: canCapture,
                    hasResolvedExternalOwner: hasExternalOwner,
                    canResolveOwners: canResolve
                )
                if !hideProvisionally {
                    provisionalItems.append(item)
                }
            }

            self.capturedItems = provisionalItems
            self.isLoading = false
            self.updatePanelContent()

            let resolved = await extras
            guard !Task.isCancelled else { return }

            var finalItems: [CapturedOverflowItem] = []
            finalItems.reserveCapacity(candidateEntries.count)
            var matchedAny = false

            for entry in candidateEntries {
                let copies = self.menuBarCopies(of: entry.snapshot, in: windows)
                let extra = Self.matchExtraItem(for: entry.snapshot, copies: copies, in: resolved, owner: entry.owner)
                let finalItem: CapturedOverflowItem
                let hasExternalOwner: Bool
                if let extra {
                    let extraApp = NSRunningApplication(processIdentifier: extra.pid)
                    let extraBundle = extraApp?.bundleIdentifier?.lowercased()
                    if MenuBarOverflowPlanner.isBuiltInSystemStatusItem(entry.snapshot, resolvedBundleID: extraBundle) {
                        continue
                    }
                    let extraIsSystemHost = extraBundle == "com.apple.controlcenter"
                        || extraBundle == "com.apple.systemuiserver"
                    hasExternalOwner = extra.pid != entry.snapshot.ownerPID
                    matchedAny = true
                    finalItem = CapturedOverflowItem(
                        snapshot: entry.item.snapshot,
                        image: entry.item.image,
                        fallbackAppIcon: entry.item.image == nil
                            ? ((!extraIsSystemHost ? extraApp?.icon : nil) ?? entry.item.fallbackAppIcon)
                            : nil,
                        fallbackSymbolName: entry.item.fallbackSymbolName,
                        resolvedAppName: extraIsSystemHost ? entry.item.resolvedAppName : extra.appName,
                        resolvedPID: extraIsSystemHost ? entry.item.resolvedPID : extra.pid,
                        axMenuBarItem: extra.axItem
                    )
                } else {
                    hasExternalOwner = entry.owner != nil && entry.owner?.processIdentifier != entry.snapshot.ownerPID
                    finalItem = entry.item
                }

                if MenuBarOverflowPlanner.isOrphanedControlCenterProxy(
                    entry.snapshot,
                    isControlCenterHost: entry.isControlCenterHost,
                    hasCapturedImage: finalItem.image != nil,
                    canCaptureImages: canCapture,
                    hasResolvedExternalOwner: hasExternalOwner,
                    canResolveOwners: canResolve
                ) {
                    continue
                }
                finalItems.append(finalItem)
            }

            let itemsChanged = matchedAny || finalItems.map(\.id) != self.capturedItems.map(\.id)
            self.capturedItems = finalItems
            self.lastRawSnapshots = snapshots
            self.lastScan = .now
            self.lastScanScale = scale
            self.lastScanAppearance = appearance
            if itemsChanged { self.updatePanelContent() }
        }
    }

    nonisolated static func statusWindowsForShelf() async -> [StatusBarWindowSnapshot] {
        scanRawStatusWindows()
    }

    nonisolated static func visibleStatusFrames(excludingWindowIDs: Set<CGWindowID> = []) -> [CGRect] {
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var frames: [CGRect] = []
        frames.reserveCapacity(16)
        for dict in rawList {
            guard let layer = dict[kCGWindowLayer as String] as? Int,
                  layer == MenuBarOverflowPlanner.statusWindowLayer,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            if !excludingWindowIDs.isEmpty,
               let wid = dict[kCGWindowNumber as String] as? UInt32,
               excludingWindowIDs.contains(wid) {
                continue
            }
            let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }
            let windowTitle = (dict[kCGWindowName as String] as? String) ?? ""
            if MenuBarOverflowPlanner.isHideBarrierWindowTitle(windowTitle) { continue }
            frames.append(bounds)
        }
        return frames
    }

    nonisolated static func scanRawStatusWindows(windowID: CGWindowID? = nil, options: CGWindowListOption = .optionAll) -> [StatusBarWindowSnapshot] {
        let options: CGWindowListOption = windowID == nil ? options : .optionIncludingWindow
        guard let rawList = CGWindowListCopyWindowInfo(options, windowID ?? kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var results: [StatusBarWindowSnapshot] = []
        results.reserveCapacity(32)
        for dict in rawList {
            guard let layer = dict[kCGWindowLayer as String] as? Int,
                  layer == MenuBarOverflowPlanner.statusWindowLayer,
                  let wid = dict[kCGWindowNumber as String] as? UInt32,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let ownerPID = (dict[kCGWindowOwnerPID as String] as? Int32) ?? 0
            let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
            let windowTitle = (dict[kCGWindowName as String] as? String) ?? ""
            let isOnscreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false

            results.append(
                StatusBarWindowSnapshot(
                    windowID: wid,
                    ownerPID: ownerPID,
                    ownerName: ownerName,
                    windowTitle: windowTitle,
                    bounds: bounds,
                    isOnscreen: isOnscreen,
                    layer: layer
                )
            )
        }
        return results
    }

    func scanOverflowSnapshots(on screen: NSScreen, windows: [StatusBarWindowSnapshot]) -> [StatusBarWindowSnapshot] {
        let displayQuartz = cocoaToQuartz(screen.frame)
        var excluded: [CGRect] = []
        if let mainFrame = statusItem?.button?.window?.frame {
            excluded.append(cocoaToQuartz(mainFrame))
        }
        if let barrierFrame = barrierStatusItem?.button?.window?.frame {
            excluded.append(cocoaToQuartz(barrierFrame))
        }
        return MenuBarOverflowPlanner.selectOverflowWindows(
            from: windows,
            displayBounds: displayQuartz,
            rightSafeZoneWidth: state.prefs.menuBarOverflowRightZonePt,
            ownPID: getpid(),
            excludedRects: excluded
        )
    }

    enum SkyLightWindowCapture {
        private typealias SLWindowListCreateImageFromArrayFn = @convention(c) (
            CGRect,
            CFArray,
            UInt32
        ) -> Unmanaged<CGImage>?

        private nonisolated static let windowListCreateImageFromArray: SLWindowListCreateImageFromArrayFn? = {
            let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
            guard let handle = dlopen(path, RTLD_LAZY),
                  let symbol = dlsym(handle, "SLWindowListCreateImageFromArray") else {
                return nil
            }
            return unsafeBitCast(symbol, to: SLWindowListCreateImageFromArrayFn.self)
        }()

        nonisolated static var isAvailable: Bool {
            windowListCreateImageFromArray != nil
        }

        nonisolated static func captureWindows(
            _ windowIDs: [UInt32],
            bounds: CGRect,
            scale: CGFloat
        ) -> CGImage? {
            guard !windowIDs.isEmpty,
                  let fn = windowListCreateImageFromArray,
                  MenuBarOverflowPlanner.isValidOffscreenCaptureBounds(bounds, scale: scale) else {
                return nil
            }
            var rawPointers: [UnsafeRawPointer?] = windowIDs.map { UnsafeRawPointer(bitPattern: UInt($0)) }
            let windowArray: CFArray? = rawPointers.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return nil }
                return CFArrayCreate(nil, base, buffer.count, nil)
            }
            guard let windowArray else { return nil }
            let option = CGWindowImageOption.boundsIgnoreFraming.rawValue
            // Pass CGRect.null to SLWindowListCreateImageFromArray so SkyLight captures the offscreen backing store
            // directly at full Retina resolution instead of intersecting against onscreen display bounds.
            return fn(.null, windowArray, option)?.takeRetainedValue()
        }
    }

    nonisolated static func captureCGImages(
        for snapshots: [StatusBarWindowSnapshot],
        scale: CGFloat
    ) async -> [UInt32: CGImage] {
        guard !snapshots.isEmpty else { return [:] }
        var captured: [UInt32: CGImage] = [:]
        captured.reserveCapacity(snapshots.count)

        if SkyLightWindowCapture.isAvailable {
            // Tier 1: One single SkyLight offscreen composite capture (Thaw / Ice approach), avoiding any barrier unfold.
            let unionBounds = snapshots.reduce(CGRect.null) { $0.union($1.bounds) }
            if !unionBounds.isNull,
               let composite = SkyLightWindowCapture.captureWindows(
                   snapshots.map(\.windowID),
                   bounds: unionBounds,
                   scale: scale
               ),
               unionBounds.width > 0,
               unionBounds.height > 0 {
                let scaleX = CGFloat(composite.width) / unionBounds.width
                let scaleY = CGFloat(composite.height) / unionBounds.height
                let scaleConsistent = abs(scaleX - scaleY) <= 0.15
                    && (abs(scaleX - scale) <= 0.25 || abs(scaleX - 1.0) <= 0.15)

                if scaleConsistent {
                    for snap in snapshots {
                        if Task.isCancelled { break }
                        let rawX = Int(((snap.bounds.minX - unionBounds.minX) * scaleX).rounded(.down))
                        let rawY = Int(((snap.bounds.minY - unionBounds.minY) * scaleY).rounded(.down))
                        let rawW = Int((snap.bounds.width * scaleX).rounded())
                        let rawH = Int((snap.bounds.height * scaleY).rounded())
                        let cropX = max(0, min(composite.width, rawX))
                        let cropY = max(0, min(composite.height, rawY))
                        let cropW = min(max(0, rawW), composite.width - cropX)
                        let cropH = min(max(0, rawH), composite.height - cropY)

                        guard cropW > 0, cropH > 0,
                              let cropped = composite.cropping(
                                  to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
                              ),
                              Self.hasVisiblePixels(cropped) else {
                            continue
                        }
                        captured[snap.windowID] = cropped
                    }
                }
            }

            // Tier 2: Per-window offscreen SkyLight capture for any item missed by the composite pass.
            for snap in snapshots where captured[snap.windowID] == nil {
                if Task.isCancelled { break }
                if let cg = SkyLightWindowCapture.captureWindows([snap.windowID], bounds: snap.bounds, scale: scale),
                   Self.hasVisiblePixels(cg) {
                    captured[snap.windowID] = cg
                }
            }

            return captured
        }

        // Tier 3: Fallback to ScreenCaptureKit only when SkyLight symbol is unavailable (onscreen items only).
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            var scByID: [UInt32: SCWindow] = [:]
            scByID.reserveCapacity(content.windows.count)
            for win in content.windows {
                scByID[win.windowID] = win
            }

            for snap in snapshots where snap.isOnscreen {
                if Task.isCancelled { break }
                guard let scWin = scByID[snap.windowID] else { continue }
                let logicalSize = snap.bounds.size
                let pxW = max(1, Int((logicalSize.width * scale).rounded()))
                let pxH = max(1, Int((logicalSize.height * scale).rounded()))

                let filter = SCContentFilter(desktopIndependentWindow: scWin)
                let cfg = SCStreamConfiguration()
                cfg.width = pxW
                cfg.height = pxH
                cfg.scalesToFit = true
                cfg.showsCursor = false
                cfg.backgroundColor = .clear

                if let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
                   Self.hasVisiblePixels(cg) {
                    captured[snap.windowID] = cg
                }
            }
            return captured
        } catch {
            return captured
        }
    }

    nonisolated static func hasVisiblePixels(_ cgImage: CGImage) -> Bool {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return false }

        let sampleW = min(w, 24)
        let sampleH = min(h, 24)
        var buffer = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &buffer,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return true
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        for idx in stride(from: 3, to: buffer.count, by: 4) {
            if buffer[idx] > 18 {
                return true
            }
        }
        return false
    }

    /// Resolves a zero-permission fallback app icon (matching Bartender 6's fallback when Screen Recording is off)
    /// or a semantic SF Symbol for system ControlCenter / SystemUIServer items.
    static func resolveFallbackBadge(for snap: StatusBarWindowSnapshot) -> (NSImage?, String?) {
        let lowerOwner = snap.ownerName.lowercased()
        let lowerTitle = snap.windowTitle.lowercased()
        let isSystemHost = NSRunningApplication(processIdentifier: snap.ownerPID)?.bundleIdentifier == "com.apple.controlcenter"
            || lowerOwner.contains("controlcenter")
            || lowerOwner.contains("control center")
            || lowerOwner.contains("systemuiserver")
            || lowerOwner.contains("windowserver")

        if !isSystemHost, let running = NSRunningApplication(processIdentifier: snap.ownerPID), let icon = running.icon {
            let sized = icon.copy() as? NSImage ?? icon
            sized.size = NSSize(width: 20, height: 20)
            return (sized, nil)
        }

        if lowerTitle.contains("wifi") || lowerTitle.contains("wi-fi") { return (nil, "wifi") }
        if lowerTitle.contains("bluetooth") { return (nil, "dot.radiowaves.left.and.right") }
        if lowerTitle.contains("battery") { return (nil, "battery.100percent") }
        if lowerTitle.contains("sound") || lowerTitle.contains("audio") { return (nil, "speaker.wave.2.fill") }
        if lowerTitle.contains("focus") || lowerTitle.contains("dnd") { return (nil, "moon.fill") }
        if lowerTitle.contains("clock") { return (nil, "clock") }
        if lowerTitle.contains("display") || lowerTitle.contains("screen") { return (nil, "display") }
        if lowerTitle.contains("spotlight") { return (nil, "magnifyingglass") }
        if lowerTitle.contains("siri") { return (nil, "sparkles") }
        if lowerTitle.contains("nowplaying") { return (nil, "play.circle") }
        if lowerTitle.contains("timemachine") { return (nil, "clock.arrow.circlepath") }
        if lowerTitle.contains("input") || lowerTitle.contains("keyboard") { return (nil, "keyboard") }
        return (nil, nil)
    }

    // MARK: - macOS 26 AXExtrasMenuBar Resolution & In-Place Menu Mirroring

    struct ResolvedExtraItem {
        let pid: pid_t
        let appName: String
        let frame: CGRect?
        let axItem: AXUIElement
    }

    /// Resolves real owning apps and live `AXMenuBarItem` elements for status bar items (essential on macOS 26 where
    /// `CGWindowListCopyWindowInfo` attributes all third-party status windows to `ControlCenter`).
    nonisolated static func discoverExtras(enabled: Bool) async -> sending [ResolvedExtraItem] {
        guard enabled, !Task.isCancelled else { return [] }
        return await discoverExtras(in: NSWorkspace.shared.runningApplications, parallelism: 4)
    }

    /// Separate PIDs may stall independently. Limit concurrent AX requests and preserve app traversal order.
    nonisolated static func discoverExtras(in apps: [NSRunningApplication], parallelism: Int) async -> sending [ResolvedExtraItem] {
        guard !Task.isCancelled else { return [] }
        guard parallelism > 1, apps.count >= 8 else { return resolveExtraMenuBarItems(in: apps) }
        let middle = apps.count / 2
        async let first = discoverExtras(in: Array(apps[..<middle]), parallelism: parallelism / 2)
        let last = await discoverExtras(in: Array(apps[middle...]), parallelism: parallelism / 2)
        return await first + last
    }

    nonisolated static func resolveExtraMenuBarItems(in apps: [NSRunningApplication]) -> sending [ResolvedExtraItem] {
        let ownPID = getpid()
        var results: [ResolvedExtraItem] = []
        results.reserveCapacity(16)

        for app in apps {
            if Task.isCancelled { break }
            let pid = app.processIdentifier
            guard pid > 0, pid != ownPID else { continue }
            let bid = app.bundleIdentifier ?? ""
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.03)

            guard let menuBar = axElement(appEl, kAXExtrasMenuBarAttribute) else { continue }
            let children = axChildren(menuBar)
            guard !children.isEmpty else { continue }

            let appName = app.localizedName ?? bid
            let isControlCenter = bid.lowercased() == "com.apple.controlcenter"
            for child in children where axString(child, kAXRoleAttribute) != kAXPopoverRole as String {
                if isControlCenter {
                    let axID = axString(child, kAXIdentifierAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let axDesc = axString(child, kAXDescriptionAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let axTitle = axString(child, kAXTitleAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    // Skip anonymous macOS 26 proxy placeholders (including orphaned ghost slots from exited apps)
                    // and built-in Control Center system modules (`com.apple.menuextra.*`).
                    if (axID.isEmpty && axDesc.isEmpty && axTitle.isEmpty)
                        || axID.lowercased().hasPrefix("com.apple.menuextra.") {
                        continue
                    }
                }
                results.append(
                    ResolvedExtraItem(
                        pid: pid,
                        appName: isControlCenter ? (axString(child, kAXDescriptionAttribute) ?? appName) : appName,
                        frame: axRect(of: child),
                        axItem: child
                    )
                )
            }
        }
        return results
    }

    static func matchExtraItem(
        for snap: StatusBarWindowSnapshot,
        copies: [StatusBarWindowSnapshot],
        in extras: [ResolvedExtraItem],
        owner: NSRunningApplication?
    ) -> ResolvedExtraItem? {
        let host = NSRunningApplication(processIdentifier: snap.ownerPID)?.bundleIdentifier
        let isProxy = host == "com.apple.controlcenter" || host == "com.apple.systemuiserver"
        if let owner {
            let owned = extras.filter { $0.pid == owner.processIdentifier }
            if owned.count == 1 { return owned.first }
            let matches = owned.filter { extra in
                guard let frame = extra.frame else { return false }
                return ([snap] + copies).contains {
                    MenuBarOverflowPlanner.matchesAccessibilityFrame(frame, windowFrame: $0.bounds)
                }
            }
            return matches.count == 1 ? matches.first : nil
        }
        let matches = extras.filter {
            guard let frame = $0.frame else { return false }
            return ([snap] + copies).contains { MenuBarOverflowPlanner.matchesAccessibilityFrame(frame, windowFrame: $0.bounds) }
        }
        let owners = matches.filter { $0.pid == snap.ownerPID }
        guard isProxy else { return owners.count == 1 ? owners.first : nil }
        let apps = matches.filter { $0.pid != snap.ownerPID }
        if apps.count == 1 { return apps.first }
        return apps.isEmpty && owners.count == 1 ? owners.first : nil
    }

    func menuBarCopies(
        of item: StatusBarWindowSnapshot,
        in windows: [StatusBarWindowSnapshot]
    ) -> [StatusBarWindowSnapshot] {
        guard let bundleID = Bundle.main.bundleIdentifier,
              NSRunningApplication(processIdentifier: item.ownerPID)?.bundleIdentifier == "com.apple.controlcenter"
        else { return [] }

        for status in [barrierStatusItem, statusItem] {
            guard let name = status?.autosaveName,
                  let own = windows.first(where: {
                      $0.ownerPID == item.ownerPID && $0.windowTitle == name
                          && abs($0.bounds.minY - item.bounds.minY) <= 4
                  }) else { continue }
            if status === barrierStatusItem && item.bounds.maxX > own.bounds.minX { continue }
            let related = windows.filter {
                $0.windowTitle == bundleID && abs($0.bounds.width - own.bounds.width) <= 3
            }
            let copies = MenuBarOverflowPlanner.menuBarCopies(
                of: item, relativeTo: own, otherAnchors: related, windows: windows
            )
            if !copies.isEmpty { return copies }
        }
        return []
    }

    static func applicationIdentified(by copies: [StatusBarWindowSnapshot]) -> NSRunningApplication? {
        let identifiers = Set(copies.map(\.windowTitle).filter { $0.contains(".") })
        guard identifiers.count == 1, let identifier = identifiers.first else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        guard apps.count == 1, let app = apps.first, app.processIdentifier != getpid() else { return nil }
        return app
    }

    nonisolated static func axRect(of element: AXUIElement) -> CGRect? {
        AXElementHelpers.frame(of: element)
    }

    nonisolated static func axString(_ element: AXUIElement, _ attr: String) -> String? {
        AXElementHelpers.string(element, attr)
    }

    nonisolated static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        AXElementHelpers.element(element, attribute)
    }

    static func axBool(_ element: AXUIElement, _ attr: String, default fallback: Bool) -> Bool {
        AXElementHelpers.bool(element, attr, default: fallback)
    }

    nonisolated static func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
           let children = ref as? [AXUIElement], !children.isEmpty {
            return children
        }
        guard AXUIElementCopyAttributeValue(element, kAXVisibleChildrenAttribute as CFString, &ref) == .success else {
            return []
        }
        return (ref as? [AXUIElement]) ?? []
    }

    /// Builds a native macOS `NSMenu` mirroring the target status bar item's live `AXMenu` hierarchy
    /// (titles, separators, disabled status rows, checkmarks, and submenus). Returns `nil` for custom-popover apps.
    static func buildMirroredMenu(
        from axMenuBarItem: AXUIElement,
        proxy: OverflowAXMenuActionProxy
    ) -> NSMenu? {
        AXUIElementSetMessagingTimeout(axMenuBarItem, 0.08)
        let children = axChildren(axMenuBarItem)
        let axMenus = children.filter { axString($0, kAXRoleAttribute) == (kAXMenuRole as String) }
        guard axMenus.count <= 1 else { return nil }
        let menu = NSMenu()
        return populateMenu(menu, items: axMenus.first.map(axChildren) ?? children, proxy: proxy) ? menu : nil
    }

    static func populateMenu(
        _ menu: NSMenu, items: [AXUIElement], proxy: OverflowAXMenuActionProxy
    ) -> Bool {
        menu.autoenablesItems = false

        for axChild in items {
            let role = axString(axChild, kAXRoleAttribute)
            guard role == (kAXMenuItemRole as String) else { return false }

            let title = axString(axChild, kAXTitleAttribute) ?? axString(axChild, kAXDescriptionAttribute) ?? ""
            let children = axChildren(axChild)
            if children.count > 1, let toggle = mirroredSwitch(in: children, proxy: proxy) {
                menu.addItem(toggle)
                continue
            }
            guard children.count <= 1,
                  children.allSatisfy({ axString($0, kAXRoleAttribute) == (kAXMenuRole as String) }) else { return false }
            let subMenuElement = children.first

            if title.isEmpty && subMenuElement == nil {
                if !menu.items.isEmpty && !(menu.items.last?.isSeparatorItem ?? false) {
                    menu.addItem(.separator())
                }
                continue
            }

            let enabled = axBool(axChild, kAXEnabledAttribute, default: true)
            let nsItem = NSMenuItem(
                title: title,
                action: subMenuElement == nil ? #selector(OverflowAXMenuActionProxy.select(_:)) : nil,
                keyEquivalent: ""
            )
            nsItem.isEnabled = enabled
            if let mark = axString(axChild, kAXMenuItemMarkCharAttribute), !mark.isEmpty {
                if mark == "-" || mark == "–" {
                    nsItem.state = .mixed
                } else {
                    nsItem.state = .on
                }
            }

            if let subEl = subMenuElement {
                let sub = NSMenu(title: title)
                proxy.populateOnOpen(sub) { [weak proxy] menu in
                    guard let proxy else { return false }
                    return populateMenu(menu, items: axChildren(subEl), proxy: proxy)
                }
                nsItem.submenu = sub
            } else {
                nsItem.target = proxy
                proxy.register(nsItem, axElement: axChild)
            }
            menu.addItem(nsItem)
        }

        while menu.items.last?.isSeparatorItem == true {
            menu.removeItem(at: menu.items.count - 1)
        }
        return !menu.items.isEmpty
    }

    /// Some NSStatusItem menus use a labeled switch as their first row.
    static func mirroredSwitch(in children: [AXUIElement], proxy: OverflowAXMenuActionProxy) -> NSMenuItem? {
        guard (2...3).contains(children.count) else { return nil }
        var labels: [String] = []
        var control: AXUIElement?
        for child in children {
            if axString(child, kAXRoleAttribute) == kAXStaticTextRole as String,
               let label = axString(child, kAXValueAttribute), !label.isEmpty {
                labels.append(label)
            } else if axString(child, kAXSubroleAttribute) == "AXSwitch", control == nil {
                control = child
            } else { return nil }
        }
        guard let control, let title = labels.first else { return nil }
        let item = NSMenuItem(title: title, action: #selector(OverflowAXMenuActionProxy.select(_:)), keyEquivalent: "")
        if #available(macOS 14.4, *) {
            item.subtitle = labels.dropFirst().first
        } else {
            item.title = labels.joined(separator: " · ")
        }
        item.isEnabled = axBool(control, kAXEnabledAttribute, default: false)
        item.state = axBool(control, kAXValueAttribute, default: false) ? .on : .off
        item.target = proxy
        proxy.register(item, axElement: control)
        return item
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
    }

    /// Transform the same live surface in both directions. Keep the NSPanel frame still
    /// so that native menu anchors, pointer tracking and the status item never jump.
    func animatePanel(_ panel: NSPanel, layer: CALayer, showing: Bool, firstShow: Bool = false,
                              completion: (@MainActor () -> Void)? = nil) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scaleX: CGFloat = reduced ? 1 : 0.96
        let scaleY: CGFloat = reduced ? 1 : 0.89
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
            onRequestScreenRecording: { [weak self] in
                self?.requestScreenRecordingPermission()
            },
            onRequestAccessibility: { [weak self] in
                self?.requestAccessibilityPermission()
            }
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
        return CGRect(
            x: rect.minX,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}
