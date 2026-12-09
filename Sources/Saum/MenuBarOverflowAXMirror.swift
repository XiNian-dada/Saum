import AppKit
import ApplicationServices
import CoreGraphics
import SaumCore

struct OverflowAXPath: Hashable, Sendable {
    let pid: pid_t
    let indices: [Int]
}

struct OverflowAXMenuNode: Sendable {
    enum Mark: Equatable, Sendable { case none, on, mixed }
    let title: String
    let subtitle: String?
    let enabled: Bool
    let mark: Mark
    let path: [Int]?
    /// Path to an `AXMenu` child populated lazily when the user hovers the submenu.
    let submenuPath: [Int]?
    let separator: Bool
}

struct OverflowAXMenuSnapshot: Sendable {
    let pid: pid_t
    let items: [OverflowAXMenuNode]
}

@MainActor
final class OverflowAXPathMenuActionProxy: NSObject, NSMenuDelegate {
    private(set) var selectedPath: OverflowAXPath?
    private(set) var requestedNativeMenu = false
    private var paths: [ObjectIdentifier: OverflowAXPath] = [:]
    private var lazySubmenus: [ObjectIdentifier: OverflowAXPath] = [:]
    let nativeMenuTitle: String

    init(nativeMenuTitle: String) {
        self.nativeMenuTitle = nativeMenuTitle
    }

    func register(_ item: NSMenuItem, path: OverflowAXPath) {
        paths[ObjectIdentifier(item)] = path
    }

    func select(_ sender: NSMenuItem) {
        selectedPath = paths[ObjectIdentifier(sender)]
    }

    @objc func selectItem(_ sender: NSMenuItem) {
        select(sender)
    }

    @objc func openNativeMenu() {
        requestedNativeMenu = true
    }

    func populateLazilyOnOpen(_ menu: NSMenu, submenuPath: OverflowAXPath) {
        lazySubmenus[ObjectIdentifier(menu)] = submenuPath
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let submenuPath = lazySubmenus.removeValue(forKey: ObjectIdentifier(menu)) else { return }
        menu.removeAllItems()
        if let nodes = MenuBarOverflowController.captureMirroredSubmenu(
            pid: submenuPath.pid,
            path: submenuPath.indices
        ), !nodes.isEmpty {
            MenuBarOverflowController.append(nodes, to: menu, pid: submenuPath.pid, proxy: self)
        }
        if menu.items.isEmpty {
            let item = menu.addItem(withTitle: nativeMenuTitle, action: #selector(openNativeMenu), keyEquivalent: "")
            item.target = self
        }
    }
}

extension MenuBarOverflowController {
    /// Captures only the top-level rows of an overflow status item's `AXMenu` off the main thread.
    /// Submenus record their AX path and populate lazily on hover so large menus (e.g. proxy lists)
    /// open immediately instead of exhausting the timeout budget.
    nonisolated static func captureMirroredMenu(
        pid: pid_t,
        frames: [CGRect],
        budget: Duration = .milliseconds(250)
    ) -> OverflowAXMenuSnapshot? {
        let deadline = ContinuousClock.now.advanced(by: budget)
        guard pid > 0, !frames.isEmpty, ContinuousClock.now < deadline else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let extras = axValue(app, kAXExtrasMenuBarAttribute as String, deadline: deadline),
              CFGetTypeID(extras) == AXUIElementGetTypeID(),
              let rootItems = axMenuChildren(unsafeDowncast(extras, to: AXUIElement.self), deadline: deadline),
              !rootItems.isEmpty else { return nil }

        let matchedRoot: (Int, AXUIElement)? = rootItems.enumerated().first { _, root in
            guard let rootFrame = axMenuFrame(root, deadline: deadline) else { return false }
            return frames.contains { MenuBarOverflowPlanner.matchesAccessibilityFrame(rootFrame, windowFrame: $0) }
        } ?? (rootItems.count == 1 ? (0, rootItems[0]) : nil)

        guard let (rootIndex, root) = matchedRoot,
              let rootChildren = axMenuChildren(root, deadline: deadline) else { return nil }

        var menus: [(Int, AXUIElement)] = []
        for (index, child) in rootChildren.enumerated()
            where axMenuString(child, kAXRoleAttribute as String, deadline: deadline) == (kAXMenuRole as String) {
            menus.append((index, child))
        }
        guard menus.count <= 1 else { return nil }

        let rows: [AXUIElement]
        let prefix: [Int]
        if let (index, menu) = menus.first {
            guard let menuRows = axMenuChildren(menu, deadline: deadline) else { return nil }
            (rows, prefix) = (menuRows, [rootIndex, index])
        } else {
            (rows, prefix) = (rootChildren, [rootIndex])
        }

        guard let snapshot = captureSingleLevelRows(rows, prefix: prefix, deadline: deadline),
              !snapshot.isEmpty else { return nil }
        return OverflowAXMenuSnapshot(pid: pid, items: snapshot)
    }

