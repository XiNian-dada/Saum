import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import ScreenCaptureKit
import SwiftUI
import SysPulseCore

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
    private enum ForwardingReveal {
        case barrier
        case full
    }

    private let state: AppState
    private weak var statusItem: NSStatusItem?
    private weak var barrierStatusItem: NSStatusItem?

    /// `(active, useFixedTimerAutoRestore)`
    var onRequestYieldSpace: ((Bool, Bool) -> Void)?
    /// Temporarily unfolds ONLY the `10_000pt` hide barrier without collapsing SysPulse into `>>`.
    var onRequestBarrierOnlyUnfold: ((Bool) -> Void)?
    var onOpenOverflowSettings: (() -> Void)?
    private var shelfAnchorX: CGFloat?
    private var closeButtonFrame: CGRect = .zero
    private var isSettingsPreview = false

    private var panel: NSPanel?
    private var forwardingTask: Task<Void, Never>?
    private var postClickRestoreTask: Task<Void, Never>?
    private var forwardingReveal: ForwardingReveal?
    private var forwardingFeedback: String?
    private var activeLoadTask: Task<Void, Never>?
    private var closeAnimTask: Task<Void, Never>?
    private var lastScan: ContinuousClock.Instant?
    private var lastScanScale: CGFloat?
    private var lastScanAppearance: NSAppearance.Name?
    private var isLoading = false
    private var inlineMenu: NSMenu?
    private var panelNeedsContentUpdate = false
    private var capturedItems: [CapturedOverflowItem] = []

    var isShown: Bool {
        closeAnimTask == nil && panel?.isVisible == true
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

    func verifyUnavailableTargetForBench() async -> Bool {
        guard isShown else { return false }
        let item = CapturedOverflowItem(
            snapshot: StatusBarWindowSnapshot(
                windowID: .max, ownerPID: getpid(), ownerName: "SysPulse",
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
        cancelForwarding()
        inlineMenu?.cancelTracking()
        shelfAnchorX = nil
        closeButtonFrame = .zero
        isSettingsPreview = asSettingsPreview
        forwardingFeedback = nil
        if closeAnimTask != nil { close() }
        refreshPermissionAndScreenInfo()
        if !state.hasScreenRecordingPermission && capturedItems.contains(where: { $0.image != nil })
            || !state.hasAccessibilityPermission && capturedItems.contains(where: { $0.axMenuBarItem != nil }) {
            capturedItems = []
            lastScan = nil
        }
        isLoading = capturedItems.isEmpty
        presentOrUpdatePanel()
        if takingKeyboardFocus { panel?.makeKey() }
        reloadItems()
    }

    func close(animated: Bool = false) {
        cancelForwarding()
        inlineMenu?.cancelTracking()
        activeLoadTask?.cancel()
        activeLoadTask = nil
        closeAnimTask?.cancel()
        closeAnimTask = nil

        guard let existingPanel = panel else { return }
        if animated && existingPanel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0)
                existingPanel.animator().alphaValue = 0.0
            }
            closeAnimTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self, self.panel === existingPanel else { return }
                existingPanel.orderOut(nil)
                existingPanel.contentViewController = nil
                self.panel = nil
                self.closeAnimTask = nil
            }
        } else {
            existingPanel.orderOut(nil)
            existingPanel.contentViewController = nil
            panel = nil
        }
    }

    func releaseIdleResources() {
        guard !isShown else { return }
        panel?.contentViewController = nil
        panel = nil
        capturedItems.removeAll(keepingCapacity: false)
        lastScan = nil
    }

    func tearDown() {
        close()
        releaseIdleResources()
    }

    // MARK: - Scanning & Offscreen SkyLight Composite Snapshot Pipeline

    private func reloadItems(force: Bool = false) {
        activeLoadTask?.cancel()
        activeLoadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.activeLoadTask = nil } }
            guard let screen = self.activeMenuBarScreen() else {
                self.capturedItems = []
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
            let sameRendering = scale == self.lastScanScale && appearance == self.lastScanAppearance
            if !force, sameRendering, let lastScan = self.lastScan,
               lastScan.duration(to: .now) < .seconds(3), snapshots == self.capturedItems.map(\.snapshot) {
                self.isLoading = false
                if snapshots.isEmpty { self.updatePanelContent() }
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

            self.capturedItems = zip(snapshots, owners).map { snapshot, owner in
                let cached = previous.first {
                    $0.id == snapshot.windowID && $0.snapshot.ownerPID == snapshot.ownerPID
                        && $0.snapshot.windowTitle == snapshot.windowTitle && $0.snapshot.bounds.size == snapshot.bounds.size
                        && (owner == nil || owner?.processIdentifier == $0.resolvedPID)
                }
                let image = images[snapshot.windowID].map { NSImage(cgImage: $0, size: snapshot.bounds.size) }
                    ?? (sameRendering && canCapture ? cached?.image : nil)
                let fallback = image == nil ? Self.resolveFallbackBadge(for: snapshot) : (nil, nil)
                return CapturedOverflowItem(snapshot: snapshot, image: image,
                    fallbackAppIcon: image == nil ? (owner?.icon ?? cached?.fallbackAppIcon ?? fallback.0) : nil,
                    fallbackSymbolName: fallback.1, resolvedAppName: cached?.resolvedAppName ?? owner?.localizedName,
                    resolvedPID: owner?.processIdentifier ?? cached?.resolvedPID,
                    axMenuBarItem: canResolve ? cached?.axMenuBarItem : nil)
            }
            self.isLoading = false
            self.updatePanelContent()

            let resolved = await extras
            guard !Task.isCancelled else { return }
            var matched = false
            for (index, item) in self.capturedItems.enumerated() {
                let copies = self.menuBarCopies(of: item.snapshot, in: windows)
                guard let extra = Self.matchExtraItem(for: item.snapshot, copies: copies, in: resolved, owner: owners[index]) else { continue }
                matched = true
                self.capturedItems[index] = CapturedOverflowItem(snapshot: item.snapshot, image: item.image,
                    fallbackAppIcon: item.image == nil ? (NSRunningApplication(processIdentifier: extra.pid)?.icon ?? item.fallbackAppIcon) : nil,
                    fallbackSymbolName: item.fallbackSymbolName, resolvedAppName: extra.appName,
                    resolvedPID: extra.pid, axMenuBarItem: extra.axItem)
            }
            self.lastScan = .now
            self.lastScanScale = scale
            self.lastScanAppearance = appearance
            if matched { self.updatePanelContent() }
        }
    }

    nonisolated private static func statusWindowsForShelf() async -> [StatusBarWindowSnapshot] {
        scanRawStatusWindows()
    }

    nonisolated private static func scanRawStatusWindows(windowID: CGWindowID? = nil) -> [StatusBarWindowSnapshot] {
        let options: CGWindowListOption = windowID == nil ? .optionAll : .optionIncludingWindow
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
            for child in children where axString(child, kAXRoleAttribute) != kAXPopoverRole as String {
                results.append(
                    ResolvedExtraItem(
                        pid: pid,
                        appName: bid == "com.apple.controlcenter" ? (axString(child, kAXDescriptionAttribute) ?? appName) : appName,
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

    // MARK: - Two-Tier Universal Item Activation

    private func currentWindow(for original: StatusBarWindowSnapshot) -> StatusBarWindowSnapshot? {
        Self.scanRawStatusWindows(windowID: original.windowID).first {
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
        if !isRightClick, let initialAXTarget, let destination {
            if Self.axString(initialAXTarget, kAXIdentifierAttribute) == "com.apple.menuextra.wifi" {
                openWiFiPanel(from: initialAXTarget, destination: destination, item: item)
                return
            }
            if presentMirroredMenu(for: item, target: initialAXTarget, at: destination) { return }
            var pid: pid_t = 0
            if AXUIElementGetPid(initialAXTarget, &pid) == .success,
               let app = NSRunningApplication(processIdentifier: pid),
               app.bundleIdentifier == "pro.betterdisplay.BetterDisplay", let executable = app.executableURL,
               let extras = Self.axElement(AXUIElementCreateApplication(pid), kAXExtrasMenuBarAttribute) {
                openBetterDisplayPanel(executable: executable, extras: extras, destination: destination, item: item)
                return
            }
        }

        activateViaReveal(
            item: item, initialWindow: initialWindow, initialAXTarget: initialAXTarget,
            isRightClick: isRightClick, destination: destination
        )
    }

    private func presentMirroredMenu(for item: CapturedOverflowItem, target: AXUIElement, at destination: PanelAnchor) -> Bool {
        guard let panel, panel.isVisible, let content = panel.contentView else { return false }
        let proxy = OverflowAXMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"))
        guard let menu = Self.buildMirroredMenu(from: target, proxy: proxy) else { return false }

        restoreForwardingReveal()
        inlineMenu = menu
        let shelfBottom = panel.convertPoint(fromScreen: NSPoint(x: destination.point.x, y: panel.frame.minY - 4))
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
                close(animated: true)
                return true
            }
        }
        if proxy.requestedNativeMenu, let window = currentWindow(for: item.snapshot) {
            forwardingTask?.cancel()
            activateViaReveal(item: item, initialWindow: window, initialAXTarget: target, isRightClick: false,
                              destination: destination, retryMirror: false)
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
            }
        }
        if panelNeedsContentUpdate {
            updatePanelContent()
        }
        return true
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

        func clickPoint(_ current: StatusBarWindowSnapshot?) -> CGPoint? {
            MenuBarOverflowPlanner.nativeClickPoint(
                original: original,
                current: current,
                displayBounds: displayBounds,
                notchRightEdge: notchRightEdge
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
                    if let current = self.currentWindow(for: original), clickPoint(current) != nil {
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
            if clickPoint(target) == nil {
                if self.barrierStatusItem != nil && self.state.hideBarrierPlacedSafely,
                   let unfold = self.onRequestBarrierOnlyUnfold {
                    self.forwardingReveal = .barrier
                    unfold(true)
                    target = await waitForSettledWindow(timeout: .milliseconds(320))
                }
                guard !Task.isCancelled else { return }

                if clickPoint(target) == nil, !self.state.isYieldingMenuBarSpace,
                   let yield = self.onRequestYieldSpace {
                    self.forwardingReveal = .full
                    yield(true, false)
                    target = await waitForSettledWindow(timeout: .milliseconds(480))
                }
                guard !Task.isCancelled else { return }
            }

            guard self.activeMenuBarScreen()?.frame == screenFrame,
                  let finalWindow = target,
                  let point = clickPoint(finalWindow) else {
                self.restoreForwardingReveal()
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }

            let windows = Self.scanRawStatusWindows()
            let copies = self.menuBarCopies(of: finalWindow, in: windows)
            let identifiedOwner = Self.applicationIdentified(by: [finalWindow] + copies)
            let resolvedPID = identifiedOwner?.processIdentifier ?? item.resolvedPID
            let primaryPIDs: Set<pid_t> = {
                if let resolvedPID, resolvedPID != finalWindow.ownerPID {
                    return [resolvedPID]
                }
                return [finalWindow.ownerPID]
            }()
            let proxyPID: pid_t? = primaryPIDs.contains(finalWindow.ownerPID) ? nil : finalWindow.ownerPID
            let didReveal = self.forwardingReveal != nil
            let axTarget = didReveal && Self.hasAccessibilityPermission
                ? self.currentMenuBarItem(for: item, in: windows)
                : initialAXTarget
            if retryMirror, didReveal, !isRightClick, let axTarget, let destination,
               self.presentMirroredMenu(for: item, target: axTarget, at: destination) {
                if !Task.isCancelled { self.restoreForwardingReveal() }
                return
            }
            let baselineOnScreenIDs = Self.currentOnScreenWindowIDs(excludingPID: getpid())

            @MainActor
            func clickNativeIcon() async -> Bool {
                await self.postNativeClick(at: point, windowID: finalWindow.windowID, isRightClick: isRightClick) {
                    self.activeMenuBarScreen()?.frame == screenFrame
                        && clickPoint(self.currentWindow(for: original)) == point
                }
            }

            // Once exposed, click custom popovers directly. Electron status items often need AXPress.
            let electron = Self.isElectronApp(pid: resolvedPID ?? finalWindow.ownerPID)
            let clickFirst = didReveal && !electron && !isRightClick && CGPreflightPostEventAccess()
            var activated = false
            if clickFirst { activated = await clickNativeIcon() }
            guard !Task.isCancelled else { return }
            if !activated, let axTarget,
               let status = Self.performNativeAXAction(on: axTarget, isRightClick: isRightClick),
               status == .success || status == .cannotComplete {
                activated = !isRightClick && electron && status == .success
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(160))
                while !activated {
                    activated = Self.openedInterface(primaryPIDs: primaryPIDs, proxyPID: proxyPID,
                                                     baselineOnScreenIDs: baselineOnScreenIDs) != nil
                    if activated || ContinuousClock.now >= deadline { break }
                    try? await Task.sleep(for: .milliseconds(15))
                    guard !Task.isCancelled else { return }
                }
            }
            if !activated && !clickFirst { activated = await clickNativeIcon() }
            guard !Task.isCancelled else { return }
            guard activated else {
                self.restoreForwardingReveal()
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }

            if !Task.isCancelled, self.forwardingReveal != nil || destination != nil {
                self.finishNativeHandoff(
                    primaryPIDs: primaryPIDs,
                    proxyPID: proxyPID,
                    baselineOnScreenIDs: baselineOnScreenIDs,
                    itemBounds: finalWindow.bounds, destination: destination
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
        primaryPIDs: Set<pid_t>, proxyPID: pid_t?, baselineOnScreenIDs: Set<UInt32>, anchoredTo itemBounds: CGRect? = nil
    ) -> (pid: pid_t, frame: CGRect)? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? UInt32,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict),
                  MenuBarOverflowPlanner.isOpenedInterfaceWindow(
                    windowID: id, ownerPID: pid, layer: layer, bounds: frame,
                    baselineOnScreenIDs: baselineOnScreenIDs, primaryPIDs: primaryPIDs,
                    proxyPID: proxyPID, anchoredTo: itemBounds
                  ) else { continue }
            return (pid, frame)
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
        let available = MenuBarOverflowPlanner.areaBelowShelf(cocoaToQuartz(window.frame), on: cocoaToQuartz(screen.visibleFrame))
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

    // BetterDisplay publishes its menu as a sibling of the status item, outside AXWindows.
    private func openBetterDisplayPanel(executable: URL, extras: AXUIElement, destination: PanelAnchor, item: CapturedOverflowItem) {
        AXUIElementSetMessagingTimeout(extras, 0.06)
        func popover() -> AXUIElement? {
            let panels = Self.axChildren(extras).filter { Self.axString($0, kAXRoleAttribute) == kAXPopoverRole as String }
            return panels.count == 1 ? panels[0] : nil
        }
        if let existing = popover(), Self.place(existing, at: destination, centered: true) { return }
        forwardingTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            // Observe while the documented CLI request is in flight so we can position the first visible frame.
            async let request = CommandRunner.run(executable: executable.path, arguments: ["set", "-appMenu=on"],
                                                  timeout: 0.8, maxOutputBytes: 1024, qos: .userInitiated)
            var deadline = ContinuousClock.now.advanced(by: .milliseconds(850))
            var sawPopover = false
            var stableSince: ContinuousClock.Instant?
            var previousSize: CGSize?
            repeat {
                guard !Task.isCancelled else { return }
                if let panel = popover(), let frame = Self.axRect(of: panel), !frame.isEmpty {
                    if !sawPopover { deadline = .now.advanced(by: .milliseconds(420)) }
                    sawPopover = true
                    // AppKit may overwrite a successful AX move on the next frame of its opening animation.
                    let origin = MenuBarOverflowPlanner.panelOrigin(at: destination.point, size: frame.size,
                                                                    visibleBounds: destination.visibleBounds, centered: true)
                    if abs(frame.minX - origin.x) > 1 || abs(frame.minY - origin.y) > 1 {
                        stableSince = nil
                        _ = Self.place(panel, at: destination, centered: true)
                    } else if previousSize != frame.size || stableSince == nil {
                        stableSince = .now
                    } else if let stableSince, stableSince.duration(to: .now) >= .milliseconds(50) { break }
                    previousSize = frame.size
                } else if sawPopover {
                    break // The user dismissed it.
                }
                try? await Task.sleep(for: .milliseconds(12))
            } while ContinuousClock.now < deadline
            _ = await request
            guard !Task.isCancelled else { return }
            self.forwardingTask = nil
            // A visible panel already handled the click, even if this version refuses AX positioning.
            if sawPopover { return }
            guard let fresh = self.currentWindow(for: item.snapshot) else {
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }
            self.activateViaReveal(item: item, initialWindow: fresh, initialAXTarget: nil,
                                   isRightClick: false, destination: destination, retryMirror: false)
        }
    }

    // Control Center exposes Wi-Fi as a live window, even when its menu extra is behind the barrier.
    private func openWiFiPanel(from target: AXUIElement, destination: PanelAnchor, item: CapturedOverflowItem) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(target, &pid) == .success,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.controlcenter" else {
            showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }
        func wifiWindow() -> (window: AXUIElement, content: CGRect)? {
            for window in Self.windows(of: pid) {
                for group in Self.axChildren(window) {
                    let controls = Self.axChildren(group)
                    guard controls.contains(where: { Self.axString($0, kAXIdentifierAttribute) == "wifi-header" }) else { continue }
                    // Tahoe's hosting window includes a large transparent margin around the controls.
                    let bounds = controls.compactMap(Self.axRect).reduce(CGRect.null) { $0.union($1) }
                    if !bounds.isEmpty {
                        // The card extends above the Wi-Fi switch and below the last button.
                        return (window, bounds.insetBy(dx: 0, dy: -12))
                    }
                }
            }
            return nil
        }
        forwardingTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard self.panel?.isVisible == true else { self.forwardingTask = nil; return }
            if let existing = wifiWindow(), Self.place(existing.window, at: destination, content: existing.content) {
                self.forwardingTask = nil
                return
            }
            let result = Self.performNativeAXAction(on: target, isRightClick: false)
            if result == .success || result == .cannotComplete {
                for _ in 0..<20 {
                    guard !Task.isCancelled else { return }
                    if let window = wifiWindow() {
                        if Self.place(window.window, at: destination, content: window.content) {
                            self.forwardingTask = nil
                            return
                        }
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            // Dismiss only the identified Wi-Fi window before handing off to its visible native icon.
            if wifiWindow() != nil { _ = Self.performNativeAXAction(on: target, isRightClick: false) }
            guard !Task.isCancelled else { return }
            self.forwardingTask = nil
            guard let fresh = self.currentWindow(for: item.snapshot) else {
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }
            self.activateViaReveal(item: item, initialWindow: fresh, initialAXTarget: nil,
                                   isRightClick: false, destination: nil, retryMirror: false)
        }
    }

    private func finishNativeHandoff(primaryPIDs: Set<pid_t>, proxyPID: pid_t?,
                                     baselineOnScreenIDs: Set<UInt32>, itemBounds: CGRect, destination: PanelAnchor?) {
        postClickRestoreTask?.cancel()
        postClickRestoreTask = Task { [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(550))
            while !Task.isCancelled, let self {
                if let (pid, frame) = Self.openedInterface(primaryPIDs: primaryPIDs, proxyPID: proxyPID,
                                                           baselineOnScreenIDs: baselineOnScreenIDs, anchoredTo: itemBounds) {
                    if let destination, primaryPIDs.contains(pid), Self.hasAccessibilityPermission {
                        // During opening, the composited window may still be smaller than the final AXPopover.
                        let app = AXUIElementCreateApplication(pid)
                        AXUIElementSetMessagingTimeout(app, 0.06)
                        var hit: AXUIElement?
                        let x = Float(frame.midX), y = Float(frame.midY)
                        if AXUIElementCopyElementAtPosition(app, x, y, &hit) == .success, let hit {
                            let popover = Self.axElement(hit, kAXWindowAttribute) ?? hit
                            if Self.axString(popover, kAXRoleAttribute) == kAXPopoverRole as String,
                               Self.place(popover, at: destination, centered: true) {
                                self.restoreForwardingReveal()
                                return
                            }
                        }
                        let matches = Self.windows(of: pid).filter { candidate in
                            guard let rect = Self.axRect(of: candidate) else { return false }
                            return abs(rect.minX - frame.minX) < 2 && abs(rect.minY - frame.minY) < 2
                                && abs(rect.width - frame.width) < 2 && abs(rect.height - frame.height) < 2
                        }
                        if matches.count == 1 { _ = Self.place(matches[0], at: destination) }
                    }
                    self.restoreForwardingReveal()
                    return
                }
                if ContinuousClock.now >= deadline { self.restoreForwardingReveal(); return }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }

    private func cancelForwarding() {
        forwardingTask?.cancel()
        forwardingTask = nil
        restoreForwardingReveal()
    }

    private func restoreForwardingReveal() {
        postClickRestoreTask?.cancel()
        postClickRestoreTask = nil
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

    private func presentOrUpdatePanel() {
        let wasVisible = panel?.isVisible ?? false
        let p = ensurePanel()
        updatePanelContent()
        positionPanel(p)
        if !wasVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            p.alphaValue = 0.0
            p.orderFrontRegardless()
            if let layer = p.contentView?.layer {
                layer.removeAnimation(forKey: "bartenderEntrance")
                let cx = layer.bounds.width * 0.5
                let topY = layer.bounds.height
                var from = CATransform3DIdentity
                from = CATransform3DTranslate(from, cx, topY, 0)
                from = CATransform3DScale(from, 0.965, 0.965, 1.0)
                from = CATransform3DTranslate(from, -cx, -topY + 8.0, 0)

                let anim = CABasicAnimation(keyPath: "transform")
                anim.fromValue = NSValue(caTransform3D: from)
                anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                anim.duration = 0.24
                anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                layer.add(anim, forKey: "bartenderEntrance")
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                p.animator().alphaValue = 1.0
            }
        } else {
            p.alphaValue = 1.0
            p.orderFrontRegardless()
        }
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
        p.barTitle = state.t("settings.section.shelf")
        p.setAccessibilityRole(.window)
        p.setAccessibilityIdentifier("SysPulseOverflowBar")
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
            onClose: { [weak self] in self?.close(animated: true) },
            onCloseButtonFrameChange: { [weak self] frame in self?.closeButtonFrame = frame },
            onYieldNativeBar: { [weak self] in
                self?.cancelForwarding()
                self?.onRequestYieldSpace?(true, true)
            },
            onRefresh: { [weak self] in
                guard let self else { return }
                self.forwardingFeedback = nil
                self.reloadItems(force: true)
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                if self.isSettingsPreview { self.close() }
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
            p.contentViewController = hosting
        }
        p.recalculateKeyViewLoop()
        let fitting = hosting.view.fittingSize
        let width = min(max(fitting.width, 200), min(760, (activeMenuBarScreen()?.visibleFrame.width ?? 780) - 20))
        let height = min(max(fitting.height, 36), 170)
        p.setContentSize(NSSize(width: width, height: height))
        positionPanel(p)
    }

    private func positionPanel(_ panel: NSPanel) {
        guard let screen = activeMenuBarScreen() else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let mouse = NSEvent.mouseLocation

        // Anchor horizontally under the cursor when invoked along the menu bar (matching Bartender 6 feel),
        // falling back cleanly to the SysPulse status item center when triggered from Settings/benchmarks.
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
        panel.setFrameOrigin(NSPoint(x: clampedX, y: topY))
    }

    // MARK: - Coordinate Helpers

    private func activeMenuBarScreen() -> NSScreen? {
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
    var barTitle: String = ""
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override var canBecomeKey: Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .window }
    override func accessibilityTitle() -> String? { barTitle }
}

private struct OverflowShelfPanelView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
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
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if isLoading && items.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                    Text(state.t("overflow.loading"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.readableSecondary)
                } else if items.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.green)
                    Text(state.t("overflow.empty"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.readableSecondary)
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
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: min(590, items.reduce(CGFloat(1)) { $0 + min(max($1.snapshot.bounds.width, 28), 64) + 3 }),
                           height: 30)
                }

                Divider()
                    .frame(height: 16)
                    .accessibilityHidden(true)

                HStack(spacing: 2) {
                    toolbarIconButton(
                        symbol: "arrow.left.to.line",
                        help: state.t("overflow.action.yield_native"),
                        action: onYieldNativeBar
                    )
                    toolbarIconButton(
                        symbol: "arrow.clockwise",
                        help: state.t("overflow.action.refresh"),
                        action: onRefresh
                    )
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
                .buttonStyle(.plain)
                .help(state.t("overflow.action.close"))
                .accessibilityLabel(state.t("overflow.action.close"))
                .accessibilityIdentifier("SysPulseOverflowClose")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("overflowShelf")) } action: { frame in
                    onCloseButtonFrameChange(frame)
                }
            }

            if let forwardingFeedback {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(forwardingFeedback)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(state.t("overflow.action.yield_native"), action: onYieldNativeBar)
                        .compactPillButton(.neutral)
                        .fixedSize()
                }
                .font(.system(size: 11))
            }

            if !hasScreenRecording || !hasAccessibility {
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
                .padding(.top, 2)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, isSlimCapsule ? 7 : 12)
        .padding(.vertical, isSlimCapsule ? 4 : 8)
        .background {
            let shape = RoundedRectangle(cornerRadius: isSlimCapsule ? 19 : 16, style: .continuous)
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                Color.clear.liquidGlassSurface(in: shape)
            }
            if contrast == .increased {
                shape.strokeBorder(.secondary, lineWidth: 1)
            }
        }
        .padding(4)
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
                .frame(width: 24, height: 24)
                .interactiveRow(cornerRadius: 8)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct OverflowIconTile: View {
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
        .frame(width: tileWidth, height: 26)
        .interactiveRow(cornerRadius: 8)
        .overlay(
            OverflowClickCatcher(title: item.displayTitle, onClick: onClick)
        )
        .help(item.displayTitle)
    }
}

private struct OverflowClickCatcher: NSViewRepresentable {
    let title: String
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
        nsView.onClick = onClick
    }
}

@MainActor
private final class OverflowClickCatcherNSView: NSView {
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

    override func mouseDown(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        finishClick(event, isRightClick: event.modifierFlags.contains(.control))
    }

    override func rightMouseUp(with event: NSEvent) {
        finishClick(event, isRightClick: true)
    }

    private func finishClick(_ event: NSEvent, isRightClick: Bool) {
        // Start menu tracking or live reveal after the click has completed.
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onClick?(isRightClick, self, point.x)
    }
}
