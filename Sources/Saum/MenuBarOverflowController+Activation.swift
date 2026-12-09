import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import ScreenCaptureKit
import SwiftUI
import SaumCore
extension MenuBarOverflowController {
    // MARK: - Two-Tier Universal Item Activation
    func currentWindow(for original: StatusBarWindowSnapshot, includingOffscreen: Bool = false) -> StatusBarWindowSnapshot? {
        // WindowServer's optionIncludingWindow produces an empty list for a hidden Control Center extra.
        Self.scanRawStatusWindows(windowID: includingOffscreen ? nil : original.windowID).first {
            $0.windowID == original.windowID && $0.ownerPID == original.ownerPID
        }
    }
    func currentMenuBarItem(for item: CapturedOverflowItem, in windows: [StatusBarWindowSnapshot]) -> AXUIElement? {
        guard windows.contains(where: { $0.windowID == item.id && $0.ownerPID == item.snapshot.ownerPID }) else { return nil }
        return item.axMenuBarItem
    }
    func activateItem(_ item: CapturedOverflowItem, isRightClick: Bool, destination: PanelAnchor?) {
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
        if !isRightClick, state.hasAccessibilityPermission, initialAXTarget == nil, let destination,
           presentMirroredMenu(for: item, target: nil, at: destination) { return }
        activateViaReveal(
            item: item, initialWindow: initialWindow, initialAXTarget: initialAXTarget,
            isRightClick: isRightClick, destination: destination
        )
    }
    func presentMirroredMenu(for item: CapturedOverflowItem, target: AXUIElement?, at destination: PanelAnchor) -> Bool {
        guard let panel, panel.isVisible else { return false }
        let current = item.snapshot
        let copies = menuBarCopies(of: current, in: Self.scanRawStatusWindows())
        var targetPID = item.resolvedPID ?? current.ownerPID
        if let target {
            var resolvedPID: pid_t = 0
            if AXUIElementGetPid(target, &resolvedPID) == .success { targetPID = resolvedPID }
        }
        let resolvedTargetPID = targetPID
        let frames = ([current] + copies).map(\.bounds)
        let proxy = OverflowAXPathMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"))
        Task { @MainActor [weak self, weak panel] in
            let snapshot = await Task.detached(priority: .userInitiated) {
                Self.captureMirroredMenu(pid: resolvedTargetPID, frames: frames)
            }.value
            guard let self, let panel, self.panel === panel, panel.isVisible else { return }
            guard let snapshot, !snapshot.items.isEmpty else {
                self.activateViaReveal(item: item, initialWindow: current, initialAXTarget: target,
                                       isRightClick: false, destination: destination, retryMirror: false)
                return
            }
            let menu = Self.makeMirroredMenu(snapshot, proxy: proxy)
            _ = self.track(menu: menu, proxy: proxy, for: item, target: target, at: destination)
        }
        return true
    }
    func track(menu: NSMenu, proxy: OverflowAXPathMenuActionProxy, for item: CapturedOverflowItem,
               target: AXUIElement?, at destination: PanelAnchor) -> Bool {
        guard let panel, panel.isVisible, let content = panel.contentView else { return false }
        restoreForwardingReveal()
        inlineMenu = menu
        let origin = MenuBarOverflowPlanner.panelOrigin(at: destination.point, size: menu.size,
                                                       visibleBounds: destination.visibleBounds, centered: true)
        let shelfBottom = panel.convertPoint(fromScreen: NSPoint(x: origin.x,
            y: (NSScreen.screens.first?.frame.maxY ?? panel.frame.maxY) - origin.y - 5))
        let presses = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        menu.popUp(positioning: nil, at: content.convert(shelfBottom, from: nil), in: content)
        inlineMenu = nil
        guard self.panel === panel, panel.isVisible else { return true }
        if proxy.selectedPath == nil, !proxy.requestedNativeMenu,
           CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) != presses,
           let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp,
           let content = panel.contentView {
            let point = content.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
            if closeButtonFrame.contains(CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)) {
                close()
                return true
            }
        }
        if proxy.requestedNativeMenu {
            openOriginalMenu(for: item, target: target)
        } else if let path = proxy.selectedPath {
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Self.performMirroredAction(pid: path.pid, path: path.indices)
                }.value
                guard let self else { return }
                if result { self.close() }
                else { self.showMenuFeedback("overflow.feedback.menu_action_failed", for: item) }
            }
        } else if panelNeedsContentUpdate {
            updatePanelContent()
        }
        return true
    }
    func track(menu: NSMenu, proxy: OverflowAXMenuActionProxy, for item: CapturedOverflowItem,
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
                let menuOwnerPIDs = primaryPIDs
                let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
                let baselineNormalWindows = Set(menuOwnerPIDs.flatMap { Self.normalAppWindowIDs(for: $0) })
                self.nativeInterfaceWatchTask = Task { @MainActor [weak self] in
                    let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                    while !Task.isCancelled && ContinuousClock.now < deadline {
                        try? await Task.sleep(for: .milliseconds(160))
                        guard !Task.isCancelled, let self, self.forwardingReveal != nil else { return }
                        let hasLiveMenu = (self.nativeInterfaceIsOpen?() == true) || Self.hasOpenPopupMenuWindow(ownerPIDs: menuOwnerPIDs)
                        if !hasLiveMenu {
                            self.nativeInterfaceWatchTask = nil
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
                    guard !Task.isCancelled else { return }
                    self?.nativeInterfaceWatchTask = nil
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
    static func performNativeAXAction(on target: AXUIElement, isRightClick: Bool) -> AXError? {
        AXUIElementSetMessagingTimeout(target, 0.25)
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
        AXUIElementSetMessagingTimeout(app, 0.06)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }
    static func place(_ window: AXUIElement, at anchor: PanelAnchor, content: CGRect? = nil, centered: Bool = false) -> Bool {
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
    static func statusPanels(of pid: pid_t) -> [AXUIElement] {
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
    static func panelChildren(_ root: AXUIElement) -> [AXUIElement] {
        var children = axChildren(root)
        for _ in 0..<4 {
            guard children.count == 1, let group = children.first, axString(group, kAXRoleAttribute) == kAXGroupRole as String else { break }
            children = axChildren(group)
        }
        return children.filter { axRect(of: $0)?.isEmpty == false }
    }
    func openAccessiblePanel(from target: AXUIElement, pid: pid_t, destination: PanelAnchor, item: CapturedOverflowItem) {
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
    static func visiblePanelContent(of window: AXUIElement, frame: CGRect) -> CGRect {
        // NSPopover exposes a hosting surface inside its shadow, with the final size even while animating.
        if axString(window, kAXRoleAttribute) == kAXPopoverRole as String,
           let child = axChildren(window).first.flatMap(axRect), !child.isEmpty { return child }
        let bounds = panelChildren(window).compactMap(axRect).reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isEmpty, frame.contains(bounds),
              frame.height - bounds.height > 48 || frame.width - bounds.width > 48 else { return frame }
        return bounds.insetBy(dx: 0, dy: -12).intersection(frame)
    }
    func finishNativeHandoff(primaryPIDs: Set<pid_t>, proxyPID: pid_t?,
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
    func cancelForwarding() {
        forwardingTask?.cancel()
        forwardingTask = nil
        nativeInterfaceWatchTask?.cancel()
        nativeInterfaceWatchTask = nil
        restoreForwardingReveal()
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
    }
    func showMenuFeedback(_ key: String, for item: CapturedOverflowItem) {
        forwardingFeedback = state.f(key, item.displayTitle)
        if isShown { updatePanelContent() }
    }
}
