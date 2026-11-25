import AppKit
import ApplicationServices
import CoreGraphics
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
}

/// Manages macOS status bar overflow discovery, ScreenCaptureKit icon snapshots, the floating Liquid Glass
/// Bartender-style overflow bar (`NSPanel`), and Accessibility click forwarding.
@MainActor
final class MenuBarOverflowController {
    private let state: AppState
    private weak var statusItem: NSStatusItem?
    private weak var barrierStatusItem: NSStatusItem?

    /// `(active, useFixedTimerAutoRestore)`
    var onRequestYieldSpace: ((Bool, Bool) -> Void)?
    var onOpenOverflowSettings: (() -> Void)?

    private var panel: NSPanel?
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private var postClickRestoreMonitor: Any?
    private var postClickRestoreKeyMonitor: Any?
    private var postClickRestoreCeilingTask: Task<Void, Never>?
    private var activeLoadTask: Task<Void, Never>?
    private var closeAnimTask: Task<Void, Never>?
    private var cachedImages: [UInt32: (image: NSImage, capturedAt: Date)] = [:]
    private var isLoading = false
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

    func toggle() {
        if isShown {
            close()
        } else {
            show()
        }
    }

    var panelContentViewForBench: NSView? {
        panel?.contentView
    }

    func show() {
        cancelPostClickRestoreMonitors()
        closeAnimTask?.cancel()
        closeAnimTask = nil
        refreshPermissionAndScreenInfo()
        isLoading = true
        presentOrUpdatePanel()
        installDismissMonitors()
        reloadItems(allowBriefYieldFallback: true)
    }

    func close(animated: Bool = false) {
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
        cancelPostClickRestoreMonitors()
        close(animated: false)
        releaseIdleResources()
    }

    // MARK: - Scanning & ScreenCaptureKit Snapshot Pipeline

