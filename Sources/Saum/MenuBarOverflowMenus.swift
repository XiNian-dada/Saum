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
    func handleShelfClick(_ item: CapturedOverflowItem, isRightClick: Bool, view: NSView, localX: CGFloat) {
        guard let panel, isShown, view.window === panel, (view as? OverflowClickCatcherNSView)?.itemID == item.id,
              let current = capturedItems.first(where: { $0.matches(item) }) else { return }
        if let menu = inlineMenu {
            // Wait for the nested tracking loop to unwind before routing a real second click.
            if panel.interaction.activeItemID != current.id {
                queuedMenuClick = { [weak self, weak view] in
                    guard let self, let view, self.inlineMenu == nil else { return }
                    self.handleShelfClick(current, isRightClick: isRightClick, view: view, localX: localX)
                }
            }
            menu.cancelTracking()
            return
        }
        activateItem(current, isRightClick: isRightClick, destination: panelAnchor(for: view, localX: localX))
    }

    func track(menu: NSMenu, proxy: OverflowAXPathMenuActionProxy, for item: CapturedOverflowItem,
               target: @autoclosure () -> AXUIElement?, at destination: PanelAnchor) -> Bool {
        guard let panel, isShown, panel.interaction.activeItemID == item.id, let content = panel.contentView else { return false }
        restoreForwardingReveal()
        inlineMenu = menu
        let origin = MenuBarOverflowPlanner.panelOrigin(at: destination.point, size: menu.size,
                                                       visibleBounds: destination.visibleBounds, centered: true)
        let shelfBottom = panel.convertPoint(fromScreen: NSPoint(x: origin.x,
            y: (NSScreen.screens.first?.frame.maxY ?? panel.frame.maxY) - origin.y - 5))
        let presses = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        let rightPresses = CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
        let openingEvent = NSApp.currentEvent
        menu.popUp(positioning: nil, at: content.convert(shelfBottom, from: nil), in: content)
        guard inlineMenu === menu else { return true }
        let nextClick = queuedMenuClick
        inlineMenu = nil
        guard self.panel === panel, isShown else { return true }
        let leftClicked = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) != presses
        let rightClicked = CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown) != rightPresses
        if leftClicked || rightClicked { panel.clearKeyboardFocus() }
        guard panel.interaction.activeItemID == item.id else {
            if panelNeedsContentUpdate { updatePanelContent() }
            return true
        }
        if proxy.selectedPath == nil, !proxy.requestedNativeMenu {
            if nextClick == nil, let event = NSApp.currentEvent, event !== openingEvent,
               event.timestamp > (openingEvent?.timestamp ?? 0) {
                if leftClicked, event.type == .leftMouseDown || event.type == .leftMouseUp {
                    let point = content.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
                    if closeButtonFrame.contains(CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)) {
                        close()
                        return true
                    }
                }
                if leftClicked || rightClicked { panel.rememberMenuPress(event, excluding: item.id) }
            }
            if panelNeedsContentUpdate { updatePanelContent() }
            nextClick?()
            if panel.interaction.activeItemID == item.id { panel.interaction.activeItemID = nil }
            return true
        }
        if proxy.requestedNativeMenu {
            panel.clearKeyboardFocus()
            openOriginalMenu(for: item, target: target())
        } else if let path = proxy.selectedPath {
            forwardingTask = Task { @MainActor [weak self, weak panel] in
                guard !Task.isCancelled else { return }
                let result = await OverflowAXWorker.shared.performAction(
                    path, frames: proxy.frames, deadline: ContinuousClock.now.advanced(by: .milliseconds(350))
                )
                guard let self, !Task.isCancelled else { return }
                self.forwardingTask = nil
                guard let panel, self.panel === panel, self.isShown else { return }
                if result { self.close() }
                else { self.showMenuFeedback("overflow.feedback.menu_action_failed", for: item) }
            }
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
        guard isShown, inlineMenu == nil else { return }
        // Only a lookup is replaceable. Never interrupt a selected action or a native click in flight.
        if forwardingTask != nil, !isResolvingMenu || panel?.interaction.activeItemID == item.id { return }
        cancelForwarding(replacingWith: item.id)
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
            isResolvingMenu = true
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
           presentMirroredMenu(for: item, currentWindow: initialWindow, target: initialAXTarget, at: destination) {
            isResolvingMenu = true
            return
        }
        activateViaReveal(
            item: item, initialWindow: initialWindow, initialAXTarget: initialAXTarget,
            isRightClick: isRightClick, destination: destination
        )
    }

    @MainActor
    func fallbackAfterMirrorMiss(
        for item: CapturedOverflowItem,
        current: StatusBarWindowSnapshot,
        targetPID: pid_t,
        frames: [CGRect],
        at destination: PanelAnchor
    ) {
        guard isShown, panel?.interaction.activeItemID == item.id else { return }
        guard targetPID > 0, !requiresVisibleIcon.contains(item.id) else {
            activateViaReveal(item: item, initialWindow: current, initialAXTarget: nil,
                              isRightClick: false, destination: destination, retryMirror: false)
            return
        }
        let isControlCenter = NSRunningApplication(processIdentifier: targetPID)?.bundleIdentifier?.lowercased()
            == "com.apple.controlcenter"
        let request = OverflowAXFallbackRequest(
            pid: targetPID, frames: frames, title: item.displayTitle,
            isControlCenter: isControlCenter,
            deadline: ContinuousClock.now.advanced(by: .milliseconds(250))
        )
        forwardingTask = Task { @MainActor [weak self, weak panel] in
            guard let self, let panel, !Task.isCancelled else { return }
            let disposition = await OverflowAXWorker.shared.resolveFallback(request)
            guard !Task.isCancelled, self.panel === panel, self.isShown,
                  panel.interaction.activeItemID == item.id else { return }
            self.forwardingTask = nil
            guard let disposition else {
                self.activateViaReveal(item: item, initialWindow: current, initialAXTarget: nil,
                                       isRightClick: false, destination: destination, retryMirror: false)
                return
            }
            switch disposition {
            case .openAccessiblePanel:
                self.openAccessiblePanel(pid: targetPID, frames: frames, destination: destination, item: item)
            case .revealNativeIcon:
                self.activateViaReveal(item: item, initialWindow: current, initialAXTarget: nil,
                                       isRightClick: false, destination: destination, retryMirror: false)
            case let .presentPassiveStatusSummary(header, detail):
                let proxy = OverflowAXPathMenuActionProxy(nativeMenuTitle: self.state.t("overflow.action.open_original"), frames: frames)
                let menu = NSMenu()
                menu.addItem(.sectionHeader(title: header))
                if let detail, !detail.isEmpty {
                    let row = menu.addItem(withTitle: detail, action: nil, keyEquivalent: "")
                    row.attributedTitle = NSAttributedString(
                        string: detail, attributes: [.foregroundColor: NSColor.secondaryLabelColor]
                    )
                }
                menu.addItem(.separator())
                proxy.addNativeMenuRequest(to: menu)
                _ = self.track(menu: menu, proxy: proxy, for: item, target: nil, at: destination)
            }
        }
    }

}

