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

/// Keeps Accessibility IPC off the main-thread menu construction path and resolves actions by fresh paths.
extension MenuBarOverflowController {
    enum MirrorAttemptOutcome: Sendable {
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
        let proxy = OverflowAXPathMenuActionProxy(nativeMenuTitle: state.t("overflow.action.open_original"), frames: frames)
        forwardingTask = Task { @MainActor [weak self, weak panel] in
            guard !Task.isCancelled else { return }
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(450))
            let result = await OverflowAXWorker.shared.captureMenu(
                pid: resolvedTargetPID, candidatePIDs: candidatePIDs, frames: frames, deadline: deadline
            )
            guard let self, !Task.isCancelled else { return }
            self.forwardingTask = nil
            guard let panel, self.panel === panel, self.isShown else { return }
            guard let snapshot = result.snapshot, !snapshot.items.isEmpty else {
                guard let fresh = self.currentWindow(for: item.snapshot, includingOffscreen: true) else {
                    self.showMenuFeedback("overflow.feedback.native_click_unavailable", for: item)
                    return
                }
                self.fallbackAfterMirrorMiss(for: item, current: fresh, targetPID: result.pid, frames: frames, at: destination)
                return
            }
            let menu = Self.makeMirroredMenu(snapshot, proxy: proxy)
            _ = self.track(menu: menu, proxy: proxy, for: item, target: target, at: destination)
        }
        return true
    }

    nonisolated private static func axMenuRoot(
        pid: pid_t,
        frames: [CGRect],
        deadline: ContinuousClock.Instant
    ) -> (index: Int, element: AXUIElement)? {
        guard pid > 0, !frames.isEmpty, axTimeout(until: deadline) != nil else { return nil }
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

    /// Value-oriented entry point used by `OverflowAXWorker`; the AX element never leaves the worker.
    nonisolated static func resolveAXMenuBarTarget(
        pid: pid_t,
        frames: [CGRect],
        deadline: ContinuousClock.Instant
    ) -> AXUIElement? {
        axMenuRoot(pid: pid, frames: frames, deadline: deadline)?.element
    }

    nonisolated static func captureMirrorAttempt(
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

    nonisolated static func captureAXSubmenu(
        _ path: OverflowAXPath, frames: [CGRect], deadline: ContinuousClock.Instant
    ) -> [OverflowAXMenuNode]? {
        let parentPath = Array(path.indices.dropLast())
        guard let root = axMenuRoot(pid: path.pid, frames: frames, deadline: deadline), root.index == path.indices.first,
              let parent = resolveAXElement(pid: path.pid, path: parentPath, deadline: deadline),
              let children = axMenuChildren(parent, deadline: deadline), let index = path.indices.last,
              children.indices.contains(index) else { return nil }
        let title = axMenuString(parent, kAXTitleAttribute as String, deadline: deadline)
            ?? axMenuString(parent, kAXDescriptionAttribute as String, deadline: deadline)
        guard (title.flatMap { $0.isEmpty ? nil : $0 } ?? customRowFallbackTitle(in: children, deadline: deadline)) == path.expectedTitle,
              axMenuString(children[index], kAXRoleAttribute as String, deadline: deadline) == kAXMenuRole as String,
              let rows = axMenuChildren(children[index], deadline: deadline) else { return nil }
        return captureSingleLevelRows(rows[...], prefix: path.indices, deadline: deadline)
    }

    @MainActor
    static func makeMirroredMenu(
        _ snapshot: OverflowAXMenuSnapshot,
        proxy: OverflowAXPathMenuActionProxy
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = proxy
        append(snapshot.items, to: menu, pid: snapshot.pid, proxy: proxy)
        return menu
    }

    @MainActor
    static func append(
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

    nonisolated static func performMirroredAction(_ path: OverflowAXPath, frames: [CGRect], deadline: ContinuousClock.Instant) -> Bool {
        let parentPath = Array(path.indices.dropLast())
        guard let root = axMenuRoot(pid: path.pid, frames: frames, deadline: deadline), root.index == path.indices.first,
              let index = path.indices.last,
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
        guard let timeout = axTimeout(until: deadline) else { return false }
        AXElementHelpers.stampTimeout(element, timeout)
        let pressed = AXUIElementPerformAction(element, kAXPressAction as CFString)
        guard pressed == .actionUnsupported, let retryTimeout = axTimeout(until: deadline) else { return pressed == .success }
        AXElementHelpers.stampTimeout(element, retryTimeout)
        return AXUIElementPerformAction(element, kAXPickAction as CFString) == .success
    }

    // MARK: - Budgeted AX Traversal Helpers

    nonisolated static func axTimeout(until deadline: ContinuousClock.Instant) -> Float? {
        guard !Task.isCancelled else { return nil }
        return OverflowAXMirrorPolicy.boundedMessagingTimeoutSeconds(remainingSeconds: remainingSeconds(until: deadline))
    }

    nonisolated static func remainingSeconds(until deadline: ContinuousClock.Instant) -> Double {
        let now = ContinuousClock.now
        guard now < deadline else { return 0 }
        let components = now.duration(to: deadline).components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }

    nonisolated static func supportsInteractiveAXAction(_ element: AXUIElement, deadline: ContinuousClock.Instant) -> Bool {
        guard let timeout = axTimeout(until: deadline) else { return false }
        AXElementHelpers.stampTimeout(element, timeout)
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
            guard let extrasRef = axValue(app, kAXExtrasMenuBarAttribute as String, deadline: deadline),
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

    nonisolated static func axValue(
        _ element: AXUIElement,
        _ key: String,
        deadline: ContinuousClock.Instant
    ) -> CFTypeRef? {
        guard let timeout = axTimeout(until: deadline) else { return nil }
        let result = AXElementHelpers.attributeValue(of: element, attribute: key, timeout: timeout)
        guard result.status == .success,
              ContinuousClock.now < deadline else { return nil }
        return result.value
    }

    nonisolated static func axMenuString(
        _ element: AXUIElement,
        _ key: String,
        deadline: ContinuousClock.Instant
    ) -> String? {
        axValue(element, key, deadline: deadline) as? String
    }

    /// Reads AX children cleanly: treats unsupported/noValue `AXChildren` or `AXVisibleChildren` on leaf items as `[]`
    /// while returning `nil` on IPC timeout (`.cannotComplete`), invalid element, or expired deadline.
    nonisolated static func axMenuChildren(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> [AXUIElement]? {
        let children = AXElementHelpers.children(of: element, timeoutForNextCall: {
            axTimeout(until: deadline)
        })
        guard ContinuousClock.now < deadline else { return nil }
        return children
    }

    nonisolated static func axMenuFrame(
        _ element: AXUIElement,
        deadline: ContinuousClock.Instant
    ) -> CGRect? {
        AXElementHelpers.frame(of: element, timeoutForNextCall: {
            axTimeout(until: deadline)
        }).flatMap { ContinuousClock.now < deadline ? $0 : nil }
    }

    nonisolated static func resolveAXElement(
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