    /// Captures a single submenu level on demand when the user hovers over a mirrored submenu row.
    nonisolated static func captureMirroredSubmenu(
        pid: pid_t,
        path: [Int],
        budget: Duration = .milliseconds(250)
    ) -> [OverflowAXMenuNode]? {
        let deadline = ContinuousClock.now.advanced(by: budget)
        guard let menuElement = resolveAXElement(pid: pid, path: path, deadline: deadline),
              let subRows = axMenuChildren(menuElement, deadline: deadline) else { return nil }
        return captureSingleLevelRows(subRows, prefix: path, deadline: deadline)
    }

    @MainActor
    static func makeMirroredMenu(
        _ snapshot: OverflowAXMenuSnapshot,
        proxy: OverflowAXPathMenuActionProxy
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        append(snapshot.items, to: menu, pid: snapshot.pid, proxy: proxy)
        return menu
    }

    @MainActor
    fileprivate static func append(
        _ nodes: [OverflowAXMenuNode],
        to menu: NSMenu,
        pid: pid_t,
        proxy: OverflowAXPathMenuActionProxy
    ) {
        for node in nodes {
            if node.separator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(
                title: node.title,
                action: node.submenuPath == nil ? #selector(OverflowAXPathMenuActionProxy.selectItem(_:)) : nil,
                keyEquivalent: ""
            )
            item.isEnabled = node.enabled
            item.state = node.mark == .on ? .on : (node.mark == .mixed ? .mixed : .off)
            if #available(macOS 14.4, *), let subtitle = node.subtitle {
                item.subtitle = subtitle
            } else if let subtitle = node.subtitle {
                item.title = "\(node.title) · \(subtitle)"
            }
            if let path = node.path {
                proxy.register(item, path: OverflowAXPath(pid: pid, indices: path))
                item.target = proxy
            }
            if let submenuPath = node.submenuPath {
                let submenu = NSMenu(title: node.title)
                proxy.populateLazilyOnOpen(submenu, submenuPath: OverflowAXPath(pid: pid, indices: submenuPath))
                item.submenu = submenu
            }
            menu.addItem(item)
        }
    }

