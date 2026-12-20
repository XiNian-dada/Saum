import AppKit
import Foundation
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func captureFullSurfaceNotchAndToolsAudit() async {
        await captureNotchAudit()
        await captureToolsAudit()
    }

    func captureNotchAudit() async {
        guard let hooks = featureHooks,
              let controller = hooks.notchController() ?? hooks.settingsPreviewController() else {
            log("FULL_SURFACE_NOTCH_SKIPPED reason=no_controller")
            return
        }
        let savedPrefs = appState.prefs
        let savedLang = appState.language
        var prefs = savedPrefs
        prefs.notchIslandEnabled = true
        prefs.notchShowCollapsedLyrics = true
        prefs.notchShowCountdownHints = true
        prefs.notchShowLyrics = true
        appState.prefs = prefs
        hooks.syncNotchState()
        controller.isSurfaceActive = true
        controller.ensurePanel()

        // 1. Resting collapsed sub-states (plain, schedule+focus ears, chin lyrics, privacy dot)
        controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil, lyrics: nil)
        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.model.privacySensorSnapshot = PrivacySensorSnapshot()
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(360))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "collapsed")
        }

        let now = Date()
        let activeEvent = CalendarEventSummary(
            id: "fs-evt-57m",
            title: "Design Engineering Review",
            startDate: now.addingTimeInterval(-33 * 60),
            endDate: now.addingTimeInterval(57 * 60),
            isAllDay: false,
            calendarTitle: "Work",
            colorRed: 0.24,
            colorGreen: 0.80,
            colorBlue: 0.48,
            location: "Studio A > Room 305",
            meetingURL: "https://meet.google.com/abc-defg-hij"
        )
        controller.injectBenchSampleData(focusActive: true, sampleEvents: [activeEvent])
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(360))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "collapsed_schedule_focus")
        }

        let savedClearance = controller.model.restingSideClearance
        controller.model.restingSideClearance = 0
        controller.injectBenchSampleData(focusActive: true, sampleEvents: [])
        controller.model.focusState = FocusModeState(
            isActive: true,
            modeIdentifier: "com.apple.focus.work",
            displayName: "工作",
            symbolName: "briefcase.fill",
            tint: .teal
        )
        try? await Task.sleep(for: .milliseconds(260))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "collapsed_crowded_focus")
        }
        controller.injectBenchSampleData(focusActive: true, sampleEvents: [activeEvent])
        try? await Task.sleep(for: .milliseconds(260))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "collapsed_crowded_schedule_focus")
        }
        controller.model.restingSideClearance = savedClearance

        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.model.privacySensorSnapshot = PrivacySensorSnapshot(cameraActive: true, microphoneActive: true)
        try? await Task.sleep(for: .milliseconds(260))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "collapsed_privacy_dots")
        }
        controller.model.privacySensorSnapshot = PrivacySensorSnapshot()

        let cover = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
        let sampleTrack = NowPlayingTrack(
            source: .appleMusic,
            trackID: "fs-audit:track",
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            duration: 243,
            elapsedAtSnapshot: 78,
            snapshotDate: Date(),
            isPlaying: true
        )
        let syncedLyrics = NotchNowPlayingCardView.previewSyncedLyrics(for: sampleTrack, language: .en)
        controller.model.showCollapsedLyrics = true
        controller.injectBenchNowPlaying(track: sampleTrack, artwork: cover.image, accent: cover.accent, lyrics: syncedLyrics)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(420))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "chin_lyrics")
        }
        controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil, lyrics: nil)

        // 2. Transient & interactive Notch cards via production preview controller
        let samples: [(NotchPreviewEffect, String, Int)] = [
            (.hover, "hover", 420), (.focusWork, "focus_work", 450), (.focusDND, "focus_dnd", 450),
            (.capsOn, "caps_on", 420), (.volumeUp, "volume_up", 450), (.volumeMute, "volume_mute", 450),
            (.brightnessDisplay, "brightness", 450), (.schedule, "schedule", 450), (.countdown, "countdown", 450),
            (.notification, "notif_single", 450), (.notificationPair, "notif_pair", 450),
            (.notificationBurst, "notif_stack", 450), (.alert, "alert", 450),
            (.powerConnected, "power_connected", 450), (.batteryLimitReached, "battery_limit", 450),
            (.batteryLow, "battery_low", 450), (.keepAwakeLowBattery, "keep_awake_low_battery", 450),
            (.usbIPhone, "usb_iphone", 450), (.usbIPad, "usb_ipad", 450),
            (.usbUnsafeRemoval, "usb_unsafe", 450), (.usbEject, "usb_eject", 450),
            (.displayConnect, "display_connect", 450), (.headphonesConnect, "headphones", 450),
            (.airPodsConnect, "airpods", 520), (.airPodsMaxConnect, "airpods_max", 450),
            (.airPodsListeningMode, "airpods_listening", 450), (.airPodsCaseOpen, "airpods_case", 520),
            (.airPodsMaxShowcase, "airpods_max_showcase", 520), (.beatsPillShowcase, "beats_pill", 520),
            (.bluetoothKeyboard, "bluetooth_keyboard", 450), (.bluetoothMouse, "bluetooth_mouse", 450),
            (.privacyCamera, "privacy_camera", 450), (.privacyMic, "privacy_mic", 450),
            (.privacyScreenRecording, "privacy_screen_recording", 450), (.networkHotspot, "network_hotspot", 450),
            (.networkOffline, "network_offline", 450), (.weatherSunny, "weather_sunny", 450),
            (.weatherRainCold, "weather_rain", 450), (.timerComplete, "timer_complete", 450),
            (.processExited, "process_exited", 450), (.dropShelf, "drop_shelf", 450),
            (.downloadProgress, "download_progress", 450), (.downloadComplete, "download_complete", 450)
        ]
        for (effect, name, wait) in samples {
            controller.playSettingsPreview(effect)
            try? await Task.sleep(for: .milliseconds(wait))
            let target = hooks.settingsPreviewController() ?? controller
            if let view = target.panelContentViewForBench {
                captureNotchComposite(view, controller: target, name: name)
            }
        }

        // USB drive two-stage capture: connecting (model) -> mounted (volume + green check)
        controller.playSettingsPreview(.usbDrive)
        try? await Task.sleep(for: .milliseconds(210))
        if let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench {
            captureNotchComposite(view, controller: target, name: "usb_drive_connecting")
        }
        try? await Task.sleep(for: .milliseconds(760))
        if let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench {
            captureNotchComposite(view, controller: target, name: "usb_drive_mounted")
        }

        // Now Playing card: controls view vs synced lyrics view
        appState.prefs.notchShowLyrics = false
        controller.playSettingsPreview(.nowPlaying)
        try? await Task.sleep(for: .milliseconds(450))
        if let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench {
            captureNotchComposite(view, controller: target, name: "nowplaying_controls")
        }
        appState.prefs.notchShowLyrics = true
        controller.playSettingsPreview(.nowPlaying)
        if let target = hooks.settingsPreviewController() {
            target.model.showLyrics = true
            target.injectBenchNowPlaying(track: sampleTrack, artwork: cover.image, accent: cover.accent, lyrics: syncedLyrics)
            target.openNowPlayingForBench()
        }
        try? await Task.sleep(for: .milliseconds(450))
        if let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench {
            captureNotchComposite(view, controller: target, name: "nowplaying_lyrics")
        }

        // Expanded EN, Expanded ZH, and Mirror
        appState.language = .en
        controller.playSettingsPreview(.expand)
        hooks.settingsPreviewController()?.injectBenchSampleData(focusActive: true, sampleEvents: [activeEvent])
        try? await Task.sleep(for: .milliseconds(450))
        if let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench {
            captureNotchComposite(view, controller: target, name: "expanded_en")
        }
        hooks.endSettingsPreview()

        appState.language = .zhHans
        controller.injectBenchSampleData(focusActive: true, sampleEvents: [activeEvent])
        controller.previewExpand()
        try? await Task.sleep(for: .milliseconds(450))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "expanded_zh")
        }
        controller.model.phase = .mirror
        try? await Task.sleep(for: .milliseconds(450))
        if let view = controller.panelContentViewForBench {
            captureNotchComposite(view, controller: controller, name: "mirror")
        }

        controller.previewCollapse()
        appState.language = savedLang
        appState.prefs = savedPrefs
        hooks.syncNotchState()
    }

    func captureNotchComposite(_ view: NSView, controller: NotchIslandController, name: String) {
        guard let directory = captureDirectory else { return }
        view.window?.layoutIfNeeded()
        view.window?.displayIfNeeded()
        view.layoutSubtreeIfNeeded()
        guard let raw = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let output = makeBitmap(width: CGFloat(raw.pixelsWide), height: CGFloat(raw.pixelsHigh)) else { return }
        view.cacheDisplay(in: view.bounds, to: raw)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.22, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: output.pixelsWide, height: output.pixelsHigh).fill()
        NSImage(size: view.bounds.size).alsoAdd(raw).draw(in: NSRect(x: 0, y: 0, width: output.pixelsWide, height: output.pixelsHigh))
        NSGraphicsContext.restoreGraphicsState()

        let scale = view.window?.backingScaleFactor ?? 2
        let notchWidth = controller.model.notchWidth * scale
        let notchHeight = controller.model.notchHeight * scale
        let rawMidX = CGFloat(raw.pixelsWide) / 2 + controller.model.hardwareNotchCenterOffset * scale
        if controller.model.hasHardwareNotch {
            let topDownCutout = NSRect(x: rawMidX - notchWidth / 2, y: 0, width: notchWidth, height: notchHeight)
                .insetBy(dx: 3 * scale, dy: 3 * scale)
            let count = countNonBlackPixels(raw, rect: topDownCutout)
            if count > 0 { log("NOTCH_OCCLUSION_WARN card=\(name) nonBlackPixels=\(count)") }
        }

        let boundary = NSRect(x: rawMidX - notchWidth / 2, y: CGFloat(output.pixelsHigh) - notchHeight,
                              width: notchWidth, height: notchHeight)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        let dash = NSBezierPath(rect: boundary.insetBy(dx: 1 * scale, dy: 1 * scale))
        dash.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.systemTeal.withAlphaComponent(0.75).setStroke()
        dash.lineWidth = 1
        dash.stroke()
        NSGraphicsContext.restoreGraphicsState()

        let filename = "fs_06_notch_\(name).png"
        guard let png = output.representation(using: .png, properties: [:]) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent(filename))
        log("CAPTURE_SAVED \(directory.appendingPathComponent(filename).path)")
    }

    func countNonBlackPixels(_ bitmap: NSBitmapImageRep, rect: NSRect) -> Int {
        guard let bytes = bitmap.bitmapData else { return 0 }
        let minX = max(0, Int(rect.minX))
        let maxX = min(bitmap.pixelsWide, Int(rect.maxX))
        let minY = max(0, Int(rect.minY))
        let maxY = min(bitmap.pixelsHigh, Int(rect.maxY))
        var count = 0
        for y in minY..<maxY {
            for x in minX..<maxX {
                let offset = y * bitmap.bytesPerRow + x * 4
                if bytes[offset] > 18 || bytes[offset + 1] > 18 || bytes[offset + 2] > 18 { count += 1 }
            }
        }
        return count
    }

    func captureToolsAudit() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SaumFullSurfaceClipboard-\(UUID().uuidString)")
        let store = ClipboardHistoryStore(directoryURL: directory)
        try? await store.openIfNeeded()
        let texts = ["Sample clipboard text", String(repeating: "let value = 42\n", count: 900), "#34C759", "https://example.com/design"]
        for text in texts {
            if let item = ClipboardItem.makeText(text, sourceAppName: "Saum", sourceAppBundleID: Bundle.main.bundleIdentifier) {
                _ = try? await store.upsert(item)
            }
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard)
        var enabledPrefs = appState.prefs
        enabledPrefs.clipboardHistoryEnabled = true
        enabledPrefs.clipboardExcludedBundleIDs = []
        appState.prefs = enabledPrefs
        monitor.setPanelVisible(true)
        monitor.sync(prefs: enabledPrefs, isBenchMode: false)
        for _ in 0..<40 where !monitor.hasVerifiedStoreContents {
            try? await Task.sleep(for: .milliseconds(25))
        }
        let previousLanguage = appState.language
        for (appearance, suffix) in [(NSAppearance(named: .darkAqua), "dark"), (NSAppearance(named: .aqua), "light")] {
            appState.language = suffix == "dark" ? .zhHans : .en
            if suffix == "light" { monitor.updateRecording(.pause(.untilUnlock)) }
            let view = ClipboardPanelView(monitor: monitor, appState: appState, onSelect: { _, _ in },
                onCopyOnly: { _ in }, onSendToDropShelf: { _ in }, onEnable: {}, onSettings: {}, onClose: {})
            await captureMountedSwiftUIPanel(
                view,
                size: NSSize(width: 580, height: 440),
                appearance: appearance,
                background: NSColor(calibratedWhite: suffix == "dark" ? 0.08 : 0.94, alpha: 1),
                filename: "fs_07_clipboard_\(suffix).png"
            )
        }
        appState.language = previousLanguage
        pasteboard.clearContents()
        pasteboard.setString("Paused pasteboard", forType: .string)
        monitor.recordExternalCopy(text: "Paused external copy")
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        monitor.updateRecording(.unlock)
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(250))
        if monitor.items.count != texts.count || !monitor.recording.canRecord {
            recordAssertionFailure("Clipboard pause leaked content or failed to resume")
        }
        pasteboard.clearContents()
        pasteboard.setString("Resumed copy", forType: .string)
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for _ in 0..<40 where monitor.items.count == texts.count {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if monitor.items.count != texts.count + 1 || !monitor.items.contains(where: { $0.textContent == "Resumed copy" }) {
            recordAssertionFailure("Clipboard did not capture exactly the first new copy after resume")
        }
        await verifyClipboardPaging(monitor, store: store)
        var disabledPrefs = enabledPrefs
        disabledPrefs.clipboardHistoryEnabled = false
        appState.prefs = disabledPrefs
        let disabled = ClipboardPanelView(monitor: monitor, appState: appState, onSelect: { _, _ in },
            onCopyOnly: { _ in }, onSendToDropShelf: { _ in }, onEnable: {}, onSettings: {}, onClose: {})
        await captureMountedSwiftUIPanel(
            disabled,
            size: NSSize(width: 580, height: 440),
            appearance: NSAppearance(named: .darkAqua),
            background: .black,
            filename: "fs_07_clipboard_disabled.png"
        )
        monitor.stop()
        await store.close()
        appState.prefs = enabledPrefs

        let cleaning = CleaningModeOverlayState()
        cleaning.progress = 0.38
        cleaning.isHolding = true
        captureHostedView(CleaningModeOverlayView(state: cleaning), size: NSSize(width: 640, height: 400),
                          appearance: NSAppearance(named: .darkAqua), background: .black,
                          filename: "fs_07_cleaning_overlay.png")
        let toolbarCases: [(ScreenshotToolKind, CGFloat, String)] = [
            (.select, 1100, ""), (.pen, 1100, "_pen"), (.pen, 820, "_compact"),
            (.pen, 600, "_stacked"), (.text, 1100, "_text"), (.mosaic, 1100, "_mosaic"), (.step, 1100, "_step")
        ]
        for (language, code) in [(AppLanguage.en, "en"), (.zhHans, "zh")] {
            let toolbar = ScreenshotToolbarView(language: language, isStowEnabled: true)
            for (tool, width, suffix) in toolbarCases {
                _ = toolbar.updateState(selectedTool: tool, selectedColor: .red, selectedWidth: .medium,
                                        canUndo: false, canRedo: false, availableWidth: width)
                toolbar.frame = NSRect(origin: .zero, size: toolbar.fittingSize)
                if toolbar.frame.width > width {
                    recordAssertionFailure("Screenshot toolbar overflow \(code) \(tool) at \(width) pt")
                }
                captureViewSnapshot(toolbar, filename: "fs_07_screenshot_toolbar_\(code)\(suffix).png")
            }
        }
        let recHUD = ScreenRecordingHUDController()
        let recRect = CGRect(x: 320, y: 320, width: 420, height: 320)
        let recRegion = ScreenRecordingRegion(
            displayID: CGMainDisplayID(),
            displayLocalPointRect: recRect,
            globalAppKitRect: recRect,
            backingScale: 2
        )
        recHUD.start(region: recRegion, language: .en, captureAudio: true)
        try? await Task.sleep(for: .milliseconds(180))
        for win in NSApp.windows where win.level == .statusBar && win.isVisible {
            if win.frame.height >= 120 {
                await captureWindowSnapshot(win, filename: "fs_07_recording_countdown.png")
            } else if win.frame.height >= 28 && win.frame.height < 100 {
                await captureWindowSnapshot(win, filename: "fs_07_recording_hud.png")
            }
        }
        recHUD.cancelRecording()
        try? await Task.sleep(for: .milliseconds(80))

        let panel = ScreenshotOCRResultPanel()
        let result = ScreenshotRecognitionResult(text: "Saum UI Audit\nCPU usage 42%\nMemory pressure normal\nhttps://example.com/report", barcodes: [])
        let text = panel.present(result: result, near: NSRect(x: 300, y: 300, width: 20, height: 20), language: .en, forBenchmark: true)
        try? await Task.sleep(for: .milliseconds(180))
        if let window = text.window, window.level == .floating, window.isVisible, window.firstResponder === text, text.string == result.combinedText {
            await captureWindowSnapshot(window, filename: "fs_07_ocr_panel.png")
            text.setSelectedRange(NSRange(location: 0, length: 4))
            await captureWindowSnapshot(window, filename: "fs_07_ocr_selected.png")
        } else {
            recordAssertionFailure("OCR result panel did not focus the recognized text")
        }
        panel.close()
        try? FileManager.default.removeItem(at: directory)
    }

    private func verifyClipboardPaging(_ monitor: ClipboardMonitor, store: ClipboardHistoryStore) async {
        monitor.setPanelVisible(false)
        do {
            try await store.clearAll()
            for index in 1...24 {
                guard let item = ClipboardItem.makeText("Meeting notes · \(index)", sourceAppName: "Saum") else {
                    recordAssertionFailure("Could not create clipboard fixture")
                    return
                }
                try await store.upsert(item)
                if index == 1 { _ = try await store.togglePin(id: item.id) }
            }
            let text = String(repeating: "Project review\n", count: 600)
            monitor.recordExternalCopy(text: text)
            for _ in 0..<80 where monitor.items.count != 12 {
                try await Task.sleep(for: .milliseconds(25))
            }
            let page = monitor.items
            guard checkBenchmark(page.count == 12 && page[0].isPinned && page[1].isPayloadDeferred
                                 && !monitor.hasVerifiedStoreContents, "background clipboard page incorrect") else { return }
            monitor.setPanelVisible(true)
            await Task.yield()
            monitor.setPanelVisible(false)
            try await Task.sleep(for: .milliseconds(100))
            checkBenchmark(monitor.items == page, "closed panel retained full history")
            monitor.setPanelVisible(true)
            for _ in 0..<80 where !monitor.hasVerifiedStoreContents {
                try await Task.sleep(for: .milliseconds(25))
            }
            let restored = await monitor.loadFullText(for: page[1])
            checkBenchmark(monitor.items.count == 25 && monitor.items.starts(with: page) && restored == text,
                           "clipboard reopened with stale ordering or missing payload")
            let view = ClipboardPanelView(monitor: monitor, appState: appState, onSelect: { _, _ in },
                onCopyOnly: { _ in }, onSendToDropShelf: { _ in }, onEnable: {}, onSettings: {}, onClose: {})
            await captureMountedSwiftUIPanel(view, size: NSSize(width: 580, height: 440),
                                            appearance: NSAppearance(named: .aqua), background: .white,
                                            filename: "fs_07_clipboard_reopened.png")
            monitor.setPanelVisible(false)
            monitor.clearUnpinned()
            for _ in 0..<80 where monitor.items.count != 1 {
                try await Task.sleep(for: .milliseconds(25))
            }
            checkBenchmark(monitor.items == [page[0]], "background clear did not preserve the pinned row")
        } catch {
            recordAssertionFailure("clipboard paging fixture failed: \(error)")
        }
    }

    func captureMountedSwiftUIPanel<V: View>(
        _ rootView: V,
        size: NSSize,
        appearance: NSAppearance?,
        background: NSColor,
        filename: String
    ) async {
        let panel = NSPanel(
            contentRect: NSRect(x: 240, y: 240, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.appearance = appearance
        panel.backgroundColor = background
        panel.isOpaque = true
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(240))
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        if let contentView = panel.contentView {
            captureViewSnapshot(contentView, filename: filename)
        }
        panel.orderOut(nil)
        panel.close()
    }
}

private extension NSImage {
    func alsoAdd(_ representation: NSBitmapImageRep) -> NSImage {
        addRepresentation(representation)
        return self
    }
}
