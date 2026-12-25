import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import ScreenCaptureKit
import SwiftUI
import SaumCore
/// Architecture: Reveals a captured item, forwards native activation, and anchors accessible panels beside the shelf.
/// Performance: AX probing is time-bounded and activation runs outside the drawing path.
/// Troubleshooting: A failed reveal can indicate stale snapshots, restricted AX access, or a changed target window.
extension MenuBarOverflowController {
    // MARK: - Two-Tier Universal Item Activation
    func openOriginalMenu(for item: CapturedOverflowItem, target: AXUIElement? = nil) {
        guard let fresh = currentWindow(for: item.snapshot, includingOffscreen: true) else {
            showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }
        activateViaReveal(item: item, initialWindow: fresh, initialAXTarget: target,
                          isRightClick: false, destination: nil, retryMirror: false)
    }
    func activateViaReveal(
        item: CapturedOverflowItem,
        initialWindow: StatusBarWindowSnapshot,
        initialAXTarget: AXUIElement?,
        isRightClick: Bool,
        destination: PanelAnchor?, retryMirror: Bool = true
    ) {
        panel?.clearKeyboardFocus()
        guard let screen = activeMenuBarScreen() else {
            showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
            return
        }
        let screenFrame = screen.frame
        let displayBounds = cocoaToQuartz(screenFrame)
        let notchRightEdge = screen.auxiliaryTopRightArea?.minX
        let original = item.snapshot
        let hasNativeMenu = !retryMirror && !isRightClick && initialAXTarget.map { target in
            AXElementHelpers.stampTimeout(target, 0.08)
            return Self.axChildren(target, timeout: 0.08).contains { Self.axString($0, kAXRoleAttribute) == kAXMenuRole as String }
        } == true
        func clickPoint(_ current: StatusBarWindowSnapshot?, checkingOwner: Bool = false) -> CGPoint? {
            MenuBarOverflowPlanner.nativeClickPoint(
                original: original, current: current, displayBounds: displayBounds, notchRightEdge: notchRightEdge,
                ownerFrame: checkingOwner ? initialAXTarget.flatMap(Self.axRect) : nil
            )
        }
        forwardingTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            var handedOffToMirror = false
            defer {
                if !Task.isCancelled && !handedOffToMirror { self.forwardingTask = nil }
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
            let windows = Self.scanRawStatusWindows()
            guard self.activeMenuBarScreen()?.frame == screenFrame,
                  let anchorWindow = windows.first(where: { $0.windowID == original.windowID && $0.ownerPID == original.ownerPID }) else {
                self.restoreForwardingReveal()
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }
            let resolvedTarget = target?.bounds == anchorWindow.bounds ? anchorWindow : nil
            let resolvedPoint = resolvedTarget.flatMap { clickPoint($0, checkingOwner: hasNativeMenu) }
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
                guard !hasNativeMenu, let axTarget else {
                    self.restoreForwardingReveal()
                    self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                    return
                }
                // AXPress can synchronously open the popup before it returns.
                let baselineOnScreenIDs = Self.currentOnScreenWindowIDs(excludingPID: getpid())
                if let status = Self.performNativeAXAction(on: axTarget, isRightClick: isRightClick),
                   status == .success || status == .cannotComplete {
                    // AXPress can dispatch the menu and still return .cannotComplete when the app's AX tree changes.
                    // The native-interface watcher verifies the resulting window before the shelf is restored.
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
                    guard !Task.isCancelled else { return }
                    if let opened {
                        self.rememberNativeWindow(opened.id, pid: opened.pid)
                        if Self.normalAppWindowIDs(for: opened.pid).contains(opened.id) {
                            self.restoreForwardingReveal()
                            if !self.isSettingsPreview { self.close() }
                            return
                        }
                        if let destination {
                            self.finishNativeHandoff(
                                primaryPIDs: primaryPIDs, proxyPID: proxyPID, baselineOnScreenIDs: baselineOnScreenIDs,
                                itemBounds: nil, initialTrackedID: opened.id, destination: destination
                            )
                        } else {
                            self.restoreForwardingReveal()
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
               self.presentMirroredMenu(for: item, currentWindow: finalWindow, target: axTarget, at: destination) {
                handedOffToMirror = true
                self.isResolvingMenu = true
                if !Task.isCancelled { self.restoreForwardingReveal() }
                return
            }
            if destination == nil {
                self.dismissShelfForNativeReveal()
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
            guard !Task.isCancelled else { return }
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
                let menuOwnerPIDs = primaryPIDs
                let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
                let baselineNormalWindows = Set(menuOwnerPIDs.flatMap { Self.normalAppWindowIDs(for: $0) })
                self.watchNativeInterface(
                    deadline: ContinuousClock.now.advanced(by: .seconds(20)),
                    interval: { _ in .milliseconds(160) },
                    isOpen: { [weak self] in
                        guard let self, self.forwardingReveal != nil else { return false }
                        return self.nativeInterfaceIsOpen?() == true
                            || Self.hasOpenPopupMenuWindow(ownerPIDs: menuOwnerPIDs)
                    },
                    didClose: { [weak self] in
                        guard let self else { return }
                        self.restoreForwardingReveal()
                        let currentNormalWindows = Set(menuOwnerPIDs.flatMap { Self.normalAppWindowIDs(for: $0) })
                        let openedNormal = !currentNormalWindows.subtracting(baselineNormalWindows).isEmpty
                        self.finishNativeInterfaceWatch(
                            openedNormalWindow: openedNormal,
                            initialMouseDownCount: initialMouseDownCount
                        )
                    },
                    didExpire: { [weak self] in self?.restoreForwardingReveal() }
                )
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
    static func performNativeAXAction(on target: AXUIElement, isRightClick: Bool) -> AXError? {
        AXElementHelpers.stampTimeout(target, 0.08)
        if isRightClick {
            var names: CFArray?
            guard AXUIElementCopyActionNames(target, &names) == .success,
                  (names as? [String])?.contains(kAXShowMenuAction as String) == true else { return nil }
            return AXUIElementPerformAction(target, kAXShowMenuAction as CFString)
        }
        return AXUIElementPerformAction(target, kAXPressAction as CFString)
    }
    func postNativeClick(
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
    static func nativeClickEvents(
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
    static func currentOnScreenWindowIDs(excludingPID: pid_t) -> Set<UInt32> {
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
    static func isElectronApp(pid: pid_t) -> Bool {
        guard let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
            return false
        }
        let electronFramework = bundleURL.appendingPathComponent(
            "Contents/Frameworks/Electron Framework.framework"
        )
        return FileManager.default.fileExists(atPath: electronFramework.path)
    }
    static func openedInterface(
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
    struct PanelAnchor {
        let point: CGPoint
        let visibleBounds: CGRect
    }
    func panelAnchor(for view: NSView, localX: CGFloat) -> PanelAnchor? {
        guard let window = view.window, let screen = window.screen else { return nil }
        let point = view.convert(NSPoint(x: localX, y: view.bounds.midY), to: nil)
        let x = window.convertPoint(toScreen: point).x
        let shelfSurface = cocoaToQuartz(window.frame.insetBy(dx: Self.shelfSurfaceInset, dy: Self.shelfSurfaceInset))
        let available = MenuBarOverflowPlanner.areaBelowShelf(shelfSurface, on: cocoaToQuartz(screen.visibleFrame))
        return PanelAnchor(point: CGPoint(x: x, y: available.minY), visibleBounds: available)
    }
    static func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        let result = AXElementHelpers.attributeValue(
            of: app,
            attribute: kAXWindowsAttribute as String,
            timeout: 0.08
        )
        guard result.status == .success else { return [] }
        return result.value as? [AXUIElement] ?? []
    }
    static func expectedWindowOrigin(
        for frame: CGRect,
        at anchor: PanelAnchor,
        content: CGRect? = nil,
        centered: Bool = false
    ) -> CGPoint {
        let visible = content ?? frame
        var point = MenuBarOverflowPlanner.panelOrigin(
            at: anchor.point,
            size: visible.size,
            visibleBounds: anchor.visibleBounds,
            centered: centered
        )
        point.x -= visible.minX - frame.minX
        point.y -= visible.minY - frame.minY
        return point
    }
    static func place(_ window: AXUIElement, at anchor: PanelAnchor, content: CGRect? = nil, centered: Bool = false) -> Bool {
        AXElementHelpers.stampTimeout(window, 0.08)
        var writable = DarwinBoolean(false)
        guard let frame = axRect(of: window),
              AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success,
              writable.boolValue else { return false }
        let visible = content ?? frame
        guard !visible.isEmpty else { return false }
        var point = expectedWindowOrigin(for: frame, at: anchor, content: visible, centered: centered)
        guard let value = AXValueCreate(.cgPoint, &point),
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success,
              let moved = axRect(of: window) else { return false }
        return abs(moved.minX - point.x) <= 2 && abs(moved.minY - point.y) <= 2
    }
    static func statusPanels(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXElementHelpers.stampTimeout(app, 0.08)
        let extras = axElement(app, kAXExtrasMenuBarAttribute).map { axChildren($0, timeout: 0.08) } ?? []
        let panelSubroles: Set<String> = [
            kAXSystemDialogSubrole as String, kAXDialogSubrole as String, kAXUnknownSubrole as String, ""
        ]
        let candidates = (windows(of: pid) + extras).filter { element in
            AXElementHelpers.stampTimeout(element, 0.08)
            let role = axString(element, kAXRoleAttribute)
            if role == kAXPopoverRole as String { return true }
            guard role == kAXWindowRole as String,
                  panelSubroles.contains(axString(element, kAXSubroleAttribute) ?? ""),
                  let rect = axRect(of: element) else { return false }
            return rect.width >= 36 && rect.height > 40
        }
        var unique: [AXUIElement] = []
        for candidate in candidates where !unique.contains(where: { CFEqual($0, candidate) }) { unique.append(candidate) }
        return unique
    }
    /// Unwrap singleton hosting groups. Keep real scroll views intact to measure their viewport.
    static func panelChildFrames(_ root: AXUIElement) -> [CGRect] {
        var children = axChildren(root)
        for _ in 0..<4 {
            guard children.count == 1, let group = children.first, axString(group, kAXRoleAttribute) == kAXGroupRole as String else { break }
            children = axChildren(group)
        }
        return children.compactMap(axRect).filter { !$0.isEmpty }
    }
    func openAccessiblePanel(from target: AXUIElement, pid: pid_t, destination: PanelAnchor, item: CapturedOverflowItem) {
        panel?.clearKeyboardFocus()
        AXElementHelpers.stampTimeout(target, 0.08)
        let previous = Self.statusPanels(of: pid)
        let baselineNormalWindows = Self.normalAppWindowIDs(for: pid)
        let hadPopupMenuBefore = Self.hasOpenPopupMenuWindow(ownerPIDs: [pid])
        let previousFrontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let app = NSRunningApplication(processIdentifier: pid)
        let isControlCenter = app?.bundleIdentifier == "com.apple.controlcenter"
        let isRegularApp = app?.activationPolicy == .regular
        forwardingTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let result = Self.performNativeAXAction(on: target, isRightClick: false)
            if result == .success || result == .cannotComplete {
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(isControlCenter ? 180 : 140))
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
                        let content = Self.visiblePanelContent(of: window, frame: frame)
                        let placed = Self.place(window, at: destination, content: content, centered: true)
                        let keepOpen = placed
                            || (isControlCenter && self.cocoaToQuartz(self.panel?.screen?.frame ?? .zero).intersects(frame))
                        if keepOpen {
                            self.forwardingTask = nil
                            let isOpen: () -> Bool = { Self.statusPanels(of: pid).contains { CFEqual($0, window) } }
                            self.nativeInterfaceIsOpen = isOpen
                            self.startNativeInterfaceCompletionWatch(ownerPID: pid, isOpen: isOpen)
                            if placed {
                                self.scheduleSnapbackGuard(for: window, destination: destination, isOpen: isOpen)
                            }
                            return
                        }
                        _ = Self.performNativeAXAction(on: target, isRightClick: false)
                        break
                    }
                    if !isControlCenter,
                       !Self.normalAppWindowIDs(for: pid).subtracting(baselineNormalWindows).isEmpty {
                        self.forwardingTask = nil
                        if !self.isSettingsPreview { self.close() }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                } while ContinuousClock.now < deadline
                guard !Task.isCancelled else { return }
                if !isControlCenter {
                    let activatedRegular = isRegularApp && pid != previousFrontmostPID
                        && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    if activatedRegular {
                        self.forwardingTask = nil
                        if !self.isSettingsPreview { self.close() }
                        return
                    }
                    if !hadPopupMenuBefore && Self.hasOpenPopupMenuWindow(ownerPIDs: [pid]) {
                        self.forwardingTask = nil
                        return
                    }
                }
            }
            guard !Task.isCancelled else { return }
            self.requiresVisibleIcon.insert(item.id)
            self.forwardingTask = nil
            guard let fresh = self.currentWindow(for: item.snapshot, includingOffscreen: true) else {
                self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                return
            }
            self.activateViaReveal(
                item: item,
                initialWindow: fresh,
                initialAXTarget: target,
                isRightClick: false,
                destination: destination,
                retryMirror: false
            )
        }
    }
    static func visiblePanelContent(of window: AXUIElement, frame: CGRect) -> CGRect {
        // NSPopover exposes a hosting surface inside its shadow, with the final size even while animating.
        if axString(window, kAXRoleAttribute) == kAXPopoverRole as String,
           let child = axChildren(window).first.flatMap(axRect), !child.isEmpty { return child }
        let bounds = panelChildFrames(window).reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isEmpty, frame.contains(bounds),
              frame.height - bounds.height > 48 || frame.width - bounds.width > 48 else { return frame }
        return bounds.insetBy(dx: 0, dy: -12).intersection(frame)
    }
    func cancelForwarding(replacingWith itemID: UInt32? = nil) {
        forwardingTask?.cancel()
        forwardingTask = nil
        cancelNativeInterfaceWatch()
        nativeInterfaceIsOpen = nil
        restoreForwardingReveal()
        activationGeneration &+= 1
        panel?.interaction.activeItemID = itemID
    }
    func restoreForwardingReveal() {
        postClickRestoreTask?.cancel()
        postClickRestoreTask = nil
        endReveal()
    }
    func endReveal() {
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
        if reveal != nil, panel == nil {
            scheduleIdleResourceReclaim()
        }
    }
    func showMenuFeedback(_ key: String, for item: CapturedOverflowItem) {
        panel?.interaction.activeItemID = nil
        forwardingFeedback = state.f(key, item.displayTitle)
        if isShown { updatePanelContent() }
    }
}
