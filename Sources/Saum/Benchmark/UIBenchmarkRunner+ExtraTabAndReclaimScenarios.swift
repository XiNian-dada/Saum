import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Exercises extra tab interactions, cache-scan restart, onboarding, and reclaim.
/// Compare scenario result tags with lifecycle samples before diagnosing a failure.
extension UIBenchmarkRunner {
    private func welcomeButton(_ hooks: FeatureHooks) -> NSButton? {
        guard let root = hooks.onboardingWindowProvider()?.contentView,
              let button = benchmarkView(NSButton.self, in: root, matching: { $0.identifier?.rawValue == "SaumWelcomeStatus" }),
              let image = hooks.statusBarButton()?.image, button.image === image,
              button.bounds.width >= image.size.width, button.bounds.height >= image.size.height else {
            recordAssertionFailure("onboarding must use the current, unscaled status item image")
            return nil
        }
        return button
    }

    private func verifyWelcomeChoices(_ hooks: FeatureHooks) async {
        guard let win = hooks.onboardingWindowProvider(), let root = win.contentView else {
            recordAssertionFailure("missing onboarding content")
            return
        }
        appState.prefs.menuBarDotOnly = true
        try? await Task.sleep(for: .milliseconds(240))
        _ = welcomeButton(hooks)
        await captureWindowSnapshot(win, filename: "onboarding_01_icon.png")
        appState.prefs.menuBarDotOnly = false

        hooks.previewExperience(.island)
        try? await Task.sleep(for: .milliseconds(320))
        await captureWindowSnapshot(win, filename: "onboarding_01_island.png")
        if appState.hasHardwareNotchScreen {
            appState.onPreviewNotchEffect?(.nowPlaying)
            try? await Task.sleep(for: .milliseconds(420))
            checkBenchmark(hooks.settingsPreviewController() != nil && !appState.prefs.notchIslandEnabled, "preview changed live island settings or did not appear")
            hooks.endSettingsPreview()
        }

        hooks.previewExperience(.tools)
        try? await Task.sleep(for: .milliseconds(320))
        let buttons = benchmarkViews(ShortcutRecorderButton.self, in: root)
        checkBenchmark(buttons.count == 3 && buttons.allSatisfy { !$0.isEnabled }, "shortcut recorders should start disabled")
        await captureWindowSnapshot(win, filename: "onboarding_01_tools.png")
        appState.prefs.globalHotkeysEnabled = true
        appState.language = .zhHans
        try? await Task.sleep(for: .milliseconds(250))
        let recorders = benchmarkViews(ShortcutRecorderButton.self, in: root)
        let actions: [GlobalHotkeyAction] = [.togglePopover, .captureScreenshot, .toggleClipboardHistory]
        let badges = actions.map { appState.prefs.effectiveHotkeyBinding(for: $0).shortcutBadge }
        checkBenchmark(recorders.allSatisfy(\.isEnabled) && recorders.map(\.badge).sorted() == badges.sorted(), "welcome shortcuts differ from Settings")
        await captureWindowSnapshot(win, filename: "onboarding_01_tools_enabled.png")
        appState.prefs.globalHotkeysEnabled = false
        hooks.previewExperience(.monitor)
    }

