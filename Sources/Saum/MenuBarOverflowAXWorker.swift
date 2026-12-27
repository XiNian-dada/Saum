import ApplicationServices
import CoreGraphics
import Foundation
import SaumCore

struct OverflowAXSubmenuRequest: Sendable {
    let path: OverflowAXPath
    let frames: [CGRect]
    let deadline: ContinuousClock.Instant
}

struct OverflowAXFallbackRequest: Sendable {
    let pid: pid_t
    let frames: [CGRect]
    let title: String
    let isControlCenter: Bool
    let deadline: ContinuousClock.Instant
}

struct OverflowAXPanelRequest: Sendable {
    let pid: pid_t
    var windowID: CGWindowID? = nil
    var expectedFrame: CGRect = .zero
    var excludedFrames: [CGRect] = []
    let deadline: ContinuousClock.Instant
}

struct OverflowAXPanelInspection: Sendable {
    let frame: CGRect
    let content: CGRect
}

/// AX calls run in synchronous actor turns. Retry delays suspend between calls without holding an AX element.
actor OverflowAXWorker {
    static let shared = OverflowAXWorker()
    typealias AX = MenuBarOverflowController
    var observations: [UInt: [OverflowNativeAXRegistration]] = [:]

    func captureMenu(
        pid: pid_t, candidatePIDs: [pid_t], frames: [CGRect], deadline: ContinuousClock.Instant
    ) async -> (pid: pid_t, snapshot: OverflowAXMenuSnapshot?) {
        let owner = AX.resolveProxyOwnerPID(candidatePIDs: candidatePIDs, frames: frames, deadline: deadline) ?? pid
        for attempt in 0..<2 {
            guard owner > 0, AX.axTimeout(until: deadline) != nil else { break }
            switch AX.captureMirrorAttempt(pid: owner, frames: frames, deadline: deadline) {
            case let .captured(snapshot): return (owner, snapshot)
            case .noMenu: return (owner, nil)
            case .transientFailure:
                guard attempt == 0, OverflowAXMirrorPolicy.shouldRetryMirrorCapture(
                    outcomeIsTransientFailure: true, remainingMilliseconds: AX.remainingSeconds(until: deadline) * 1000
                ) else { return (owner, nil) }
                do { try await Task.sleep(for: .milliseconds(35)) }
                catch { return (owner, nil) }
            }
        }
        return (owner, nil)
    }

    func captureSubmenu(_ request: OverflowAXSubmenuRequest) -> [OverflowAXMenuNode]? {
        AX.captureAXSubmenu(request.path, frames: request.frames, deadline: request.deadline)
    }

    func performAction(_ path: OverflowAXPath, frames: [CGRect], deadline: ContinuousClock.Instant) -> Bool {
        AX.performMirroredAction(path, frames: frames, deadline: deadline)
    }

    func resolveFallback(_ request: OverflowAXFallbackRequest) -> OverflowAXFallbackDisposition? {
        let deadline = request.deadline
        guard let target = AX.resolveAXMenuBarTarget(pid: request.pid, frames: request.frames, deadline: deadline) else { return nil }
        if request.isControlCenter { return .openAccessiblePanel }
        guard let children = AX.axMenuChildren(target, deadline: deadline) else { return nil }
        let hasMenu = children.contains { child in
            let role = AX.axMenuString(child, kAXRoleAttribute as String, deadline: deadline)
            return role == kAXMenuRole as String || role == kAXMenuItemRole as String
        }
        if hasMenu { return .revealNativeIcon }
        let supportsPress = AX.supportsInteractiveAXAction(target, deadline: deadline)
        let title = AX.axMenuString(target, kAXTitleAttribute as String, deadline: deadline)
        let description = AX.axMenuString(target, kAXDescriptionAttribute as String, deadline: deadline)
        guard AX.axTimeout(until: deadline) != nil else { return nil }
        return OverflowAXMirrorPolicy.fallbackDisposition(
            isControlCenter: false, hasAXMenuChild: false, supportsPressAction: supportsPress,
            title: title, description: description, fallbackHeader: request.title
        )
    }

    func menuBarItemHasMenu(pid: pid_t, frames: [CGRect], deadline: ContinuousClock.Instant) -> Bool {
        guard let target = AX.resolveAXMenuBarTarget(pid: pid, frames: frames, deadline: deadline),
              let children = AX.axMenuChildren(target, deadline: deadline) else { return false }
        return children.contains { AX.axMenuString($0, kAXRoleAttribute as String, deadline: deadline) == kAXMenuRole as String }
    }

    func press(pid: pid_t, frames: [CGRect], rightClick: Bool, deadline: ContinuousClock.Instant) -> AXError? {
        guard let target = AX.resolveAXMenuBarTarget(pid: pid, frames: frames, deadline: deadline),
              let timeout = AX.axTimeout(until: deadline) else { return nil }
        let action = rightClick ? kAXShowMenuAction : kAXPressAction
        AXElementHelpers.stampTimeout(target, timeout)
        if rightClick {
            var names: CFArray?
            guard AXUIElementCopyActionNames(target, &names) == .success,
                  (names as? [String])?.contains(action as String) == true,
                  let timeout = AX.axTimeout(until: deadline) else { return nil }
            AXElementHelpers.stampTimeout(target, timeout)
        }
        return AXUIElementPerformAction(target, action as CFString)
    }

    func panelFrames(pid: pid_t, deadline: ContinuousClock.Instant) -> [CGRect]? {
        let frames = statusPanels(pid: pid, deadline: deadline).map { $0.1 }
        return AX.axTimeout(until: deadline) == nil ? nil : frames
    }

    func inspectPanel(_ request: OverflowAXPanelRequest) -> OverflowAXPanelInspection? {
        guard let (window, frame) = findPanel(request) else { return nil }
        let content = visiblePanelContent(window, frame: frame, deadline: request.deadline)
        return OverflowAXPanelInspection(frame: frame, content: content)
    }

    func placePanel(_ request: OverflowAXPanelRequest, origin: CGPoint) -> Bool {
        guard let (window, _) = findPanel(request), let timeout = AX.axTimeout(until: request.deadline) else { return false }
        AXElementHelpers.stampTimeout(window, timeout)
        var writable = DarwinBoolean(false)
        var point = origin
        guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success,
              writable.boolValue, let value = AXValueCreate(.cgPoint, &point),
              request.windowID.map({ AX.isWindowOnScreen($0, ownerPID: request.pid) }) ?? true,
              let timeout = AX.axTimeout(until: request.deadline) else { return false }
        AXElementHelpers.stampTimeout(window, timeout)
        guard AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success,
              let moved = AX.axMenuFrame(window, deadline: request.deadline) else { return false }
        return abs(moved.minX - point.x) <= 2 && abs(moved.minY - point.y) <= 2
    }

    func findPanel(_ request: OverflowAXPanelRequest) -> (AXUIElement, CGRect)? {
        var expected = request.expectedFrame
        if let id = request.windowID {
            guard let live = AX.nativeWindowFrame(id, ownerPID: request.pid) else { return nil }
            expected = live
        }
        let panels = statusPanels(pid: request.pid, deadline: request.deadline).filter { _, frame in
            !request.excludedFrames.contains { Self.matches($0, frame, tolerance: 2) }
        }
        guard AX.axTimeout(until: request.deadline) != nil else { return nil }
        if expected.isEmpty { return panels.count == 1 ? panels.first : nil }
        let exact = panels.filter { Self.matches($0.1, expected, tolerance: 2) }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        let sameOrigin = panels.filter { abs($0.1.minX - expected.minX) <= 16 && abs($0.1.minY - expected.minY) <= 16 }
        if !sameOrigin.isEmpty { return sameOrigin.count == 1 ? sameOrigin.first : nil }
        guard request.windowID != nil else { return nil }
        let similar = panels.filter { abs($0.1.width - expected.width) <= 48 && abs($0.1.height - expected.height) <= 48 }
        return similar.count == 1 ? similar.first : nil
    }

    static func matches(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance && abs(lhs.height - rhs.height) <= tolerance
    }

    private func statusPanels(pid: pid_t, deadline: ContinuousClock.Instant) -> [(AXUIElement, CGRect)] {
        guard pid > 0, AX.axTimeout(until: deadline) != nil else { return [] }
        let app = AXUIElementCreateApplication(pid)
        let windows = AX.axValue(app, kAXWindowsAttribute as String, deadline: deadline) as? [AXUIElement] ?? []
        let extrasValue = AX.axValue(app, kAXExtrasMenuBarAttribute as String, deadline: deadline)
        let extras = extrasValue.flatMap { value -> [AXUIElement]? in
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return AX.axMenuChildren(unsafeDowncast(value, to: AXUIElement.self), deadline: deadline)
        } ?? []
        let panelSubroles = [kAXSystemDialogSubrole as String, kAXDialogSubrole as String, kAXUnknownSubrole as String, ""]
        var panels: [(AXUIElement, CGRect)] = []
        for window in windows + extras {
            guard AX.axTimeout(until: deadline) != nil else { break }
            guard !panels.contains(where: { CFEqual($0.0, window) }) else { continue }
            let role = AX.axMenuString(window, kAXRoleAttribute as String, deadline: deadline)
            guard role == kAXPopoverRole as String || (role == kAXWindowRole as String && panelSubroles.contains(
                AX.axMenuString(window, kAXSubroleAttribute as String, deadline: deadline) ?? ""
            )), let frame = AX.axMenuFrame(window, deadline: deadline), frame.width >= 36, frame.height > 40 else { continue }
            panels.append((window, frame))
        }
        return panels
    }

    private func visiblePanelContent(_ window: AXUIElement, frame: CGRect, deadline: ContinuousClock.Instant) -> CGRect {
        var children = AX.axMenuChildren(window, deadline: deadline) ?? []
        if AX.axMenuString(window, kAXRoleAttribute as String, deadline: deadline) == kAXPopoverRole as String,
           let child = children.first, let content = AX.axMenuFrame(child, deadline: deadline), !content.isEmpty { return content }
        for _ in 0..<4 {
            guard children.count == 1, let group = children.first,
                  AX.axMenuString(group, kAXRoleAttribute as String, deadline: deadline) == kAXGroupRole as String else { break }
            children = AX.axMenuChildren(group, deadline: deadline) ?? []
        }
        let bounds = children.compactMap { AX.axMenuFrame($0, deadline: deadline) }.reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isEmpty, frame.contains(bounds), frame.height - bounds.height > 48 || frame.width - bounds.width > 48 else { return frame }
        return bounds.insetBy(dx: 0, dy: -12).intersection(frame)
    }
}
