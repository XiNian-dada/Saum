import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func verifyRestingNotch(_ controller: NotchIslandController) async -> Bool {
        guard let view = controller.panelContentViewForBench, let window = view.window, let screen = window.screen,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return false }
        let savedCapsLock = controller.model.isCapsLockActive
        defer { controller.model.isCapsLockActive = savedCapsLock }
        let now = Date()
        let event = CalendarEventSummary(id: "bench-symmetry", title: "Test", startDate: now.addingTimeInterval(-600),
                                         endDate: now.addingTimeInterval(3600), isAllDay: false, calendarTitle: "Test",
                                         colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98)
        let cases = [("idle", false, false, false), ("countdown", true, false, false), ("focus", false, true, false),
                     ("caps", false, false, true), ("both", true, true, false)]
        var verified = true
        for (name, schedule, focus, caps) in cases {
            controller.injectBenchSampleData(focusActive: focus, sampleEvents: schedule ? [event] : [])
            controller.model.isCapsLockActive = caps
            for hover in [false, true] {
                if hover { controller.previewHoverPeek() } else { controller.previewCollapse() }
                try? await Task.sleep(for: .milliseconds(450))
                let state = name + (hover ? "_hover" : "_collapsed")
                view.layoutSubtreeIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
                view.cacheDisplay(in: view.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / view.bounds.width
                // Halfway down the hardware menu bar the peninsula has two straight walls.
                let row = Int(left.height * scale / 2)
                let xs = (0..<rep.pixelsWide).filter { (rep.colorAt(x: $0, y: row)?.alphaComponent ?? 0) >= 0.9 }
                guard let first = xs.first, let last = xs.last else {
                    log("NOTCH_WINGS \(state) missing rendered body")
                    return false
                }
                let leftPixels = (left.maxX - window.frame.minX) * scale - CGFloat(first)
                let rightPixels = CGFloat(last + 1) - (right.minX - window.frame.minX) * scale
                let phase: NotchIslandPhase = hover ? .hoverPeek : .collapsed
                let ok = controller.model.phase == phase && controller.model.hasLeftEarContent == schedule
                    && controller.model.hasRightEarContent == (focus || caps)
                    && min(leftPixels, rightPixels) >= -1 && abs(leftPixels - rightPixels) <= 1
                verified = verified && ok
                log("NOTCH_WINGS \(state) leftPx=\(leftPixels) rightPx=\(rightPixels) verified=\(ok)")
                captureViewSnapshot(view, filename: "notch_symmetry_\(state).png")
            }
        }
        return verified
    }

    func verifyMenuBarReadouts(_ hooks: FeatureHooks) async -> (Bool, String) {
        let previousVitals = appState.vitals
        let previousPrefs = appState.prefs
        let previousSettings = appState.showSettings
        let previousSection = appState.selectedSettingsSection
        defer {
            appState.vitals = previousVitals
            appState.prefs = previousPrefs
            appState.selectedSettingsSection = previousSection
            appState.showSettings = previousSettings
        }
        var prefs = previousPrefs
        prefs.menuBarDotOnly = false
        prefs.showMenuBarCPU = true
        prefs.showMenuBarMemory = true
        prefs.showMenuBarGPU = false
        prefs.showMenuBarBattery = true
        prefs.showMenuBarPowerWatts = false
        prefs.showMenuBarTemp = false
        prefs.showMenuBarFanRPM = false
        appState.prefs = prefs
        appState.showSettings = true
        appState.selectedSettingsSection = .menuBar
        try? await Task.sleep(for: .milliseconds(400))
        guard let button = hooks.statusBarButton(),
              let window = hooks.settingsWindowProvider() else {
            return (false, "missing menu bar button or settings window")
        }

        var widths: [CGFloat] = []
        var positions: [CGFloat] = []
        for n in [9, 10, 99, 100, 9] {
            let sample = SystemVitals(
                timestamp: .now, cpuTotalPercent: Double(n), cpuUserPercent: Double(n), cpuSystemPercent: 0,
                load1: 0, load5: 0, load15: 0, logicalCores: 8,
                memoryTotalBytes: 100, memoryUsedBytes: UInt64(n), memoryAppBytes: 0,
                memoryWiredBytes: 0, memoryCompressedBytes: 0, memoryCachedBytes: 0, swapUsedBytes: 0,
                swapTotalBytes: 0, memoryPressure: n == 100 ? .critical : .normal,
                diskTotalBytes: 100, diskFreeBytes: 50, diskImportantFreeBytes: 50, diskMountPath: "/",
                netRxBytesPerSec: 0, netTxBytesPerSec: 0, uptimeSeconds: 600
            )
            let cpu = "\(appState.t("settings.menubar.cpu")) \(n)%"
            let memory = "\(appState.t("settings.menubar.memory")) \(n)%"
            // A live sampler may publish between frames. Measure frames displaying the requested sample.
            var frames = 0
            for _ in 0..<24 {
                if appState.vitals != sample { appState.vitals = sample }
                try? await Task.sleep(for: .milliseconds(15))
                guard let help = button.accessibilityHelp(), help.contains(cpu), help.contains(memory) else { continue }
                guard appState.showSettings, window.isVisible,
                      let width = button.image?.size.width, width > 0 else { return (false, "settings closed or missing readout") }
                widths.append(width)
                positions.append(window.frame.minX)
                frames += 1
                if frames == 8 { break }
            }
            guard frames == 8 else { return (false, "readouts did not update to \(n)%") }
            if n == 100, captureDirectory != nil {
                captureViewSnapshot(button, filename: "02c_menubar_readouts.png")
                await captureWindowSnapshot(window, filename: "02d_menubar_settings.png")
            }
        }
        let widthDelta = widths.max()! - widths.min()!
        let xDelta = positions.max()! - positions.min()!
        let passed = widthDelta == 0 && xDelta <= 1 / window.backingScaleFactor
        return (passed, "samples=9,10,99,100,9 frames=\(widths.count) imageWidth=\(widths[0]) widthDelta=\(widthDelta) settingsXDelta=\(xDelta) verified=\(passed)")
    }

    func waitForShelfScan(_ hooks: FeatureHooks) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !hooks.shelfScanFinished(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return hooks.shelfScanFinished()
    }

    func waitForShelfRelease(_ hooks: FeatureHooks) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while hooks.overflowPanelViewProvider() != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(12))
        }
        return hooks.overflowPanelViewProvider() == nil
    }

    func sampleShelfDismissal(_ view: NSView, timeout: Duration = .milliseconds(350)) async -> (Float, CGFloat)? {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline, view.window != nil {
            if let live = view.layer?.presentation(), live.opacity > 0.2, live.opacity < 0.9,
               reduced || live.transform.m11 < 0.998 {
                return (live.opacity, live.transform.m11)
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return nil
    }

    func verifyShelfMotion(_ hooks: FeatureHooks) async -> (Bool, String) {
        let saved = appState.prefs
        defer { appState.prefs = saved }
        appState.prefs.menuBarShelfMode = .bartenderBar
        // The previous scenario may have initiated a close during cleanup.
        if hooks.overflowPanelViewProvider() != nil, !(await waitForShelfRelease(hooks)) {
            hooks.toggleOverflowBar()
            guard await waitForShelfRelease(hooks) else { return (false, "previous shelf still visible") }
        }
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(500))
        guard await waitForShelfScan(hooks), let view = hooks.overflowPanelViewProvider(), let window = view.window else { return (false, "missing shelf or unfinished scan") }

        var filter: SCContentFilter?
        if captureDirectory != nil, CGPreflightScreenCaptureAccess(),
           let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
           let target = content.windows.first(where: { $0.windowID == UInt32(window.windowNumber) }) {
            filter = SCContentFilter(desktopIndependentWindow: target)
        }
        func captureFrame(_ name: String) async {
            guard let filter, let dir = captureDirectory else { return }
            let config = SCStreamConfiguration()
            config.width = Int((window.frame.width * window.backingScaleFactor).rounded())
            config.height = Int((window.frame.height * window.backingScaleFactor).rounded())
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? png.write(to: dir.appendingPathComponent(name + ".png"))
        }
        hooks.toggleOverflowBar()
        guard let (alpha, scale) = await sampleShelfDismissal(view) else { return (false, "toggle skipped visible exit") }
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(350))
        guard hooks.overflowPanelViewProvider() === view, view.window === window, !window.ignoresMouseEvents,
              (view.layer?.presentation()?.opacity ?? 0) >= 0.99 else { return (false, "reopening lost the live shelf") }

        guard await waitForShelfScan(hooks) else { return (false, "reopened shelf did not finish scanning") }
        await captureFrame("shelf_open")
        window.cancelOperation(nil)
        guard await sampleShelfDismissal(view) != nil else { return (false, "Escape skipped visible exit") }
        await captureFrame("shelf_closing")
        guard await waitForShelfRelease(hooks) else { return (false, "Escape did not release") }
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(400))
        guard await waitForShelfScan(hooks), let next = hooks.overflowPanelViewProvider(), let nextWindow = next.window else {
            return (false, "missing reopened shelf")
        }
        guard nextWindow.contentView != nil else { return (false, "missing shelf content") }
        let app = AXUIElementCreateApplication(getpid())
        func findButton(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value)
            if value as? String == "SaumOverflowClose" { return element }
            guard depth < 18, AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
                  let children = value as? [AXUIElement] else { return nil }
            for child in children { if let button = findButton(child, depth: depth + 1) { return button } }
            return nil
        }
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        let button = (windows as? [AXUIElement] ?? []).compactMap { window -> AXUIElement? in
            var identifier: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXIdentifierAttribute as CFString, &identifier)
            return identifier as? String == "SaumOverflowBar" ? findButton(window, depth: 0) : nil
        }.first
        guard let button, AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            return (false, "edge button missing or refused accessibility press")
        }
        guard await sampleShelfDismissal(next) != nil, await waitForShelfRelease(hooks) else { return (false, "edge button skipped visible exit") }
        return (true, "toggleAlpha=\(alpha) toggleScale=\(scale) reversalSameWindow=true escape=true edgeButton=true")
    }

    func verifyShelfIdle(_ hooks: FeatureHooks) async -> (Bool, String) {
        let saved = appState.prefs
        if hooks.overflowPanelViewProvider() != nil { hooks.toggleOverflowBar() }
        defer {
            hooks.setShelfBenchPointer(nil)
            if hooks.overflowPanelViewProvider() != nil { hooks.toggleOverflowBar() }
            appState.prefs = saved
        }
        appState.prefs.menuBarShelfMode = .bartenderBar
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(500))
        guard await waitForShelfScan(hooks), let window = hooks.overflowPanelViewProvider()?.window else {
            return (false, "missing shelf or unfinished scan")
        }
        let anchoredFrame = window.frame
        let inside = NSPoint(x: anchoredFrame.midX, y: anchoredFrame.midY)
        let outside = NSPoint(x: anchoredFrame.midX, y: anchoredFrame.minY - 10)
        hooks.setShelfBenchPointer(outside)
        appState.prefs.menuBarOverflowIdleSeconds = 0.65
        try? await Task.sleep(for: .milliseconds(100))
        hooks.setShelfBenchPointer(inside)
        try? await Task.sleep(for: .milliseconds(900))
        // Measure the stationary panel separately from scanning, dismissal and reopening.
        // The enclosing measurement still covers the whole cycle, including both scans.
        await measure("9d_shelf_idle_pointer") {
            for _ in 0..<6 {
                guard hooks.overflowPanelViewProvider()?.window === window, window.frame == anchoredFrame else {
                    recordAssertionFailure("shelf moved or closed with pointer inside")
                    return "stationary=false"
                }
                try? await Task.sleep(for: .seconds(1))
            }
            return "stationary=true"
        }
        guard hooks.overflowPanelViewProvider()?.window === window, window.frame == anchoredFrame else { return (false, "closed or moved under stationary pointer") }
        hooks.setShelfBenchPointer(outside)
        try? await Task.sleep(for: .milliseconds(150))
        guard hooks.overflowPanelViewProvider()?.window === window, window.frame == anchoredFrame else { return (false, "closed or moved before grace period") }
        guard let idleView = hooks.overflowPanelViewProvider(), await sampleShelfDismissal(idleView, timeout: .seconds(1)) != nil,
              await waitForShelfRelease(hooks) else { return (false, "idle exit skipped animation or release") }
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(900))
        let reopened = hooks.overflowPanelViewProvider() != nil
        return (reopened, "hoverHeld=true exitDelay=true manualReopen=\(reopened)")
    }

    func verifyMenuBarAppearance(_ hooks: FeatureHooks) async -> (Bool, String) {
        let savedPrefs = appState.prefs
        let savedSection = appState.selectedSettingsSection
        let savedSettings = appState.showSettings
        let savedLang = appState.language
        defer {
            appState.prefs = savedPrefs
            appState.selectedSettingsSection = savedSection
            appState.showSettings = savedSettings
            appState.language = savedLang
        }
        var prefs = savedPrefs
        prefs.showMenuBarCPU = true
        prefs.showMenuBarMemory = true
        prefs.showMenuBarGPU = true
        prefs.showMenuBarBattery = false
        prefs.showMenuBarPowerWatts = false
        prefs.showMenuBarTemp = false
        prefs.showMenuBarFanRPM = false
        prefs.menuBarDotOnly = false
        prefs.menuBarIcons = .init()
        appState.prefs = prefs
        appState.language = .zhHans
        appState.showSettings = true
        appState.selectedSettingsSection = .appearance
        try? await Task.sleep(for: .milliseconds(450))
        guard let button = hooks.statusBarButton(),
              let window = hooks.settingsWindowProvider(),
              let root = window.contentView else {
            return (false, "missing appearance window")
        }
        func findPickers(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl, control.accessibilityIdentifier().hasPrefix("appearance.") { return [control] }
            return view.subviews.flatMap { findPickers(in: $0) }
        }
        // Enable the optional GPU reading through its normal sampling path before measuring geometry.
        let gpuDeadline = ContinuousClock.now.advanced(by: .seconds(6))
        while appState.vitals?.gpuUtilizationPercent == nil, ContinuousClock.now < gpuDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        let gpuSample = appState.vitals?.gpuUtilizationPercent
        let controls = findPickers(in: root)
        var selected = 0
        // Changing the visible readings on entry can reposition a window.
        // Measure style changes after the new status item's anchor has settled.
        var previousFrame = window.frame
        var previousWidth = button.image?.size.width
        var stableFrames = 0
        for _ in 0..<35 {
            try? await Task.sleep(for: .milliseconds(50))
            let width = button.image?.size.width
            if window.frame == previousFrame, width == previousWidth { stableFrames += 1 } else { stableFrames = 0 }
            previousFrame = window.frame
            previousWidth = width
            if stableFrames >= 8 { break }
        }
        guard stableFrames >= 8 else { return (false, "initial status item anchor did not settle") }
        let originalX = window.frame.minX
        for metric in MenuBarMetric.allCases {
            guard let control = controls.first(where: { $0.accessibilityIdentifier() == "appearance." + metric.rawValue }) else {
                return (false, "missing title or icon in picker for \(metric)")
            }
            let sample = MenuBarReading.example(for: metric)
            for scale: CGFloat in [1, 2] {
                let images = metric.icons.compactMap {
                    MenuBarRenderer.specimen(sample.item(icon: $0), scale: scale).tiffRepresentation
                }
                guard Set(images).count == metric.icons.count else { return (false, "indistinct \(metric) at \(scale)x") }
            }
            for index in metric.icons.indices {
                let prior = button.image
                if let menu = control as? NSPopUpButton, let item = menu.item(at: index), item.image != nil, !item.title.isEmpty {
                    menu.selectItem(at: index)
                } else if let segments = control as? NSSegmentedControl, segments.image(forSegment: index) != nil, segments.label(forSegment: index) != nil {
                    segments.selectedSegment = index
                } else {
                    return (false, "missing artwork or label: \(metric) at \(index)")
                }
                _ = control.sendAction(control.action, to: control.target)
                try? await Task.sleep(for: .milliseconds(50))
                guard appState.prefs.menuBarIcons[metric] == metric.icons[index], window.isVisible,
                      abs(window.frame.minX - originalX) <= 1 / window.backingScaleFactor else {
                    return (false, "metric=\(metric) index=\(index) stored=\(appState.prefs.menuBarIcons[metric]) visible=\(window.isVisible) xDelta=\(window.frame.minX - originalX)")
                }
                if index > 0, metric == .cpu || metric == .memory || (metric == .gpu && gpuSample != nil), button.image === prior {
                    return (false, "status item did not update for \(metric)")
                }
                selected += 1
            }
        }
        if captureDirectory != nil {
            let priorWindowAppearance = window.appearance
            defer {
                window.appearance = priorWindowAppearance
            }
            appState.prefs.menuBarIcons[.cpu] = .cpuLabel
            appState.prefs.menuBarIcons[.memory] = .ramLabel
            appState.prefs.menuBarIcons[.gpu] = .gpuLabel
            window.appearance = NSAppearance(named: .aqua)
            try? await Task.sleep(for: .milliseconds(200))
            await captureWindowSnapshot(window, filename: "appearance_zh.png")
            appState.prefs.menuBarIcons[.cpu] = .cpuBadge
            appState.prefs.menuBarIcons[.memory] = .ramBadge
            appState.language = .en
            window.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(250))
            await captureWindowSnapshot(window, filename: "appearance_en.png")
        }
        return (true, "pickers=\(MenuBarMetric.allCases.count) gpu=\(gpuSample.map { String(format: "%.0f%%", $0) } ?? "unavailable") selections=\(selected) distinctAt1xAnd2x=true fixedWindow=true")
    }

}