    nonisolated static func performMirroredAction(pid: pid_t, path: [Int]) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(350))
        guard let element = resolveAXElement(pid: pid, path: path, deadline: deadline),
              ContinuousClock.now < deadline else { return false }
        AXUIElementSetMessagingTimeout(element, 0.06)
        let pressed = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return pressed == .actionUnsupported
            ? AXUIElementPerformAction(element, kAXPickAction as CFString) == .success
            : pressed == .success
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
                let descriptions = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
                    .compactMap { Self.axString(target, $0) }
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
                    _ = track(menu: menu, proxy: proxy, for: item, target: target, at: destination)
                    return
                }
                let isControlCenter = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.controlcenter"
                AXUIElementSetMessagingTimeout(target, 0.06)
                let hasAXMenuChild = Self.axChildren(target).contains {
                    Self.axString($0, kAXRoleAttribute) == (kAXMenuRole as String)
                }
                if isControlCenter || !hasAXMenuChild {
                    openAccessiblePanel(from: target, pid: pid, destination: destination, item: item)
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

    // MARK: - Budgeted AX Traversal Helpers

    nonisolated private static func axValue(
        _ element: AXUIElement,
        _ key: String,
        deadline: ContinuousClock.Instant
    ) -> CFTypeRef? {
        guard ContinuousClock.now < deadline else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.04)
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success,
              ContinuousClock.now < deadline else { return nil }
        return result
    }

    nonisolated private static func axMenuString(
        _ element: AXUIElement,
        _ key: String,
        deadline: ContinuousClock.Instant
    ) -> String? {
        axValue(element, key, deadline: deadline) as? String
    }

    /// Reads AX children cleanly: treats unsupported `AXVisibleChildren` on leaf items as `[]`
    /// rather than aborting with `nil` (only returns `nil` when the deadline has expired).
    nonisolated private static func axMenuChildren(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> [AXUIElement]? {
        guard ContinuousClock.now < deadline else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.04)
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
           let list = ref as? [AXUIElement] {
            if !list.isEmpty { return ContinuousClock.now < deadline ? list : nil }
            var visibleRef: CFTypeRef?
            if ContinuousClock.now < deadline,
               AXUIElementCopyAttributeValue(element, kAXVisibleChildrenAttribute as CFString, &visibleRef) == .success,
               let visibleList = visibleRef as? [AXUIElement], !visibleList.isEmpty {
                return ContinuousClock.now < deadline ? visibleList : nil
            }
            return ContinuousClock.now < deadline ? [] : nil
        }
        guard ContinuousClock.now < deadline else { return nil }
        var visibleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXVisibleChildrenAttribute as CFString, &visibleRef) == .success,
           let visibleList = visibleRef as? [AXUIElement] {
            return ContinuousClock.now < deadline ? visibleList : nil
        }
        return ContinuousClock.now < deadline ? [] : nil
    }

    nonisolated private static func axMenuFrame(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> CGRect? {
        guard let posRef = axValue(element, kAXPositionAttribute as String, deadline: deadline),
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              let sizeRef = axValue(element, kAXSizeAttribute as String, deadline: deadline),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posRef, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(sizeRef, to: AXValue.self), .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    nonisolated private static func resolveAXElement(
        pid: pid_t,
        path: [Int],
        deadline: ContinuousClock.Instant
    ) -> AXUIElement? {
        guard pid > 0, !path.isEmpty, ContinuousClock.now < deadline else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let rootRef = axValue(app, kAXExtrasMenuBarAttribute as String, deadline: deadline),
              CFGetTypeID(rootRef) == AXUIElementGetTypeID() else { return nil }
        var element = unsafeDowncast(rootRef, to: AXUIElement.self)
        for index in path {
            guard let children = axMenuChildren(element, deadline: deadline),
                  children.indices.contains(index) else { return nil }
            element = children[index]
        }
        return element
    }

    nonisolated private static func captureSingleLevelRows(
        _ rows: [AXUIElement],
        prefix: [Int],
        deadline: ContinuousClock.Instant
    ) -> [OverflowAXMenuNode]? {
        guard ContinuousClock.now < deadline else { return nil }
        var result: [OverflowAXMenuNode] = []
        for (index, row) in rows.enumerated() {
            guard ContinuousClock.now < deadline,
                  axMenuString(row, kAXRoleAttribute as String, deadline: deadline) == (kAXMenuItemRole as String) else {
                return nil
            }
            let title = axMenuString(row, kAXTitleAttribute as String, deadline: deadline)
                ?? axMenuString(row, kAXDescriptionAttribute as String, deadline: deadline) ?? ""
            let path = prefix + [index]
            guard let rowChildren = axMenuChildren(row, deadline: deadline) else { return nil }

            if (2...3).contains(rowChildren.count) {
                var labels: [String] = []
                var control: (Int, AXUIElement)?
                for (childIndex, child) in rowChildren.enumerated() {
                    let role = axMenuString(child, kAXRoleAttribute as String, deadline: deadline)
                    if role == (kAXStaticTextRole as String),
                       let label = axMenuString(child, kAXValueAttribute as String, deadline: deadline), !label.isEmpty {
                        labels.append(label)
                    } else if axMenuString(child, kAXSubroleAttribute as String, deadline: deadline) == "AXSwitch",
                              control == nil {
                        control = (childIndex, child)
                    } else {
                        control = nil
                        break
                    }
                }
                if let (childIndex, toggle) = control, let label = labels.first {
                    let enabled = (axValue(toggle, kAXEnabledAttribute as String, deadline: deadline) as? NSNumber)?.boolValue ?? false
                    let isOn = (axValue(toggle, kAXValueAttribute as String, deadline: deadline) as? NSNumber)?.boolValue ?? false
                    guard ContinuousClock.now < deadline else { return nil }
                    result.append(OverflowAXMenuNode(
                        title: label,
                        subtitle: labels.dropFirst().first,
                        enabled: enabled,
                        mark: isOn ? .on : .none,
                        path: path + [childIndex],
                        submenuPath: nil,
                        separator: false
                    ))
                    continue
                }
            }

            guard rowChildren.count <= 1,
                  rowChildren.first.map({ axMenuString($0, kAXRoleAttribute as String, deadline: deadline) == (kAXMenuRole as String) }) ?? true else {
                return nil
            }
            if title.isEmpty, rowChildren.isEmpty {
                if !result.isEmpty && !result[result.count - 1].separator {
                    result.append(OverflowAXMenuNode(
                        title: "", subtitle: nil, enabled: false, mark: .none,
                        path: nil, submenuPath: nil, separator: true
                    ))
                }
                continue
            }

            let enabled = (axValue(row, kAXEnabledAttribute as String, deadline: deadline) as? NSNumber)?.boolValue ?? true
            let marked = axMenuString(row, kAXMenuItemMarkCharAttribute as String, deadline: deadline)
            guard ContinuousClock.now < deadline else { return nil }

            let hasSubmenu = rowChildren.first != nil
            let mark: OverflowAXMenuNode.Mark = (marked?.isEmpty != false)
                ? .none
                : ((marked == "-" || marked == "–") ? .mixed : .on)
            result.append(OverflowAXMenuNode(
                title: title,
                subtitle: nil,
                enabled: enabled,
                mark: mark,
                path: hasSubmenu ? nil : path,
                submenuPath: hasSubmenu ? (path + [0]) : nil,
                separator: false
            ))
        }
        while result.last?.separator == true { result.removeLast() }
        return result
    }
}
