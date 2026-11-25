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
private final class OverflowAXMenuActionProxy: NSObject {
    private var mapping: [ObjectIdentifier: AXUIElement] = [:]
    private(set) var didInvoke = false
    private(set) var didFail = false

    func register(_ menuItem: NSMenuItem, axElement: AXUIElement) {
        mapping[ObjectIdentifier(menuItem)] = axElement
    }

    @objc func invoke(_ sender: NSMenuItem) {
        didInvoke = true
        guard let axEl = mapping[ObjectIdentifier(sender)] else {
            didFail = true
            return
        }
        let err = AXUIElementPerformAction(axEl, kAXPressAction as CFString)
        if err == .actionUnsupported {
            didFail = AXUIElementPerformAction(axEl, kAXPickAction as CFString) != .success
        } else {
            didFail = err != .success
        }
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
    var tracksExternalDismissal = true
    private var isSettingsPreview = false

    private var panel: NSPanel?
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private var postClickRestoreTask: Task<Void, Never>?
    private var forwardingTask: Task<Void, Never>?
    private var forwardingReveal: ForwardingReveal?
    private var forwardingFeedback: String?
    private var activeLoadTask: Task<Void, Never>?
    private var closeAnimTask: Task<Void, Never>?
    private var cachedImages: [UInt32: (image: NSImage, capturedAt: Date)] = [:]
    private var isLoading = false
    private var isShowingInlineMenu = false
    private var capturedItems: [CapturedOverflowItem] = []

    var isShown: Bool {
        panel?.isVisible ?? false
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
        forwardNativeClick(to: item, isRightClick: false)
        await forwardingTask?.value
        return isShown && forwardingFeedback == state.f("overflow.feedback.native_click_unavailable", item.displayTitle)
    }

    func show(takingKeyboardFocus: Bool = false, asSettingsPreview: Bool = false) {
        cancelForwarding()
        isSettingsPreview = asSettingsPreview
        forwardingFeedback = nil
        closeAnimTask?.cancel()
        closeAnimTask = nil
        refreshPermissionAndScreenInfo()
        isLoading = true
        presentOrUpdatePanel()
        if takingKeyboardFocus { panel?.makeKey() }
        installDismissMonitors()
        reloadItems()
    }

    func close(animated: Bool = false) {
        if forwardingTask != nil {
            cancelForwarding()
        }
        activeLoadTask?.cancel()
        activeLoadTask = nil
        closeAnimTask?.cancel()
        closeAnimTask = nil
        removeDismissMonitors()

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
        cachedImages.removeAll(keepingCapacity: false)
    }

    func tearDown() {
        cancelForwarding()
        close(animated: false)
        releaseIdleResources()
    }

    // MARK: - Scanning & Offscreen SkyLight Composite Snapshot Pipeline

    private func reloadItems() {
        activeLoadTask?.cancel()
        activeLoadTask = Task { [weak self] in
            guard let self else { return }

            guard let screen = self.activeMenuBarScreen() else {
                self.capturedItems = []
                self.isLoading = false
                self.updatePanelContent()
                return
            }

            let snapshots = self.scanOverflowSnapshots(on: screen)
            guard !Task.isCancelled else { return }

            let hasScreenRec = Self.hasScreenRecordingPermission
            self.state.hasScreenRecordingPermission = hasScreenRec

            let now = Date()
            let hasWarmCache = snapshots.contains { snap in
                if let cached = self.cachedImages[snap.windowID],
                   now.timeIntervalSince(cached.capturedAt) < 300 {
                    return true
                }
                return false
            }

            if hasWarmCache && !snapshots.isEmpty {
                let warmExtras = Self.resolveExtraMenuBarItems()
                self.capturedItems = self.buildCapturedItems(
                    from: snapshots,
                    freshImagesByID: [:],
                    resolvedExtras: warmExtras,
                    now: now
                )
                self.isLoading = false
                self.updatePanelContent()
            } else {
                self.isLoading = true
                self.updatePanelContent()
            }

            var imagesByID: [UInt32: NSImage] = [:]
            if hasScreenRec && !snapshots.isEmpty {
                let scale = max(1.0, screen.backingScaleFactor)
                let cgImagesByID = await Task.detached(priority: .userInitiated) {
                    await Self.captureCGImages(for: snapshots, scale: scale)
                }.value
                guard !Task.isCancelled else { return }
                imagesByID.reserveCapacity(cgImagesByID.count)
                for snap in snapshots {
                    if let cg = cgImagesByID[snap.windowID] {
                        imagesByID[snap.windowID] = NSImage(cgImage: cg, size: snap.bounds.size)
                    }
                }
            }

            guard !Task.isCancelled else { return }
            let resolvedExtras = Self.resolveExtraMenuBarItems()
            let refreshedAt = Date()
            let built = self.buildCapturedItems(
                from: snapshots,
                freshImagesByID: imagesByID,
                resolvedExtras: resolvedExtras,
                now: refreshedAt
            )

            self.capturedItems = built
            self.isLoading = false
            self.updatePanelContent()
        }
    }

    private func buildCapturedItems(
        from snapshots: [StatusBarWindowSnapshot],
        freshImagesByID: [UInt32: NSImage],
        resolvedExtras: [ResolvedExtraItem],
        now: Date
    ) -> [CapturedOverflowItem] {
        var built: [CapturedOverflowItem] = []
        built.reserveCapacity(snapshots.count)
        for snap in snapshots {
            let matchedExtra = Self.matchExtraItem(for: snap, in: resolvedExtras)
            let resolved: NSImage?
            if let fresh = freshImagesByID[snap.windowID] {
                self.cachedImages[snap.windowID] = (fresh, now)
                resolved = fresh
            } else if let cached = self.cachedImages[snap.windowID],
                      now.timeIntervalSince(cached.capturedAt) < 300 {
                resolved = cached.image
            } else {
                resolved = nil
            }
            let fallback: (NSImage?, String?) = {
                if resolved != nil { return (nil, nil) }
                if let appIcon = matchedExtra?.appIcon { return (appIcon, nil) }
                return Self.resolveFallbackBadge(for: snap)
            }()
            built.append(
                CapturedOverflowItem(
                    snapshot: snap,
                    image: resolved,
                    fallbackAppIcon: fallback.0,
                    fallbackSymbolName: fallback.1,
                    resolvedAppName: matchedExtra?.appName,
                    resolvedPID: matchedExtra?.pid,
                    axMenuBarItem: matchedExtra?.axItem
                )
            )
        }
        return built
    }

    private func scanRawStatusWindows() -> [StatusBarWindowSnapshot] {
        guard let rawList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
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

    private func scanOverflowSnapshots(on screen: NSScreen) -> [StatusBarWindowSnapshot] {
        let all = scanRawStatusWindows()
        let displayQuartz = cocoaToQuartz(screen.frame)
        var excluded: [CGRect] = []
        if let mainFrame = statusItem?.button?.window?.frame {
            excluded.append(cocoaToQuartz(mainFrame))
        }
        if let barrierFrame = barrierStatusItem?.button?.window?.frame {
            excluded.append(cocoaToQuartz(barrierFrame))
        }
        return MenuBarOverflowPlanner.selectOverflowWindows(
            from: all,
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
        let isSystemHost = lowerOwner.contains("controlcenter")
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
        let appIcon: NSImage?
        let frame: CGRect
        let axItem: AXUIElement
    }

    /// Resolves real owning apps and live `AXMenuBarItem` elements for status bar items (essential on macOS 26 where
    /// `CGWindowListCopyWindowInfo` attributes all third-party status windows to `ControlCenter`).
    private static func resolveExtraMenuBarItems() -> [ResolvedExtraItem] {
        guard hasAccessibilityPermission else { return [] }
        let ownPID = getpid()
        var results: [ResolvedExtraItem] = []
        results.reserveCapacity(16)

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 0, pid != ownPID else { continue }
            let bid = app.bundleIdentifier ?? ""
            if bid == "com.apple.controlcenter" || bid == "com.apple.systemuiserver" {
                continue
            }

            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.03)

            var mbRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXExtrasMenuBarAttribute as CFString, &mbRef) == .success,
                  let mb = mbRef, CFGetTypeID(mb) == AXUIElementGetTypeID() else {
                continue
            }
            var chRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(mb as! AXUIElement, kAXChildrenAttribute as CFString, &chRef) == .success,
                  let children = chRef as? [AXUIElement], !children.isEmpty else {
                continue
            }

            let appName = app.localizedName ?? bid
            let appIcon: NSImage? = app.icon.map { src in
                let copy = (src.copy() as? NSImage) ?? src
                copy.size = NSSize(width: 20, height: 20)
                return copy
            }

            for child in children {
                guard let rect = axRect(of: child),
                      rect.width >= 4, rect.width <= 420,
                      rect.minY >= -8, rect.minY <= 60 else {
                    continue
                }
                results.append(
                    ResolvedExtraItem(
                        pid: pid,
                        appName: appName,
                        appIcon: appIcon,
                        frame: rect,
                        axItem: child
                    )
                )
            }
        }
        return results
    }

