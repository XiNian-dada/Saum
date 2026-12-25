import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SaumCore

/// Mirrored `NSMenu` tracking and status-item click routing for `MenuBarOverflowController`.
///
/// Routing Order (`activateItem`):
/// 1. Left-click on standard menu-extra -> try zero-jank inline `OverflowAXMenuMirror` (`track(menu:...)`) first so
///    the user stays inside the floating shelf without shifting the macOS menu bar.
/// 2. Right-click, modifier-click, or custom non-NSMenu popover -> reveal the hidden status item (preferring minimal
///    barrier unfold when space allows, otherwise full yield) and trigger AX press or synthetic `CGEvent` click.
extension MenuBarOverflowController {
    func track(menu: NSMenu, proxy: OverflowAXPathMenuActionProxy, for item: CapturedOverflowItem,
               target: @autoclosure () -> AXUIElement?, at destination: PanelAnchor) -> Bool {
        guard let panel, isShown, let content = panel.contentView else { return false }
        restoreForwardingReveal()
        inlineMenu = menu
        let origin = MenuBarOverflowPlanner.panelOrigin(at: destination.point, size: menu.size,
                                                       visibleBounds: destination.visibleBounds, centered: true)
        let shelfBottom = panel.convertPoint(fromScreen: NSPoint(x: origin.x,
            y: (NSScreen.screens.first?.frame.maxY ?? panel.frame.maxY) - origin.y - 5))
        let presses = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        menu.popUp(positioning: nil, at: content.convert(shelfBottom, from: nil), in: content)
        guard inlineMenu === menu else { return true }
        inlineMenu = nil
        guard self.panel === panel, isShown else { return true }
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
            openOriginalMenu(for: item, target: target())
        } else if let path = proxy.selectedPath {
            forwardingTask = Task { @MainActor [weak self, weak panel] in
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .userInitiated) {
                    Self.performMirroredAction(path)
                }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, !Task.isCancelled else { return }
                self.forwardingTask = nil
                guard let panel, self.panel === panel, self.isShown else { return }
                if result { self.close() }
                else { self.showMenuFeedback("overflow.feedback.menu_action_failed", for: item) }
            }
        } else if panelNeedsContentUpdate {
            updatePanelContent()
        }
        return true
    }
    func currentWindow(for original: StatusBarWindowSnapshot, includingOffscreen: Bool = false) -> StatusBarWindowSnapshot? {
        // WindowServer's optionIncludingWindow produces an empty list for a hidden Control Center extra.
        Self.scanRawStatusWindows(windowID: includingOffscreen ? nil : original.windowID).first {
            $0.windowID == original.windowID && $0.ownerPID == original.ownerPID
        }
    }
    func currentMenuBarItem(for item: CapturedOverflowItem, in windows: [StatusBarWindowSnapshot]) -> AXUIElement? {
        guard windows.contains(where: { $0.windowID == item.id && $0.ownerPID == item.snapshot.ownerPID }) else { return nil }
        return item.axMenuBarItem.map { AXElementHelpers.stampTimeout($0, 0.08) }
    }
    func activateItem(_ item: CapturedOverflowItem, isRightClick: Bool, destination: PanelAnchor?) {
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
        if !isRightClick, state.hasAccessibilityPermission, let destination,
           presentMirroredMenu(for: item, currentWindow: initialWindow, target: initialAXTarget, at: destination) { return }
        activateViaReveal(
            item: item, initialWindow: initialWindow, initialAXTarget: initialAXTarget,
            isRightClick: isRightClick, destination: destination
        )
    }

    @MainActor
    func fallbackAfterMirrorMiss(
        for item: CapturedOverflowItem,
        current: StatusBarWindowSnapshot,
        target: AXUIElement?,
        at destination: PanelAnchor
    ) {
        if let target {
            var pid: pid_t = 0
            if AXUIElementGetPid(target, &pid) == .success, !requiresVisibleIcon.contains(item.id) {
                let isControlCenter = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.controlcenter"
                AXUIElementSetMessagingTimeout(target, 0.10)
                let children = Self.axChildren(target)
                let hasAXMenuChild = children.contains { child in
                    AXUIElementSetMessagingTimeout(child, 0.08)
                    let role = Self.axString(child, kAXRoleAttribute)
                    return role == (kAXMenuRole as String) || role == (kAXMenuItemRole as String)
                }
                let supportsPressAction = Self.supportsInteractiveAXAction(target)
                let disposition = OverflowAXMirrorPolicy.fallbackDisposition(
                    isControlCenter: isControlCenter,
                    hasAXMenuChild: hasAXMenuChild,
                    supportsPressAction: supportsPressAction,
                    title: Self.axString(target, kAXTitleAttribute),
                    description: Self.axString(target, kAXDescriptionAttribute),
                    fallbackHeader: item.displayTitle
                )
                switch disposition {
                case .openAccessiblePanel:
                    openAccessiblePanel(from: target, pid: pid, destination: destination, item: item)
                    return
                case .revealNativeIcon:
                    break
                case let .presentPassiveStatusSummary(header, detail):
                    let proxy = OverflowAXPathMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"))
                    let menu = NSMenu()
                    menu.addItem(.sectionHeader(title: header))
                    if let detail, !detail.isEmpty {
                        let row = menu.addItem(withTitle: detail, action: nil, keyEquivalent: "")
                        row.attributedTitle = NSAttributedString(
                            string: detail,
                            attributes: [.foregroundColor: NSColor.secondaryLabelColor]
                        )
                    }
                    menu.addItem(.separator())
                    proxy.addNativeMenuRequest(to: menu)
                    _ = track(menu: menu, proxy: proxy, for: item, target: target, at: destination)
                    return
                }
            }
        }
        activateViaReveal(
            item: item,
            initialWindow: current,
            initialAXTarget: target,
            isRightClick: false,
            destination: destination,
            retryMirror: false
        )
    }

}
