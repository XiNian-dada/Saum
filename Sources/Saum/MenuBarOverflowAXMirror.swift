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
    private enum MirrorAttemptOutcome {
        case captured(OverflowAXMenuSnapshot)
        case noMenu
        case transientFailure
    }

    func presentMirroredMenu(
        for item: CapturedOverflowItem,
        currentWindow: StatusBarWindowSnapshot,
        target: AXUIElement?,
        at destination: PanelAnchor
    ) -> Bool {
        guard let panel, panel.isVisible else { return false }
        let copies = menuBarCopies(of: currentWindow, in: Self.scanRawStatusWindows())
        var targetPID = item.resolvedPID ?? currentWindow.ownerPID
        if let target {
            var resolvedPID: pid_t = 0
            if AXUIElementGetPid(target, &resolvedPID) == .success { targetPID = resolvedPID }
        }
        let resolvedTargetPID = targetPID
        let frames = [currentWindow.bounds, item.snapshot.bounds] + copies.map(\.bounds)
        let hostBundle = NSRunningApplication(processIdentifier: currentWindow.ownerPID)?.bundleIdentifier?.lowercased()
        let isProxy = hostBundle == "com.apple.controlcenter" || hostBundle == "com.apple.systemuiserver"
        let candidatePIDs = target == nil && item.resolvedPID == nil && isProxy
            ? NSWorkspace.shared.runningApplications.map(\.processIdentifier).filter {
                $0 > 0 && $0 != getpid() && $0 != currentWindow.ownerPID
            } : []
        let proxy = OverflowAXPathMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"))
        forwardingTask = Task { @MainActor [weak self, weak panel] in
            let result = await Task.detached(priority: .userInitiated) {
                let ownerPID = Self.resolveProxyOwnerPID(
                    candidatePIDs: candidatePIDs, frames: frames,
                    deadline: ContinuousClock.now.advanced(by: .milliseconds(450))
                ) ?? resolvedTargetPID
                return (pid: ownerPID, snapshot: Self.captureMirroredMenu(pid: ownerPID, frames: frames))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.forwardingTask = nil
            guard let panel, self.panel === panel, panel.isVisible else { return }
            let resolvedTarget = target ?? Self.axMenuRoot(
                pid: result.pid, frames: frames, deadline: ContinuousClock.now.advanced(by: .milliseconds(250))
            )?.element
            guard let snapshot = result.snapshot, !snapshot.items.isEmpty else {
                self.fallbackAfterMirrorMiss(for: item, current: currentWindow, target: resolvedTarget, at: destination)
                return
            }
            let menu = Self.makeMirroredMenu(snapshot, proxy: proxy)
            _ = self.track(menu: menu, proxy: proxy, for: item, target: resolvedTarget, at: destination)
        }
        return true
    }

    /// Captures only the top-level rows of an overflow status item's `AXMenu` off the main thread.
    /// Submenus record their AX path and populate lazily on hover so large menus (e.g. proxy lists)
    /// open immediately instead of exhausting the timeout budget.
    nonisolated static func captureMirroredMenu(
        pid: pid_t,
        frames: [CGRect],
        budget: Duration = .milliseconds(450)
    ) -> OverflowAXMenuSnapshot? {
        let deadline = ContinuousClock.now.advanced(by: budget)
        guard pid > 0, !frames.isEmpty, ContinuousClock.now < deadline else { return nil }
        for attempt in 0..<2 {
            switch captureMirrorAttempt(pid: pid, frames: frames, deadline: deadline) {
            case let .captured(snapshot):
                return snapshot
            case .noMenu:
                return nil
            case .transientFailure:
                guard attempt == 0, OverflowAXMirrorPolicy.shouldRetryMirrorCapture(
                    outcomeIsTransientFailure: true,
                    remainingMilliseconds: remainingSeconds(until: deadline) * 1000
                ) else { return nil }
                Thread.sleep(forTimeInterval: 0.035)
            }
        }
        return nil
    }

    nonisolated private static func axMenuRoot(
        pid: pid_t,
        frames: [CGRect],
        deadline: ContinuousClock.Instant
    ) -> (index: Int, element: AXUIElement)? {
        let app = AXUIElementCreateApplication(pid)
        guard let extras = axValue(app, kAXExtrasMenuBarAttribute as String, deadline: deadline),
              CFGetTypeID(extras) == AXUIElementGetTypeID(),
              let rootItems = axMenuChildren(unsafeDowncast(extras, to: AXUIElement.self), deadline: deadline),
              !rootItems.isEmpty else { return nil }

        return rootItems.enumerated().first { _, root in
            guard let rootFrame = axMenuFrame(root, deadline: deadline) else { return false }
            return frames.contains { MenuBarOverflowPlanner.matchesAccessibilityFrame(rootFrame, windowFrame: $0) }
        } ?? (rootItems.count == 1 ? (0, rootItems[0]) : nil)

    }

    nonisolated private static func captureMirrorAttempt(
        pid: pid_t,
        frames: [CGRect],
        deadline: ContinuousClock.Instant
    ) -> MirrorAttemptOutcome {
        guard let (rootIndex, root) = axMenuRoot(pid: pid, frames: frames, deadline: deadline),
              let rootChildren = axMenuChildren(root, deadline: deadline) else { return .transientFailure }

        var menus: [(Int, AXUIElement)] = []
        var hasMenuItems = false
        for (index, child) in rootChildren.enumerated() {
            guard let role = axMenuString(child, kAXRoleAttribute as String, deadline: deadline) else { return .transientFailure }
            if role == (kAXMenuRole as String) { menus.append((index, child)) }
            if role == (kAXMenuItemRole as String) { hasMenuItems = true }
        }
        guard menus.count <= 1 else { return .transientFailure }
        if menus.isEmpty && !hasMenuItems { return .noMenu }

        let rows: [AXUIElement]
        let prefix: [Int]
        if let (index, menu) = menus.first {
            guard let menuRows = axMenuChildren(menu, deadline: deadline), !menuRows.isEmpty else { return .transientFailure }
            (rows, prefix) = (menuRows, [rootIndex, index])
        } else {
            (rows, prefix) = (rootChildren, [rootIndex])
        }

        guard let snapshot = captureSingleLevelRows(rows, prefix: prefix, deadline: deadline),
              !snapshot.isEmpty else { return .transientFailure }
        return .captured(OverflowAXMenuSnapshot(pid: pid, items: snapshot))
    }

    /// Captures a single submenu level on demand when the user hovers over a mirrored submenu row.
    nonisolated static func captureMirroredSubmenu(
        pid: pid_t,
        path: [Int],
        budget: Duration = .milliseconds(350)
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
                    let proxy = OverflowAXMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"))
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
                    proxy.addOriginalMenuItem(to: menu)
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

    // MARK: - Budgeted AX Traversal Helpers

    nonisolated private static func remainingSeconds(until deadline: ContinuousClock.Instant) -> Double {
        let now = ContinuousClock.now
        guard now < deadline else { return 0 }
        let components = now.duration(to: deadline).components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }

    nonisolated private static func supportsInteractiveAXAction(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.08)
        var namesRef: CFArray?
        let status = AXUIElementCopyActionNames(element, &namesRef)
        if status == .cannotComplete { return true }
        guard status == .success, let names = namesRef as? [String] else { return false }
        return names.contains(kAXPressAction as String) || names.contains(kAXShowMenuAction as String)
    }

    nonisolated static func resolveProxyOwnerPID(
        candidatePIDs: [pid_t],
        frames: [CGRect],
        deadline: ContinuousClock.Instant
    ) -> pid_t? {
        guard !candidatePIDs.isEmpty, !frames.isEmpty else { return nil }
        for pid in candidatePIDs {
            guard ContinuousClock.now < deadline else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.06)
            var extrasRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
                  let extrasRef,
                  CFGetTypeID(extrasRef) == AXUIElementGetTypeID() else { continue }
            let extras = unsafeDowncast(extrasRef, to: AXUIElement.self)
            guard let items = axMenuChildren(extras, deadline: deadline) else { continue }
            for item in items {
                guard let itemFrame = axMenuFrame(item, deadline: deadline) else { continue }
                if frames.contains(where: { MenuBarOverflowPlanner.matchesAccessibilityFrame(itemFrame, windowFrame: $0) }) {
                    return pid
                }
            }
        }
        return nil
    }

    nonisolated private static func axValue(
        _ element: AXUIElement,
        _ key: String,
        deadline: ContinuousClock.Instant
    ) -> CFTypeRef? {
        let remaining = remainingSeconds(until: deadline)
        guard remaining > 0 else { return nil }
        AXUIElementSetMessagingTimeout(element, OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining))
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

    /// Reads AX children cleanly: treats unsupported/noValue `AXChildren` or `AXVisibleChildren` on leaf items as `[]`
    /// while returning `nil` on IPC timeout (`.cannotComplete`), invalid element, or expired deadline.
    nonisolated private static func axMenuChildren(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> [AXUIElement]? {
        let remaining = remainingSeconds(until: deadline)
        guard remaining > 0 else { return nil }
        AXUIElementSetMessagingTimeout(element, OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining))
        var ref: CFTypeRef?
        let primaryStatus = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref)
        switch primaryStatus {
        case .success:
            let list = (ref as? [AXUIElement]) ?? []
            if !list.isEmpty { return ContinuousClock.now < deadline ? list : nil }
            return axVisibleChildrenFallback(element, deadline: deadline, defaultEmpty: true)
        case .attributeUnsupported, .noValue:
            return axVisibleChildrenFallback(element, deadline: deadline, defaultEmpty: true)
        default:
            return nil
        }
    }

    nonisolated private static func axVisibleChildrenFallback(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant,
        defaultEmpty: Bool
    ) -> [AXUIElement]? {
        let remaining = remainingSeconds(until: deadline)
        guard remaining > 0 else { return nil }
        AXUIElementSetMessagingTimeout(element, OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining))
        var visibleRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXVisibleChildrenAttribute as CFString, &visibleRef)
        switch status {
        case .success:
            let list = (visibleRef as? [AXUIElement]) ?? []
            return ContinuousClock.now < deadline ? list : nil
        case .attributeUnsupported, .noValue:
            return ContinuousClock.now < deadline && defaultEmpty ? [] : nil
        default:
            return nil
        }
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
                  let rowRole = axMenuString(row, kAXRoleAttribute as String, deadline: deadline) else {
                return nil
            }
            if rowRole != (kAXMenuItemRole as String) {
                if rowRole == (kAXGroupRole as String), !result.isEmpty, !result[result.count - 1].separator {
                    result.append(OverflowAXMenuNode(
                        title: "", subtitle: nil, enabled: false, mark: .none,
                        path: nil, submenuPath: nil, separator: true
                    ))
                }
                continue
            }
            let title = axMenuString(row, kAXTitleAttribute as String, deadline: deadline)
                ?? axMenuString(row, kAXDescriptionAttribute as String, deadline: deadline) ?? ""
            let path = prefix + [index]
            guard let rowChildren = axMenuChildren(row, deadline: deadline) else { return nil }

            if (2...3).contains(rowChildren.count),
               let switchNode = captureSwitchRow(rowChildren: rowChildren, path: path, deadline: deadline) {
                result.append(switchNode)
                continue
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

            let submenuIndex = rowChildren.enumerated().first { _, child in
                axMenuString(child, kAXRoleAttribute as String, deadline: deadline) == (kAXMenuRole as String)
            }?.offset
            let resolvedTitle = title.isEmpty ? customRowFallbackTitle(in: rowChildren, deadline: deadline) : title
            guard !resolvedTitle.isEmpty else { continue }

            let hasSubmenu = submenuIndex != nil
            let mark: OverflowAXMenuNode.Mark = (marked?.isEmpty != false)
                ? .none
                : ((marked == "-" || marked == "–") ? .mixed : .on)
            result.append(OverflowAXMenuNode(
                title: resolvedTitle,
                subtitle: nil,
                enabled: enabled,
                mark: mark,
                path: hasSubmenu ? nil : (enabled ? path : nil),
                submenuPath: submenuIndex.map { path + [$0] },
                separator: false
            ))
        }
        while result.last?.separator == true { result.removeLast() }
        return result
    }

    nonisolated private static func captureSwitchRow(
        rowChildren: [AXUIElement],
        path: [Int],
        deadline: ContinuousClock.Instant
    ) -> OverflowAXMenuNode? {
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
                return nil
            }
        }
        guard let (childIndex, toggle) = control, let label = labels.first else { return nil }
        let enabled = (axValue(toggle, kAXEnabledAttribute as String, deadline: deadline) as? NSNumber)?.boolValue ?? false
        let isOn = (axValue(toggle, kAXValueAttribute as String, deadline: deadline) as? NSNumber)?.boolValue ?? false
        guard ContinuousClock.now < deadline else { return nil }
        return OverflowAXMenuNode(
            title: label,
            subtitle: labels.dropFirst().first,
            enabled: enabled,
            mark: isOn ? .on : .none,
            path: path + [childIndex],
            submenuPath: nil,
            separator: false
        )
    }

    nonisolated private static func customRowFallbackTitle(
        in rowChildren: [AXUIElement],
        deadline: ContinuousClock.Instant
    ) -> String {
        var parts: [String] = []
        for child in rowChildren {
            guard ContinuousClock.now < deadline else { break }
            if let text = axMenuString(child, kAXValueAttribute as String, deadline: deadline)
                ?? axMenuString(child, kAXTitleAttribute as String, deadline: deadline) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            }
        }
        return parts.joined(separator: " ")
    }
}