    private static func matchExtraItem(
        for snap: StatusBarWindowSnapshot,
        in extras: [ResolvedExtraItem]
    ) -> ResolvedExtraItem? {
        let owner = NSRunningApplication(processIdentifier: snap.ownerPID)?.bundleIdentifier
        let isProxy = owner == "com.apple.controlcenter" || owner == "com.apple.systemuiserver"
        let matches = extras.filter {
            ($0.pid == snap.ownerPID || isProxy) && framesMatch($0.frame, snap.bounds)
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func framesMatch(_ axFrame: CGRect, _ windowFrame: CGRect) -> Bool {
        abs(axFrame.midX - windowFrame.midX) <= 6
            && abs(axFrame.minY - windowFrame.minY) <= 4
            && abs(axFrame.width - windowFrame.width) <= 12
    }

    private static func axRect(of element: AXUIElement) -> CGRect? {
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

    private static func axString(_ element: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func axBool(_ element: AXUIElement, _ attr: String, default fallback: Bool) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else { return fallback }
        if let num = ref as? NSNumber { return num.boolValue }
        return fallback
    }

    /// Builds a native macOS `NSMenu` mirroring the target status bar item's live `AXMenu` hierarchy
    /// (titles, separators, disabled status rows, checkmarks, and submenus). Returns `nil` for custom-popover apps.
    private static func buildMirroredMenu(
        from axMenuBarItem: AXUIElement,
        proxy: OverflowAXMenuActionProxy
    ) -> NSMenu? {
        AXUIElementSetMessagingTimeout(axMenuBarItem, 0.08)
        var chRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axMenuBarItem, kAXChildrenAttribute as CFString, &chRef) == .success,
              let children = chRef as? [AXUIElement] else {
            return nil
        }
        guard let axMenu = children.first(where: { axString($0, kAXRoleAttribute) == (kAXMenuRole as String) }) else {
            return nil
        }
        let menu = populateMenu(from: axMenu, proxy: proxy, depth: 0)
        guard menu.items.contains(where: { !$0.isSeparatorItem }) else {
            return nil
        }
        return menu
    }

    private static func populateMenu(
        from axMenu: AXUIElement,
        proxy: OverflowAXMenuActionProxy,
        depth: Int
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard depth <= 3 else { return menu }

        var chRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axMenu, kAXChildrenAttribute as CFString, &chRef) == .success,
              let items = chRef as? [AXUIElement] else {
            return menu
        }

        for axChild in items.prefix(48) {
            let role = axString(axChild, kAXRoleAttribute)
            guard role == (kAXMenuItemRole as String) else { continue }

            let title = axString(axChild, kAXTitleAttribute) ?? ""
            var subMenuElement: AXUIElement?
            var subChRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axChild, kAXChildrenAttribute as CFString, &subChRef) == .success,
               let subCh = subChRef as? [AXUIElement] {
                subMenuElement = subCh.first(where: { axString($0, kAXRoleAttribute) == (kAXMenuRole as String) })
            }

            if title.isEmpty && subMenuElement == nil {
                if !menu.items.isEmpty && !(menu.items.last?.isSeparatorItem ?? false) {
                    menu.addItem(.separator())
                }
                continue
            }

            let enabled = axBool(axChild, kAXEnabledAttribute, default: true)
            let nsItem = NSMenuItem(
                title: title,
                action: subMenuElement == nil ? #selector(OverflowAXMenuActionProxy.invoke(_:)) : nil,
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
                let sub = populateMenu(from: subEl, proxy: proxy, depth: depth + 1)
                if !sub.items.isEmpty {
                    nsItem.submenu = sub
                }
            } else {
                nsItem.target = proxy
                proxy.register(nsItem, axElement: axChild)
            }
            menu.addItem(nsItem)
        }

        while menu.items.last?.isSeparatorItem == true {
            menu.removeItem(at: menu.items.count - 1)
        }
        return menu
    }