    func runExtraTabsAndReclaimScenarios(filter: String?) async {
        if shouldRun(filter: filter, "all_tabs_interactive") {
            let restorePrefs = benchmarkRestoration(appState, \.prefs)
            openAction()
            await measure("12_startup_ports_fans_battery_stress") {
                // Startup tab: filter toggle + focus expand + hover sweep
                await selectBenchmarkTab(.startup, settlingFor: 300)
                appState.showOnlyStartupIssues = true
                try? await Task.sleep(for: .milliseconds(120))
                appState.showOnlyStartupIssues = false
                try? await Task.sleep(for: .milliseconds(120))
                if let firstStartup = appState.startupItems.first {
                    appState.inspectStartupItem(id: firstStartup.id)
                    try? await Task.sleep(for: .milliseconds(120))
                }
                await sweepCurrentTabHover(ticks: 60)

                // Ports & Logs tab: hide-system toggle + port trust/restore + hover sweep
                await selectBenchmarkTab(.ports, settlingFor: 300)
                appState.hideExpectedSystemPorts = false
                try? await Task.sleep(for: .milliseconds(120))
                appState.hideExpectedSystemPorts = true
                try? await Task.sleep(for: .milliseconds(120))
                if let exposed = appState.listeningPorts.first(where: \.needsNetworkWarning) {
                    let key = AnomalyEngine.portMuteKey(command: exposed.muteIdentifier, port: exposed.port)
                    appState.muteAnomalyKey(key, displayName: exposed.command)
                    try? await Task.sleep(for: .milliseconds(80))
                    appState.unmuteAnomalyKey(key)
                    try? await Task.sleep(for: .milliseconds(80))
                }
                await sweepCurrentTabHover(ticks: 60)

                // Fans tab: render + hover sweep
                await selectBenchmarkTab(.fans, settlingFor: 250)
                await sweepCurrentTabHover(ticks: 60)

                // Battery tab: toggle detailed electrical stats & energy threshold filter
                await selectBenchmarkTab(.battery, settlingFor: 250)
                appState.prefs.batteryShowDetailedStats.toggle()
                try? await Task.sleep(for: .milliseconds(140))
                appState.prefs.highEnergyThreshold = .low
                try? await Task.sleep(for: .milliseconds(120))
                appState.prefs.highEnergyThreshold = .high
                try? await Task.sleep(for: .milliseconds(120))
                restorePrefs()

                // Processes tab: CPU <-> RAM sort + inspector toggle
                await selectBenchmarkTab(.processes, settlingFor: 250)
                appState.processSortMode = .ram
                try? await Task.sleep(for: .milliseconds(180))
                if let topPID = appState.processTreeRoots.first?.entry.pid {
                    appState.toggleProcessInspected(pid: topPID)
                    try? await Task.sleep(for: .milliseconds(120))
                    appState.toggleProcessInspected(pid: topPID)
                }
                appState.processSortMode = .cpu
                await selectBenchmarkTab(.overview, settlingFor: 150)

                return "startup=\(appState.startupItems.count) ports=\(appState.listeningPorts.count) fans=\(appState.fans.count)"
            }
        }

        if shouldRun(filter: filter, "cache_scan_restart") {
            await measure("13_cache_scan_cancel_restart") {
                appState.selectedTab = .ports
                let verified = await appState.verifyDevCacheScanRestart()
                checkBenchmark(verified, "dev cache scan restart verification failed")
                return "verified=\(verified) entries=\(appState.devCaches.count) finished=\(appState.lastCacheAuditAt != nil)"
            }
        }

        if shouldRun(filter: filter, "onboarding"), let hooks = featureHooks {
            await measure("14_onboarding_walkthrough") {
                let restoreState = [
                    benchmarkRestoration(appState, \.prefs),
                    benchmarkRestoration(appState, \.language)
                ]
                closeAction()
                try? await Task.sleep(for: .milliseconds(180))

                appState.prefs = UserPreferences()
                appState.language = .zhHans
                hooks.openOnboarding(.welcome)
                try? await Task.sleep(for: .milliseconds(550))
                let aliveOnOpen = hooks.isOnboardingAlive()
                if let win = hooks.onboardingWindowProvider() {
                    await captureWindowSnapshot(win, filename: "onboarding_01_welcome_zh.png")
                }

                let liveButton = welcomeButton(hooks)
                let originalImage = liveButton?.image
                liveButton?.performClick(nil)
                try? await Task.sleep(for: .milliseconds(450))
                checkBenchmark(popoverProvider()?.isShown == true && hooks.isOnboardingAlive(), "welcome button must open the real panel")
                await capturePopoverSnapshot(filename: "onboarding_01_panel.png")
                closeAction()
                appState.language = .en
                appState.prefs.showMenuBarNetwork = true
                try? await Task.sleep(for: .milliseconds(250))
                if let win = hooks.onboardingWindowProvider() {
                    if captureDirectory != nil {
                        let original = win.appearance
                        win.appearance = NSAppearance(named: .aqua)
                        try? await Task.sleep(for: .milliseconds(200))
                        await captureWindowSnapshot(win, filename: "onboarding_01_welcome_en.png")
                        win.appearance = original
                    }
                }

                checkBenchmark(welcomeButton(hooks)?.image !== originalImage, "welcome status image did not refresh")
                await verifyWelcomeChoices(hooks)
                appState.language = .zhHans
                checkBenchmark(!hooks.selectOnboardingStep(.permissions) && hooks.selectOnboardingStep(.ready), "default onboarding should proceed directly to Ready")
                try? await Task.sleep(for: .milliseconds(600))
                if let win = hooks.onboardingWindowProvider() {
                    await captureWindowSnapshot(win, filename: "onboarding_03_ready.png")
                }
                appState.prefs.menuBarShelfMode = .bartenderBar
                hooks.openOnboarding(.welcome)
                let needsPermissions = !appState.hasScreenRecordingPermission || !appState.hasAccessibilityPermission
                checkBenchmark(hooks.selectOnboardingStep(.permissions) == needsPermissions, "replaying onboarding should reflect pending permissions")
                if needsPermissions, let win = hooks.onboardingWindowProvider() {
                    try? await Task.sleep(for: .milliseconds(320))
                    await captureWindowSnapshot(win, filename: "onboarding_02_permissions.png")
                }
                hooks.closeOnboarding()
                try? await Task.sleep(for: .milliseconds(160))
                let aliveAfterClose = hooks.isOnboardingAlive()
                restoreState.forEach { $0() }
                checkBenchmark(aliveOnOpen && !aliveAfterClose, "onboarding window lifecycle failed")
                return "aliveOnOpen=\(aliveOnOpen) aliveAfterClose=\(aliveAfterClose)"
            }
        }

        if filter == "visual_audit" {
            await recordScenario("visual_audit") { await runVisualAudit() }
        } else if filter == "gif_showcase" {
            await recordScenario("gif_showcase") { await runGifShowcase() }
        } else if filter == "gif_music_airpods" {
            await recordScenario("gif_music_airpods") { await runGifMusicAndAirPods() }
        } else if filter == "settings_reclaim" {
            await recordScenario("settings_reclaim") { await runSettingsReclaim() }
        } else if filter == "natural_reclaim" {
            for tab in appState.visibleTabs {
                await selectBenchmarkTab(tab, settlingFor: 250)
            }
            await measure("8_natural_reclaim") {
                let preCloseMB = currentFootprintMB()
                let preCloseRoots = appState.processTreeRoots.count
                closeAction()
                var structuredSamples: [NaturalReclaimSample] = []
                var textSamples: [String] = []
                for sec in [1, 11, 13, 16] {
                    let wait = (sec == 1) ? 1 : (sec == 11 ? 10 : (sec == 13 ? 2 : 3))
                    try? await Task.sleep(for: .seconds(wait))
                    let fp = currentFootprintMB()
                    let roots = appState.processTreeRoots.count
                    let popAlive = popoverProvider() != nil
                    structuredSamples.append(
                        NaturalReclaimSample(
                            elapsedSeconds: sec,
                            footprintMB: fp,
                            processTreeRoots: roots,
                            popoverAlive: popAlive
                        )
                    )
                    textSamples.append(String(format: "t%ds=%.1fMB(roots=%d,pop=%@)", sec, fp, roots, popAlive ? "Y" : "N"))
                }
                let sample13 = structuredSamples.first(where: { $0.elapsedSeconds == 13 })
                let sample16 = structuredSamples.first(where: { $0.elapsedSeconds == 16 })
                let rootsCleared = (sample13?.processTreeRoots == 0) && (sample16?.processTreeRoots == 0)
                let popoverReleased = (sample13?.popoverAlive == false) && (sample16?.popoverAlive == false)
                let reclaim = BenchmarkGate.evaluateReclaim(
                    preCloseMB: preCloseMB,
                    samples: structuredSamples.map { (seconds: $0.elapsedSeconds, footprintMB: $0.footprintMB) },
                    preCloseRoots: preCloseRoots,
                    rootsCleared: rootsCleared,
                    popoverReleased: popoverReleased
                )
                let verified = reclaim.verified
                let report = NaturalReclaimReport(
                    preCloseMB: preCloseMB,
                    preCloseRoots: preCloseRoots,
                    samples: structuredSamples,
                    rootsClearedAt13s: rootsCleared,
                    popoverReleasedAt13s: popoverReleased,
                    reclaimVerified: verified,
                    footprintVerified: reclaim.footprintPassed,
                    lifecycleVerified: reclaim.lifecyclePassed,
                    minReclaimMB: reclaim.minReclaimMB
                )
                checkBenchmark(verified, "natural_reclaim lifecycle or footprint verification failed")
                log(String(format: "NATURAL_RECLAIM preClose=%.1fMB(roots=%d) %@ verified=%@", preCloseMB, preCloseRoots, textSamples.joined(separator: " "), verified ? "PASS" : "FAIL"))
                if let jsonData = try? JSONEncoder().encode(report),
                   let jsonStr = String(data: jsonData, encoding: .utf8) {
                    log("NATURAL_RECLAIM_JSON \(jsonStr)")
                }
                return String(format: "preClose=%.1fMB(roots=%d) verified=%@", preCloseMB, preCloseRoots, verified ? "true" : "false")
            }
        } else {
            closeAction()
            try? await Task.sleep(for: .milliseconds(350))
            let preReclaimMB = currentFootprintMB()
            await reclaimAction()
            try? await Task.sleep(for: .milliseconds(250))
            let finalMB = currentFootprintMB()
            log(String(format: "UI_BENCH_DONE forced_reclaim pre_reclaim_mb=%.1f post_reclaim_mb=%.1f", preReclaimMB, finalMB))
        }

    }
    /// Isolate settings from the popover's 12-second reclaim. Each round starts without a warm popover.
    private func runSettingsReclaim() async {
        guard let hooks = featureHooks else {
            recordAssertionFailure("settings reclaim needs window hooks")
            return
        }
        let original = appState.selectedSettingsSection
        defer {
            appState.showSettings = false
            appState.selectedSettingsSection = original
        }
        for tab in appState.visibleTabs {
            await selectBenchmarkTab(tab, settlingFor: 250)
        }
        closeAction()
        try? await Task.sleep(for: .seconds(14))
        guard checkBenchmark(popoverProvider() == nil && appState.processTreeRoots.isEmpty, "popover still warm") else { return }
        for round in 1...2 {
            let baseline = currentFootprintMB()
            appState.openSettings(section: .general)
            for section: AppState.SettingsSection in [.general, .monitoring, .menuBar, .appearance, .notch, .clipboard] {
                appState.selectedSettingsSection = section
                try? await Task.sleep(for: .milliseconds(450))
                checkBenchmark(hooks.settingsWindowProvider()?.isVisible == true && appState.selectedSettingsSection == section,
                               "missing settings section \(section)")
            }
            let open = currentFootprintMB()
            appState.showSettings = false
            try? await Task.sleep(for: .seconds(1))
            let closed = currentFootprintMB()
            try? await Task.sleep(for: .seconds(13))
            let idle = currentFootprintMB()
            checkBenchmark(!hooks.isSettingsWindowAlive() && popoverProvider() == nil && appState.processTreeRoots.isEmpty,
                           "settings or popover retained after round \(round)")
            log(String(format: "SETTINGS_RECLAIM round=%d baseline=%.1f open=%.1f closed1s=%.1f idle14s=%.1f",
                       round, baseline, open, closed, idle))
        }
    }
}
