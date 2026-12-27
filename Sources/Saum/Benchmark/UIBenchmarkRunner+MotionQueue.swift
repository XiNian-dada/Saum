import AppKit
import SaumCore

/// Verifies notification swipes, queued USB handoffs, and reconnect priority.
/// Compare queue-step assertions with the recorded state transition order.
@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionQueue(_ c: NotchIslandController, _ island: NSWindow) async {
        var singleSwipeStayedVisible = false
        var singleSwipeDismissed = false
        var usbWasQueued = false
        var reconnectReplacedQueuedDisconnect = false
        var reconnectWasPresented = false
        var activeDisconnectWasPresented = false
        var activeReconnectWasPresented = false
        func notification(_ title: String) {
            let item = NotchNotificationItem(
                source: .accessibilityBanner,
                appName: "Saum motion bench",
                title: title,
                body: "Synthetic queue handoff fixture"
            )
            c.handleIncomingNotification(item, icon: nil, axBanner: nil, bypassMuteAndMode: true)
        }
        func connectUSB(_ id: UInt64) {
            c.receiveUSBEvent(USBConnectionNotice(id: id, name: "Bench WorkSSD", kind: .storageConnected, port: 0x221_004))
        }
        func disconnectUSB(_ id: UInt64) {
            c.receiveUSBEvent(USBConnectionNotice(id: id, name: "Bench WorkSSD", kind: .disconnected, port: 0x221_004, isStorageDevice: true))
        }

        c.dismissAllNotifications(userInitiated: false)
        c.previewCollapse()
        await recordMotion("queue", island, [
            (460, "single", {
                notification("Single swipe gesture")
            }),
            motionCheck(260, "check-single", c.model.phase == .notificationStack && c.model.visibleNotifications.count == 1, "queue single notification did not appear"),
            (350, "check-swipe-up", {
                c.isPointerInsideIsland = true
                c.handleScrollGesture(deltaY: 22, isContinuous: true)
                singleSwipeStayedVisible = c.model.phase == .notificationStack
                    && c.model.visibleNotifications.count == 1
            }),
            (260, "rebound", {
                c.handleRubberBandChange(14, isDiscreteWheel: false)
            }),
            (220, "settle", {
                c.resetRubberBandStretch(animated: true)
            }),
            (360, "swipe-down", {
                c.handleScrollGesture(deltaY: -22, isContinuous: true)
                singleSwipeDismissed = c.model.phase != .notificationStack
                    && c.model.visibleNotifications.isEmpty
            }),
            motionCheck(280, "check-swipe-dismissed", singleSwipeStayedVisible && singleSwipeDismissed, "queue single notification swipe state mismatch"),
            (420, "usb-connect", {
                connectUSB(88_001)
            }),
            (430, "notification-arrives", {
                notification("USB queue handoff")
            }),
            (1_400, "check-notification-handoff", {
                usbWasQueued = c.model.phase == .notificationStack
                    && c.model.visibleNotifications.count == 1
            }),
            (400, "check-usb-disconnect-reconnect-queued", {
                disconnectUSB(88_001)
                connectUSB(88_002)
                reconnectReplacedQueuedDisconnect = c.model.phase == .notificationStack
            }),
            (430, "notification-clears", {
                c.dismissAllNotifications(userInitiated: true)
                reconnectWasPresented = c.model.phase == .usbConnection
                    && c.model.usbNotice?.id == 88_002
                    && c.model.usbNotice?.kind == .storageConnected
            }),
            motionCheck(280, "check-reconnect-visible", usbWasQueued && reconnectReplacedQueuedDisconnect && reconnectWasPresented, "queue reconnect handoff state mismatch"),
            (620, "active-disconnect", {
                disconnectUSB(88_002)
                activeDisconnectWasPresented = c.model.phase == .usbConnection
                    && c.model.usbNotice?.id == 88_002
                    && c.model.usbNotice?.kind == .disconnected
            }),
            (430, "active-reconnect", {
                connectUSB(88_003)
                activeReconnectWasPresented = c.model.phase == .usbConnection
                    && c.model.usbNotice?.id == 88_003
                    && c.model.usbNotice?.kind == .storageConnected
            }),
            (560, "settled", {
                c.previewCollapse()
            })
        ])

        let checks = [singleSwipeStayedVisible, singleSwipeDismissed, usbWasQueued,
                      reconnectReplacedQueuedDisconnect, reconnectWasPresented,
                      activeDisconnectWasPresented, activeReconnectWasPresented]
        checkBenchmark(
            !checks.contains(false),
            "queue handoff checks failed singleStayed=\(singleSwipeStayedVisible) "
            + "singleDismissed=\(singleSwipeDismissed) queued=\(usbWasQueued) "
            + "queuedReconnect=\(reconnectReplacedQueuedDisconnect) "
            + "reconnectShown=\(reconnectWasPresented) disconnectShown=\(activeDisconnectWasPresented) "
            + "activeReconnectShown=\(activeReconnectWasPresented)"
        )
        c.isPointerInsideIsland = false
    }
}
