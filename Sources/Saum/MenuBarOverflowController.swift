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
private final class OverflowAXMenuActionProxy: NSObject, NSMenuDelegate {
    private var mapping: [ObjectIdentifier: AXUIElement] = [:]
    private(set) var selectedElement: AXUIElement?
    private(set) var requestedNativeMenu = false
    private var submenuLoaders: [ObjectIdentifier: (NSMenu) -> Bool] = [:]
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
    fileprivate static let shelfSurfaceInset: CGFloat = 4

    private enum ForwardingReveal {
        case barrier
        case full
    }

    private let state: AppState
    private weak var statusItem: NSStatusItem?
    private weak var barrierStatusItem: NSStatusItem?

    /// `(active, useFixedTimerAutoRestore)`
    var onRequestYieldSpace: ((Bool, Bool) -> Void)?
    /// Temporarily unfolds ONLY the `10_000pt` hide barrier without collapsing Saum into `>>`.
    var onRequestBarrierOnlyUnfold: ((Bool) -> Void)?
    var onOpenOverflowSettings: (() -> Void)?
    private var shelfScreenID: CGDirectDisplayID?
    private var shelfAnchorX: CGFloat?
    private var closeButtonFrame: CGRect = .zero
    private var isSettingsPreview = false

    private var requiresVisibleIcon: Set<UInt32> = []
    private var panel: NSPanel?
    private var idleTask: Task<Void, Never>?
    private var yieldVisibilityTask: Task<Void, Never>?
    private var nativeInterfaceIsOpen: (() -> Bool)?
    private var nativeInterfaceWatchTask: Task<Void, Never>?
    private var forwardingTask: Task<Void, Never>? {
        didSet { resetIdleCountdown() }
    }
    private var postClickRestoreTask: Task<Void, Never>?
    private var forwardingReveal: ForwardingReveal?
    private var forwardingFeedback: String?
    private var activeLoadTask: Task<Void, Never>?
    private var dismissalID: UUID?
    private var lastScan: ContinuousClock.Instant?
    private var lastScanScale: CGFloat?
    private var lastScanAppearance: NSAppearance.Name?
    private var lastRawSnapshots: [StatusBarWindowSnapshot] = []
    private var isLoading = false
    private var inlineMenu: NSMenu? { didSet { resetIdleCountdown() } }
    private var panelNeedsContentUpdate = false
    private var capturedItems: [CapturedOverflowItem] = []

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

