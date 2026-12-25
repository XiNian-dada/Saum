import AppKit
import ApplicationServices
import CoreGraphics
import SaumCore

/// Architecture: Identifies mirrored-menu actions by process and positional path, avoiding stale element captures.
/// Performance: Menu snapshots read only one visible level. Submenu AX work is deferred until hover.
/// Troubleshooting: Missing rows generally indicate an expired AX budget, unavailable permission, or unsupported owner.
struct OverflowAXPath: Hashable, Sendable {
    let pid: pid_t
    let indices: [Int]
    let expectedTitle: String
}

/// A value-only row snapshot safe to hand from the background AX walk to AppKit menu construction.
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

/// Top-level menu rows captured within one bounded accessibility deadline.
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

/// Keeps Accessibility IPC off the main-thread menu construction path and resolves actions by fresh paths.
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
        guard let panel, isShown else { return false }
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
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                let ownerPID = Self.resolveProxyOwnerPID(
                    candidatePIDs: candidatePIDs, frames: frames,
                    deadline: ContinuousClock.now.advanced(by: .milliseconds(450))
                ) ?? resolvedTargetPID
                return (pid: ownerPID, snapshot: Self.captureMirroredMenu(pid: ownerPID, frames: frames))
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.forwardingTask = nil
            guard let panel, self.panel === panel, self.isShown else { return }
            // Most selections use only a path. Resolve a live AX root only for native fallback.
            func resolvedTarget() -> AXUIElement? {
                target ?? Self.axMenuRoot(
                    pid: result.pid, frames: frames, deadline: ContinuousClock.now.advanced(by: .milliseconds(250))
                )?.element
            }
            guard let snapshot = result.snapshot, !snapshot.items.isEmpty else {
                guard let fresh = self.currentWindow(for: item.snapshot, includingOffscreen: true) else {
                    self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                    return
                }
                self.fallbackAfterMirrorMiss(for: item, current: fresh, target: resolvedTarget(), at: destination)
                return
            }
            let menu = Self.makeMirroredMenu(snapshot, proxy: proxy)
            _ = self.track(menu: menu, proxy: proxy, for: item, target: resolvedTarget(), at: destination)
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
            guard !Task.isCancelled else { return nil }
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

        guard let snapshot = captureSingleLevelRows(rows[...], prefix: prefix, deadline: deadline),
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
        return captureSingleLevelRows(subRows[...], prefix: path, deadline: deadline)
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
            if node.enabled, let path = node.path {
                proxy.register(item, path: OverflowAXPath(pid: pid, indices: path, expectedTitle: node.title))
                item.target = proxy
            }
            if let submenuPath = node.submenuPath {
                let submenu = NSMenu(title: node.title)
                submenu.autoenablesItems = false
                proxy.populateLazilyOnOpen(submenu, submenuPath: OverflowAXPath(pid: pid, indices: submenuPath, expectedTitle: node.title))
                item.submenu = submenu
            }
            menu.addItem(item)
        }
    }

    nonisolated static func performMirroredAction(_ path: OverflowAXPath) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(350))
        let parentPath = Array(path.indices.dropLast())
        guard !Task.isCancelled, let index = path.indices.last,
              let parent = resolveAXElement(pid: path.pid, path: parentPath, deadline: deadline),
              let children = axMenuChildren(parent, deadline: deadline), children.indices.contains(index) else { return false }
        let element = children[index]
        // A dynamic menu may have inserted a different command at the selected index.
        if axMenuString(element, kAXRoleAttribute as String, deadline: deadline) == kAXMenuItemRole as String {
            guard let row = captureSingleLevelRows(children[index...index], prefix: parentPath, deadline: deadline)?.first,
                  row.path == path.indices, row.title == path.expectedTitle else { return false }
        } else {
            guard (2...3).contains(children.count),
                  let row = captureSwitchRow(rowChildren: children, path: parentPath, deadline: deadline),
                  row.path == path.indices, row.title == path.expectedTitle else { return false }
        }
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
        AXElementHelpers.stampTimeout(element, 0.06)
        let pressed = AXUIElementPerformAction(element, kAXPressAction as CFString)
        guard pressed == .actionUnsupported, !Task.isCancelled, ContinuousClock.now < deadline else { return pressed == .success }
        return AXUIElementPerformAction(element, kAXPickAction as CFString) == .success
    }

    // MARK: - Budgeted AX Traversal Helpers

    nonisolated private static func remainingSeconds(until deadline: ContinuousClock.Instant) -> Double {
        let now = ContinuousClock.now
        guard now < deadline else { return 0 }
        let components = now.duration(to: deadline).components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }

    nonisolated static func supportsInteractiveAXAction(_ element: AXUIElement) -> Bool {
        AXElementHelpers.stampTimeout(element, 0.08)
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
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            let app = AXUIElementCreateApplication(pid)
            let result = AXElementHelpers.attributeValue(
                of: app,
                attribute: kAXExtrasMenuBarAttribute as String,
                timeout: 0.06
            )
            guard result.status == .success,
                  let extrasRef = result.value,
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
        let result = AXElementHelpers.attributeValue(
            of: element,
            attribute: key,
            timeout: OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining)
        )
        guard result.status == .success,
              ContinuousClock.now < deadline else { return nil }
        return result.value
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
        let children = AXElementHelpers.children(of: element, timeoutForNextCall: {
            let remaining = remainingSeconds(until: deadline)
            guard remaining > 0 else { return nil }
            return OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining)
        })
        guard ContinuousClock.now < deadline else { return nil }
        return children
    }

    nonisolated private static func axMenuFrame(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> CGRect? {
        AXElementHelpers.frame(of: element, timeoutForNextCall: {
            let remaining = remainingSeconds(until: deadline)
            guard remaining > 0 else { return nil }
            return OverflowAXMirrorPolicy.perCallMessagingTimeoutSeconds(remainingSeconds: remaining)
        }).flatMap { ContinuousClock.now < deadline ? $0 : nil }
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
            guard !Task.isCancelled, let children = axMenuChildren(element, deadline: deadline),
                  children.indices.contains(index) else { return nil }
            element = children[index]
        }
        return element
    }

    nonisolated private static func captureSingleLevelRows(
        _ rows: ArraySlice<AXUIElement>,
        prefix: [Int],
        deadline: ContinuousClock.Instant
    ) -> [OverflowAXMenuNode]? {
        guard ContinuousClock.now < deadline else { return nil }
        var result: [OverflowAXMenuNode] = []
        for index in rows.indices {
            let row = rows[index]
            guard !Task.isCancelled, ContinuousClock.now < deadline,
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
            guard ContinuousClock.now < deadline else { return nil }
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
            path: enabled ? path + [childIndex] : nil,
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
