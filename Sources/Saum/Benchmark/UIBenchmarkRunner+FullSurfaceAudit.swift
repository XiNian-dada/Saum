import AppKit
import Foundation
import SwiftUI
import SaumCore

/// Captures menu-bar, overflow, popover, settings, onboarding, notch, and tools
/// surfaces. Diagnose missing or misaligned images from CAPTURE_* and ICON_METRIC logs.
extension UIBenchmarkRunner {
    func runFullSurfaceAudit() async {
        let savedPrefs = appState.prefs
        let savedLanguage = appState.language
        let savedAppearance = NSApp.appearance
        let savedAlerts = FilteredAnomalies(
            level: appState.healthLevel, active: appState.anomalies, suppressed: appState.suppressedAnomalies,
            criticalCount: appState.criticalAnomalyCount, warningCount: appState.warningAnomalyCount
        )
        let restoreState = [
            benchmarkRestoration(appState, \.selectedSettingsSection),
            benchmarkRestoration(appState, \.selectedTab),
            benchmarkRestoration(appState, \.selectedPortsSection),
            benchmarkRestoration(appState, \.battery),
            benchmarkRestoration(appState, \.pendingVitalsRefresh),
            benchmarkRestoration(appState, \.fans),
            benchmarkRestoration(appState, \.startupItems),
            benchmarkRestoration(appState, \.largeLogs),
            benchmarkRestoration(appState, \.devCaches),
            benchmarkRestoration(appState, \.showQuitFanGuard),
            benchmarkRestoration(appState, \.actionFeedback)
        ]
        let dark = NSAppearance(named: .darkAqua)
        let light = NSAppearance(named: .aqua)
        defer {
            featureHooks?.endSettingsPreview()
            featureHooks?.closeOnboarding()
            appState.showSettings = false
            restoreState.forEach { $0() }
            appState.applyAnomalySnapshot(savedAlerts)
            appState.closeMemoryReclaim()
            appState.memoryReclaim.lastOutcome = nil
            appState.memoryReclaim.lastErrorMessage = nil
            appState.language = savedLanguage
            appState.prefs = savedPrefs
            NSApp.appearance = savedAppearance
        }

        appState.prefs.menuBarOverflowIdleSeconds = 0
        await captureMenuBarAudit(dark: dark, light: light)
        await captureOverflowAudit(dark: dark, light: light)
        await capturePopoverAudit(dark: dark, light: light)
        await captureSettingsAndOnboardingAudit(dark: dark, light: light)
        await captureFullSurfaceNotchAndToolsAudit()
    }