    // MARK: - Click Forwarding

    private func forwardClick(to item: CapturedOverflowItem, isRightClick: Bool, anchorView: NSView?) {
        guard isShown, !isShowingInlineMenu else { return }
        cancelForwarding()

        guard Self.hasAccessibilityPermission else {
            showForwardingFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }

        // AXChildren exposes one menu hierarchy, regardless of the input button.
        if !isRightClick, let anchorView, anchorView.window === panel,
           let axItem = item.axMenuBarItem, let axFrame = Self.axRect(of: axItem),
           let current = currentWindow(for: item.snapshot),
           Self.framesMatch(axFrame, current.bounds) {
            let proxy = OverflowAXMenuActionProxy()
            if let menu = Self.buildMirroredMenu(from: axItem, proxy: proxy) {
                isShowingInlineMenu = true
                removeDismissMonitors()
                _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -10), in: anchorView)
                isShowingInlineMenu = false

                if proxy.didFail {
                    showForwardingFeedback("overflow.feedback.menu_action_failed", for: item)
                    if isShown { installDismissMonitors() }
                } else if proxy.didInvoke || (panel?.isKeyWindow != true && panel?.frame.contains(NSEvent.mouseLocation) == false) {
                    close(animated: true)
                } else if isShown {
                    installDismissMonitors()
                }
                return
            }
        }

        forwardNativeClick(to: item, isRightClick: isRightClick)
    }

    private func currentWindow(for original: StatusBarWindowSnapshot) -> StatusBarWindowSnapshot? {
        scanRawStatusWindows().first {
            $0.windowID == original.windowID && $0.ownerPID == original.ownerPID
        }
    }

    private func forwardNativeClick(to item: CapturedOverflowItem, isRightClick: Bool) {
        guard let screen = activeMenuBarScreen(), CGPreflightPostEventAccess() else {
            showForwardingFeedback("overflow.feedback.native_click_unavailable", for: item)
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

            @MainActor
            func waitForSettledWindow(attempts: Int) async -> StatusBarWindowSnapshot? {
                var previousFrame: CGRect?
                var stableSamples = 0
                for _ in 0..<attempts {
                    try? await Task.sleep(for: .milliseconds(20))
                    guard !Task.isCancelled else { return nil }
                    let current = self.currentWindow(for: original)
                    guard let current, clickPoint(current) != nil else {
                        previousFrame = nil
                        stableSamples = 0
                        continue
                    }
                    stableSamples = current.bounds == previousFrame ? stableSamples + 1 : 1
                    if stableSamples == 3 { return current }
                    previousFrame = current.bounds
                }
                return nil
            }

            var target = self.currentWindow(for: original)
            if clickPoint(target) == nil, target != nil {
                if self.barrierStatusItem != nil && self.state.hideBarrierPlacedSafely,
                   let unfold = self.onRequestBarrierOnlyUnfold {
                    self.forwardingReveal = .barrier
                    unfold(true)
                    target = await waitForSettledWindow(attempts: 15)
                }
                guard !Task.isCancelled else { return }

                if clickPoint(target) == nil, !self.state.isYieldingMenuBarSpace,
                   let yield = self.onRequestYieldSpace {
                    self.forwardingReveal = .full
                    yield(true, false)
                    target = await waitForSettledWindow(attempts: 25)
                }
                guard !Task.isCancelled else { return }

                if target != nil {
                    // Allow Control Center to synchronize the newly revealed item's frame with its owner.
                    try? await Task.sleep(for: .milliseconds(140))
                    guard !Task.isCancelled else { return }
                    let current = self.currentWindow(for: original)
                    target = current?.bounds == target?.bounds ? current : nil
                }
            }

            self.forwardingTask = nil
            guard self.activeMenuBarScreen()?.frame == screenFrame,
                  let point = clickPoint(target),
                  let events = Self.nativeClickEvents(at: point, isRightClick: isRightClick) else {
                self.restoreForwardingReveal()
                self.showForwardingFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }

            let pids = Set([original.ownerPID, item.resolvedPID].compactMap { $0 })
            let existingWindows = self.forwardingReveal == nil ? [] : Self.popoverWindowIDs(for: pids)
            self.close()
            events.down.post(tap: .cgSessionEventTap)
            events.up.post(tap: .cgSessionEventTap)
            if self.forwardingReveal != nil {
                self.armPostClickRestore(for: pids, excluding: existingWindows)
            }
        }
    }

    private static func nativeClickEvents(at point: CGPoint, isRightClick: Bool) -> (down: CGEvent, up: CGEvent)? {
        let button: CGMouseButton = isRightClick ? .right : .left
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(mouseEventSource: source, mouseType: isRightClick ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: point, mouseButton: button),
              let up = CGEvent(mouseEventSource: source, mouseType: isRightClick ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: point, mouseButton: button) else {
            return nil
        }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        return (down, up)
    }

    private func showForwardingFeedback(_ key: String, for item: CapturedOverflowItem) {
        forwardingFeedback = state.f(key, item.displayTitle)
        if isShown { updatePanelContent() }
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
        case .barrier: onRequestBarrierOnlyUnfold?(false)
        case .full: onRequestYieldSpace?(false, false)
        case nil: break
        }
    }

    private static func popoverWindowIDs(for pids: Set<Int32>) -> Set<UInt32> {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return Set(windows.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  let number = window[kCGWindowNumber as String] as? UInt32,
                  let info = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: info),
                  frame.width >= 36, frame.height >= 28 else { return nil }
            return number
        })
    }

    private func armPostClickRestore(for pids: Set<Int32>, excluding existingWindows: Set<UInt32>) {
        postClickRestoreTask = Task { [weak self] in
            // New windows from the selected item can outlive multiple clicks and key presses inside them.
            var observedPopup = false
            var missingSamples = 0
            for sample in 1...240 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                let hasPopup = !Self.popoverWindowIDs(for: pids).subtracting(existingWindows).isEmpty
                if hasPopup {
                    observedPopup = true
                    missingSamples = 0
                } else {
                    missingSamples += 1
                    if (observedPopup && missingSamples >= 2) || (!observedPopup && sample >= 40) {
                        self.restoreForwardingReveal()
                        return
                    }
                }
            }
            self?.restoreForwardingReveal()
        }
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
        let rootView = OverflowShelfPanelView(
            state: state,
            items: capturedItems,
            isLoading: isLoading,
            hasScreenRecording: Self.hasScreenRecordingPermission,
            hasAccessibility: Self.hasAccessibilityPermission,
            forwardingFeedback: forwardingFeedback,
            isSettingsPreview: isSettingsPreview,
            onClickItem: { [weak self] item, isRight, anchorView in
                self?.forwardClick(to: item, isRightClick: isRight, anchorView: anchorView)
            },
            onYieldNativeBar: { [weak self] in
                self?.close(animated: true)
                self?.onRequestYieldSpace?(true, true)
            },
            onRefresh: { [weak self] in
                guard let self else { return }
                self.cancelForwarding()
                self.forwardingFeedback = nil
                self.reloadItems()
            },
            onOpenSettings: { [weak self] in
                self?.close()
                self?.onOpenOverflowSettings?()
            },
            onRequestScreenRecording: { [weak self] in
                self?.requestScreenRecordingPermission()
            },
            onRequestAccessibility: { [weak self] in
                self?.requestAccessibilityPermission()
            }
        )

        let hosting = NSHostingController(rootView: rootView)
        p.contentViewController = hosting
        p.recalculateKeyViewLoop()
        let fitting = hosting.view.fittingSize
        let width = min(max(fitting.width, 200), 760)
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
        if screen.frame.contains(mouse) && mouse.y >= visible.maxY - 12 {
            anchorMidX = mouse.x
        } else if let anchorFrame = statusItem?.button?.window?.frame {
            anchorMidX = anchorFrame.midX
        } else {
            anchorMidX = visible.maxX - size.width * 0.5 - 12
        }

        let desiredX = anchorMidX - size.width * 0.5
        let clampedX = min(max(desiredX, visible.minX + 10), visible.maxX - size.width - 10)
        let topY = visible.maxY - size.height - 4
        panel.setFrameOrigin(NSPoint(x: clampedX, y: topY))
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        guard tracksExternalDismissal else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close()
            }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown && event.keyCode == 53, let panel = self.panel, event.window === panel {
                self.close()
                if self.isSettingsPreview { self.onOpenOverflowSettings?() }
                return nil
            }
            if (event.type == .leftMouseDown || event.type == .rightMouseDown),
               let p = self.panel,
               event.window !== p {
                self.close()
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let g = globalClickMonitor {
            NSEvent.removeMonitor(g)
            globalClickMonitor = nil
        }
        if let l = localEventMonitor {
            NSEvent.removeMonitor(l)
            localEventMonitor = nil
        }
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
    override var canBecomeKey: Bool { true }
}

