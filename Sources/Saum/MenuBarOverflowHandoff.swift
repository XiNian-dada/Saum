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
                        let worker = OverflowAXWorker.shared
                        let settleDeadline = ContinuousClock.now.advanced(by: .milliseconds(760))
                        let request = OverflowAXPanelRequest(
                            pid: pid, expectedFrame: frame, excludedFrames: [], deadline: settleDeadline
                        )
                        if let inspection = await worker.inspectPanel(request) {
                            if self.forwardingReveal != nil {
                                self.watchNativePanelUntilClosed(windowID: id, ownerPID: pid)
                            }
                            let origin = Self.expectedWindowOrigin(
                                for: inspection.frame, at: destination, content: inspection.content, centered: true
                            )
                            let placed = await worker.placePanel(request, origin: origin)
                            let beforeDesc = Self.formatRect(inspection.frame)
                            let contentDesc = Self.formatRect(inspection.content)
                            let msg = "place pid=\(pid) ok=\(placed) before=\(beforeDesc) content=\(contentDesc) after=\(beforeDesc)"
                            overflowHandoffLog.debug("\(msg, privacy: .public)")

                            var lastHeight = inspection.frame.height
                            var stableSince = ContinuousClock.now
                            var expectedFrame = inspection.frame
                            while !Task.isCancelled, ContinuousClock.now < settleDeadline {
                                try? await Task.sleep(for: .milliseconds(20))
                                guard !Task.isCancelled, Self.isWindowOnScreen(id, ownerPID: pid) else { return }
                                if CGEventSource.buttonState(.combinedSessionState, button: .left) { continue }
                                let settledRequest = OverflowAXPanelRequest(
                                    pid: pid, expectedFrame: expectedFrame, excludedFrames: [], deadline: settleDeadline
                                )
                                guard let settledInfo = await worker.inspectPanel(settledRequest) else { return }
                                let settled = settledInfo.frame
                                expectedFrame = settled
                                let content = settledInfo.content
                                let expectedOrigin = MenuBarOverflowPlanner.panelOrigin(
                                    at: destination.point, size: content.size,
                                    visibleBounds: destination.visibleBounds, centered: true
                                )
                                let expectedPoint = CGPoint(
                                    x: expectedOrigin.x - content.minX + settled.minX,
                                    y: expectedOrigin.y - content.minY + settled.minY
                                )
                                let offTarget = abs(settled.minX - expectedPoint.x) > 4
                                    || abs(settled.minY - expectedPoint.y) > 4
                                let heightChanged = abs(settled.height - lastHeight) > 2
                                if offTarget || heightChanged {
                                    lastHeight = settled.height
                                    stableSince = .now
                                    if offTarget {
                                        let retryRequest = OverflowAXPanelRequest(
                                            pid: pid, expectedFrame: settled, excludedFrames: [], deadline: settleDeadline
                                        )
                                        let retryOK = await worker.placePanel(retryRequest, origin: expectedPoint)
                                        let driftedDesc = Self.formatRect(settled)
                                        let retriedDesc = retryOK ? "placed" : "unchanged"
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
                            overflowHandoffLog.debug(
                                "movableStatusPanel nil pid=\(pid, privacy: .public) frame=\(Self.formatRect(frame), privacy: .public)"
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

    /// optionIncludingWindow asks WindowServer about this known popup even if it is not on-screen.
    nonisolated static func isWindowOnScreen(_ windowID: CGWindowID, ownerPID: pid_t) -> Bool {
        guard let win = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first else {
            return false
        }
        return (win[kCGWindowNumber as String] as? UInt32) == windowID
            && (win[kCGWindowOwnerPID as String] as? Int32) == ownerPID
            && (win[kCGWindowIsOnscreen as String] as? Bool) == true
    }

    nonisolated static func nativeWindowFrame(_ windowID: CGWindowID, ownerPID: pid_t) -> CGRect? {
        guard let win = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first,
              (win[kCGWindowNumber as String] as? UInt32) == windowID,
              (win[kCGWindowOwnerPID as String] as? Int32) == ownerPID,
              (win[kCGWindowIsOnscreen as String] as? Bool) == true,
              let dict = win[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        return CGRect(dictionaryRepresentation: dict)
    }

    /// Watches an open native popup/panel window and restores the menu bar barrier only after it closes.
    private func watchNativePanelUntilClosed(windowID: CGWindowID, ownerPID: pid_t) {
        let initialMouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        let baselineNormalWindows = Set(Self.normalAppWindowIDs(for: ownerPID))
        watchNativeInterface(
            target: OverflowNativeTarget(ownerPIDs: [ownerPID], interface: .window(windowID)),
            deadline: ContinuousClock.now.advanced(by: .seconds(300)),
            baselineNormalWindows: baselineNormalWindows,
            didClose: { [weak self] openedNormal in
                guard let self, self.forwardingReveal != nil else { return }
                self.restoreForwardingReveal()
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
            },
            didExpire: { [weak self] in self?.restoreForwardingReveal() }
        )
    }
}