    func captureMenuBarAudit(dark: NSAppearance?, light: NSAppearance?) async {
        guard captureDirectory != nil else { return }
        var cells: [(MenuBarMetric, MenuBarIcon, NSImage)] = []
        for metric in MenuBarMetric.allCases {
            let reading = MenuBarReading.example(for: metric)
            for icon in metric.icons {
                let image = MenuBarRenderer.specimen(reading.item(icon: icon), scale: 2)
                cells.append((metric, icon, image))
                logIconMetric(image, metric: metric, icon: icon)
            }
        }
        let columns = 5
        let cellWidth: CGFloat = 150
        let cellHeight: CGFloat = 100
        let rows = Int(ceil(Double(cells.count) / Double(columns)))
        for (isDark, suffix, background, foreground) in [
            (true, "dark", NSColor(calibratedWhite: 0.12, alpha: 1), NSColor.white),
            (false, "light", NSColor(calibratedWhite: 0.94, alpha: 1), NSColor.black)
        ] {
            guard let bitmap = makeBitmap(width: cellWidth * CGFloat(columns), height: cellHeight * CGFloat(rows)) else {
                recordAssertionFailure("Could not allocate menu bar icon sheet appearance=\(suffix)")
                continue
            }
            bitmap.size = NSSize(width: cellWidth * CGFloat(columns), height: cellHeight * CGFloat(rows))
            withBenchmarkBitmapContext(bitmap) {
                background.setFill()
                NSRect(origin: .zero, size: bitmap.size).fill()
                for (index, cell) in cells.enumerated() {
                    let column = index % columns
                    let row = index / columns
                    let rect = NSRect(x: CGFloat(column) * cellWidth, y: CGFloat(rows - row - 1) * cellHeight,
                                      width: cellWidth, height: cellHeight)
                    let item = MenuBarReading.example(for: cell.0).item(icon: cell.1)
                    let glyph = isDark ? MenuBarRenderer.darkNotchGlyph(item, scale: 4) : MenuBarRenderer.specimen(item, scale: 4)
                    let imageRect = NSRect(x: rect.midX - glyph.size.width * 2,
                                           y: rect.midY - glyph.size.height * 2 + 6,
                                           width: glyph.size.width * 4, height: glyph.size.height * 4)
                    NSColor.systemTeal.withAlphaComponent(0.35).setStroke()
                    let border = rect.insetBy(dx: 1, dy: 1)
                    let path = NSBezierPath(rect: border)
                    path.lineWidth = 1
                    path.stroke()
                    let iconBox = NSBezierPath(rect: imageRect)
                    iconBox.setLineDash([2, 2], count: 2, phase: 0)
                    iconBox.lineWidth = 0.8
                    iconBox.stroke()
                    NSColor.systemRed.withAlphaComponent(0.65).setStroke()
                    let cross = NSBezierPath()
                    cross.move(to: NSPoint(x: imageRect.midX - 6, y: imageRect.midY))
                    cross.line(to: NSPoint(x: imageRect.midX + 6, y: imageRect.midY))
                    cross.move(to: NSPoint(x: imageRect.midX, y: imageRect.midY - 6))
                    cross.line(to: NSPoint(x: imageRect.midX, y: imageRect.midY + 6))
                    cross.lineWidth = 0.8
                    cross.stroke()
                    glyph.draw(in: imageRect)
                    drawLabel("\(cell.0.rawValue).\(cell.1.rawValue)", at: NSPoint(x: rect.minX + 6, y: rect.minY + 5), color: foreground)
                }
            }
            saveBitmap(bitmap, name: "fs_01_menubar_icons_\(suffix).png")
        }

        var stripRows: [NSImage] = []
        for (appearance, _) in [(dark, "dark"), (light, "light")] {
            guard let appearance else { continue }
            let items = MenuBarMetric.allCases.map { MenuBarReading.example(for: $0).item(icon: $0.icons[0]) }
            let normal = MenuBarRenderer.render(statusSymbol: "waveform.path", tone: .monochrome,
                alertSummary: .init(criticalCount: 1, warningCount: 2), items: items, appearance: appearance, scale: 4)
            stripRows.append(normal)
        }
        if let bitmap = makeBitmap(width: 1800, height: CGFloat(stripRows.count) * 88) {
            withBenchmarkBitmapContext(bitmap) {
                NSColor(calibratedWhite: 0.2, alpha: 1).setFill()
                NSRect(x: 0, y: 0, width: 1800, height: bitmap.pixelsHigh).fill()
                for (index, image) in stripRows.enumerated() {
                    image.draw(in: NSRect(x: 8, y: CGFloat(index) * 88 + 20, width: image.size.width, height: image.size.height))
                }
            }
            saveBitmap(bitmap, name: "fs_01_menubar_strips.png")
        } else {
            recordAssertionFailure("Could not allocate menu bar strip sheet")
        }
    }