    private func rememberNativeWindow(_ id: CGWindowID, pid: pid_t) {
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

    private func startNativeInterfaceCompletionWatch(ownerPID: pid_t, isOpen: @escaping () -> Bool) {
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

    nonisolated private static func normalAppWindowIDs(for pid: pid_t) -> Set<UInt32> {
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

    private func removePanel(_ panel: NSPanel) {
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
    private func verifyNativeItemsAfterYield(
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

    private func reloadItems(force: Bool = false) {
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

    nonisolated private static func statusWindowsForShelf() async -> [StatusBarWindowSnapshot] {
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

    private func scanOverflowSnapshots(on screen: NSScreen, windows: [StatusBarWindowSnapshot]) -> [StatusBarWindowSnapshot] {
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

    private enum SkyLightWindowCapture {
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

    nonisolated private static func captureCGImages(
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

    nonisolated private static func hasVisiblePixels(_ cgImage: CGImage) -> Bool {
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
    private static func resolveFallbackBadge(for snap: StatusBarWindowSnapshot) -> (NSImage?, String?) {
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

    private struct ResolvedExtraItem {
        let pid: pid_t
        let appName: String
        let frame: CGRect?
        let axItem: AXUIElement
    }

    /// Resolves real owning apps and live `AXMenuBarItem` elements for status bar items (essential on macOS 26 where
    /// `CGWindowListCopyWindowInfo` attributes all third-party status windows to `ControlCenter`).
    nonisolated private static func discoverExtras(enabled: Bool) async -> sending [ResolvedExtraItem] {
        guard enabled, !Task.isCancelled else { return [] }
        return await discoverExtras(in: NSWorkspace.shared.runningApplications, parallelism: 4)
    }

    /// Separate PIDs may stall independently. Limit concurrent AX requests and preserve app traversal order.
    nonisolated private static func discoverExtras(in apps: [NSRunningApplication], parallelism: Int) async -> sending [ResolvedExtraItem] {
        guard !Task.isCancelled else { return [] }
        guard parallelism > 1, apps.count >= 8 else { return resolveExtraMenuBarItems(in: apps) }
        let middle = apps.count / 2
        async let first = discoverExtras(in: Array(apps[..<middle]), parallelism: parallelism / 2)
        let last = await discoverExtras(in: Array(apps[middle...]), parallelism: parallelism / 2)
        return await first + last
    }

    nonisolated private static func resolveExtraMenuBarItems(in apps: [NSRunningApplication]) -> sending [ResolvedExtraItem] {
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

    private static func matchExtraItem(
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

    private func menuBarCopies(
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

    private static func applicationIdentified(by copies: [StatusBarWindowSnapshot]) -> NSRunningApplication? {
        let identifiers = Set(copies.map(\.windowTitle).filter { $0.contains(".") })
        guard identifiers.count == 1, let identifier = identifiers.first else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        guard apps.count == 1, let app = apps.first, app.processIdentifier != getpid() else { return nil }
        return app
    }

    nonisolated private static func axRect(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    nonisolated private static func axString(_ element: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    nonisolated private static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func axBool(_ element: AXUIElement, _ attr: String, default fallback: Bool) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else { return fallback }
        if let num = ref as? NSNumber { return num.boolValue }
        return fallback
    }

    nonisolated private static func axChildren(_ element: AXUIElement) -> [AXUIElement] {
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
    private static func buildMirroredMenu(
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

    private static func populateMenu(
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
    private static func mirroredSwitch(in children: [AXUIElement], proxy: OverflowAXMenuActionProxy) -> NSMenuItem? {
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

    // MARK: - Two-Tier Universal Item Activation

    private func currentWindow(for original: StatusBarWindowSnapshot, includingOffscreen: Bool = false) -> StatusBarWindowSnapshot? {
        // WindowServer's optionIncludingWindow produces an empty list for a hidden Control Center extra.
        Self.scanRawStatusWindows(windowID: includingOffscreen ? nil : original.windowID).first {
            $0.windowID == original.windowID && $0.ownerPID == original.ownerPID
        }
    }

    private func currentMenuBarItem(for item: CapturedOverflowItem, in windows: [StatusBarWindowSnapshot]) -> AXUIElement? {
        guard let current = windows.first(where: {
            $0.windowID == item.snapshot.windowID && $0.ownerPID == item.snapshot.ownerPID
        }) else { return nil }
        let copies = menuBarCopies(of: current, in: windows)
        let owner = Self.applicationIdentified(by: [current] + copies)

        if let cached = item.axMenuBarItem, owner == nil || item.resolvedPID == owner?.processIdentifier,
           let frame = Self.axRect(of: cached), ([current] + copies).contains(where: {
               MenuBarOverflowPlanner.matchesAccessibilityFrame(frame, windowFrame: $0.bounds)
           }) {
            return cached
        }

        let pids = Set([owner?.processIdentifier ?? item.resolvedPID ?? current.ownerPID, current.ownerPID])
        let owners = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
        if owner == nil, item.resolvedPID == nil, current.windowTitle.hasPrefix("Item-"),
           owners.contains(where: { $0.bundleIdentifier == "com.apple.controlcenter" }) {
            return nil
        }
        let extras = Self.resolveExtraMenuBarItems(in: owners)
        return Self.matchExtraItem(for: current, copies: copies, in: extras, owner: owner)?.axItem
    }

    private func activateItem(_ item: CapturedOverflowItem, isRightClick: Bool, destination: PanelAnchor?) {
        guard isShown, inlineMenu == nil, forwardingTask == nil else { return }
        nativeInterfaceWatchTask?.cancel()
        nativeInterfaceWatchTask = nil
        nativeInterfaceIsOpen = nil
        resetIdleCountdown()
        cancelForwarding()
        forwardingFeedback = nil

        let windows = Self.scanRawStatusWindows()
        guard let initialWindow = windows.first(where: {
            $0.windowID == item.snapshot.windowID && $0.ownerPID == item.snapshot.ownerPID
        }) else {
            showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }

        // Tahoe can expose several unrelated apps as Control Center's "Item-0". A cold click
        // on such an icon should still open its own mirrored menu after its owner is identified.
        if item.resolvedPID == nil, initialWindow.windowTitle.hasPrefix("Item-"),
           state.hasAccessibilityPermission, let load = activeLoadTask {
            forwardingTask = Task { [weak self] in
                await load.value
                guard let self, !Task.isCancelled else { return }
                self.forwardingTask = nil
                guard self.isShown, let updated = self.capturedItems.first(where: {
                    $0.id == item.id && $0.snapshot.ownerPID == initialWindow.ownerPID
                }) else { return }
                self.activateItem(updated, isRightClick: isRightClick, destination: destination)
            }
            return
        }
        let initialAXTarget = Self.hasAccessibilityPermission ? currentMenuBarItem(for: item, in: windows) : nil
        // Never collapse Saum's menu bar readout (yield space) for an unowned/dead Control Center proxy slot
        // or a built-in macOS system component.
        let hostBundle = NSRunningApplication(processIdentifier: initialWindow.ownerPID)?.bundleIdentifier?.lowercased()
        let lowerTitle = initialWindow.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasExternalOwner = item.resolvedPID != nil && item.resolvedPID != initialWindow.ownerPID
        if hostBundle == "com.apple.controlcenter",
           initialAXTarget == nil,
           !hasExternalOwner,
           (lowerTitle.isEmpty || lowerTitle.hasPrefix("item-")),
           item.image == nil {
            showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }
        if !isRightClick, let initialAXTarget, let destination {
            if presentMirroredMenu(for: item, target: initialAXTarget, at: destination) { return }
            var pid: pid_t = 0
            if AXUIElementGetPid(initialAXTarget, &pid) == .success,
               !requiresVisibleIcon.contains(item.id) {
                let descriptions = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
                    .compactMap { Self.axString(initialAXTarget, $0) }
                if let status = descriptions.first(where: { $0.contains(where: \.isNewline) }) {
                    let proxy = OverflowAXMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"))
                    let menu = NSMenu()
                    let lines = status.split(whereSeparator: \.isNewline)
                    menu.addItem(.sectionHeader(title: lines.first.map(String.init) ?? item.displayTitle))
                    if lines.count > 1 {
                        let label = lines.dropFirst().joined(separator: " ")
                        let row = menu.addItem(withTitle: label, action: nil, keyEquivalent: "")
                        row.attributedTitle = NSAttributedString(string: label, attributes: [.foregroundColor: NSColor.secondaryLabelColor])
                    }
                    menu.addItem(.separator())
                    proxy.addOriginalMenuItem(to: menu)
                    _ = track(menu: menu, proxy: proxy, for: item, target: initialAXTarget, at: destination)
                    return
                }
                if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.controlcenter" {
                    openAccessiblePanel(from: initialAXTarget, pid: pid, destination: destination, item: item)
                    return
                }
            }
        }

        activateViaReveal(
            item: item, initialWindow: initialWindow, initialAXTarget: initialAXTarget,
            isRightClick: isRightClick, destination: destination
        )
    }

    private func presentMirroredMenu(for item: CapturedOverflowItem, target: AXUIElement, at destination: PanelAnchor) -> Bool {
        let proxy = OverflowAXMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"))
        guard let menu = Self.buildMirroredMenu(from: target, proxy: proxy) else { return false }
        return track(menu: menu, proxy: proxy, for: item, target: target, at: destination)
    }

    private func track(menu: NSMenu, proxy: OverflowAXMenuActionProxy, for item: CapturedOverflowItem,
                       target: AXUIElement, at destination: PanelAnchor) -> Bool {
        guard let panel, panel.isVisible, let content = panel.contentView else { return false }
        restoreForwardingReveal()
        inlineMenu = menu
        let origin = MenuBarOverflowPlanner.panelOrigin(at: destination.point, size: menu.size,
                                                       visibleBounds: destination.visibleBounds, centered: true)
        // NSMenu positions its first row at this point. Its rounded surface starts 5 pt above it.
        let shelfBottom = panel.convertPoint(fromScreen: NSPoint(x: origin.x,
            y: (NSScreen.screens.first?.frame.maxY ?? panel.frame.maxY) - origin.y - 5))
        let initialPressCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        menu.popUp(positioning: nil, at: content.convert(shelfBottom, from: nil), in: content)
        inlineMenu = nil

        guard self.panel === panel, panel.isVisible else { return true }
        // AppKit consumes the click that dismisses a tracking menu, including clicks on the shelf's close button.
        if proxy.selectedElement == nil, !proxy.requestedNativeMenu,
           CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) != initialPressCount,
           let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp,
           let content = panel.contentView {
            let point = content.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
            let topDownPoint = CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
            if closeButtonFrame.contains(topDownPoint) {
                close()
                return true
            }
        }
        if proxy.requestedNativeMenu {
            forwardingTask?.cancel()
            openOriginalMenu(for: item, target: target)
            return true
        }
        if let selection = proxy.selectedElement {
            // Dispatch only after AppKit has finished tracking the local menu.
            let status = AXUIElementPerformAction(selection, kAXPressAction as CFString)
            let activated = status == .actionUnsupported
                ? AXUIElementPerformAction(selection, kAXPickAction as CFString) == .success
                : status == .success
            if !activated {
                showMenuFeedback("overflow.feedback.menu_action_failed", for: item)
            } else {
                close()
                return true
            }
        }
        if panelNeedsContentUpdate {
            updatePanelContent()
        }
        return true
    }

    private func openOriginalMenu(for item: CapturedOverflowItem, target: AXUIElement? = nil) {
        guard let fresh = currentWindow(for: item.snapshot, includingOffscreen: true) else {
            showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }
        activateViaReveal(item: item, initialWindow: fresh, initialAXTarget: target,
                          isRightClick: false, destination: nil, retryMirror: false)
    }

    private func activateViaReveal(
        item: CapturedOverflowItem,
        initialWindow: StatusBarWindowSnapshot,
        initialAXTarget: AXUIElement?,
        isRightClick: Bool,
        destination: PanelAnchor?, retryMirror: Bool = true
    ) {
        guard let screen = activeMenuBarScreen() else {
            showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }
        let screenFrame = screen.frame
        let displayBounds = cocoaToQuartz(screenFrame)
        let notchRightEdge = screen.auxiliaryTopRightArea?.minX
        let original = item.snapshot
        let hasNativeMenu = !retryMirror && !isRightClick && initialAXTarget.map { target in
            Self.axChildren(target).contains { Self.axString($0, kAXRoleAttribute) == kAXMenuRole as String }
        } == true

        func clickPoint(_ current: StatusBarWindowSnapshot?, checkingOwner: Bool = false) -> CGPoint? {
            MenuBarOverflowPlanner.nativeClickPoint(
                original: original, current: current, displayBounds: displayBounds, notchRightEdge: notchRightEdge,
                ownerFrame: checkingOwner ? initialAXTarget.flatMap(Self.axRect) : nil
            )
        }

        forwardingTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { self.forwardingTask = nil }
            }

            @MainActor
            func waitForSettledWindow(timeout: Duration) async -> StatusBarWindowSnapshot? {
                let deadline = ContinuousClock.now.advanced(by: timeout)
                var previousFrame: CGRect?
                repeat {
                    guard !Task.isCancelled else { return nil }
                    if let current = self.currentWindow(for: original),
                       clickPoint(current, checkingOwner: hasNativeMenu) != nil {
                        if previousFrame == current.bounds { return current }
                        previousFrame = current.bounds
                    } else {
                        previousFrame = nil
                    }
                    try? await Task.sleep(for: .milliseconds(12))
                } while ContinuousClock.now < deadline
                return nil
            }

            var target: StatusBarWindowSnapshot? = initialWindow
            if clickPoint(target, checkingOwner: hasNativeMenu) == nil {
                // An explicit native menu needs the owner's icon on the actual menu bar. A
                // barrier-only reveal can leave it occluded while still reporting an AX frame.
                let canYield = !self.state.isYieldingMenuBarSpace && self.onRequestYieldSpace != nil
                if !(hasNativeMenu && canYield), self.barrierStatusItem != nil && self.state.hideBarrierPlacedSafely,
                   let unfold = self.onRequestBarrierOnlyUnfold {
                    self.forwardingReveal = .barrier
                    unfold(true)
                    target = await waitForSettledWindow(timeout: .milliseconds(320))
                }
                guard !Task.isCancelled else { return }

                if clickPoint(target, checkingOwner: hasNativeMenu) == nil, canYield, let yield = self.onRequestYieldSpace {
                    self.forwardingReveal = .full
                    yield(true, false)
                    target = await waitForSettledWindow(timeout: .milliseconds(hasNativeMenu ? 1500 : 480))
                }
                guard !Task.isCancelled else { return }
            }

            let resolvedTarget: StatusBarWindowSnapshot? = self.activeMenuBarScreen()?.frame == screenFrame ? target : nil
            let resolvedPoint = resolvedTarget.flatMap { clickPoint($0, checkingOwner: hasNativeMenu) }
            let windows = Self.scanRawStatusWindows()
            let anchorWindow = resolvedTarget ?? initialWindow
            let copies = self.menuBarCopies(of: anchorWindow, in: windows)
            let identifiedOwner = Self.applicationIdentified(by: [anchorWindow] + copies)
            let resolvedPID = identifiedOwner?.processIdentifier ?? item.resolvedPID
            let primaryPIDs: Set<pid_t> = {
                if let resolvedPID, resolvedPID != anchorWindow.ownerPID {
                    return [resolvedPID]
                }
                return [anchorWindow.ownerPID]
            }()
            let proxyPID: pid_t? = primaryPIDs.contains(anchorWindow.ownerPID) ? nil : anchorWindow.ownerPID
            let didReveal = self.forwardingReveal != nil
            let axTarget = didReveal && Self.hasAccessibilityPermission
                ? (self.currentMenuBarItem(for: item, in: windows) ?? initialAXTarget)
                : initialAXTarget

            guard let finalWindow = resolvedTarget, let point = resolvedPoint else {
                // If the icon is still offscreen or behind the notch (e.g., too many icons on a notched display),
                // non-native-menu items can still be triggered directly via AXPress when Accessibility is available.
                if !hasNativeMenu, let axTarget,
                   let status = Self.performNativeAXAction(on: axTarget, isRightClick: isRightClick),
                   status == .success || status == .cannotComplete {
                    let baselineOnScreenIDs = Self.currentOnScreenWindowIDs(excludingPID: getpid())
                    let deadline = ContinuousClock.now.advanced(by: .milliseconds(450))
                    var opened: (id: UInt32, pid: pid_t, frame: CGRect)?
                    while ContinuousClock.now < deadline {
                        guard !Task.isCancelled else { return }
                        if let match = Self.openedInterface(
                            primaryPIDs: primaryPIDs,
                            proxyPID: proxyPID,
                            baselineOnScreenIDs: baselineOnScreenIDs
                        ) {
                            opened = match
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(15))
                    }
                    if let opened {
                        self.rememberNativeWindow(opened.id, pid: opened.pid)
                        self.restoreForwardingReveal()
                        if Self.normalAppWindowIDs(for: opened.pid).contains(opened.id), !self.isSettingsPreview {
                            self.close()
                        }
                        return
                    }
                    if !isRightClick && status == .success {
                        self.restoreForwardingReveal()
                        return
                    }
                }
                self.restoreForwardingReveal()
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }
            if retryMirror, didReveal, !isRightClick, let axTarget, let destination,
               self.presentMirroredMenu(for: item, target: axTarget, at: destination) {
                if !Task.isCancelled { self.restoreForwardingReveal() }
                return
            }
            let baselineOnScreenIDs = Self.currentOnScreenWindowIDs(excludingPID: getpid())

            @MainActor
            func waitForInterface() async -> Bool {
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(hasNativeMenu ? 600 : 450))
                repeat {
                    guard !Task.isCancelled else { return false }
                    if let opened = Self.openedInterface(primaryPIDs: primaryPIDs, proxyPID: hasNativeMenu ? nil : proxyPID,
                                            baselineOnScreenIDs: baselineOnScreenIDs,
                                            menuOn: hasNativeMenu ? displayBounds : nil) {
                        self.rememberNativeWindow(opened.id, pid: opened.pid)
                        return true
                    }
                    try? await Task.sleep(for: .milliseconds(15))
                } while ContinuousClock.now < deadline
                return false
            }

            @MainActor
            func clickNativeIcon() async -> Bool {
                await self.postNativeClick(at: point, windowID: finalWindow.windowID, isRightClick: isRightClick) {
                    self.activeMenuBarScreen()?.frame == screenFrame
                        && clickPoint(self.currentWindow(for: original)) == point
                }
            }

            // Once exposed, click custom popovers directly. Electron status items often need AXPress.
            let electron = Self.isElectronApp(pid: resolvedPID ?? finalWindow.ownerPID)
            let clickFirst = didReveal && !hasNativeMenu && !electron && !isRightClick && CGPreflightPostEventAccess()
            var activated = false
            var axPressSucceeded = false
            if clickFirst { activated = await clickNativeIcon() }
            guard !Task.isCancelled else { return }
            if !activated, let axTarget,
               let status = Self.performNativeAXAction(on: axTarget, isRightClick: isRightClick),
               status == .success || status == .cannotComplete {
                axPressSucceeded = (status == .success)
                activated = !hasNativeMenu && !isRightClick && electron && status == .success
                if !activated { activated = await waitForInterface() }
            }
            if !activated && !clickFirst && CGPreflightPostEventAccess() {
                activated = await clickNativeIcon()
                if hasNativeMenu && activated { activated = await waitForInterface() }
            }
            if !activated && !hasNativeMenu && !isRightClick && axPressSucceeded {
                activated = true
            }
            guard !Task.isCancelled else { return }
            guard activated else {
                self.restoreForwardingReveal()
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }

            if hasNativeMenu {
                // Keep the revealed icon visible while the native menu is open, then restore once it closes.
                self.nativeInterfaceWatchTask?.cancel()
                self.nativeInterfaceWatchTask = nil
                let menuOwnerPIDs = primaryPIDs
                let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
                let baselineNormalWindows = Set(menuOwnerPIDs.flatMap { Self.normalAppWindowIDs(for: $0) })
                Task { @MainActor [weak self] in
                    let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                    while ContinuousClock.now < deadline {
                        try? await Task.sleep(for: .milliseconds(160))
                        guard let self, self.forwardingReveal != nil else { return }
                        let hasLiveMenu = (self.nativeInterfaceIsOpen?() == true) || Self.scanRawStatusWindows().contains { win in
                            menuOwnerPIDs.contains(win.ownerPID)
                                && win.layer >= 25
                                && win.bounds.height > 28
                                && win.bounds.width > 60
                        }
                        if !hasLiveMenu {
                            self.restoreForwardingReveal()
                            self.nativeInterfaceIsOpen = nil
                            let openedNormal = !Set(menuOwnerPIDs.flatMap { Self.normalAppWindowIDs(for: $0) })
                                .subtracting(baselineNormalWindows).isEmpty
                            let clicked = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) != initialMouseDownCount
                            let pointerInside = self.panel?.frame.contains(self.pointerLocation()) ?? false
                            if !self.isSettingsPreview,
                               MenuBarOverflowPlanner.shouldDismissShelfAfterNativeInterface(
                                   interfaceClosed: true,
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
                    self?.restoreForwardingReveal()
                }
                return
            }
            if !Task.isCancelled, self.forwardingReveal != nil || destination != nil {
                self.finishNativeHandoff(
                    primaryPIDs: primaryPIDs,
                    proxyPID: proxyPID,
                    baselineOnScreenIDs: baselineOnScreenIDs,
                    itemBounds: finalWindow.bounds, destination: destination, originalAnchor: initialWindow,
                    accessibilityAnchor: axTarget
                )
            }
        }
    }

    private static func performNativeAXAction(on target: AXUIElement, isRightClick: Bool) -> AXError? {
        AXUIElementSetMessagingTimeout(target, 0.25)
        if isRightClick {
            var names: CFArray?
            guard AXUIElementCopyActionNames(target, &names) == .success,
                  (names as? [String])?.contains(kAXShowMenuAction as String) == true else { return nil }
            return AXUIElementPerformAction(target, kAXShowMenuAction as CFString)
        }
        return AXUIElementPerformAction(target, kAXPressAction as CFString)
    }

    private func postNativeClick(
        at point: CGPoint,
        windowID: UInt32,
        isRightClick: Bool,
        targetStillValid: () -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, targetStillValid(), CGPreflightPostEventAccess(),
              let events = Self.nativeClickEvents(at: point, windowID: windowID, isRightClick: isRightClick),
              let savedCursor = CGEvent(source: nil)?.location else { return false }

        let display = activeMenuBarScreen()?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? CGMainDisplayID()
        guard CGDisplayHideCursor(display) == .success else { return false }
        var didWarp = false
        defer {
            if didWarp, let current = CGEvent(source: nil)?.location,
               MenuBarOverflowPlanner.isCursor(current, atNativeClickPoint: point) {
                CGWarpMouseCursorPosition(savedCursor)
            }
            CGDisplayShowCursor(display)
        }

        guard CGWarpMouseCursorPosition(point) == .success else { return false }
        didWarp = true
        guard !Task.isCancelled, targetStillValid(), let current = CGEvent(source: nil)?.location,
              MenuBarOverflowPlanner.isCursor(current, atNativeClickPoint: point) else { return false }

        events.down.post(tap: .cgSessionEventTap)
        events.up.post(tap: .cgSessionEventTap)
        await Task.yield()
        return true
    }

    private static func nativeClickEvents(
        at point: CGPoint,
        windowID: UInt32,
        isRightClick: Bool
    ) -> (down: CGEvent, up: CGEvent)? {
        let button: CGMouseButton = isRightClick ? .right : .left
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(
                  mouseEventSource: source,
                  mouseType: isRightClick ? .rightMouseDown : .leftMouseDown,
                  mouseCursorPosition: point,
                  mouseButton: button
              ),
              let up = CGEvent(
                  mouseEventSource: source,
                  mouseType: isRightClick ? .rightMouseUp : .leftMouseUp,
                  mouseCursorPosition: point,
                  mouseButton: button
              ) else {
            return nil
        }
        let targetWindow = Int64(windowID)
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: targetWindow)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: targetWindow)
        }
        return (down, up)
    }

    private static func currentOnScreenWindowIDs(excludingPID: pid_t) -> Set<UInt32> {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else {
            return []
        }
        var ids: Set<UInt32> = []
        ids.reserveCapacity(windows.count)
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32, pid != excludingPID,
                  let wid = window[kCGWindowNumber as String] as? UInt32 else {
                continue
            }
            ids.insert(wid)
        }
        return ids
    }

    private static func isElectronApp(pid: pid_t) -> Bool {
        guard let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
            return false
        }
        let electronFramework = bundleURL.appendingPathComponent(
            "Contents/Frameworks/Electron Framework.framework"
        )
        return FileManager.default.fileExists(atPath: electronFramework.path)
    }

    private static func openedInterface(
        primaryPIDs: Set<pid_t>, proxyPID: pid_t?, baselineOnScreenIDs: Set<UInt32>, anchoredTo itemBounds: CGRect? = nil,
        tracking windowID: UInt32? = nil, menuOn display: CGRect? = nil
    ) -> (id: UInt32, pid: pid_t, frame: CGRect)? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? UInt32,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict),
                  windowID == nil || windowID == id,
                  display.map({ $0.intersects(frame) && (layer == NSWindow.Level.popUpMenu.rawValue || layer == NSWindow.Level.mainMenu.rawValue) }) ?? true,
                  MenuBarOverflowPlanner.isOpenedInterfaceWindow(
                    windowID: id, ownerPID: pid, layer: layer, bounds: frame,
                    baselineOnScreenIDs: baselineOnScreenIDs, primaryPIDs: primaryPIDs,
                    proxyPID: proxyPID, anchoredTo: windowID == nil ? itemBounds : nil
                  ) else { continue }
            return (id, pid, frame)
        }
        return nil
    }

    private struct PanelAnchor {
        let point: CGPoint
        let visibleBounds: CGRect
    }

    private func panelAnchor(for view: NSView, localX: CGFloat) -> PanelAnchor? {
        guard let window = view.window, let screen = window.screen else { return nil }
        let point = view.convert(NSPoint(x: localX, y: view.bounds.midY), to: nil)
        let x = window.convertPoint(toScreen: point).x
        let shelfSurface = cocoaToQuartz(window.frame.insetBy(dx: Self.shelfSurfaceInset, dy: Self.shelfSurfaceInset))
        let available = MenuBarOverflowPlanner.areaBelowShelf(shelfSurface, on: cocoaToQuartz(screen.visibleFrame))
        return PanelAnchor(point: CGPoint(x: x, y: available.minY), visibleBounds: available)
    }

    private static func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func place(_ window: AXUIElement, at anchor: PanelAnchor, content: CGRect? = nil, centered: Bool = false) -> Bool {
        var writable = DarwinBoolean(false)
        guard let frame = axRect(of: window),
              AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success,
              writable.boolValue else { return false }
        let visible = content ?? frame
        guard !visible.isEmpty else { return false }
        var point = MenuBarOverflowPlanner.panelOrigin(at: anchor.point, size: visible.size,
                                                      visibleBounds: anchor.visibleBounds, centered: centered)
        point.x -= visible.minX - frame.minX
        point.y -= visible.minY - frame.minY
        guard let value = AXValueCreate(.cgPoint, &point),
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success,
              let moved = axRect(of: window) else { return false }
        return abs(moved.minX - point.x) <= 2 && abs(moved.minY - point.y) <= 2
    }

    private static func statusPanels(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        let extras = axElement(app, kAXExtrasMenuBarAttribute).map(axChildren) ?? []
        let candidates = (windows(of: pid) + extras).filter {
            let role = axString($0, kAXRoleAttribute)
            return role == kAXPopoverRole as String || (role == kAXWindowRole as String
                && [kAXSystemDialogSubrole as String, kAXDialogSubrole as String].contains(axString($0, kAXSubroleAttribute) ?? ""))
        }
        var unique: [AXUIElement] = []
        for candidate in candidates where !unique.contains(where: { CFEqual($0, candidate) }) { unique.append(candidate) }
        return unique
    }

    /// Unwrap singleton hosting groups. Keep real scroll views intact to measure their viewport.
    private static func panelChildren(_ root: AXUIElement) -> [AXUIElement] {
        var children = axChildren(root)
        for _ in 0..<4 {
            guard children.count == 1, let group = children.first, axString(group, kAXRoleAttribute) == kAXGroupRole as String else { break }
            children = axChildren(group)
        }
        return children.filter { axRect(of: $0)?.isEmpty == false }
    }

    private func openAccessiblePanel(from target: AXUIElement, pid: pid_t, destination: PanelAnchor, item: CapturedOverflowItem) {
        let previous = Self.statusPanels(of: pid)
        forwardingTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let result = Self.performNativeAXAction(on: target, isRightClick: false)
            if result == .success || result == .cannotComplete {
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(180))
                repeat {
                    guard !Task.isCancelled else { return }
                    let panels = Self.statusPanels(of: pid)
                    // AXPress can toggle an already-open panel closed. Avoid reopening it via fallback.
                    if previous.contains(where: { old in !panels.contains(where: { CFEqual($0, old) }) }) {
                        self.forwardingTask = nil
                        return
                    }
                    let fresh = panels.filter { candidate in !previous.contains(where: { CFEqual($0, candidate) }) }
                    if fresh.count == 1, let window = fresh.first, let frame = Self.axRect(of: window), frame.height > 40 {
                        self.forwardingTask = nil
                        let isOpen: () -> Bool = { Self.statusPanels(of: pid).contains { CFEqual($0, window) } }
                        self.nativeInterfaceIsOpen = isOpen
                        self.startNativeInterfaceCompletionWatch(ownerPID: pid, isOpen: isOpen)
                        let content = Self.visiblePanelContent(of: window, frame: frame)
                        if Self.place(window, at: destination, content: content, centered: true) { return }
                        if self.cocoaToQuartz(self.panel?.screen?.frame ?? .zero).intersects(frame) { return }
                        _ = Self.performNativeAXAction(on: target, isRightClick: false)
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(12))
                } while ContinuousClock.now < deadline
            }
            guard !Task.isCancelled else { return }
            self.requiresVisibleIcon.insert(item.id)
            self.forwardingTask = nil
            guard let fresh = self.currentWindow(for: item.snapshot, includingOffscreen: true) else {
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }
            self.activateViaReveal(item: item, initialWindow: fresh, initialAXTarget: target, isRightClick: false, destination: destination)
        }
    }

    private static func visiblePanelContent(of window: AXUIElement, frame: CGRect) -> CGRect {
        // NSPopover exposes a hosting surface inside its shadow, with the final size even while animating.
        if axString(window, kAXRoleAttribute) == kAXPopoverRole as String,
           let child = axChildren(window).first.flatMap(axRect), !child.isEmpty { return child }
        let bounds = panelChildren(window).compactMap(axRect).reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isEmpty, frame.contains(bounds),
              frame.height - bounds.height > 48 || frame.width - bounds.width > 48 else { return frame }
        return bounds.insetBy(dx: 0, dy: -12).intersection(frame)
    }

    private func finishNativeHandoff(primaryPIDs: Set<pid_t>, proxyPID: pid_t?,
                                     baselineOnScreenIDs: Set<UInt32>, itemBounds: CGRect, destination: PanelAnchor?,
                                     originalAnchor: StatusBarWindowSnapshot, accessibilityAnchor: AXUIElement?) {
        postClickRestoreTask?.cancel()
        postClickRestoreTask = Task { [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(900))
            var trackedID: UInt32?
            var previousFrame: CGRect?
            var stableSince = ContinuousClock.now
            var awaitingAnchorRestore = false
            while !Task.isCancelled, let self {
                if awaitingAnchorRestore {
                    // Restoring the barrier is asynchronous in both WindowServer and the owning app.
                    // Moving the popover while either still sees the exposed icon lets its next layout undo the move.
                    let restored = self.currentWindow(for: originalAnchor, includingOffscreen: true)
                    let axFrame = accessibilityAnchor.flatMap(Self.axRect)
                    if let restored, abs(restored.bounds.midX - originalAnchor.bounds.midX) <= 2,
                       axFrame.map({ MenuBarOverflowPlanner.matchesAccessibilityFrame($0, windowFrame: restored.bounds) }) ?? true {
                        awaitingAnchorRestore = false
                        previousFrame = nil
                    } else {
                        if ContinuousClock.now >= deadline { return }
                        try? await Task.sleep(for: .milliseconds(12))
                        continue
                    }
                }
                if let (id, pid, frame) = Self.openedInterface(primaryPIDs: primaryPIDs, proxyPID: proxyPID,
                                                               baselineOnScreenIDs: baselineOnScreenIDs, anchoredTo: itemBounds, tracking: trackedID) {
                    if trackedID == nil {
                        trackedID = id
                        self.rememberNativeWindow(id, pid: pid)
                    }
                    if Self.normalAppWindowIDs(for: pid).contains(id), !self.isSettingsPreview {
                        self.endReveal()
                        self.close()
                        return
                    }
                    // The native opening animation owns the frame until it settles. Make at most one move.
                    guard let destination else { self.endReveal(); return }
                    if previousFrame != frame {
                        previousFrame = frame
                        stableSince = .now
                    } else if stableSince.duration(to: .now) >= .milliseconds(90),
                              primaryPIDs.contains(pid), Self.hasAccessibilityPermission {
                        let candidates = Self.statusPanels(of: pid).filter { window in
                            guard let rect = Self.axRect(of: window) else { return false }
                            return abs(rect.minX - frame.minX) <= 2 && abs(rect.minY - frame.minY) <= 2
                                && abs(rect.width - frame.width) <= 2 && abs(rect.height - frame.height) <= 2
                        }
                        if candidates.count == 1, let window = candidates.first {
                            if self.forwardingReveal != nil {
                                // Collapse only once the opening animation has finished. Hiding its
                                // anchor can trigger one last app-driven reposition on the next frame.
                                self.endReveal()
                                awaitingAnchorRestore = true
                                previousFrame = nil
                                stableSince = .now
                                continue
                            }
                            _ = Self.place(window, at: destination, content: Self.visiblePanelContent(of: window, frame: frame), centered: true)
                            return
                        }
                    }
                }
                if ContinuousClock.now >= deadline { self.endReveal(); return }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }

    private func cancelForwarding() {
        forwardingTask?.cancel()
        forwardingTask = nil
        nativeInterfaceWatchTask?.cancel()
        nativeInterfaceWatchTask = nil
        restoreForwardingReveal()
    }

    private func restoreForwardingReveal() {
        postClickRestoreTask?.cancel()
        postClickRestoreTask = nil
        endReveal()
    }

    private func endReveal() {
        let reveal = forwardingReveal
        forwardingReveal = nil
        switch reveal {
        case .barrier:
            onRequestBarrierOnlyUnfold?(false)
        case .full:
            onRequestYieldSpace?(false, false)
        case nil:
            break
        }
    }

    private func showMenuFeedback(_ key: String, for item: CapturedOverflowItem) {
        forwardingFeedback = state.f(key, item.displayTitle)
        if isShown { updatePanelContent() }
    }

    // MARK: - Panel Layout & Presentation

    private func presentOrUpdatePanel(reversingDismissal: Bool) {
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
    private func animatePanel(_ panel: NSPanel, layer: CALayer, showing: Bool, firstShow: Bool = false,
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

    private func ensurePanel() -> NSPanel {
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

    private func updatePanelContent() {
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

    private func activeMenuBarScreen() -> NSScreen? {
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

    private func cocoaToQuartz(_ rect: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        return CGRect(
            x: rect.minX,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

// MARK: - Liquid Glass Floating Overflow Bar UI

private final class OverflowKeyboardPanel: NSPanel {
    var onActivity: (() -> Void)?
    override func mouseEntered(with event: NSEvent) { onActivity?() }
    override func mouseExited(with event: NSEvent) { onActivity?() }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel: onActivity?()
        default: break
        }
        super.sendEvent(event)
    }
    var barTitle: String = ""
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override var canBecomeKey: Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .window }
    override func accessibilityTitle() -> String? { barTitle }
}

private struct OverflowShelfPanelView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    @State private var refreshSpinCount = 0
    let state: AppState
    let items: [CapturedOverflowItem]
    let isLoading: Bool
    let hasScreenRecording: Bool
    let hasAccessibility: Bool
    let forwardingFeedback: String?
    let isSettingsPreview: Bool
    let onClickItem: (CapturedOverflowItem, Bool, NSView, CGFloat) -> Void
    let onClose: () -> Void
    let onCloseButtonFrameChange: (CGRect) -> Void
    let onYieldNativeBar: () -> Void
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void
    let onRequestScreenRecording: () -> Void
    let onRequestAccessibility: () -> Void

    var body: some View {
        let isSlimCapsule = hasScreenRecording && hasAccessibility && forwardingFeedback == nil
        let hairline = 1.0 / max(1, displayScale)
        let hairlineColor = Color.primary.opacity(contrast == .increased ? 0.26 : 0.12)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if isLoading && items.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(state.t("overflow.loading"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.leading, 2)
                    .frame(minHeight: 30)
                } else if items.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.green)
                        Text(state.t("overflow.empty"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                    }
                    .padding(.leading, 2)
                    .frame(minHeight: 30)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 3) {
                            ForEach(items) { item in
                                OverflowIconTile(
                                    item: item,
                                    onClick: { isRightClick, view, localX in
                                        onClickItem(item, isRightClick, view, localX)
                                    }
                                )
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: min(590, items.reduce(CGFloat(1)) { $0 + min(max($1.snapshot.bounds.width, 28), 64) + 3 }),
                           height: 30)
                }

                Rectangle()
                    .fill(hairlineColor)
                    .frame(width: hairline, height: 15)
                    .accessibilityHidden(true)

                HStack(spacing: 2) {
                    toolbarIconButton(
                        symbol: "arrow.left.to.line",
                        help: state.t("overflow.action.yield_native"),
                        action: onYieldNativeBar
                    )
                    Button {
                        if !reduceMotion {
                            withAnimation(.spring(duration: 0.50, bounce: 0.16)) {
                                refreshSpinCount += 1
                            }
                        }
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.readableSecondary)
                            .rotationEffect(.degrees(reduceMotion ? 0 : Double(refreshSpinCount) * 360))
                            .frame(width: 26, height: 26)
                            .interactiveRow(cornerRadius: 13)
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.90))
                    .help(state.t("overflow.action.refresh"))
                    .accessibilityLabel(state.t("overflow.action.refresh"))
                    toolbarIconButton(
                        symbol: isSettingsPreview ? "chevron.backward" : "gearshape",
                        help: state.t(isSettingsPreview ? "overflow.action.back_to_settings" : "overflow.action.settings"),
                        action: onOpenSettings
                    )
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 20, height: 20)
                        .background(.quaternary, in: Circle())
                        .frame(width: 28, height: 28)
                        .interactiveRow(cornerRadius: 14)
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.88))
                .help(state.t("overflow.action.close"))
                .accessibilityLabel(state.t("overflow.action.close"))
                .accessibilityIdentifier("SaumOverflowClose")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("overflowShelf")) } action: { frame in
                    onCloseButtonFrameChange(frame)
                }
            }

            if let forwardingFeedback {
                Rectangle()
                    .fill(hairlineColor)
                    .frame(height: hairline)
                    .accessibilityHidden(true)

                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(forwardingFeedback)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(state.t("overflow.action.yield_native"), action: onYieldNativeBar)
                        .compactPillButton(.neutral)
                        .fixedSize()
                }
                .font(.system(size: 11))
                .transition(reduceMotion ? .opacity : .appleReveal)
            }

            if !hasScreenRecording || !hasAccessibility {
                Rectangle()
                    .fill(hairlineColor)
                    .frame(height: hairline)
                    .accessibilityHidden(true)

                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text(permissionHintText)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !hasScreenRecording {
                        Button(state.t("overflow.perm.grant_screen")) {
                            onRequestScreenRecording()
                        }
                        .compactPillButton(.neutral)
                    }
                    if !hasAccessibility {
                        Button(state.t("overflow.perm.grant_ax")) {
                            onRequestAccessibility()
                        }
                        .compactPillButton(.neutral)
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, isSlimCapsule ? 6 : 10)
        .padding(.vertical, isSlimCapsule ? 5 : 8)
        .background {
            let shape = RoundedRectangle(cornerRadius: isSlimCapsule ? 20 : 16, style: .continuous)
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                Color.clear.liquidGlassSurface(in: shape)
            }
            if contrast == .increased {
                shape.strokeBorder(.secondary, lineWidth: 1)
            }
        }
        .padding(MenuBarOverflowController.shelfSurfaceInset)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: forwardingFeedback != nil)
        .coordinateSpace(name: "overflowShelf")
    }

    private var permissionHintText: String {
        if !hasScreenRecording && !hasAccessibility {
            return state.t("overflow.perm.hint_both")
        }
        if !hasScreenRecording {
            return state.t("overflow.perm.hint_screen")
        }
        return state.t("overflow.perm.hint_ax")
    }

    private func toolbarIconButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.readableSecondary)
                .frame(width: 26, height: 26)
                .interactiveRow(cornerRadius: 13)
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.90))
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct OverflowIconTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false
    let item: CapturedOverflowItem
    let onClick: (Bool, NSView, CGFloat) -> Void

