import AppKit
import Darwin
import Foundation
import SaumCore

extension UIBenchmarkRunner {
    private func interruptWakeups() -> UInt64? {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V6, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
        }
        return status == 0 ? info.ri_interrupt_wkups : nil
    }

    /// Explicit long test. The normal CI smoke check remains short. No network,
    /// location, clipboard monitoring or hardware writes in either configuration.
    func runIdleProfile() async {
        guard let hooks = featureHooks else {
            recordAssertionFailure("idle profile missing hooks")
            return
        }
        let saved = appState.prefs
        defer {
            appState.prefs = saved
            hooks.syncNotchState()
        }
        closeAction()
        for enhanced in [false, true] {
            var prefs = UserPreferences()
            prefs.notchIslandEnabled = enhanced
            prefs.notchShowCalendar = false
            prefs.notchShowNowPlaying = false
            prefs.showMenuBarNetwork = enhanced
            prefs.showMenuBarGPU = enhanced
            prefs.showMenuBarTemp = enhanced
            prefs.showMenuBarPowerWatts = enhanced
            appState.prefs = prefs
            hooks.syncNotchState()
            try? await Task.sleep(for: .seconds(enhanced ? 2 : 14))
            let phase = enhanced ? "idle_profile_enhanced" : "idle_profile_base"
            await measure(phase) {
                let first = interruptWakeups()
                let start = monotonicSeconds()
                try? await Task.sleep(for: .seconds(60))
                let elapsed = monotonicSeconds() - start
                guard let first, let end = interruptWakeups(), end >= first else {
                    recordAssertionFailure("interrupt wakeups unavailable")
                    return "no_wakeup_data"
                }
                let rate = Double(end - first) / elapsed
                let panel = hooks.isNotchPanelAlive()
                checkBenchmark(!appState.isPopoverOpen && panel == (enhanced && appState.hasHardwareNotchScreen), "idle profile surface changed")
                checkBenchmark(elapsed >= 59.9 && !appState.isDisplaySleeping, "idle interval interrupted")
                log("IDLE_PROFILE phase=\(phase) wakeupsPerSecond=\(rate) notchPanel=\(panel)")
                return "interruptWakeupsPerSecond=\(rate)"
            }
        }
    }

    func captureRecentActivity() async {
        let saved = appState.recentActivity
        appState.recentActivity = RecentActivity()
        let now = Date()
        let start = now.addingTimeInterval(-44)
        let example = ProcessEntry(pid: 0, ppid: 0, uid: 501, cpuPercent: 225, rssBytes: 0, elapsedText: "", name: "Xcode",
                                   executablePath: "", isOwnedByCurrentUser: false, sustainedHighCPUSeconds: 0)
        appState.recentActivity.recordProcesses([example], at: start)
        for offset in stride(from: 0, through: 40, by: 4) {
            appState.recentActivity.record(at: start.addingTimeInterval(Double(offset)), cpu: offset == 0 ? 94 : 87,
                                           memory: 62, pressure: .normal, watts: 38, temperature: 89)
        }
        appState.recentActivity.record(at: now, cpu: 12, memory: 60, pressure: .normal)
        appState.activityExpanded = true
        try? await Task.sleep(for: .milliseconds(350))
        if let root = currentPopoverSurface()?.contentView, let host = tabDeck(in: root)?.hosts[.overview] {
            _ = scrollActiveScrollViewToFraction(0.42, in: host)
            try? await Task.sleep(for: .milliseconds(180))
            await capturePopoverSnapshot(filename: "01_recent_activity.png")
            _ = scrollActiveScrollViewToFraction(0, in: host)
        } else {
            recordAssertionFailure("missing activity overview")
        }
        appState.activityExpanded = false
        appState.recentActivity = saved
    }
}
