import AppKit
import SaumCore

extension UIBenchmarkRunner {
    func verifyPopoverNavigation() async {
        guard let popover = popoverProvider(), let root = popover.contentViewController?.view,
              let window = root.window else {
            recordAssertionFailure("popover navigation requires a visible window")
            return
        }
        let initialBehavior = popover.behavior
        let initialLevel = window.level
        let pin = appState.popoverPin
        pin.toggle(popover)
        appState.openMemoryReclaim()
        try? await Task.sleep(for: .milliseconds(320))
        appState.closeMemoryReclaim()
        try? await Task.sleep(for: .milliseconds(320))
        let pinSurvived = pin.isPinned && window.level == .floating && popover.behavior == .applicationDefined
        pin.toggle(popover)
        try? await Task.sleep(for: .milliseconds(80))
        guard pinSurvived, !pin.isPinned, popover.isShown, window.level == initialLevel, popover.behavior == initialBehavior else {
            pin.release()
            recordAssertionFailure("popover pin lost on navigation or unpin dismissed the window")
            return
        }

        guard let host = tabDeck(in: root)?.hosts[.overview], let scroll = findScrollView(in: host),
              let document = scroll.documentView else {
            recordAssertionFailure("overview scroll view missing after navigation")
            return
        }
        let alerts = (1...16).map { index in
            Anomaly(
                id: "bench-scroll-\(index)", muteKey: "cpu:bench-\(index)", severity: .warning,
                title: appState.f("anomaly.cpu.title_fmt", "Sample", index), detail: appState.f("anomaly.cpu.detail_fmt", 120.0, "5m"),
                advice: appState.t("anomaly.advice.cpu"), category: .cpu,
                target: .process(pid: Int32(index), name: "Sample", canTerminate: false)
            )
        }
        // Keep the overflow fixture across live telemetry updates without forwarding simulated alerts.
        let savedPrefs = appState.prefs
        appState.prefs.notificationsEnabled = false
        appState.prefs.notchNotificationMode = .off
        appState.cachedAuditAnomalies = alerts
        appState.publishMergedAnomalies()
        defer {
            appState.recomputeAuditAnomalies()
            appState.prefs = savedPrefs
        }
        try? await Task.sleep(for: .milliseconds(140))
        guard scrollActiveScrollViewToBottom(in: host) else {
            recordAssertionFailure("overview alert fixture did not overflow")
            return
        }
        func distanceFromTop() -> CGFloat {
            let visible = scroll.documentVisibleRect
            return document.isFlipped ? visible.minY : document.bounds.maxY - visible.maxY
        }
        let before = distanceFromTop()
        appState.selectedTab = .battery
        try? await Task.sleep(for: .milliseconds(280))
        appState.selectedTab = .overview
        try? await Task.sleep(for: .milliseconds(280))
        let returned = distanceFromTop()
        appState.selectedTab = .battery
        try? await Task.sleep(for: .milliseconds(280))
        appState.jumpToAlertsOverview()
        try? await Task.sleep(for: .milliseconds(400))
        let after = distanceFromTop()
        let verified = before > 1 && returned > 1 && abs(after) <= 1 && !appState.alertScrollRequested
        log("POPOVER_NAV pin=\(pinSurvived) before=\(before) returned=\(returned) alert=\(after) verified=\(verified)")
        if !verified { recordAssertionFailure("overview did not preserve reading position or jump to alerts") }
    }
}