    var body: some View {
        let tileWidth = min(max(item.snapshot.bounds.width, 28), 64)
        ZStack {
            if let img = item.image {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: tileWidth - 2, maxHeight: 22)
            } else if let appIcon = item.fallbackAppIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 19, height: 19)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            } else if let symbol = item.fallbackSymbolName {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.86))
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.readableSecondary)
            }
        }
        .accessibilityHidden(true)
        .frame(width: tileWidth, height: 28)
        .interactiveRow(cornerRadius: 9)
        .scaleEffect(isPressed && !reduceMotion ? 0.89 : 1.0)
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.28), value: isPressed)
        .overlay(
            OverflowClickCatcher(
                title: item.displayTitle,
                onPressChanged: { pressed in
                    if isPressed != pressed { isPressed = pressed }
                },
                onClick: onClick
            )
        )
        .help(item.displayTitle)
    }
}

private struct OverflowClickCatcher: NSViewRepresentable {
    let title: String
    let onPressChanged: (Bool) -> Void
    let onClick: (Bool, NSView, CGFloat) -> Void

    func makeNSView(context: Context) -> OverflowClickCatcherNSView {
        let view = OverflowClickCatcherNSView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: OverflowClickCatcherNSView, context: Context) {
        nsView.setAccessibilityLabel(title)
        nsView.onPressChanged = onPressChanged
        nsView.onClick = onClick
    }
}

@MainActor
private final class OverflowClickCatcherNSView: NSView {
    var onPressChanged: ((Bool) -> Void)?
    var onClick: ((Bool, NSView, CGFloat) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49: onClick?(event.modifierFlags.contains(.control), self, bounds.midX)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            onClick(false, self, self.bounds.midX)
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        onPressChanged?(true)
    }

    override func rightMouseDown(with event: NSEvent) {
        onPressChanged?(true)
    }

    override func mouseUp(with event: NSEvent) {
        onPressChanged?(false)
        finishClick(event, isRightClick: event.modifierFlags.contains(.control))
    }

    override func rightMouseUp(with event: NSEvent) {
        onPressChanged?(false)
        finishClick(event, isRightClick: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            onPressChanged?(false)
        }
    }

    private func finishClick(_ event: NSEvent, isRightClick: Bool) {
        // Start menu tracking or live reveal after the click has completed.
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onClick?(isRightClick, self, point.x)
    }
}