    private func reloadItems(allowBriefYieldFallback: Bool) {
        activeLoadTask?.cancel()
        activeLoadTask = Task { [weak self] in
            guard let self else { return }
            self.isLoading = true
            self.updatePanelContent()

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

            var imagesByID: [UInt32: NSImage] = [:]
            if hasScreenRec && !snapshots.isEmpty {
                let scale = max(1.0, screen.backingScaleFactor)
                imagesByID = await Self.captureImages(for: snapshots, scale: scale)
                guard !Task.isCancelled else { return }

                // On macOS 26, offscreen ControlCenter-hosted status windows sometimes lack a freshly painted surface
                // until they slide onto the visible bar for a single frame. If any icon came back empty and we aren't
                // currently yielding, perform one brief yield-and-capture pass and restore immediately.
                let missing = snapshots.filter { imagesByID[$0.windowID] == nil }
                if allowBriefYieldFallback && !missing.isEmpty && !self.state.isYieldingMenuBarSpace {
                    self.onRequestYieldSpace?(true, false)
                    try? await Task.sleep(for: .milliseconds(110))
                    if !Task.isCancelled {
                        let retryImages = await Self.captureImages(for: missing, scale: scale)
                        for (wid, img) in retryImages {
                            imagesByID[wid] = img
                        }
                    }
                    self.onRequestYieldSpace?(false, false)
                }
            }

            guard !Task.isCancelled else { return }
            let now = Date()
            var built: [CapturedOverflowItem] = []
            built.reserveCapacity(snapshots.count)
            for snap in snapshots {
                let resolved: NSImage?
                if let fresh = imagesByID[snap.windowID] {
                    self.cachedImages[snap.windowID] = (fresh, now)
                    resolved = fresh
                } else if let cached = self.cachedImages[snap.windowID],
                          now.timeIntervalSince(cached.capturedAt) < 60 {
                    resolved = cached.image
                } else {
                    resolved = nil
                }
                let fallback = resolved == nil ? Self.resolveFallbackBadge(for: snap) : (nil, nil)
                built.append(
                    CapturedOverflowItem(
                        snapshot: snap,
                        image: resolved,
                        fallbackAppIcon: fallback.0,
                        fallbackSymbolName: fallback.1
                    )
                )
            }

            self.capturedItems = built
            self.isLoading = false
            self.updatePanelContent()
        }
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

    nonisolated private static func captureImages(
        for snapshots: [StatusBarWindowSnapshot],
        scale: CGFloat
    ) async -> [UInt32: NSImage] {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            var scByID: [UInt32: SCWindow] = [:]
            scByID.reserveCapacity(content.windows.count)
            for win in content.windows {
                scByID[win.windowID] = win
            }

            var captured: [UInt32: NSImage] = [:]
            for snap in snapshots {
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
                    captured[snap.windowID] = NSImage(cgImage: cg, size: logicalSize)
                }
            }
            return captured
        } catch {
            return [:]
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

    // MARK: - Click Forwarding & Smart Menu-Close Auto-Restore

    private func forwardClick(to item: CapturedOverflowItem, isRightClick: Bool) {
        close(animated: true)

        guard Self.hasAccessibilityPermission else {
            // Seamless zero-dead-end fallback: reveal the native menu bar directly so the user can click it now.
            onRequestYieldSpace?(true, true)
            state.actionFeedback = state.t("overflow.feedback.accessibility_fallback")
            state.actionFeedbackIsError = false
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let screen = self.activeMenuBarScreen()
            let auxRightMinX = screen?.auxiliaryTopRightArea?.minX ?? 0

            var targetBounds = item.snapshot.bounds
            let needsYieldToReach = !item.snapshot.isOnscreen || (auxRightMinX > 0 && targetBounds.minX < auxRightMinX + 4)

            if needsYieldToReach {
                // Disable fixed 8s timer while menu is open; smart post-click monitor restores right when menu closes.
                self.onRequestYieldSpace?(true, false)
                try? await Task.sleep(for: .milliseconds(105))
                if let refreshed = self.scanRawStatusWindows().first(where: { $0.windowID == item.snapshot.windowID }) {
                    targetBounds = refreshed.bounds
                }
            }

            let clickPoint = CGPoint(x: targetBounds.midX, y: targetBounds.midY)
            let savedCursor = CGEvent(source: nil)?.location

            let downType: CGEventType = isRightClick ? .rightMouseDown : .leftMouseDown
            let upType: CGEventType = isRightClick ? .rightMouseUp : .leftMouseUp
            let button: CGMouseButton = isRightClick ? .right : .left

            if let source = CGEventSource(stateID: .hidSystemState) {
                let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: clickPoint, mouseButton: button)
                let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: clickPoint, mouseButton: button)
                let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: clickPoint, mouseButton: button)
                move?.post(tap: .cghidEventTap)
                down?.post(tap: .cghidEventTap)
                up?.post(tap: .cghidEventTap)

                if let savedCursor {
                    try? await Task.sleep(for: .milliseconds(45))
                    let restore = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: savedCursor, mouseButton: .left)
                    restore?.post(tap: .cghidEventTap)
                }
            }

            if needsYieldToReach {
                self.armPostClickRestoreAfterMenuCloses()
            }
        }
    }

    /// Restores the top menu bar immediately after the user finishes with the opened third-party menu
    /// (on next mouse release or Escape/Return key), with a 20s ceiling so the bar can never stay stuck yielded.
    private func armPostClickRestoreAfterMenuCloses() {
        cancelPostClickRestoreMonitors()
        postClickRestoreCeilingTask = Task { [weak self] in
            // Let the synthetic click settle before listening for menu selection / dismissal.
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self, self.state.isYieldingMenuBarSpace else { return }

            let triggerRestore: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                self.cancelPostClickRestoreMonitors()
                self.postClickRestoreCeilingTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled, let self, !self.isShown else { return }
                    self.onRequestYieldSpace?(false, false)
                }
            }

            self.postClickRestoreMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { _ in
                MainActor.assumeIsolated {
                    triggerRestore()
                }
            }
            self.postClickRestoreKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
                guard event.keyCode == 53 || event.keyCode == 36 else { return } // Escape or Return
                MainActor.assumeIsolated {
                    triggerRestore()
                }
            }

            // Safety ceiling (20s) in case the clicked item toggled a silent action with no menu.
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, self.state.isYieldingMenuBarSpace, !self.isShown else { return }
            self.cancelPostClickRestoreMonitors()
            self.onRequestYieldSpace?(false, false)
        }
    }

    private func cancelPostClickRestoreMonitors() {
        postClickRestoreCeilingTask?.cancel()
        postClickRestoreCeilingTask = nil
        if let m = postClickRestoreMonitor {
            NSEvent.removeMonitor(m)
            postClickRestoreMonitor = nil
        }
        if let k = postClickRestoreKeyMonitor {
            NSEvent.removeMonitor(k)
            postClickRestoreKeyMonitor = nil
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
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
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
            onClickItem: { [weak self] item, isRight in
                self?.forwardClick(to: item, isRightClick: isRight)
            },
            onYieldNativeBar: { [weak self] in
                self?.close(animated: true)
                self?.onRequestYieldSpace?(true, true)
            },
            onRefresh: { [weak self] in
                self?.reloadItems(allowBriefYieldFallback: true)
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
        let fitting = hosting.view.fittingSize
        let width = min(max(fitting.width, 200), 680)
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
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close()
            }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // Escape
                self.close()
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

private struct OverflowShelfPanelView: View {
    let state: AppState
    let items: [CapturedOverflowItem]
    let isLoading: Bool
    let hasScreenRecording: Bool
    let hasAccessibility: Bool
    let onClickItem: (CapturedOverflowItem, Bool) -> Void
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
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 3) {
                            ForEach(items) { item in
                                OverflowIconTile(
                                    item: item,
                                    onClick: { isRight in
                                        onClickItem(item, isRight)
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .frame(maxWidth: 540, maxHeight: 30)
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
                        help: state.t("overflow.action.settings"),
                        action: onOpenSettings
                    )
                }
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
    }
}

private struct OverflowIconTile: View {
    let item: CapturedOverflowItem
    let onClick: (Bool) -> Void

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
        .overlay(
            OverflowClickCatcher(onClick: onClick)
        )
        .help(item.snapshot.displayName)
    }
}

private struct OverflowClickCatcher: NSViewRepresentable {
    let onClick: (Bool) -> Void

    func makeNSView(context: Context) -> OverflowClickCatcherNSView {
        let view = OverflowClickCatcherNSView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ nsView: OverflowClickCatcherNSView, context: Context) {
        nsView.onClick = onClick
    }
}

@MainActor
private final class OverflowClickCatcherNSView: NSView {
    var onClick: ((Bool) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let isRight = event.modifierFlags.contains(.control)
        onClick?(isRight)
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?(true)
    }
}