    func logIconMetric(_ image: NSImage, metric: MenuBarMetric, icon: MenuBarIcon) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return }
        let width = cg.width
        let height = cg.height
        let rowBytes = cg.bytesPerRow
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        var weight = 0.0
        var sumX = 0.0
        var sumY = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let alpha = Int(bytes[y * rowBytes + x * 4 + 3])
                guard alpha > 16 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
                let a = Double(alpha)
                weight += a
                sumX += (Double(x) + 0.5) * a
                sumY += (Double(y) + 0.5) * a
            }
        }
        guard weight > 0 else { return }
        let scale = 2.0
        let left = Double(minX) / scale
        let right = Double(width - maxX - 1) / scale
        let top = Double(height - maxY - 1) / scale
        let bottom = Double(minY) / scale
        let dx = (sumX / weight - Double(width) / 2) / scale
        let dy = (Double(height) / 2 - sumY / weight) / scale
        log(String(format: "ICON_METRIC metric=%@ icon=%@ leftPt=%.3f rightPt=%.3f topPt=%.3f bottomPt=%.3f dxPt=%.3f dyPt=%.3f",
                   metric.rawValue, icon.rawValue, left, right, top, bottom, dx, dy))
    }

    func captureOverflowAudit(dark: NSAppearance?, light: NSAppearance?) async {
        let sampleBounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        let sampleApps = [
            ("Finder", "com.apple.finder", "folder"),
            ("Safari", "com.apple.Safari", "safari"),
            ("Calendar", "com.apple.iCal", "calendar"),
            ("Music", "com.apple.Music", "music.note"),
            ("Settings", "com.apple.systempreferences", "gearshape")
        ]
        let items = sampleApps.enumerated().map { index, entry in
            let (name, bundleID, symbolName) = entry
            let snapshot = StatusBarWindowSnapshot(windowID: UInt32(700 + index), ownerPID: getpid(),
                ownerName: name, bounds: sampleBounds, isOnscreen: true)
            let appIcon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            appIcon?.size = NSSize(width: 18, height: 18)
            return CapturedOverflowItem(snapshot: snapshot, image: nil,
                fallbackAppIcon: appIcon,
                fallbackSymbolName: symbolName,
                resolvedAppName: name, resolvedPID: getpid(), axMenuBarItem: nil)
        }
        for (appearance, suffix, background) in [
            (dark, "dark", NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.20, alpha: 1)),
            (light, "light", NSColor(calibratedRed: 0.91, green: 0.93, blue: 0.96, alpha: 1))
        ] {
            let view = benchmarkOverflowShelf(items: items)
            captureHostedView(view, size: NSSize(width: 620, height: 72), appearance: appearance,
                              background: background, filename: "fs_02_overflow_populated_\(suffix).png")
        }
        captureOverflowState(items: [], recording: true, accessibility: true, feedback: nil,
                             name: "fs_02_overflow_empty_dark.png", appearance: dark)
        captureOverflowState(items: items, recording: false, accessibility: false,
                             feedback: String(format: appState.t("overflow.feedback.native_click_unavailable"), "Sample"),
                             name: "fs_02_overflow_banners_dark.png", appearance: dark)
        guard let hooks = featureHooks, captureDirectory != nil else {
            recordAssertionFailure("Full surface audit requires window hooks and a capture directory")
            return
        }
        let previousMode = appState.prefs.menuBarShelfMode
        defer { appState.prefs.menuBarShelfMode = previousMode }
        appState.prefs.menuBarShelfMode = .bartenderBar
        appState.onPreviewOverflowBar?()
        guard await waitForShelfScan(hooks), let view = hooks.overflowPanelViewProvider(),
              let window = view.window, window.isVisible else {
            recordAssertionFailure("Live overflow screenshot did not reach a visible, settled window")
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard view.window === window, window.isVisible else {
            recordAssertionFailure("Live overflow panel closed during presentation")
            return
        }
        let name = "fs_02_overflow_live_panel.png"
        await captureWindowSnapshot(window, filename: name)
        assertCaptureContainsVisiblePixels(name)
        hooks.toggleOverflowBar()
        if !(await waitForShelfRelease(hooks)) {
            recordAssertionFailure("Live overflow panel did not release after capture")
        }
    }

    func captureOverflowState(items: [CapturedOverflowItem], recording: Bool, accessibility: Bool,
                              feedback: String?, name: String, appearance: NSAppearance?) {
        let view = benchmarkOverflowShelf(items: items, recording: recording, accessibility: accessibility, feedback: feedback)
        captureHostedView(view, size: NSSize(width: 680, height: feedback == nil ? 90 : 150), appearance: appearance,
                          background: NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.20, alpha: 1), filename: name)
    }

    func capturePopoverAudit(dark: NSAppearance?, light: NSAppearance?) async {
        let bindings = appState.motionBindings
        let savedPausesForegroundTelemetry = bindings?.pausesForegroundTelemetry ?? false
        let savedPausesAudits = bindings?.pausesAudits ?? false
        bindings?.pausesForegroundTelemetry = true
        bindings?.pausesAudits = true
        appState.pendingVitalsRefresh = false
        defer {
            bindings?.pausesForegroundTelemetry = savedPausesForegroundTelemetry
            bindings?.pausesAudits = savedPausesAudits
        }
        openAction()
        try? await Task.sleep(for: .milliseconds(300))
        guard await stopBenchmarkSamplers() else { return }
        // Tab changes can request a foreground sample even after the periodic loops have stopped.
        appState.isSamplingVitals = true
        appState.pendingVitalsRefresh = false
        defer { appState.isSamplingVitals = false }
        appState.language = .en
        setBenchmarkAppearance(dark)
        let auditAnomalies = [
            Anomaly(
                id: "fs-crit-cpu",
                muteKey: "cpu:webkit",
                severity: .critical,
                title: "High CPU: WebKit.DevelopmentHelper (98765)",
                detail: "CPU 142% sustained for 12m",
                advice: "Locate in Process Tree or terminate with SIGTERM.",
                category: .cpu,
                target: .process(pid: 98765, name: "WebKit.DevelopmentHelper", canTerminate: true)
            ),
            Anomaly(
                id: "fs-warn-port",
                muteKey: "port:node:3000",
                severity: .warning,
                title: "node is listening on *:3000",
                detail: "Accessible from other devices on the local network",
                advice: "Trust this port if expected, or inspect the owning process.",
                category: .network,
                target: .listeningPort(id: "fs-port-1", command: "node", pid: 6182, port: 3000, address: "*", user: NSUserName())
            )
        ]
        appState.applyAnomalySnapshot(AnomalyEngine.filter(
            anomalies: auditAnomalies,
            mutedKeys: [],
            snoozedUntil: [:]
        ))
        await selectBenchmarkTab(.overview, settlingFor: 450)
        await alignOverviewForCapture()
        await capturePopoverSnapshot(filename: "fs_03_overview_dark_en.png", fallbackBackground: .black)
        captureHostedView(
            PopoverTabBar(state: appState),
            size: NSSize(width: 350, height: 46),
            appearance: dark,
            background: .windowBackgroundColor,
            filename: "fs_03_tabs_narrow_dark_en.png"
        )
        setBenchmarkAppearance(light)
        await capturePopoverSnapshot(filename: "fs_03_overview_light_en.png", settlingFor: 350, fallbackBackground: .white)
        if appState.criticalAnomalyCount != 1 || appState.warningAnomalyCount != 1 || appState.anomalies != auditAnomalies {
            recordAssertionFailure("Overview audit expected one critical and one warning throughout both captures")
        }
        setBenchmarkAppearance(dark)
        appState.showQuitFanGuard = true
        appState.actionFeedback = "Sample feedback"
        await capturePopoverSnapshot(filename: "fs_03_quit_guard_banner.png", settlingFor: 180, fallbackBackground: .black)
        appState.showQuitFanGuard = false
        appState.actionFeedback = nil
        await verifyDeviceCards()
        appState.language = .zhHans
        appState.openMemoryReclaim()
        await capturePopoverSnapshot(filename: "fs_03_memory_reclaim_dark_zh.png", settlingFor: 320, fallbackBackground: .black)
        appState.language = .en
        setBenchmarkAppearance(light)
        if let vitals = appState.vitals {
            let after = MemoryReclaimSnapshot(vitals: vitals)
            let before = MemoryReclaimSnapshot(
                usedBytes: after.usedBytes + 620_000_000,
                cachedBytes: after.cachedBytes + 1_450_000_000,
                compressedBytes: after.compressedBytes + 240_000_000,
                swapUsedBytes: after.swapUsedBytes + 512_000_000
            )
            appState.memoryReclaim.lastOutcome = MemoryReclaimOutcome(
                kind: .gracefulQuit(requestedCount: 2, exitedCount: 2),
                before: before,
                after: after
            )
        }
        await capturePopoverSnapshot(filename: "fs_03_memory_reclaim_light_en.png", settlingFor: 260, fallbackBackground: .white)
        appState.memoryReclaim.lastOutcome = nil
        appState.closeMemoryReclaim()
        setBenchmarkAppearance(dark)
        await selectBenchmarkTab(.processes, settlingFor: 220)
        await capturePopoverSnapshot(filename: "fs_03_processes_en.png", fallbackBackground: .black)
        if let pid = appState.processTreeRoots.first?.entry.pid {
            appState.toggleProcessInspected(pid: pid)
            defer { appState.toggleProcessInspected(pid: pid) }
            await capturePopoverSnapshot(filename: "fs_03_processes_inspector_en.png", settlingFor: 280, fallbackBackground: .black)
        }
        appState.selectedTab = .battery
        appState.prefs.batteryShowDetailedStats = true
        let pausedBattery = benchmarkBattery(percent: 80, plugged: true, charging: false, power: 15, isChargingInhibitedSMC: true, supportsControl: true)
        appState.battery = pausedBattery
        for (appearance, suffix) in [(light, "light"), (dark, "dark")] {
            setBenchmarkAppearance(appearance)
            await capturePopoverSnapshot(filename: "fs_03_battery_single_circuit_\(suffix).png", settlingFor: 450, fallbackBackground: .black)
            if appState.battery != pausedBattery { recordAssertionFailure("Single-circuit battery fixture changed during capture") }
        }
        appState.battery = benchmarkBattery(percent: 72, plugged: true, charging: true, power: 15, supportsControl: true)
        await capturePopoverSnapshot(filename: "fs_03_battery_dual_circuit_dark.png", settlingFor: 550, fallbackBackground: .black)
        appState.selectedTab = .fans
        appState.prefs.fanAutoCurveEnabled = true
        appState.fans = (appState.fans.isEmpty ? [
            FanInfo(index: 0, name: "Left Fan", actualRPM: 3420, minRPM: 1499, maxRPM: 4296, targetRPM: 3600, mode: .manual, rpmDataType: "flt "),
            FanInfo(index: 1, name: "Right Fan", actualRPM: 3680, minRPM: 1499, maxRPM: 4744, targetRPM: 3800, mode: .manual, rpmDataType: "flt ")
        ] : appState.fans.map { fan in
            FanInfo(index: fan.index, name: fan.name, actualRPM: fan.actualRPM, minRPM: fan.minRPM,
                    maxRPM: fan.maxRPM, targetRPM: max(fan.minRPM, fan.actualRPM), mode: .manual,
                    rpmDataType: fan.rpmDataType)
        })
        await capturePopoverSnapshot(filename: "fs_03_fans_curve_and_manual_en.png", settlingFor: 550, fallbackBackground: .black)
        let fansReadyForCapture = appState.selectedTab == .fans
            && !appState.fans.isEmpty
            && appState.fans.allSatisfy { $0.mode == .manual }
        if !fansReadyForCapture {
            recordAssertionFailure("Full-surface fan capture did not reach the manual state")
        }
        assertCaptureContainsVisiblePixels("fs_03_fans_curve_and_manual_en.png")
        appState.selectedTab = .startup
        appState.focusedStartupItemID = appState.startupItems.first?.id
        await capturePopoverSnapshot(filename: "fs_03_startup_expanded_en.png", settlingFor: 220, fallbackBackground: .black)
        appState.focusedStartupItemID = nil
        appState.selectedTab = .ports
        appState.selectedPortsSection = .ports
        await capturePopoverSnapshot(filename: "fs_03_ports_list_en.png", settlingFor: 220, fallbackBackground: .black)
        appState.largeLogs = [
            LargeLogEntry(path: "/Library/Logs/Saum/sample.log", name: "sample.log", sizeBytes: 1_240_000, modifiedAt: Date()),
            LargeLogEntry(path: "/Library/Logs/Saum/diagnostic.log", name: "diagnostic.log", sizeBytes: 840_000, modifiedAt: Date())
        ]
        appState.selectedPortsSection = .logs
        await capturePopoverSnapshot(filename: "fs_03_ports_logs_en.png", settlingFor: 220, fallbackBackground: .black)
        appState.devCaches = [
            CacheEntry(name: "DerivedData", path: "~/Library/Developer/Xcode/DerivedData", sizeBytes: 1_840_000_000),
            CacheEntry(name: "ModuleCache", path: "~/Library/Developer/Xcode/DerivedData/ModuleCache.noindex", sizeBytes: 380_000_000),
            CacheEntry(name: "SwiftPM", path: "~/Library/Caches/org.swift.swiftpm", sizeBytes: 240_000_000)
        ]
        appState.selectedPortsSection = .caches
        await capturePopoverSnapshot(filename: "fs_03_ports_caches_en.png", settlingFor: 220, fallbackBackground: .black)
        await captureHelperAudit()
        closeAction()
    }

    private func alignOverviewForCapture() async {
        guard let root = currentPopoverRootView, let host = tabDeck(in: root)?.hosts[.overview],
              let scroll = findScrollView(in: host), let document = scroll.documentView else {
            recordAssertionFailure("Overview host is missing during capture")
            return
        }
        _ = scrollBenchmarkScrollView(scroll, to: 0)
        try? await Task.sleep(for: .milliseconds(120))
        let top = document.isFlipped ? scroll.documentVisibleRect.minY : document.bounds.maxY - scroll.documentVisibleRect.maxY
        checkBenchmark(abs(top) <= 1, "Overview capture is scrolled away from the first alert by \(top)pt")
    }

    private func captureHelperAudit() async {
        let state = appState
        guard checkBenchmark(state.suppressPreferencesPersistence && !state.hardwareControlEnabled && state.lastHelperCheckAt == nil,
                             "Helper fixtures require isolated preferences and hardware control") else { return }
        let bindings = state.motionBindings
        let savedPausesForegroundTelemetry = bindings?.pausesForegroundTelemetry ?? false
        bindings?.pausesForegroundTelemetry = true
        let restore = [
            benchmarkRestoration(state, \.language), benchmarkRestoration(state, \.prefs),
            benchmarkRestoration(state, \.listeningPorts), benchmarkRestoration(state, \.largeLogs),
            benchmarkRestoration(state, \.startupItems), benchmarkRestoration(state, \.startupWarningCount),
            benchmarkRestoration(state, \.lastStartupAuditAt), benchmarkRestoration(state, \.lastAuditAt),
            benchmarkRestoration(state, \.startupAuditIncomplete), benchmarkRestoration(state, \.showOnlyStartupIssues),
            benchmarkRestoration(state, \.focusedStartupItemID), benchmarkRestoration(state, \.temporarilyRevealedTabs),
            benchmarkRestoration(state, \.isSMCHelperInstalled), benchmarkRestoration(state, \.hasCheckedHelperVersion),
            benchmarkRestoration(state, \.helperVersion), benchmarkRestoration(state, \.selectedTab),
            benchmarkRestoration(state, \.cachedTelemetryAnomalies), benchmarkRestoration(state, \.cachedAuditAnomalies),
            benchmarkRestoration(state, \.pendingVitalsRefresh)
        ]
        defer {
            restore.forEach { $0() }
            state.publishMergedAnomalies()
            bindings?.pausesForegroundTelemetry = savedPausesForegroundTelemetry
        }
        state.pendingVitalsRefresh = false
        func snapshot(runs: Int, exit: Int) -> AuditSnapshot<StartupItem> {
            let issue = LaunchdAuditor.classifyIssue(
                brokenReason: nil, isEmptyPlaceholder: false, isDisabled: false,
                executablePath: SMCHelperProtocol.helperBinaryPath, executableExists: true,
                keepAlive: false, isRunning: false, runs: runs, exitCode: exit, state: "not running"
            )
            let entry = StartupItem(
                id: "surface-smc", label: SMCHelperProtocol.helperLabel, scope: .globalDaemon,
                plistPath: SMCHelperProtocol.helperPlistPath, executablePath: SMCHelperProtocol.helperBinaryPath,
                runtimeState: .loaded, pid: nil, enablement: .enabled, lastExitCode: exit, runs: runs,
                keepAlive: false, runAtLoad: false, issue: issue, isThirdParty: true
            )
            return AuditSnapshot(entries: [entry], isComplete: true)
        }

        state.language = .zhHans
        state.listeningPorts = []
        state.largeLogs = []
        state.cachedTelemetryAnomalies = []
        AnomalyEngine.restoreAlerts([AnomalyEngine.startupMuteKey(label: SMCHelperProtocol.helperLabel)], in: &state.prefs)
        state.applyStartupAudit(snapshot(runs: 488, exit: -13))
        await selectBenchmarkTab(.overview, settlingFor: 420)
        checkBenchmark(state.warningAnomalyCount == 1, "SMC warning count expected=1 actual=\(state.warningAnomalyCount)")
        checkBenchmark(state.criticalAnomalyCount == 0, "SMC critical count expected=0 actual=\(state.criticalAnomalyCount)")
        checkBenchmark(state.anomalies.first != nil, "SMC warning missing actual=\(state.anomalies)")
        guard let alert = state.anomalies.first else { return }
        checkBenchmark(alert.detail.contains("SIGPIPE"), "SMC warning detail missing SIGPIPE actual=\(alert.detail)")
        checkBenchmark(!alert.detail.contains("488"), "SMC warning detail includes run count actual=\(alert.detail)")
        let startupID: String?
        if case .startupItem(let id, _, _, false) = alert.target {
            startupID = id
        } else {
            startupID = nil
        }
        checkBenchmark(startupID != nil, "SMC warning target must be a non-toggleable startup item actual=\(alert.target)")
        checkBenchmark(bindings?.expandedAnomaly != nil, "SMC warning expansion binding actual=\(String(describing: bindings?.expandedAnomaly))")
        guard let id = startupID, let expansion = bindings?.expandedAnomaly else { return }
        expansion.wrappedValue = alert.id
        try? await Task.sleep(for: .milliseconds(300))
        await alignOverviewForCapture()
        checkBenchmark(expansion.wrappedValue == alert.id, "SMC warning did not expand")
        await capturePopoverSnapshot(filename: "fs_03_smc_warning_zh.png", fallbackBackground: .black)
        state.inspectStartupItem(id: id)
        await capturePopoverSnapshot(filename: "fs_03_smc_startup_zh.png", settlingFor: 430, fallbackBackground: .black)
        checkBenchmark(state.motionBindings?.startup?.expanded.wrappedValue.contains(id) == true, "SMC details did not open")
        state.applyStartupAudit(snapshot(runs: 489, exit: 0))
        checkBenchmark(state.startupAlertLevel == nil, "SMC recovered alert level expected=nil actual=\(String(describing: state.startupAlertLevel))")
        checkBenchmark(state.startupWarningCount == 0, "SMC recovered warning count expected=0 actual=\(state.startupWarningCount)")
        checkBenchmark(state.anomalies.isEmpty, "SMC recovered anomalies expected=[] actual=\(state.anomalies)")
        await selectBenchmarkTab(.overview, settlingFor: 400)
        await alignOverviewForCapture()
        await capturePopoverSnapshot(filename: "fs_03_smc_recovered_zh.png", fallbackBackground: .black)

        state.isSMCHelperInstalled = true
        state.hasCheckedHelperVersion = true
        state.helperVersion = SMCHelperProtocol.currentProtocolVersion
        await selectBenchmarkTab(.battery, settlingFor: 380)
        checkBenchmark(bindings?.batteryLimitEditor != nil, "SMC battery editor binding actual=\(String(describing: bindings?.batteryLimitEditor))")
        checkBenchmark(state.helperIsReady,
                       "SMC helper readiness actual=\(state.helperIsReady) installed=\(state.isSMCHelperInstalled)"
                           + " checked=\(state.hasCheckedHelperVersion) version=\(String(describing: state.helperVersion))")
        guard let editor = bindings?.batteryLimitEditor else { return }
        guard state.helperIsReady else { return }
        editor.wrappedValue = true
        await capturePopoverSnapshot(filename: "fs_03_smc_battery_zh.png", settlingFor: 380, fallbackBackground: .black)
        editor.wrappedValue = false
        state.selectedTab = .fans
        await capturePopoverSnapshot(filename: "fs_03_smc_fans_zh.png", settlingFor: 400, fallbackBackground: .black)
        checkBenchmark(state.lastHelperCheckAt == nil, "Fixture changed lastHelperCheckAt actual=\(String(describing: state.lastHelperCheckAt))")
        checkBenchmark(!state.isManagingHelper, "Fixture changed isManagingHelper actual=\(state.isManagingHelper)")
        log("SMC_AUDIT warning=1 critical=0 recovered=true helperProbe=false")
    }

    func captureSettingsAndOnboardingAudit(dark: NSAppearance?, light: NSAppearance?) async {
        let sections: [(AppState.SettingsSection, String)] = [
            (.general, "general"), (.monitoring, "monitoring"), (.menuBar, "menubar"),
            (.appearance, "appearance"), (.notch, "notch"), (.clipboard, "clipboard")
        ]
        appState.showSettings = true
        for (section, name) in sections {
            appState.selectedSettingsSection = section
            let savedPreferences = appState.prefs
            defer {
                if section == .general || section == .notch { appState.prefs = savedPreferences }
            }
            if section == .notch {
                var previewPreferences = appState.prefs
                previewPreferences.notchIslandEnabled = true
                previewPreferences.notchHoverToExpand = true
                previewPreferences.notchDropShelfEnabled = true
                previewPreferences.notchShowCalendar = true
                previewPreferences.notchShowSystemPulse = true
                appState.prefs = previewPreferences
            }
            try? await Task.sleep(for: .milliseconds(260))
            guard let window = featureHooks?.settingsWindowProvider(), let root = window.contentView else {
                recordAssertionFailure("Missing settings window section=\(name)")
                continue
            }
            if section == .general {
                var profilePreferences = appState.prefs
                SystemProfilePlanner.apply(.balanced, to: &profilePreferences)
                appState.prefs = profilePreferences
            }
            await captureWindowSnapshot(window, filename: "fs_04_settings_\(name)_top.png")
            if section == .notch {
                await captureNotchSettingsMiddle(window, in: root)
            }
            _ = scrollActiveScrollViewToBottom(in: root)
            try? await Task.sleep(for: .milliseconds(100))
            await captureWindowSnapshot(window, filename: "fs_04_settings_\(name)_bottom.png")
        }
        appState.showSettings = false
        guard let hooks = featureHooks else { return }
        var prefs = appState.prefs
        prefs.menuBarShelfMode = .bartenderBar
        prefs.notchIslandEnabled = true
        prefs.notchShowCalendar = true
        prefs.notchShowWeatherGreeting = true
        prefs.weatherLocationMode = .automatic
        prefs.clipboardHistoryEnabled = true
        prefs.clipboardAutoPaste = true
        appState.prefs = prefs
        hooks.openOnboarding(.welcome)
        for (step, file) in [(OnboardingStep.welcome, "fs_05_onboarding_welcome.png"),
                             (.permissions, "fs_05_onboarding_permissions.png"),
                             (.ready, "fs_05_onboarding_ready.png")] {
            guard hooks.selectOnboardingStep(step) else { continue }
            // Allow the last staggered reveal to settle after the page transition.
            try? await Task.sleep(for: .milliseconds(600))
            guard let window = hooks.onboardingWindowProvider() else {
                recordAssertionFailure("Missing onboarding window name=\(file)")
                continue
            }
            await captureWindowSnapshot(window, filename: file)
        }
        hooks.closeOnboarding()
    }

    private func captureNotchSettingsMiddle(_ window: NSWindow, in root: NSView) async {
        guard let scroll = findScrollView(in: root), let document = scroll.documentView,
              scrollBenchmarkScrollView(scroll, to: 0.5) else {
            recordAssertionFailure("Notch settings preview has no scrollable content")
            return
        }
        try? await Task.sleep(for: .milliseconds(100))
        let delta = abs(scroll.documentVisibleRect.midY - document.bounds.midY)
        guard checkBenchmark(appState.prefs.notchIslandEnabled && delta <= 1, "Notch settings midpoint mismatch delta=\(delta)") else { return }
        await captureWindowSnapshot(window, filename: "fs_04_settings_notch_middle.png")
    }

    func scrollActiveScrollViewToFraction(_ fraction: CGFloat, in root: NSView) -> Bool {
        guard let scroll = findScrollView(in: root) else { return false }
        return scrollBenchmarkScrollView(scroll, to: fraction)
    }

    func findScrollView(in view: NSView) -> NSScrollView? {
        benchmarkView(NSScrollView.self, in: view) { $0.documentView != nil }
    }

    func makeBitmap(width: CGFloat, height: CGFloat) -> NSBitmapImageRep? {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: max(1, Int(width)), pixelsHigh: max(1, Int(height)),
                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    }

    func drawLabel(_ text: String, at point: NSPoint, color: NSColor) {
        (text as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: color])
    }

    func makeAuditHostingView<Content: View>(_ content: Content, size: NSSize, appearance: NSAppearance?) -> NSView {
        let rootView = Group {
            if let appearance {
                let resolvedScheme: ColorScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
                content.environment(\.colorScheme, resolvedScheme)
            } else {
                content
            }
        }
        // The capture canvas owns the size, even when the hosted content changes after mounting.
        let hosting = NSHostingView(rootView: rootView.frame(width: size.width, height: size.height, alignment: .topLeading).clipped())
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance
        return hosting
    }

    func captureHostedView<Content: View>(_ content: Content, size: NSSize, appearance: NSAppearance?,
                                          background: NSColor, filename: String) {
        guard captureDirectory != nil else { return }
        autoreleasepool {
            let hosting = makeAuditHostingView(content, size: size, appearance: appearance)
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                recordAssertionFailure("Could not allocate hosted screenshot name=\(filename)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            withBenchmarkBitmapContext(bitmap) {
                background.setFill()
                NSRect(origin: .zero, size: size).fill(using: .destinationOver)
            }
            saveBitmap(bitmap, name: filename)
        }
    }
}