private struct OverflowShelfPanelView: View {
    let state: AppState
    let items: [CapturedOverflowItem]
    let isLoading: Bool
    let hasScreenRecording: Bool
    let hasAccessibility: Bool
    let forwardingFeedback: String?
    let isSettingsPreview: Bool
    let onClickItem: (CapturedOverflowItem, Bool, NSView?) -> Void
    let onYieldNativeBar: () -> Void
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void
    let onRequestScreenRecording: () -> Void
    let onRequestAccessibility: () -> Void

    var body: some View {
        let isSlimCapsule = hasScreenRecording && hasAccessibility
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
                                    onClick: { isRight, anchorView in
                                        onClickItem(item, isRight, anchorView)
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .frame(maxWidth: 620, maxHeight: 30)
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 0.8, height: 18)
                    .padding(.horizontal, 2)

                HStack(spacing: 3) {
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
                        symbol: "slider.horizontal.3",
                        help: state.t(isSettingsPreview ? "overflow.action.back_to_settings" : "overflow.action.settings"),
                        action: onOpenSettings
                    )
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
                        .lineLimit(1)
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
        .padding(.horizontal, isSlimCapsule ? 10 : 12)
        .padding(.vertical, isSlimCapsule ? 5 : 8)
        .liquidGlassSurface(
            in: RoundedRectangle(cornerRadius: isSlimCapsule ? 19 : 16, style: .continuous),
            tint: nil,
            interactive: true
        )
        .padding(4)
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
    let onClick: (Bool, NSView?) -> Void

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
        .frame(width: tileWidth, height: 26)
        .interactiveRow(cornerRadius: 8)
        .accessibilityHidden(true)
        .overlay(
            OverflowClickCatcher(title: item.displayTitle, onClick: onClick)
        )
        .help(item.displayTitle)
    }
}

private struct OverflowClickCatcher: NSViewRepresentable {
    let title: String
    let onClick: (Bool, NSView?) -> Void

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
    var onClick: ((Bool, NSView?) -> Void)?
    private var isControlClick = false

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49: onClick?(event.modifierFlags.contains(.control), self)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick(false, self)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        isControlClick = event.modifierFlags.contains(.control)
    }

    override func rightMouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        finishClick(event, isRightClick: isControlClick)
    }

    override func rightMouseUp(with event: NSEvent) {
        finishClick(event, isRightClick: true)
    }

    private func finishClick(_ event: NSEvent, isRightClick: Bool) {
        // Complete the original click before opening or forwarding a different menu.
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?(isRightClick, self)
    }
}
