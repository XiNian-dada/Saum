import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Exercises visual states across tabs, settings, language, appearance, and the
/// notch. Diagnose layout regressions from the matching va_* capture and scroll log.
extension UIBenchmarkRunner {
    func runVisualAudit() async {
        let restoreState = [
            benchmarkRestoration(appState, \.fans),
            benchmarkRestoration(appState, \.listeningPorts),
            benchmarkRestoration(appState, \.startupItems)
        ]
        let restoreLanguage = benchmarkRestoration(appState, \.language)
        let restorePrefs = benchmarkRestoration(appState, \.prefs)
        let savedAppearance = NSApp.appearance
        let savedPorts = appState.listeningPorts
        let savedStartup = appState.startupItems
        let savedAnomalies = FilteredAnomalies(
            level: appState.healthLevel, active: appState.anomalies, suppressed: appState.suppressedAnomalies,
            criticalCount: appState.criticalAnomalyCount, warningCount: appState.warningAnomalyCount
        )

        let darkBg = NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
        let lightBg = NSColor(calibratedRed: 0.94, green: 0.94, blue: 0.96, alpha: 1.0)
        let darkApp = NSAppearance(named: .darkAqua)
        let lightApp = NSAppearance(named: .aqua)
        let hcDarkApp = NSAppearance(named: .accessibilityHighContrastDarkAqua)

        openAction()
        try? await Task.sleep(for: .milliseconds(300))

        func injectAlerts() {
            let process = "com.apple.WebKit.WebContent.DevelopmentHelper"
            let alerts = [
                Anomaly(
                    id: "audit-crit-cpu", muteKey: "cpu:webkit", severity: .critical,
                    title: appState.f("anomaly.cpu.title_fmt", process, 98765),
                    detail: appState.f("anomaly.cpu.detail_fmt", 142.0, "12m"),
                    advice: appState.t("anomaly.advice.cpu"), category: .cpu,
                    target: .process(pid: 98765, name: process, canTerminate: true)
                ),
                Anomaly(
                    id: "audit-warn-port", muteKey: "port:Bilibili:63339", severity: .warning,
                    title: appState.f("anomaly.port.title_fmt", "Bilibili", 63339),
                    detail: appState.f("anomaly.port.detail_fmt", "*:63339", appState.t("ports.badge.wildcard")),
                    advice: appState.t("anomaly.advice.port"), category: .network,
                    target: .listeningPort(id: "audit-port-1", command: "Bilibili", pid: 6182, port: 63339, address: "*", user: NSUserName())
                )
            ]
            appState.applyAnomalySnapshot(AnomalyEngine.filter(anomalies: alerts, mutedKeys: [], snoozedUntil: [:]))
        }

        // 1. Overview: Dark ZH (+ Grayscale), Light ZH, Increase Contrast Dark ZH, Dark EN
        appState.showSettings = false
        appState.selectedTab = .overview
        appState.language = .zhHans
        setBenchmarkAppearance(darkApp)
        await captureAuditPopoverSnapshot(filename: "va_01_overview_quiet_zh.png", fallbackBackground: darkBg) {
            self.appState.applyAnomalySnapshot(AnomalyEngine.filter(anomalies: [], mutedKeys: [], snoozedUntil: [:]))
        }
        await captureAuditPopoverSnapshot(
            filename: "va_01_overview_dark_zh.png", fallbackBackground: darkBg,
            grayscaleFilename: "va_01_overview_dark_zh_gray.png", beforeCapture: injectAlerts
        )
        setBenchmarkAppearance(lightApp)
        await captureAuditPopoverSnapshot(filename: "va_01_overview_light_zh.png", fallbackBackground: lightBg, beforeCapture: injectAlerts)
        setBenchmarkAppearance(hcDarkApp)
        await captureAuditPopoverSnapshot(filename: "va_01_overview_hc_dark_zh.png", fallbackBackground: darkBg, beforeCapture: injectAlerts)
        appState.language = .en
        setBenchmarkAppearance(darkApp)
        await captureAuditPopoverSnapshot(filename: "va_01_overview_dark_en.png", fallbackBackground: darkBg, beforeCapture: injectAlerts)
        appState.applyAnomalySnapshot(savedAnomalies)

        // 2. Battery: Dark ZH (+ Grayscale), Light ZH, Dark EN (charge limit active at 80%)
        appState.prefs.chargeLimitEnabled = true
        appState.prefs.chargeLimitPercent = 80
        appState.selectedTab = .battery
        appState.language = .zhHans
        setBenchmarkAppearance(darkApp)
        await captureAuditPopoverSnapshot(
            filename: "va_02_battery_dark_zh.png", fallbackBackground: darkBg,
            grayscaleFilename: "va_02_battery_dark_zh_gray.png"
        )
        setBenchmarkAppearance(lightApp)
        await captureAuditPopoverSnapshot(filename: "va_02_battery_light_zh.png", fallbackBackground: lightBg)
        appState.language = .en
        setBenchmarkAppearance(darkApp)
        await captureAuditPopoverSnapshot(filename: "va_02_battery_dark_en.png", fallbackBackground: darkBg)

        // 3. Fans: 4-digit RPM stress with real asymmetric MBP ranges (1499–4296 & 1499–4744 RPM)
        // in System Auto (ZH & EN) AND Manual Active (ZH)
        let stressFansAuto = [
            FanInfo(index: 0, name: "Left Fan", actualRPM: 3842, minRPM: 1499, maxRPM: 4296, targetRPM: 4200, mode: .auto, rpmDataType: "flt "),
            FanInfo(index: 1, name: "Right Fan", actualRPM: 0, minRPM: 1499, maxRPM: 4744, targetRPM: 1499, mode: .auto, rpmDataType: "flt ")
        ]
        let stressFansManual = [
            FanInfo(index: 0, name: "Left Fan", actualRPM: 3842, minRPM: 1499, maxRPM: 4296, targetRPM: 4200, mode: .manual, rpmDataType: "flt "),
            FanInfo(index: 1, name: "Right Fan", actualRPM: 4185, minRPM: 1499, maxRPM: 4744, targetRPM: 4200, mode: .manual, rpmDataType: "flt ")
        ]
        appState.fans = stressFansAuto
        appState.selectedTab = .fans
        appState.language = .zhHans
        setBenchmarkAppearance(darkApp)
        await captureAuditPopoverSnapshot(filename: "va_03_fans_stress_zh.png", fallbackBackground: darkBg) {
            self.appState.fans = stressFansAuto
        }
        appState.language = .en
        await captureAuditPopoverSnapshot(filename: "va_03_fans_stress_en.png", fallbackBackground: darkBg) {
            self.appState.fans = stressFansAuto
        }
        appState.language = .zhHans
        appState.fans = stressFansManual
        try? await Task.sleep(for: .milliseconds(550))
        let manualFansReady = appState.selectedTab == .fans
            && !appState.fans.isEmpty
            && appState.fans.allSatisfy { $0.mode == .manual }
        if !manualFansReady {
            recordAssertionFailure("Visual-audit fan capture did not reach the manual state")
        }
        await captureAuditPopoverSnapshot(filename: "va_03_fans_manual_zh.png", fallbackBackground: darkBg) {
            self.appState.fans = stressFansManual
        }
        assertCaptureContainsVisiblePixels("va_03_fans_manual_zh.png")
        appState.fans = stressFansAuto

        // 4. Processes: EN top + scrolled to bottom
        appState.selectedTab = .processes
        appState.language = .en
        setBenchmarkAppearance(darkApp)
        await captureAuditPopoverSnapshot(filename: "va_04_processes_en.png", fallbackBackground: darkBg)
        if let rootView = currentPopoverRootView {
            let scrolled = scrollActiveScrollViewToBottom(in: rootView)
            log("AUDIT_SCROLL tab=processes scrolled=\(scrolled)")
        }
        await captureAuditPopoverSnapshot(filename: "va_04_processes_bottom.png", fallbackBackground: darkBg)

        // 5. Startup: long labels, independent runtime/enablement states, top + scrolled to bottom.
        let savedStartupIncomplete = appState.startupAuditIncomplete
        var stressStartup: [StartupItem] = [
            StartupItem(
                id: "audit-startup-unknown",
                label: "com.example.runtime-unavailable",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.example.runtime-unavailable.plist",
                executablePath: nil,
                runtimeState: .unknown,
                pid: nil,
                enablement: .enabled,
                lastExitCode: nil,
                runs: nil,
                keepAlive: false,
                runAtLoad: false,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-1",
                label: "com.microsoft.autoupdate.helper.background.updater",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.microsoft.autoupdate.helper.plist",
                executablePath: "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app/Contents/MacOS/msupdate",
                isLoaded: true,
                isRunning: false,
                pid: nil,
                isDisabled: false,
                lastExitCode: 78,
                runs: 14,
                keepAlive: true,
                runAtLoad: true,
                issue: .crashLoop(runs: 14, exitCode: 78),
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-3",
                label: "com.oray.sunlogin.desktopagent",
                scope: .globalAgent,
                plistPath: "/Library/LaunchAgents/com.oray.sunlogin.desktopagent.plist",
                executablePath: "/Applications/AweSun.app/Contents/MacOS/AweSun",
                isLoaded: true,
                isRunning: true,
                pid: 1842,
                isDisabled: false,
                lastExitCode: 0,
                runs: 1,
                keepAlive: true,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-4",
                label: "com.oray.sunlogin.service",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.oray.sunlogin.service.plist",
                executablePath: "/Applications/AweSun.app/Contents/Helpers/SunloginService",
                runtimeState: .running,
                pid: 912,
                enablement: .disabled,
                lastExitCode: 0,
                runs: 1,
                keepAlive: true,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "audit-startup-2",
                label: "com.openai.codex.desktop.background-agent",
                scope: .userAgent,
                plistPath: "~/Library/LaunchAgents/com.openai.codex.plist",
                executablePath: "/Applications/Codex.app/Contents/MacOS/Codex",
                isLoaded: false,
                isRunning: false,
                pid: nil,
                isDisabled: true,
                lastExitCode: 0,
                runs: 1,
                keepAlive: false,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            )
        ]
        stressStartup.append(contentsOf: savedStartup)
        appState.applyStartupAudit(AuditSnapshot(entries: stressStartup, isComplete: false))
        appState.selectedTab = .startup
        appState.language = .en
        await captureAuditPopoverSnapshot(filename: "va_05_startup_en.png", fallbackBackground: darkBg)
        if let rootView = currentPopoverRootView {
            let scrolled = scrollActiveScrollViewToBottom(in: rootView)
            log("AUDIT_SCROLL tab=startup scrolled=\(scrolled)")
        }
        await captureAuditPopoverSnapshot(filename: "va_05_startup_bottom.png", fallbackBackground: darkBg)
        appState.applyStartupAudit(AuditSnapshot(entries: savedStartup, isComplete: !savedStartupIncomplete))

        // 6. Ports: wildcard, specific interface, loopback and unknown bindings.
        var stressPorts: [ListeningPort] = [
            ListeningPort(id: "audit-p1", command: "wpsclouds", pid: 33335, user: NSUserName(), protocolVersion: "IPv4", address: "*", port: 65118, isExpectedSystemService: false),
            ListeningPort(
                id: "audit-p2", command: "com.apple.WebKit.WebContent.DevelopmentHelper", pid: 98765,
                user: NSUserName(), protocolVersion: "IPv4", address: "127.0.0.1", port: 54321,
                isExpectedSystemService: false
            ),
            ListeningPort(id: "audit-p3", command: "node", pid: 14001, user: NSUserName(), protocolVersion: "IPv6", address: "[::1]", port: 4001, isExpectedSystemService: false),
            ListeningPort(id: "audit-p4", command: "Developer Preview", pid: 14002, user: NSUserName(), protocolVersion: "IPv6", address: "[2001:db8::10]", port: 4002, isExpectedSystemService: false),
            ListeningPort(id: "audit-p5", command: "Listener", pid: 14003, user: NSUserName(), protocolVersion: "IPv4", address: "unavailable", port: 4003, isExpectedSystemService: false)
        ]
        stressPorts.append(contentsOf: savedPorts)
        appState.listeningPorts = stressPorts
        appState.hideExpectedSystemPorts = false
        appState.selectedTab = .ports
        appState.selectedPortsSection = .ports
        appState.language = .en
        await captureAuditPopoverSnapshot(filename: "va_06_ports_en.png", fallbackBackground: darkBg)
        if let rootView = currentPopoverRootView {
            let scrolled = scrollActiveScrollViewToBottom(in: rootView)
            log("AUDIT_SCROLL tab=ports scrolled=\(scrolled)")
        }
        await captureAuditPopoverSnapshot(filename: "va_06_ports_bottom.png", fallbackBackground: darkBg)
        // 7. Settings: Light ZH, Dark EN, and scrolled to absolute bottom
        appState.showSettings = true
        appState.prefs.notchIslandEnabled = true
        appState.prefs.menuBarShelfMode = .yieldSpace
        appState.language = .zhHans
        appState.selectedSettingsSection = .general
        setBenchmarkAppearance(lightApp)
        await captureSettingsWindowSnapshot(
            filename: "va_07_settings_light_zh.png", appearance: lightApp, settlingFor: 480
        )
        appState.language = .en
        setBenchmarkAppearance(darkApp)
        await captureSettingsWindowSnapshot(
            filename: "va_07_settings_dark_en.png", appearance: darkApp, settlingFor: 280
        )
        for (section, filename) in [
            (AppState.SettingsSection.monitoring, "va_07_settings_monitoring_en.png"),
            (.menuBar, "va_07_settings_menubar_en.png"),
            (.appearance, "va_07_settings_appearance_en.png"),
            (.clipboard, "va_07_settings_clipboard_en.png"),
        ] {
            appState.selectedSettingsSection = section
            await captureSettingsWindowSnapshot(filename: filename, settlingFor: 280)
        }
        appState.selectedSettingsSection = .notch
        try? await Task.sleep(for: .milliseconds(280))
        if let settingsWin = featureHooks?.settingsWindowProvider() {
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_notch_en.png")
            if let rootView = settingsWin.contentView {
                let scrolled = scrollActiveScrollViewToBottom(in: rootView)
                log("AUDIT_SCROLL tab=settings scrolled=\(scrolled)")
            }
            await captureWindowSnapshot(settingsWin, filename: "va_07_settings_bottom.png")
        }
        await auditDownloadHandoff()
        if let hooks = featureHooks {
            closeAction()
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowFocusPrompts = true
            appState.prefs.notchShowCalendar = true
            appState.prefs.notchShowSystemPulse = true
            hooks.syncNotchState()
            try? await Task.sleep(for: .milliseconds(300))

            let now = Date()
            let cal = Calendar.current
            let todayStart = cal.startOfDay(for: now)
            let tomorrowStart = cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
            let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
            let day3Start = cal.date(byAdding: .day, value: 3, to: todayStart) ?? todayStart.addingTimeInterval(3 * 86_400)

            let stressEvents = [
                CalendarEventSummary(
                    id: "audit-evt-yest",
                    title: "数据结构上机实验",
                    startDate: yesterdayStart.addingTimeInterval(14 * 3600),
                    endDate: yesterdayStart.addingTimeInterval(16 * 3600),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.68,
                    colorGreen: 0.48,
                    colorBlue: 0.96,
                    location: "软件学院机房 301"
                ),
                CalendarEventSummary(
                    id: "audit-evt-done-1",
                    title: "线性代数 (上午已结束)",
                    startDate: todayStart.addingTimeInterval(8 * 3600),
                    endDate: todayStart.addingTimeInterval(9.75 * 3600),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.96,
                    colorGreen: 0.62,
                    colorBlue: 0.20,
                    location: "东上院 102"
                ),
                CalendarEventSummary(
                    id: "audit-evt-done-2",
                    title: "团队周会同步",
                    startDate: todayStart.addingTimeInterval(10.5 * 3600),
                    endDate: todayStart.addingTimeInterval(11.5 * 3600),
                    isAllDay: false,
                    calendarTitle: "Work",
                    colorRed: 0.24,
                    colorGreen: 0.80,
                    colorBlue: 0.48,
                    location: "线上会议"
                ),
                CalendarEventSummary(
                    id: "audit-evt-57m",
                    title: "汇编语言与微机接口实验 (304519020)",
                    startDate: now.addingTimeInterval(-33 * 60),
                    endDate: now.addingTimeInterval(57 * 60),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.58,
                    colorBlue: 0.98,
                    location: "上海交通大学闵行主校区 >> 东中院 >> 微机实验室 204"
                ),
                CalendarEventSummary(
                    id: "audit-evt-next",
                    title: "Computer Architecture Seminar",
                    startDate: now.addingTimeInterval(120 * 60),
                    endDate: now.addingTimeInterval(180 * 60),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.80,
                    colorBlue: 0.48,
                    location: "Campus A > Bldg 2 > Room 305",
                    meetingURL: "https://zoom.us/j/123456789"
                ),
                CalendarEventSummary(
                    id: "audit-evt-night",
                    title: "晚间自习与实验报告整理",
                    startDate: now.addingTimeInterval(210 * 60),
                    endDate: now.addingTimeInterval(270 * 60),
                    isAllDay: false,
                    calendarTitle: "Personal",
                    colorRed: 0.48,
                    colorGreen: 0.52,
                    colorBlue: 1.0,
                    location: "包玉刚图书馆 4F"
                ),
                CalendarEventSummary(
                    id: "audit-evt-tmrw-allday",
                    title: "实验报告提交截止",
                    startDate: tomorrowStart,
                    endDate: tomorrowStart.addingTimeInterval(86_399),
                    isAllDay: true,
                    calendarTitle: "Deadlines",
                    colorRed: 0.96,
                    colorGreen: 0.36,
                    colorBlue: 0.36
                ),
                CalendarEventSummary(
                    id: "audit-evt-tmrw-1",
                    title: "操作系统原理与实践",
                    startDate: tomorrowStart.addingTimeInterval(10 * 3600),
                    endDate: tomorrowStart.addingTimeInterval(11.75 * 3600),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.58,
                    colorBlue: 0.98,
                    location: "闵行校区 >> 东中院 >> 1-201"
                ),
                CalendarEventSummary(
                    id: "audit-evt-tmrw-2",
                    title: "Design Review Sync",
                    startDate: tomorrowStart.addingTimeInterval(15 * 3600),
                    endDate: tomorrowStart.addingTimeInterval(16 * 3600),
                    isAllDay: false,
                    calendarTitle: "Work",
                    colorRed: 0.24,
                    colorGreen: 0.80,
                    colorBlue: 0.48,
                    meetingURL: "https://meet.google.com/abc-defg-hij"
                ),
                CalendarEventSummary(
                    id: "audit-evt-d3",
                    title: "周末技术分享沙龙",
                    startDate: day3Start.addingTimeInterval(14 * 3600),
                    endDate: day3Start.addingTimeInterval(17 * 3600),
                    isAllDay: false,
                    calendarTitle: "Events",
                    colorRed: 1.0,
                    colorGreen: 0.66,
                    colorBlue: 0.24,
                    location: "创新中心报告厅"
                )
            ]

            appState.language = .zhHans
            hooks.injectNotchSample(true, stressEvents)
            hooks.collapseNotch()
            try? await Task.sleep(for: .milliseconds(420))
            capturePanelSnapshot(hooks.notchPanelViewProvider(), filename: "va_08_notch_collapsed_57m_zh.png")

            appState.language = .en
            hooks.injectNotchSample(true, stressEvents)
            try? await Task.sleep(for: .milliseconds(300))
            capturePanelSnapshot(hooks.notchPanelViewProvider(), filename: "va_08_notch_collapsed_57m_en.png")

            // Isolate the calendar preview from live hover, click-outside and EventKit updates.
            appState.language = .zhHans
            appState.onPreviewNotchEffect?(.expand)
            let preview = hooks.settingsPreviewController()
            preview?.injectBenchSampleData(focusActive: true, sampleEvents: stressEvents)
            try? await Task.sleep(for: .milliseconds(480))
            if let notchView = preview?.panelContentViewForBench {
                capturePanelSnapshot(notchView, filename: "va_08_notch_expanded_long_loc.png", grayscaleFilename: "va_08_notch_expanded_gray.png")
                let scrolled = scrollActiveScrollViewToBottom(in: notchView)
                log("AUDIT_SCROLL tab=notch_today scrolled=\(scrolled)")
                try? await Task.sleep(for: .milliseconds(160))
                capturePanelSnapshot(notchView, filename: "va_08_notch_expanded_today_bottom.png")
                if let preview { await auditBusyNotchFooter(preview, view: notchView) }
            }

            // Switch horizontally to Tomorrow (+1)
            preview?.previewSelectDayOffset(1)
            try? await Task.sleep(for: .milliseconds(420))
            capturePanelSnapshot(preview?.panelContentViewForBench, filename: "va_08_notch_expanded_tomorrow.png")

            // Switch horizontally to Yesterday (-1)
            preview?.previewSelectDayOffset(-1)
            try? await Task.sleep(for: .milliseconds(420))
            capturePanelSnapshot(preview?.panelContentViewForBench, filename: "va_08_notch_expanded_yesterday.png")

            // Single notification toast & 3-row vertically expanded burst stack (+ grayscale)
            hooks.endSettingsPreview()
            hooks.collapseNotch()
            try? await Task.sleep(for: .milliseconds(320))
            hooks.previewNotchNotificationStack(1)
            try? await Task.sleep(for: .milliseconds(420))
            capturePanelSnapshot(hooks.notchPanelViewProvider(), filename: "va_08_notch_notif_single.png")

            hooks.previewNotchNotificationStack(4)
            try? await Task.sleep(for: .milliseconds(420))
            capturePanelSnapshot(
                hooks.notchPanelViewProvider(), filename: "va_08_notch_notif_stack.png",
                grayscaleFilename: "va_08_notch_notif_stack_gray.png"
            )

            hooks.collapseNotch()
            appState.prefs.notchIslandEnabled = false
            hooks.syncNotchState()
        }

        // Restore all live state & preferences
        setBenchmarkAppearance(savedAppearance)
        appState.showSettings = false
        restoreState.forEach { $0() }
        appState.applyAnomalySnapshot(savedAnomalies)
        restoreLanguage()
        restorePrefs()
        log("VISUAL_AUDIT_DONE")
    }


}
