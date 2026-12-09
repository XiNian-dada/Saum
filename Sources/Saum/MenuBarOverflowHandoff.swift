import AppKit
import ApplicationServices
import CoreGraphics
import SaumCore

extension MenuBarOverflowController {
    /// Coordinates repositioning or anchor preservation for a newly opened native status-item panel.
    /// Never collapses the revealed menu bar anchor while an unmovable native panel (e.g. BetterDisplay's
    /// custom `layer=1000` popup window) is still open, preventing the owning app from snapping its panel
    /// to the top-left corner (`x = 0`) when its status item moves offscreen.
    func finishNativeHandoff(
        primaryPIDs: Set<pid_t>,
        proxyPID: pid_t?,
        baselineOnScreenIDs: Set<UInt32>,
        itemBounds: CGRect?,
        initialTrackedID: UInt32? = nil,
        destination: PanelAnchor?,
        originalAnchor: StatusBarWindowSnapshot,
        accessibilityAnchor: AXUIElement?
    ) {
        postClickRestoreTask?.cancel()
        postClickRestoreTask = Task { [weak self] in
            var deadline = ContinuousClock.now.advanced(by: .milliseconds(900))
            var trackedID: UInt32? = initialTrackedID
            var trackedPID: pid_t?
            var previousFrame: CGRect?
            var stableSince = ContinuousClock.now
            var anchorRestoreDeadline: ContinuousClock.Instant?

            while !Task.isCancelled, let self {
                if let restoreUntil = anchorRestoreDeadline {
                    // Restoring the barrier is asynchronous. Offscreen AX positions may report
                    // arbitrary negative Y coordinates (e.g. -1149), so only verify horizontal return
                    // or wait a bounded 220ms before placing the panel.
                    let restored = self.currentWindow(for: originalAnchor, includingOffscreen: true)
                    let horizontallyRestored = restored.map {
                        $0.bounds.minX < 0 || abs($0.bounds.midX - originalAnchor.bounds.midX) <= 8
                    } ?? true
                    if horizontallyRestored || ContinuousClock.now >= restoreUntil {
                        anchorRestoreDeadline = nil
                        previousFrame = nil
                        stableSince = .now
                    } else {
                        try? await Task.sleep(for: .milliseconds(12))
                        continue
                    }
                }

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

                    if previousFrame != frame {
                        previousFrame = frame
                        stableSince = .now
                    } else if stableSince.duration(to: .now) >= .milliseconds(90),
                              primaryPIDs.contains(pid), Self.hasAccessibilityPermission {
                        if let window = Self.movableStatusPanel(of: pid, matching: frame) {
                            if self.forwardingReveal != nil {
                                self.endReveal()
                                anchorRestoreDeadline = ContinuousClock.now.advanced(by: .milliseconds(220))
                                deadline = max(deadline, ContinuousClock.now.advanced(by: .milliseconds(600)))
                                continue
                            }
                            let content = Self.visiblePanelContent(of: window, frame: frame)
                            _ = Self.place(window, at: destination, content: content, centered: true)
                            // Re-verify once after 90ms in case the owning app ran a delayed layout pass.
                            try? await Task.sleep(for: .milliseconds(90))
                            guard !Task.isCancelled else { return }
                            if let settled = Self.axRect(of: window), settled.minX <= 8, destination.point.x > 160 {
                                _ = Self.place(
                                    window,
                                    at: destination,
                                    content: Self.visiblePanelContent(of: window, frame: settled),
                                    centered: true
                                )
                            }
                            return
                        }
                    }
                }

                if ContinuousClock.now >= deadline {
                    if let trackedID, let trackedPID, self.forwardingReveal != nil {
                        // A native panel is actively open on screen and cannot be repositioned via AX.
                        // Keep the revealed menu bar anchor intact until the user dismisses the panel.
                        self.watchNativePanelUntilClosed(windowID: trackedID, ownerPID: trackedPID)
                    } else {
                        self.endReveal()
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(12))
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

    /// Watches an open native popup/panel window and restores the menu bar barrier only after it closes.
    private func watchNativePanelUntilClosed(windowID: CGWindowID, ownerPID: pid_t) {
        nativeInterfaceWatchTask?.cancel()
        let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        let baselineNormalWindows = Set(Self.normalAppWindowIDs(for: ownerPID))
        nativeInterfaceWatchTask = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while !Task.isCancelled && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let self, self.forwardingReveal != nil else { return }
                let stillOnScreen: Bool = {
                    guard let win = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first else {
                        return false
                    }
                    return (win[kCGWindowOwnerPID as String] as? Int32) == ownerPID
                        && (win[kCGWindowIsOnscreen as String] as? Bool) == true
                }()
                if !stillOnScreen {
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
