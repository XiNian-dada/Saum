import AppKit
import SaumCore
import SwiftUI

/// Records tab transitions, notch interruptions, settings search, and onboarding.
/// Diagnose a failed handoff by matching the named step in the motion recording.
@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionTabs() async {
        appState.prefs.showOverviewTopGroups = false
        appState.anomalies = []
        appState.selectedTab = .overview
        let window = currentPopoverWindow
        window?.appearance = NSApp.appearance
        await motionPause(400)
        let tabs: [(Int, AppState.Tab)] = [
            (500, .battery), (580, .overview), (550, .fans), (550, .processes), (700, .startup), (580, .ports),
            (610, .overview), (510, .battery), (140, .overview), (110, .fans), (110, .battery), (115, .overview),
            (580, .battery), (500, .overview)
        ]
        await recordMotion("tabs", window, tabs.map { delay, tab in
            (delay, tab.rawValue, { @MainActor in self.appState.selectedTab = tab })
        })
        let state = appState
        await recordMotion("navigation", window, [
            (450, "processes", { state.selectedTab = .processes }),
            (600, "flat", { state.processViewMode = .flat }),
            (500, "filter", { state.processSearchQuery = "Saum" }),
            (450, "clear", { state.processSearchQuery = "" }),
            (420, "tree", { state.processViewMode = .tree }),
            (500, "ports", { state.selectedTab = .ports }),
            (500, "logs", { state.selectedPortsSection = .logs }),
            (550, "caches", { state.selectedPortsSection = .caches }),
            (530, "ports", { state.selectedPortsSection = .ports }),
            (500, "overview", { state.selectedTab = .overview })
        ])
        await motionPopoverLayers(window)
    }

    private func motionPopoverLayers(_ window: NSWindow?) async {
        guard let window else {
            recordAssertionFailure("Missing popover window")
            return
        }
        let state = appState
        guard let report = state.motionBindings?.report else {
            recordAssertionFailure("Missing report binding")
            return
        }
        await recordMotion("layers", window, [
            (450, "report", { report.wrappedValue = true }),
            (820, "back", { report.wrappedValue = false }),
            (620, "memory", { state.openMemoryReclaim() }),
            (810, "dismiss", { state.closeMemoryReclaim() }),
            (560, "guard", { state.showQuitFanGuard = true }),
            (650, "cancel", { state.showQuitFanGuard = false })
        ])
    }

    func motionInterruptions(_ c: NotchIslandController, _ island: NSWindow) async {
        clearBenchmarkSampleData(c)
        c.previewCollapse()
        func volume(_ level: Double) { c.presentVolumeHUD(NotchVolumeState(level: level, isMuted: false)) }
        func light(_ level: Double) { c.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: level, isMuted: false)) }
        let art = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
        let art2 = NotchNowPlayingArtworkFactory.previewCover(variant: 1)
        func music(_ variant: Int = 0) {
            let track = NotchIslandController.makePreviewNowPlayingTrack(variant: variant)
            let artwork = variant == 0 ? art : art2
            c.injectBenchNowPlaying(track: track, artwork: artwork.image, accent: artwork.accent, lyrics: NotchNowPlayingCardView.previewSyncedLyrics(for: track, language: .zhHans))
        }
        func usb(_ id: UInt64, _ ready: Bool) {
            if ready {
                c.receiveUSBEvent(.init(id: id, name: "WorkSSD", kind: .volumeReady, usage: .init(total: 128_000_000_000, available: 82_000_000_000)))
            } else {
                c.receiveUSBEvent(.init(id: id, name: "SanDisk Extreme Pro", kind: .storageConnected))
            }
        }
        await recordMotion("island", island, [
            (500, "volume-8", { volume(0.08) }),
            (330, "volume-99", { volume(0.99) }),
            (230, "volume-100", { volume(1) }),
            (270, "brightness-15", { light(0.15) }),
            (130, "volume-80", { volume(0.8) }),
            (130, "brightness-40", { light(0.4) }),
            (470, "brightness-0", { light(0) }),
            (610, "hide", { c.previewCollapse() }),
            (100, "reverse", { volume(0.45) }),
            (510, "keyboard", { c.presentVolumeHUD(.init(kind: .keyboardBacklight, level: 0.6, isMuted: false)) }),
            (540, "hide", { c.previewCollapse() }),
            (510, "track", { music() }),
            (700, "peek", { c.previewHoverPeek() }),
            (330, "expand", { c.openNowPlayingForBench() }),
            (710, "toggle", { c.toggleNowPlayingLyrics() }),
            (540, "toggle", { c.toggleNowPlayingLyrics() }),
            (610, "switch", { music(1) }),
            (720, "collapse", { c.previewCollapse() }),
            (115, "reverse", { c.openNowPlayingForBench() }),
            (670, "collapse", { c.previewCollapse() }),
            (600, "remove", { c.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil) }),
            (620, "usb", { usb(451, false) }),
            (95, "fast", { usb(451, true) }),
            (1110, "eject", { c.receiveUSBEvent(.init(id: 451, name: "WorkSSD", kind: .ejected)) }),
            (570, "hide", { c.previewCollapse() }),
            (480, "usb", { usb(452, false) }),
            (810, "slow", { usb(452, true) }),
            (950, "hide", { c.previewCollapse() }),
            (540, "expand", { c.previewExpand() }),
            (640, "close", { c.previewCollapse() }),
            (150, "expand", { c.previewExpand() }),
            (780, "close", { c.previewCollapse() })
        ])

        let start = Date()
        func download(_ completed: Bool) {
            let folder = FileManager.default.temporaryDirectory
            let name = "Saum-1.1.0-macos-arm64.dmg"
            let item = DownloadProgressItem(
                id: name, displayName: name, destinationURL: folder.appendingPathComponent(name), folderURL: folder,
                bytesReceived: completed ? 24_000_000 : 19_000_000, totalBytes: 24_000_000,
                bytesPerSecond: completed ? nil : 12_000_000, phase: completed ? .completed : .downloading,
                startedAt: start, updatedAt: .now, completedAt: completed ? .now : nil, sourceKind: .safari, isPreview: true
            )
            c.showDownload(item)
        }
        await recordMotion("handoff", island, [
            (480, "download", { download(false) }),
            (780, "complete", { download(true) }),
            (870, "dismiss", { c.previewCollapse() }),
            (560, "airpods", { c.performSampleEffect(.airPodsCaseOpen) }),
            (5050, "dismiss", { c.previewCollapse() })
        ])
        await recordMotion("workspace", island, [
            (420, "open", { c.previewExpand() }),
            (480, "stretch", { c.handleRubberBandChange(12, isDiscreteWheel: false) }),
            (240, "release", { c.resetRubberBandStretch(animated: true) }),
            (400, "tomorrow", { c.previewSelectDayOffset(1) }),
            (420, "today", { c.previewSelectDayOffset(0) }),
            (480, "presets", { c.toggleTimerPresetBar() }),
            (540, "start", { c.startTimer(duration: 90) }),
            (460, "pause", { c.toggleTimerPause() }),
            (450, "extend", { c.extendTimer(by: 60) }),
            (440, "resume", { c.toggleTimerPause() }),
            (510, "stop", { c.cancelTimer() }),
            (550, "mirror", { c.openMirror() }),
            (620, "return", { c.previewExpand() }),
            (550, "shelf", { c.performSampleEffect(.dropShelf) }),
            (540, "duplicate", { c.showDropShelfDuplicateHint() }),
            (570, "remove", { c.beginDropShelfClearUndo() }),
            (640, "restore", { c.undoClearDropShelf() }),
            (620, "close", { c.previewCollapse() }),
            (490, "stack", { c.previewStackedNotifications() }),
            (1500, "clear", { c.dismissAllNotifications(userInitiated: true) })
        ])
    }

    func motionSettings(_ hooks: FeatureHooks) async {
        appState.selectedSettingsSection = .general
        appState.showSettings = true
        await motionPause(560)
        guard let settings = hooks.settingsWindowProvider(), let root = settings.contentView,
              let field = benchmarkView(NSSearchField.self, in: root) else {
            recordAssertionFailure("Missing settings")
            return
        }
        func query(_ s: String) {
            field.stringValue = s
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func key(_ command: Selector) {
            let editor = field.currentEditor() as? NSTextView ?? NSTextView()
            self.checkBenchmark(field.delegate?.control?(field, textView: editor, doCommandBy: command) == true, "Settings search did not handle \(command)")
        }
        let enter = #selector(NSResponder.insertNewline(_:))
        let down = #selector(NSResponder.moveDown(_:))
        let esc = #selector(NSResponder.cancelOperation(_:))
        let state = appState
        await recordMotion("search", settings, [
            (560, "one", { query("音") }),
            (375, "two", { query("音量") }),
            (460, "first-go", { key(enter) }),
            (1850, "clipboard", { state.selectedSettingsSection = .clipboard }),
            (660, "return", { state.selectedSettingsSection = .notch }),
            (620, "monitoring", { state.selectedSettingsSection = .monitoring }),
            (620, "menuBar", { state.selectedSettingsSection = .menuBar }),
            (620, "appearance", { state.selectedSettingsSection = .appearance }),
            (610, "general", { state.selectedSettingsSection = .general }),
            (600, "query", { query("音量") }),
            (350, "second-go", { key(enter) }),
            (900, "usb", { query("USB") }),
            (370, "third-go", { key(enter) }),
            (640, "off", { state.prefs.notchIslandEnabled = false }),
            (460, "brightness", { query("亮度") }),
            (410, "fourth-go", { key(enter) }),
            (960, "on", { state.prefs.notchIslandEnabled = true }),
            (1030, "results", { query("灵动半岛") }),
            (360, "down", { key(down) }),
            (350, "down", { key(down) }),
            (350, "up", { key(#selector(NSResponder.moveUp(_:))) }),
            (340, "cancel", { key(esc) }),
            (390, "empty", { query("zzzzf") }),
            (390, "cancel", { key(esc) })
        ])
        await motionSettingsPreview(settings)
        appState.showSettings = false

        appState.language = .zhHans
        hooks.openOnboarding(.welcome)
        await motionPause(400)
        func select(_ step: OnboardingStep) {
            self.checkBenchmark(hooks.selectOnboardingStep(step), "Missing onboarding step \(step)")
        }
        await recordMotion("welcome", hooks.onboardingWindowProvider(), [
            (500, "ready", { select(.ready) }),
            (810, "welcome", { select(.welcome) }),
            (980, "ready", { select(.ready) }),
            (135, "reverse", { select(.welcome) })
        ])
        hooks.closeOnboarding()
    }

    func motionOnboardingPermissions() async {
        // The daily onboarding window skips granted permissions. Exercise the optional page with a local model.
        let state = appState
        let restorePrefs = benchmarkRestoration(state, \.prefs)
        let restoreAccess = benchmarkRestoration(state, \.hasAccessibilityPermission)
        defer {
            restoreAccess()
            restorePrefs()
        }
        var prefs = state.prefs
        prefs.menuBarShelfMode = .bartenderBar
        prefs.notchIslandEnabled = true
        prefs.notchShowCalendar = true
        prefs.notchShowWeatherGreeting = true
        prefs.weatherLocationMode = .automatic
        state.prefs = prefs
        state.hasAccessibilityPermission = false
        let model = OnboardingModel()
        model.permissions = OnboardingPermission.relevant(to: prefs, hasHardwareNotch: true)
        let size = NSSize(width: 720, height: 648)
        let panel = motionPanel(Color.clear, width: size.width, height: size.height)
        panel.backgroundColor = .windowBackgroundColor
        defer { panel.close() }
        await motionPause(260)
        await recordMotion("permissions", panel, [
            (380, "entrance", {
                let page = OnboardingView(state: state, model: model, onSkip: {}, onComplete: {})
                self.checkBenchmark(model.permissions.contains(.accessibility) && !page.accessibilityReason.isEmpty,
                                    "Onboarding must explain why accessibility is requested")
                panel.contentView = self.makeAuditHostingView(page, size: size, appearance: panel.appearance)
            }),
            (950, "permissions", {
                self.checkBenchmark(panel.contentView?.bounds.size == size, "Onboarding capture canvas changed after mounting")
                model.select(.permissions)
            }),
            (750, "granted", { state.hasAccessibilityPermission = true }),
            (550, "ready", { model.select(.ready) }),
            (700, "back", {
                model.slideDirection = -1
                model.select(.permissions)
            }),
            (620, "welcome", { model.select(.welcome) })
        ])
    }
}
