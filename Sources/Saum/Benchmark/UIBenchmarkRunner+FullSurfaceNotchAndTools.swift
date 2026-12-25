import AppKit
import Foundation
import SceneKit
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
        prefs.notchShowUSBConnections = true
        prefs.notchShowCalendar = true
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
            await captureNotchComposite(view, controller: controller, name: "collapsed")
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
            await captureNotchComposite(view, controller: controller, name: "collapsed_schedule_focus")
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
            await captureNotchComposite(view, controller: controller, name: "collapsed_crowded_focus")
        }
        controller.injectBenchSampleData(focusActive: true, sampleEvents: [activeEvent])
        try? await Task.sleep(for: .milliseconds(260))
        if let view = controller.panelContentViewForBench {
            await captureNotchComposite(view, controller: controller, name: "collapsed_crowded_schedule_focus")
        }
        controller.model.restingSideClearance = savedClearance

        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.model.privacySensorSnapshot = PrivacySensorSnapshot(cameraActive: true, microphoneActive: true)
        try? await Task.sleep(for: .milliseconds(260))
        if let view = controller.panelContentViewForBench {
            await captureNotchComposite(view, controller: controller, name: "collapsed_privacy_dots")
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
            await captureNotchComposite(view, controller: controller, name: "chin_lyrics")
        }
        controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil, lyrics: nil)

        // 2. Transient & interactive Notch cards via production preview controller
        let samples: [(NotchPreviewEffect, String, Int)] = [
            (.hover, "hover", 420), (.focusWork, "focus_work", 450), (.focusDND, "focus_dnd", 450),
            (.capsOn, "caps_on", 420), (.volumeUp, "volume_up", 450), (.volumeMute, "volume_mute", 450),
            (.brightnessDisplay, "brightness", 450), (.schedule, "schedule", 450), (.countdown, "countdown", 450),
            (.notification, "notif_single", 450), (.notificationPair, "notif_pair", 450),
            (.notificationBurst, "notif_stack", 450), (.alert, "alert", 450),
            (.powerConnected, "power_connected", 450), (.powerDisconnected, "power_disconnected", 450),
            (.batteryLimitReached, "battery_limit", 450),
            (.batteryLow, "battery_low", 450), (.keepAwakeLowBattery, "keep_awake_low_battery", 450),
            (.usbIPhone, "usb_iphone", 450), (.usbIPad, "usb_ipad", 450),
            (.usbUnsafeRemoval, "usb_unsafe", 450), (.usbEject, "usb_eject", 450),
            (.displayConnect, "display_connect", 450), (.headphonesConnect, "headphones", 450),
            (.airPodsConnect, "airpods", 1250), (.airPodsMaxConnect, "airpods_max", 450),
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
            guard let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench,
                  target.model.phase == effect.expectedPreviewPhase else {
                recordAssertionFailure("Unexpected preview for \(name) phase=\(String(describing: hooks.settingsPreviewPhase()))")
                continue
            }
            if effect == .countdown {
                let lead = target.model.previewEvent?.startDate.timeIntervalSinceNow ?? 0
                if !target.model.isPersistentSchedulePeek || lead <= 0 || lead > NotchSchedulePlanner.defaultContinuousCountdownSeconds {
                    recordAssertionFailure("Countdown preview is not counting down")
                }
            }
            await captureNotchComposite(view, controller: target, name: name)
        }

        hooks.endSettingsPreview()
        await captureUSBStages(controller)

        // Now Playing card: controls view vs synced lyrics view
        appState.prefs.notchShowLyrics = false
        controller.playSettingsPreview(.nowPlaying)
        try? await Task.sleep(for: .milliseconds(450))
        if let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench {
            await captureNotchComposite(view, controller: target, name: "nowplaying_controls")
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
            await captureNotchComposite(view, controller: target, name: "nowplaying_lyrics")
        }

        // Expanded EN, Expanded ZH, and Mirror
        let originalBattery = appState.battery
        appState.prefs.notchShowSystemPulse = true
        for (language, name) in [(AppLanguage.en, "expanded_en"), (.zhHans, "expanded_zh")] {
            appState.battery = benchmarkBattery(percent: language == .en ? 99 : 100, plugged: true, charging: false, power: 12, isChargingInhibitedSMC: language == .en)
            appState.language = language
            controller.playSettingsPreview(.expand)
            hooks.settingsPreviewController()?.injectBenchSampleData(focusActive: true, sampleEvents: [activeEvent])
            try? await Task.sleep(for: .milliseconds(450))
            guard let target = hooks.settingsPreviewController(), let view = target.panelContentViewForBench,
                  target.model.phase == .expanded, target.model.language == language else {
                recordAssertionFailure("Expanded panel missing or in wrong language for \(name)")
                continue
            }
            await captureNotchComposite(view, controller: target, name: name)
        }
        hooks.endSettingsPreview()
        appState.battery = originalBattery
        controller.model.phase = .mirror
        try? await Task.sleep(for: .milliseconds(450))
        if let view = controller.panelContentViewForBench {
            await captureNotchComposite(view, controller: controller, name: "mirror")
        }

        controller.previewCollapse()
        appState.language = savedLang
        appState.prefs = savedPrefs
        hooks.syncNotchState()
    }

    /// Settings intentionally models a synchronous mount. Exercise a slower drive on the live controller too.
    private func captureUSBStages(_ controller: NotchIslandController) async {
        let id = UInt64.max - 2
        let connected = USBConnectionNotice(id: id, name: appState.t("notch.usb.sample_model"), kind: .storageConnected)
        let ready = USBConnectionNotice(id: id, name: appState.t("notch.usb.sample_drive"), kind: .volumeReady,
                                        usage: .init(total: 128_000_000_000, available: 82_000_000_000))
        controller.previewCollapse()
        defer { controller.previewCollapse() }
        for (notice, name) in [(connected, "usb_drive_connecting"), (ready, "usb_drive_mounted")] {
            controller.receiveUSBEvent(notice)
            let deadline = ContinuousClock.now + .seconds(2)
            while controller.model.usbNotice != notice && ContinuousClock.now < deadline && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? await Task.sleep(for: .milliseconds(380))
            guard controller.model.phase == .usbConnection, controller.model.usbNotice == notice,
                  let view = controller.panelContentViewForBench else {
                recordAssertionFailure("USB card did not reach \(name)")
                return
            }
            await captureNotchComposite(view, controller: controller, name: name)
        }
    }

    func captureNotchComposite(_ view: NSView, controller: NotchIslandController, name: String) async {
        guard captureDirectory != nil else { return }
        guard let window = view.window, window.isVisible else {
            recordAssertionFailure("Notch capture has no visible window name=\(name)")
            return
        }
        guard view.bounds.width > 1, view.bounds.height > 1 else {
            recordAssertionFailure("Notch capture view has empty bounds name=\(name)")
            return
        }
        prepareBenchmarkCapture(view)

        var sceneViews = benchmarkViews(SCNView.self, in: view, pruningHidden: true)
            .filter { $0.window === window && $0.alphaValue > 0.01 }
        let sceneDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < sceneDeadline {
            let hasRenderedScene = sceneViews.contains(where: { $0.scene != nil })
            if hasRenderedScene || (name != "airpods_case" && sceneViews.isEmpty) { break }
            try? await Task.sleep(for: .milliseconds(40))
            prepareBenchmarkCapture(view)
            sceneViews = benchmarkViews(SCNView.self, in: view, pruningHidden: true)
                .filter { $0.window === window && $0.alphaValue > 0.01 }
        }
        if name == "airpods_case", sceneViews.contains(where: { $0.scene != nil }) {
            try? await Task.sleep(for: .milliseconds(80))
        }

        let windowImage = await captureWindowServerImage(window)
        if !sceneViews.isEmpty, windowImage == nil {
            recordAssertionFailure("SceneKit notch capture requires WindowServer image name=\(name)")
        }
        let raw: NSBitmapImageRep
        if let windowImage {
            raw = NSBitmapImageRep(cgImage: windowImage)
            log("NOTCH_CAPTURE_SOURCE window_server name=\(name)")
        } else {
            guard let fallback = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                recordAssertionFailure("Notch capture bitmap unavailable name=\(name)")
                return
            }
            view.cacheDisplay(in: view.bounds, to: fallback)
            raw = fallback
            log("NOTCH_CAPTURE_SOURCE appkit_fallback name=\(name)")
        }
        guard raw.pixelsWide > 1, raw.pixelsHigh > 1,
              let output = makeBitmap(width: CGFloat(raw.pixelsWide), height: CGFloat(raw.pixelsHigh)) else {
            recordAssertionFailure("Notch capture bitmap is empty name=\(name)")
            return
        }

        if name == "airpods_case" {
            let hasExpectedState = controller.model.phase == .airPodsShowcase
                && controller.model.airPodsShowcase?.packet.model == .airPodsPro2
            if !hasExpectedState {
                recordAssertionFailure("AirPods Pro 2 capture state mismatch name=\(name)")
            }
            let modelPixels: Int
            if let sceneView = sceneViews.first(where: { $0.scene != nil }),
               let image = sceneView.snapshot().cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let snapshot = NSBitmapImageRep(cgImage: image)
                modelPixels = countNonBlackPixels(
                    snapshot,
                    rect: NSRect(x: 0, y: 0, width: snapshot.pixelsWide, height: snapshot.pixelsHigh)
                )
            } else {
                modelPixels = 0
            }
            if modelPixels == 0 {
                recordAssertionFailure("AirPods Pro 2 SceneKit snapshot has no visible model pixels")
            }
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.22, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: output.pixelsWide, height: output.pixelsHigh).fill()
        NSImage(size: view.bounds.size).alsoAdd(raw).draw(in: NSRect(x: 0, y: 0, width: output.pixelsWide, height: output.pixelsHigh))
        NSGraphicsContext.restoreGraphicsState()

        let scale = CGFloat(raw.pixelsWide) / view.bounds.width
        let notchWidth = controller.model.notchWidth * scale
        let notchHeight = controller.model.notchHeight * scale
        let rawMidX = CGFloat(raw.pixelsWide) / 2 + controller.model.hardwareNotchCenterOffset * scale
        // Cropping uses top-left image coordinates. The AppKit overlay below uses a bottom-left origin.
        let cutout = NSRect(x: rawMidX - notchWidth / 2, y: 0, width: notchWidth, height: notchHeight)
        if controller.model.hasHardwareNotch {
            verifyCardWings(raw, name: name, model: controller.model, cutout: cutout, scale: scale)
            let count = countNonBlackPixels(raw, rect: cutout.insetBy(dx: 3 * scale, dy: 3 * scale))
            let tolerance = max(8, Int((notchWidth * notchHeight * 0.001).rounded()))
            if count > tolerance {
                log("NOTCH_OCCLUSION_FAIL card=\(name) nonBlackPixels=\(count) tolerance=\(tolerance)")
                recordAssertionFailure("Notch cutout is occluded name=\(name) nonBlackPixels=\(count) tolerance=\(tolerance)")
            } else if count > 0 {
                log("NOTCH_OCCLUSION_TOLERATED card=\(name) nonBlackPixels=\(count) tolerance=\(tolerance)")
            }
        }

        let contentCheckedNames: Set<String> = [
            "usb_drive_connecting", "usb_drive_mounted", "airpods_case", "countdown", "schedule",
            "nowplaying_controls", "nowplaying_lyrics", "expanded_en", "expanded_zh", "mirror"
        ]
        if contentCheckedNames.contains(name) {
            let cardWidth = controller.model.currentWidth * scale
            let cardHeight = controller.model.currentHeight * scale
            let cardRect = NSRect(
                x: rawMidX - cardWidth / 2, y: 0, width: cardWidth, height: cardHeight
            ).intersection(NSRect(x: 0, y: 0, width: raw.pixelsWide, height: raw.pixelsHigh))
            var contentRect = cardRect.insetBy(dx: min(12 * scale, cardRect.width / 5), dy: min(5 * scale, cardRect.height / 5))
            if controller.model.hasHardwareNotch {
                contentRect = contentRect.intersection(NSRect(x: 0, y: cutout.maxY, width: CGFloat(raw.pixelsWide), height: CGFloat(raw.pixelsHigh)))
            }
            guard !contentRect.isEmpty else {
                recordAssertionFailure("No space for card content below the notch name=\(name)")
                return
            }
            let contentPixels = countPixels(raw, rect: contentRect, minimumChannel: 72)
            if contentPixels < 24 {
                recordAssertionFailure("Notch capture content is blank name=\(name) brightPixels=\(contentPixels)")
            } else {
                log("NOTCH_CONTENT_VALIDATED card=\(name) brightPixels=\(contentPixels)")
            }
        }

        let boundary = cutout.offsetBy(dx: 0, dy: CGFloat(output.pixelsHigh) - cutout.maxY)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        let dash = NSBezierPath(rect: boundary.insetBy(dx: 1 * scale, dy: 1 * scale))
        dash.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.systemTeal.withAlphaComponent(0.75).setStroke()
        dash.lineWidth = 1
        dash.stroke()
        NSGraphicsContext.restoreGraphicsState()

        let filename = "fs_06_notch_\(name).png"
        saveBitmap(output, name: filename, size: view.bounds.size)
    }

    func countNonBlackPixels(_ bitmap: NSBitmapImageRep, rect: NSRect) -> Int {
        countPixels(bitmap, rect: rect, minimumChannel: 18)
    }

    func countPixels(_ bitmap: NSBitmapImageRep, rect: NSRect, minimumChannel: UInt8) -> Int {
        // ScreenCaptureKit, SceneKit and decoded PNGs can differ in channel order and pixel stride.
        guard let image = bitmap.cgImage?.cropping(to: rect),
              let rgb = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ), let data = rgb.data else {
            recordAssertionFailure("Cannot read benchmark screenshot pixels")
            return 0
        }
        rgb.setBlendMode(.copy)
        rgb.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let offset = y * rgb.bytesPerRow + x * 4
                if bytes[offset] > minimumChannel || bytes[offset + 1] > minimumChannel || bytes[offset + 2] > minimumChannel { count += 1 }
            }
        }
        return count
    }

    func assertCaptureContainsVisiblePixels(_ filename: String) {
        guard let directory = captureDirectory else { return }
        let path = directory.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: path),
              let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide > 1, bitmap.pixelsHigh > 1 else {
            recordAssertionFailure("Screenshot missing or empty name=\(filename)")
            return
        }
        let visiblePixels = countNonBlackPixels(
            bitmap,
            rect: NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        )
        if visiblePixels == 0 {
            recordAssertionFailure("Screenshot contains no visible pixels name=\(filename)")
            return
        }
        log("CAPTURE_CONTENT_VALIDATED name=\(filename) visiblePixels=\(visiblePixels)")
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
                size: ClipboardPanelMetrics.panelSize,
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
        // Use a private pasteboard to exercise the interval between a copy and the next poll.
        for clearAll in [false, true] {
            pasteboard.clearContents()
            pasteboard.setString("Before clearing", forType: .string)
            if clearAll { monitor.clearAll() } else { monitor.clearUnpinned() }
            workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            for _ in 0..<40 where !monitor.items.isEmpty {
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? await Task.sleep(for: .milliseconds(150))
            if !monitor.items.isEmpty { recordAssertionFailure("Clipboard recaptured stale copy after clearAll=\(clearAll)") }
            pasteboard.clearContents()
            pasteboard.setString("After clearing", forType: .string)
            workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            for _ in 0..<40 where monitor.items.isEmpty {
                try? await Task.sleep(for: .milliseconds(25))
            }
            if monitor.items.count != 1 || monitor.items.first?.textContent != "After clearing" {
                recordAssertionFailure("Clipboard lost new copy after clearAll=\(clearAll)")
            }
        }
        await verifyClipboardPaging(monitor, store: store)
        var disabledPrefs = enabledPrefs
        disabledPrefs.clipboardHistoryEnabled = false
        appState.prefs = disabledPrefs
        let disabled = ClipboardPanelView(monitor: monitor, appState: appState, onSelect: { _, _ in },
            onCopyOnly: { _ in }, onSendToDropShelf: { _ in }, onEnable: {}, onSettings: {}, onClose: {})
        await captureMountedSwiftUIPanel(
            disabled,
            size: ClipboardPanelMetrics.panelSize,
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
            let toolbarPanel = NSPanel(
                contentRect: NSRect(x: 180, y: 260, width: 640, height: 44),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            toolbarPanel.isReleasedWhenClosed = false
            toolbarPanel.level = .floating
            toolbarPanel.backgroundColor = .clear
            toolbarPanel.isOpaque = false
            toolbarPanel.hasShadow = false
            toolbarPanel.ignoresMouseEvents = true
            toolbarPanel.contentView = toolbar
            defer {
                toolbarPanel.orderOut(nil)
                toolbarPanel.contentView = nil
                toolbarPanel.close()
            }
            for (tool, width, suffix) in toolbarCases {
                _ = toolbar.updateState(selectedTool: tool, selectedColor: .red, selectedWidth: .medium,
                                        canUndo: false, canRedo: false, availableWidth: width)
                toolbar.layoutSubtreeIfNeeded()
                let fitting = toolbar.fittingSize
                if fitting.width > width {
                    recordAssertionFailure("Screenshot toolbar overflow \(code) \(tool) at \(width) pt")
                }
                toolbarPanel.setFrame(NSRect(x: 180, y: 260, width: fitting.width, height: fitting.height), display: true)
                toolbarPanel.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(60))
                await captureWindowSnapshot(toolbarPanel, filename: "fs_07_screenshot_toolbar_\(code)\(suffix).png")
            }
        }
        await captureRecordingControls()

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

    /// Build the real panels with inert controls. A benchmark must never start an SCStream.
    private func captureRecordingControls() async {
        let coordinator = ScreenshotCoordinator()
        weak var recording: ScreenRecordingHUDController?
        weak var scrolling: ScrollingCaptureHUDController?
        do {
            let hud = coordinator.makeRecordingHUD()
            let scroll = coordinator.makeScrollingHUD()
            recording = hud
            scrolling = scroll
            let rect = CGRect(x: 320, y: 320, width: 420, height: 320)
            let region = ScreenRecordingRegion(displayID: CGMainDisplayID(), displayLocalPointRect: rect, globalAppKitRect: rect, backingScale: 2)
            let countdown = ScreenRecordingCountdown()
            let (panel, button) = countdown.makePanel(in: rect, language: .en)
            button.title = "3"
            button.action = nil
            panel.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(180))
            await captureWindowSnapshot(panel, filename: "fs_07_recording_countdown.png")
            ScreenshotHUDChrome.closePanel(panel)

            guard let window = hud.presentMotionBenchmark(region: region, language: .en), let root = window.contentView else {
                recordAssertionFailure("Recording controls did not mount")
                hud.closeMotionBenchmark()
                return
            }
            for (status, name) in [(ScreenRecordingStatus.recording, "hud"), (.paused, "paused"), (.finalizing, "saving")] {
                hud.updateMotionBenchmark(status: status, elapsedSeconds: 65, audioMuted: false)
                try? await Task.sleep(for: .milliseconds(160))
                let controls = benchmarkViews(NSButton.self, in: root, pruningHidden: true).sorted {
                    $0.convert($0.bounds, to: root).midX < $1.convert($1.bounds, to: root).midX
                }
                if controls.count != 4 || controls.last?.title != L10n.string("screenshot.recording.stop", language: .en)
                    || controls.contains(where: { $0.isEnabled == (status == .finalizing) })
                    || (status.hasUnsavedRecording && controls.first?.toolTip != L10n.string("screenshot.recording.discard", language: .en)) {
                    recordAssertionFailure("Unexpected recording control order or state for \(name)")
                }
                await captureWindowSnapshot(window, filename: "fs_07_recording_\(name).png")
            }
            hud.closeMotionBenchmark()
            hud.onFinished?()
            scroll.onFinished?()
        }
        await Task.yield()
        if recording != nil || scrolling != nil {
            recordAssertionFailure("Recording or scrolling controller retained by completion callback")
        } else {
            log("CAPTURE_CONTROLLERS_RELEASED recording=true scrolling=true")
        }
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
            await captureMountedSwiftUIPanel(view, size: ClipboardPanelMetrics.panelSize,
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
        let hosting = makeAuditHostingView(rootView, size: size, appearance: appearance)
        panel.contentView = hosting
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panel.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(240))
        await captureWindowSnapshot(panel, filename: filename)
    }
}

private extension NSImage {
    func alsoAdd(_ representation: NSBitmapImageRep) -> NSImage {
        addRepresentation(representation)
        return self
    }
}
