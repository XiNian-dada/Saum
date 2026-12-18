import AppKit
import ApplicationServices
import CoreGraphics
import OSLog
import SaumCore

private let overflowHandoffLog = Logger(subsystem: "com.leeinx.saum", category: "OverflowHandoff")

extension MenuBarOverflowController {
    /// Places a newly opened native status-item panel beneath the overflow shelf while keeping any
    /// revealed menu bar anchor intact until the panel closes. Collapsing the reveal barrier while
    /// the panel is still open moves the app's `NSStatusItem` offscreen, which makes apps that track
    /// their status item frame (e.g. BetterDisplay) immediately snap their panel to the left edge
    /// (`X = 0`), causing a jarring top-bar -> top-left -> shelf jump.
    func finishNativeHandoff(
        primaryPIDs: Set<pid_t>,
        proxyPID: pid_t?,
        baselineOnScreenIDs: Set<UInt32>,
        itemBounds: CGRect?,
        initialTrackedID: UInt32? = nil,
        destination: PanelAnchor?
    ) {
        postClickRestoreTask?.cancel()
        postClickRestoreTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.postClickRestoreTask = nil } }
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(1200))
            var trackedID: UInt32? = initialTrackedID
            var trackedPID: pid_t?
            var loggedUnmatched = false

            while !Task.isCancelled, let self {
                if let (id, pid, frame) = Self.openedInterface(
                    primaryPIDs: primaryPIDs,
                    proxyPID: proxyPID,
                    baselineOnScreenIDs: baselineOnScreenIDs,
                    anchoredTo: trackedID == nil ? itemBounds : nil,
                    tracking: trackedID
                ) {
                    if trackedID == nil {
                        trackedID = id
                        self.rememberNativeWindow(id, pid: pid)
                        let frameDesc = Self.formatRect(frame)
                        let destDesc = destination.map { Self.formatAnchor($0) } ?? "nil"
                        overflowHandoffLog.debug(
                            "opened id=\(id, privacy: .public) pid=\(pid, privacy: .public) frame=\(frameDesc, privacy: .public) dest=\(destDesc, privacy: .public)"
                        )
                    }
                    trackedPID = pid

                    if Self.normalAppWindowIDs(for: pid).contains(id), !self.isSettingsPreview {
                        self.endReveal()
                        self.close()
                        return
                    }

                    guard let destination else {
                        if self.forwardingReveal != nil {
                            self.watchNativePanelUntilClosed(windowID: id, ownerPID: pid)
                        }
                        return
                    }

                    if frame.height > 40, primaryPIDs.contains(pid), Self.hasAccessibilityPermission {
                        if let window = Self.movableStatusPanel(of: pid, matching: frame) {
                            AXElementHelpers.stampTimeout(window, 0.08)
                            if self.forwardingReveal != nil {
                                self.watchNativePanelUntilClosed(windowID: id, ownerPID: pid)
                            }
                            let axBefore = Self.axRect(of: window)
                            let content = Self.visiblePanelContent(of: window, frame: axBefore ?? frame)
                            let placed = Self.place(window, at: destination, content: content, centered: true)
                            let axAfter = Self.axRect(of: window)
                            let beforeDesc = Self.formatRect(axBefore)
                            let contentDesc = Self.formatRect(content)
                            let afterDesc = Self.formatRect(axAfter)
                            let msg = "place pid=\(pid) ok=\(placed) before=\(beforeDesc) content=\(contentDesc) after=\(afterDesc)"
                            overflowHandoffLog.debug("\(msg, privacy: .public)")

                            // Keep re-anchoring to the true computed destination while the owning app's
                            // open/height animation finishes (e.g. BetterDisplay opens a 66pt stub and
                            // expands to 827pt ~450-550ms later, re-anchoring to its NSStatusItem on resize).
                            let settleDeadline = ContinuousClock.now.advanced(by: .milliseconds(760))
                            var lastHeight = axAfter?.height ?? frame.height
                            var stableSince = ContinuousClock.now
                            while !Task.isCancelled, ContinuousClock.now < settleDeadline {
                                try? await Task.sleep(for: .milliseconds(20))
                                guard !Task.isCancelled,
                                      Self.isWindowOnScreen(id, ownerPID: pid),
                                      let settled = Self.axRect(of: window) else { return }
                                if CGEventSource.buttonState(.combinedSessionState, button: .left) { continue }
                                let settledContent = Self.visiblePanelContent(of: window, frame: settled)
                                let expected = Self.expectedWindowOrigin(
                                    for: settled,
                                    at: destination,
                                    content: settledContent,
                                    centered: true
                                )
                                let offTarget = abs(settled.minX - expected.x) > 4 || abs(settled.minY - expected.y) > 4
                                let heightChanged = abs(settled.height - lastHeight) > 2
                                if offTarget || heightChanged {
                                    lastHeight = settled.height
                                    stableSince = .now
                                    if offTarget {
                                        let retryOK = Self.place(
                                            window,
                                            at: destination,
                                            content: settledContent,
                                            centered: true
                                        )
                                        let retried = Self.axRect(of: window)
                                        let driftedDesc = Self.formatRect(settled)
                                        let retriedDesc = Self.formatRect(retried)
                                        overflowHandoffLog.debug(
                                            "settle drifted=\(driftedDesc, privacy: .public) ok=\(retryOK, privacy: .public) after=\(retriedDesc, privacy: .public)"
                                        )
                                    }
                                } else {
                                    let quietWindow: Duration = settled.height > 140 ? .milliseconds(220) : .milliseconds(560)
                                    if stableSince.duration(to: .now) >= quietWindow { return }
                                }
                            }
                            return
                        } else if !loggedUnmatched {
                            loggedUnmatched = true
                            let panelCount = Self.statusPanels(of: pid).count
                            overflowHandoffLog.debug(
                                "movableStatusPanel nil pid=\(pid, privacy: .public) frame=\(Self.formatRect(frame), privacy: .public) statusPanels=\(panelCount, privacy: .public)"
                            )
                        }
                    }
                }

                if ContinuousClock.now >= deadline {
                    let idDesc = trackedID.map(String.init) ?? "nil"
                    let pidDesc = trackedPID.map(String.init) ?? "nil"
                    overflowHandoffLog.debug(
                        "deadline id=\(idDesc, privacy: .public) pid=\(pidDesc, privacy: .public) reveal=\(self.forwardingReveal != nil, privacy: .public)"
                    )
                    if let trackedID, let trackedPID, self.forwardingReveal != nil {
                        self.dismissShelfForNativeReveal()
                        self.watchNativePanelUntilClosed(windowID: trackedID, ownerPID: trackedPID)
                    } else {
                        self.endReveal()
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private static func formatRect(_ rect: CGRect?) -> String {
        guard let rect else { return "nil" }
        return "(\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width))x\(Int(rect.height)))"
    }

    private static func formatAnchor(_ anchor: PanelAnchor) -> String {
        "pt=(\(Int(anchor.point.x)),\(Int(anchor.point.y))) vis=\(formatRect(anchor.visibleBounds))"
    }

    /// Guards against a delayed app layout pass snapping a freshly placed panel back to the left edge.
    func scheduleSnapbackGuard(for window: AXUIElement, destination: PanelAnchor, isOpen: @escaping () -> Bool) {
        AXElementHelpers.stampTimeout(window, 0.08)
        postClickRestoreTask?.cancel()
        postClickRestoreTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.postClickRestoreTask = nil } }
            for delayMs in [45, 95] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, self != nil, isOpen(), let settled = Self.axRect(of: window) else { return }
                if settled.minX <= destination.visibleBounds.minX + 8,
                   destination.point.x - destination.visibleBounds.minX > 160 {
                    _ = Self.place(
                        window,
                        at: destination,
                        content: Self.visiblePanelContent(of: window, frame: settled),
                        centered: true
                    )
                }
            }
        }
    }

    private static func movableStatusPanel(of pid: pid_t, matching frame: CGRect) -> AXUIElement? {
        let panels = statusPanels(of: pid).filter { window in
            AXElementHelpers.stampTimeout(window, 0.08)
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success
                && settable.boolValue
        }
        let exact = panels.filter { window in
            guard let rect = axRect(of: window) else { return false }
            return abs(rect.minX - frame.minX) <= 2 && abs(rect.minY - frame.minY) <= 2
                && abs(rect.width - frame.width) <= 2 && abs(rect.height - frame.height) <= 2
        }
        if exact.count == 1 { return exact.first }
        let similarSize = panels.filter { window in
            guard let rect = axRect(of: window) else { return false }
            return abs(rect.width - frame.width) <= 48 && abs(rect.height - frame.height) <= 48
        }
        if similarSize.count == 1 { return similarSize.first }
        let sameOrigin = panels.filter { window in
            guard let rect = axRect(of: window) else { return false }
            return abs(rect.minX - frame.minX) <= 16 && abs(rect.minY - frame.minY) <= 16
        }
        return sameOrigin.count == 1 ? sameOrigin.first : nil
    }

    private static func isWindowOnScreen(_ windowID: CGWindowID, ownerPID: pid_t) -> Bool {
        guard let win = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first else {
            return false
        }
        return (win[kCGWindowOwnerPID as String] as? Int32) == ownerPID
            && (win[kCGWindowIsOnscreen as String] as? Bool) == true
    }

    /// Watches an open native popup/panel window and restores the menu bar barrier only after it closes.
    private func watchNativePanelUntilClosed(windowID: CGWindowID, ownerPID: pid_t) {
        nativeInterfaceWatchTask?.cancel()
        let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        let baselineNormalWindows = Set(Self.normalAppWindowIDs(for: ownerPID))
        let startedAt = ContinuousClock.now
        nativeInterfaceWatchTask = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(300))
            while !Task.isCancelled && ContinuousClock.now < deadline {
                let interval: Duration = startedAt.duration(to: .now) < .seconds(3) ? .milliseconds(80) : .milliseconds(220)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.forwardingReveal != nil else { return }
                if !Self.isWindowOnScreen(windowID, ownerPID: ownerPID) {
                    self.nativeInterfaceWatchTask = nil
                    self.nativeInterfaceIsOpen = nil
                    self.restoreForwardingReveal()
                    let openedNormal = !Set(Self.normalAppWindowIDs(for: ownerPID)).subtracting(baselineNormalWindows).isEmpty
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
    }
}