@MainActor
final class OverflowAXPathMenuActionProxy: NSObject, NSMenuDelegate {
    private(set) var selectedPath: OverflowAXPath?
    private(set) var requestedNativeMenu = false
    private var paths: [ObjectIdentifier: OverflowAXPath] = [:]
    private var lazySubmenus: [ObjectIdentifier: OverflowAXPath] = [:]
    private var menus: [ObjectIdentifier: NSMenu] = [:]
    private var prefetchedSubmenus: [OverflowAXPath: [OverflowAXMenuNode]] = [:]
    private var submenuTasks: [OverflowAXPath: Task<Void, Never>] = [:]
    let nativeMenuTitle: String
    let frames: [CGRect]

    init(nativeMenuTitle: String, frames: [CGRect] = []) {
        self.nativeMenuTitle = nativeMenuTitle
        self.frames = frames
    }

    func register(_ item: NSMenuItem, path: OverflowAXPath) {
        paths[ObjectIdentifier(item)] = path
    }

    func select(_ sender: NSMenuItem) {
        selectedPath = paths[ObjectIdentifier(sender)]
    }

    func addNativeMenuRequest(to menu: NSMenu) {
        let item = menu.addItem(withTitle: nativeMenuTitle, action: #selector(openNativeMenu), keyEquivalent: "")
        item.target = self
    }

    @objc func selectItem(_ sender: NSMenuItem) {
        select(sender)
    }

    @objc func openNativeMenu() {
        requestedNativeMenu = true
    }

    func populateLazilyOnOpen(_ menu: NSMenu, submenuPath: OverflowAXPath) {
        lazySubmenus[ObjectIdentifier(menu)] = submenuPath
        menus[ObjectIdentifier(menu)] = menu
        menu.delegate = self
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard let item, let submenu = item.submenu,
              let path = lazySubmenus[ObjectIdentifier(submenu)] else { return }
        prefetch(path)
    }

    private func prefetch(_ path: OverflowAXPath) {
        guard prefetchedSubmenus[path] == nil, submenuTasks[path] == nil else { return }
        let request = OverflowAXSubmenuRequest(
            path: path, frames: frames,
            deadline: ContinuousClock.now.advanced(by: .milliseconds(350))
        )
        submenuTasks[path] = Task { @MainActor [weak self] in
            let result = await OverflowAXWorker.shared.captureSubmenu(request)
            guard let self, !Task.isCancelled else { return }
            self.submenuTasks[path] = nil
            if let result, !result.isEmpty {
                self.prefetchedSubmenus[path] = result
                self.fillMenus(for: path)
            }
        }
    }

    private func fillMenus(for path: OverflowAXPath) {
        for (identity, submenuPath) in lazySubmenus where submenuPath == path {
            guard let menu = menus[identity] else { continue }
            populate(menu, path: path)
        }
    }

    private func populate(_ menu: NSMenu, path: OverflowAXPath) {
        guard let nodes = prefetchedSubmenus[path], !nodes.isEmpty else { return }
        menu.removeAllItems()
        MenuBarOverflowController.append(nodes, to: menu, pid: path.pid, proxy: self)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let submenuPath = lazySubmenus[ObjectIdentifier(menu)] else { return }
        if prefetchedSubmenus[submenuPath] != nil {
            populate(menu, path: submenuPath)
        } else {
            prefetch(submenuPath)
        }
        if menu.items.isEmpty, menu.items.allSatisfy({ $0.title != nativeMenuTitle }) {
            let item = menu.addItem(withTitle: nativeMenuTitle, action: #selector(openNativeMenu), keyEquivalent: "")
            item.target = self
        }
    }
}
