import AppKit
import ApplicationServices
import CoreGraphics
import SaumCore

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
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(900))
            var trackedID: UInt32? = initialTrackedID
            var trackedPID: pid_t?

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

                    if frame.height > 40, primaryPIDs.contains(pid), Self.hasAccessibilityPermission,
                       let window = Self.movableStatusPanel(of: pid, matching: frame) {
                        let content = Self.visiblePanelContent(of: window, frame: frame)
                        if Self.place(window, at: destination, content: content, centered: true) {
                            if self.forwardingReveal != nil {
                                self.watchNativePanelUntilClosed(windowID: id, ownerPID: pid)
                            }
                            var placedFrame = Self.axRect(of: window)
                            // Re-verify briefly in case the owning app resizes or runs a post-open layout pass.
                            for delayMs in [35, 85, 160] {
                                try? await Task.sleep(for: .milliseconds(delayMs))
                                guard !Task.isCancelled,
                                      !CGEventSource.buttonState(.combinedSessionState, button: .left),
                                      Self.isWindowOnScreen(id, ownerPID: pid),
                                      let settled = Self.axRect(of: window) else { return }
                                let movedOrResized = placedFrame.map {
                                    abs(settled.minX - $0.minX) > 6 || abs(settled.minY - $0.minY) > 6
                                        || abs(settled.width - $0.width) > 6 || abs(settled.height - $0.height) > 6
                                } ?? false
                                if movedOrResized,
                                   Self.place(
                                       window,
                                       at: destination,
                                       content: Self.visiblePanelContent(of: window, frame: settled),
                                       centered: true
                                   ) {
                                    placedFrame = Self.axRect(of: window)
                                }
                            }
                            return
                        }
                    }
                }

                if ContinuousClock.now >= deadline {
                    if let trackedID, let trackedPID, self.forwardingReveal != nil {
                        self.watchNativePanelUntilClosed(windowID: trackedID, ownerPID: trackedPID)
                    } else {
                        self.endReveal()
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    /// Guards against a delayed app layout pass snapping a freshly placed panel back to the left edge.
    func scheduleSnapbackGuard(for window: AXUIElement, destination: PanelAnchor, isOpen: @escaping () -> Bool) {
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
        return similarSize.count == 1 ? similarSize.first : nil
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
