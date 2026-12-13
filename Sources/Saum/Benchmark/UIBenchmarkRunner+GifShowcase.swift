import AppKit
import Darwin
import Foundation
import QuartzCore
import SceneKit
import ScreenCaptureKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    private func compositeSceneKitSubviews(of root: NSView, into rep: NSBitmapImageRep) {
        var scnViews: [SCNView] = []
        func collect(_ node: NSView) {
            if let scn = node as? SCNView, !node.isHidden, node.alphaValue > 0.01,
               node.bounds.width > 1, node.bounds.height > 1 {
                scnViews.append(scn)
            }
            for sub in node.subviews { collect(sub) }
        }
        collect(root)
        guard !scnViews.isEmpty, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        for scn in scnViews {
            let snap = scn.snapshot()
            var rect = scn.convert(scn.bounds, to: root)
            if root.isFlipped {
                rect.origin.y = root.bounds.height - rect.maxY
            }
            snap.draw(in: rect, from: .zero, operation: .sourceOver, fraction: scn.alphaValue)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func captureGifSequence(
        view: NSView,
        dir: URL,
        subdir: String,
        totalFrames: Int,
        intervalMs: Int = 40,
        compositeSceneKit: Bool = false,
        logTag: String = "GIF_SHOWCASE_SEQ",
        events: [Int: () -> Void]
    ) async {
        let folder = dir.appendingPathComponent(subdir, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let capture = compositeSceneKit ? await windowCapture(for: view.window) : nil
        let start = ContinuousClock.now
        for frame in 0..<totalFrames {
            if let trigger = events[frame] { trigger() }
            if frame > 0 {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(frame * intervalMs)), clock: .continuous)
            }
            if let capture {
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: capture.filter, configuration: capture.configuration) else {
                    recordAssertionFailure("Window capture failed for \(subdir) frame \(frame)")
                    return
                }
                let dest = folder.appendingPathComponent(String(format: "frame_%04d.png", frame))
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: dest)
                continue
            }
            autoreleasepool {
                view.layoutSubtreeIfNeeded()
                let bounds = view.bounds
                guard bounds.width > 1, bounds.height > 1,
                      let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
                view.cacheDisplay(in: bounds, to: rep)
                if compositeSceneKit {
                    compositeSceneKitSubviews(of: view, into: rep)
                }
                if let pngData = rep.representation(using: .png, properties: [:]) {
                    let dest = folder.appendingPathComponent(String(format: "frame_%04d.png", frame))
                    try? pngData.write(to: dest)
                }
            }
        }
        log("\(logTag) \(subdir) frames=\(totalFrames)")
    }

    func runGifShowcase() async {
        guard let dir = captureDirectory,
              let hooks = featureHooks,
              appState.hasHardwareNotchScreen else {
            log("GIF_SHOWCASE skipped (requires --ui-bench-capture and notched display)")
            return
        }

        let savedPrefs = appState.prefs
        let savedLang = appState.language
        closeAction()

        appState.language = .zhHans
        appState.prefs.notchIslandEnabled = true
        appState.prefs.notchShowCalendar = true
        appState.prefs.notchShowSystemPulse = true
        appState.prefs.notchShowFocusPrompts = true
        appState.prefs.notchShowUSBConnections = true
        appState.prefs.notchShowDisplayConnections = true
        appState.prefs.notchShowAudioConnections = true
        appState.prefs.notchShowWeatherGreeting = true
        appState.prefs.notchShowBatteryMilestones = true
        appState.prefs.notchShowBluetoothPeripherals = true
        appState.prefs.notchShowVolumeHUD = true
        appState.prefs.notchShowBrightnessHUD = true
        appState.prefs.notchShowPrivacyIndicators = true
        appState.prefs.notchDropShelfEnabled = true
        appState.prefs.notchShowNowPlaying = true
        appState.prefs.notchShowLyrics = true
        appState.prefs.notchShowCollapsedLyrics = true
        appState.prefs.notchShowNetworkStatus = true
        appState.prefs.notchShowDownloads = true
        appState.prefs.notchAirPodsCaseOpenPopup = true
        appState.prefs.menuBarIcons[.cpu] = .cpuLabel
        appState.prefs.menuBarIcons[.memory] = .ramLabel
        appState.prefs.menuBarIcons[.battery] = .cells
        hooks.syncNotchState()
        try? await Task.sleep(for: .milliseconds(300))

        guard let controller = hooks.notchController(),
              let view = controller.panelContentViewForBench else {
            appState.language = savedLang
            appState.prefs = savedPrefs
            hooks.syncNotchState()
            log("GIF_SHOWCASE missing_controller")
            return
        }

        func captureSequence(subdir: String, totalFrames: Int, intervalMs: Int = 40, compositeSceneKit: Bool = false, events: [Int: () -> Void]) async {
            await captureGifSequence(
                view: view,
                dir: dir,
                subdir: subdir,
                totalFrames: totalFrames,
                intervalMs: intervalMs,
                compositeSceneKit: compositeSceneKit,
                events: events
            )
        }

        // 1. AirPods Sequential Wear / Case Return + Wired Headphones
        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        let airPodsID = "gif-airpods"
        let airPodsBat = NotchAudioNotice.Battery(leftPercent: 82, rightPercent: 85, casePercent: 41)
        let leftOnly = NotchAudioNotice.Placement(left: true, right: false)
        let bothEars = NotchAudioNotice.Placement(left: true, right: true)
        let rightOnly = NotchAudioNotice.Placement(left: false, right: true)
        let inCase = NotchAudioNotice.Placement(left: false, right: false)

        await captureSequence(
            subdir: "seq_airpods",
            totalFrames: 170,
            events: [
                8: {
                    controller.receiveAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: leftOnly))
                },
                26: {
                    controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: bothEars, previousPlacement: leftOnly))
                },
                48: {
                    controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: rightOnly, previousPlacement: bothEars))
                },
                66: {
                    controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: inCase, previousPlacement: rightOnly))
                },
                92: { controller.previewCollapse() },
                108: {
                    controller.receiveAudioEvent(NotchAudioNotice(id: "gif-wired", kind: .headphones))
                },
                152: { controller.previewCollapse() }
            ]
        )

        // 2. USB Drive Mount Morph, Safe Eject & External Display
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        let usbID: UInt64 = 900_001

        await captureSequence(
            subdir: "seq_usb_display",
            totalFrames: 214,
            events: [
                8: {
                    controller.receiveUSBEvent(USBConnectionNotice(id: usbID, name: "SanDisk Extreme Pro", kind: .storageConnected))
                },
                38: {
                    controller.receiveUSBEvent(USBConnectionNotice(
                        id: usbID,
                        name: "WorkSSD",
                        kind: .volumeReady,
                        usage: .init(total: 128_000_000_000, available: 82_000_000_000)
                    ))
                },
                82: {
                    controller.receiveUSBEvent(USBConnectionNotice(id: usbID, name: "WorkSSD", kind: .ejected))
                },
                124: { controller.previewCollapse() },
                140: {
                    controller.receiveUSBEvent(USBConnectionNotice(id: usbID + 1, name: "Studio Display", kind: .displayConnected))
                },
                194: { controller.previewCollapse() }
            ]
        )

        // 3. Bluetooth HID Peripherals (Magic Keyboard Connected + Magic Mouse Low Battery)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_bluetooth_hid",
            totalFrames: 146,
            events: [
                8: { controller.performSampleEffect(.bluetoothKeyboard) },
                56: { controller.previewCollapse() },
                72: { controller.performSampleEffect(.bluetoothMouse) },
                126: { controller.previewCollapse() }
            ]
        )

        // 4. Power Adapter & Battery Milestones (AC Connected -> 80% Charge Limit -> 20% Low Battery)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_power_battery",
            totalFrames: 184,
            events: [
                8: { controller.performSampleEffect(.powerConnected) },
                46: { controller.previewCollapse() },
                58: { controller.performSampleEffect(.batteryLimitReached) },
                104: { controller.previewCollapse() },
                118: { controller.performSampleEffect(.batteryLow) },
                164: { controller.previewCollapse() }
            ]
        )

        // 5. CoreAudio Liquid Volume HUD & Rotating Display Brightness Sun
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_volume_hud",
            totalFrames: 186,
            events: [
                8: { controller.presentVolumeHUD(NotchVolumeState(level: 0.28, isMuted: false)) },
                18: { controller.presentVolumeHUD(NotchVolumeState(level: 0.56, isMuted: false)) },
                28: { controller.presentVolumeHUD(NotchVolumeState(level: 0.84, isMuted: false)) },
                38: { controller.presentVolumeHUD(NotchVolumeState(level: 1.00, isMuted: false)) },
                56: { controller.presentVolumeHUD(NotchVolumeState(level: 0.64, isMuted: true)) },
                76: { controller.presentVolumeHUD(NotchVolumeState(level: 0.64, isMuted: false)) },
                96: { controller.previewCollapse() },
                110: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.28, isMuted: false)) },
                122: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.58, isMuted: false)) },
                134: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 0.86, isMuted: false)) },
                146: { controller.presentVolumeHUD(NotchVolumeState(kind: .displayBrightness, level: 1.00, isMuted: false)) },
                168: { controller.previewCollapse() }
            ]
        )

        // 5b. Privacy Indicators (Camera Sonar + Mic Vocal Cadence) & Notch Drop Shelf
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_privacy_drop",
            totalFrames: 196,
            events: [
                8: { controller.performSampleEffect(.privacyCamera) },
                54: { controller.previewCollapse() },
                68: { controller.performSampleEffect(.privacyMic) },
                112: { controller.previewCollapse() },
                126: { controller.performSampleEffect(.dropShelf) },
                176: { controller.previewCollapse() }
            ]
        )
        controller.model.privacySensorSnapshot = PrivacySensorSnapshot()

        // 5c. Now Playing Music Card (Resting Cover + GPU Spectrum -> Hover -> Expanded -> Pause Shrink -> Track Switch -> Collapse)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        let cover1 = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
        let cover2 = NotchNowPlayingArtworkFactory.previewCover(variant: 1)
        let musicTrack1 = NowPlayingTrack(
            source: .appleMusic,
            trackID: "gif:midnight-city",
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            duration: 243,
            elapsedAtSnapshot: 78,
            snapshotDate: Date(),
            isPlaying: true
        )
        let musicTrack2 = NowPlayingTrack(
            source: .spotify,
            trackID: "gif:starlight",
            title: "Starlight",
            artist: "Muse",
            album: "Black Holes and Revelations",
            duration: 240,
            elapsedAtSnapshot: 42,
            snapshotDate: Date(),
            isPlaying: true
        )
        let musicLyrics1 = NotchNowPlayingCardView.previewSyncedLyrics(for: musicTrack1, language: .zhHans)
        func setPlayback(_ playing: Bool) {
            let track = controller.model.nowPlayingTrack?.updating(isPlaying: playing)
            controller.injectBenchNowPlaying(track: track, artwork: cover1.image, accent: cover1.accent, lyrics: musicLyrics1)
        }
        let musicLyrics2 = NotchNowPlayingCardView.previewSyncedLyrics(for: musicTrack2, language: .zhHans)
        let darkAccent = NSColor(srgbRed: 0.12, green: 0.07, blue: 0.19, alpha: 1)

        await captureSequence(
            subdir: "seq_now_playing",
            totalFrames: 210,
            events: [
                6: { controller.injectBenchNowPlaying(track: musicTrack1, artwork: cover1.image, accent: cover1.accent, lyrics: musicLyrics1) },
                28: { controller.previewHoverPeek() },
                46: { controller.openNowPlayingForBench() },
                88: { setPlayback(false) },
                118: { setPlayback(true) },
                146: {
                    let track = musicTrack2.updating(elapsed: musicTrack2.elapsedAtSnapshot, snapshotDate: Date())
                    controller.injectBenchNowPlaying(track: track, artwork: cover2.image, accent: cover2.accent, lyrics: musicLyrics2)
                },
                160: {
                    let elapsed = musicTrack2.elapsedAtSnapshot + 0.56
                    let track = musicTrack2.updating(elapsed: elapsed, snapshotDate: Date())
                    controller.injectBenchNowPlaying(track: track, artwork: cover2.image, accent: darkAccent, lyrics: musicLyrics2)
                },
                186: { controller.previewCollapse() },
                198: { controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil) }
            ]
        )

        // 6. Focus Mode, Caps Lock, Personal Hotspot & Offline Alert
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_focus_network",
            totalFrames: 212,
            events: [
                8: { controller.performSampleEffect(.focusWork) },
                44: { controller.previewCollapse() },
                56: { controller.performSampleEffect(.capsOn) },
                88: { controller.previewCollapse() },
                100: { controller.performSampleEffect(.networkHotspot) },
                142: { controller.previewCollapse() },
                154: { controller.performSampleEffect(.networkOffline) },
                194: { controller.previewCollapse() }
            ]
        )

        // 7. Daily Weather Greetings (Sunny Morning 20° -> Cold Rainy Evening 6° + 85% Rain)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_weather",
            totalFrames: 152,
            events: [
                8: { controller.performSampleEffect(.weatherSunny) },
                60: { controller.previewCollapse() },
                76: { controller.performSampleEffect(.weatherRainCold) },
                132: { controller.previewCollapse() }
            ]
        )

        // 8. Notification Stack, Imminent 3-Minute Schedule Countdown & Focus Timer Complete
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        let notifNow = Date()
        let imminentMeeting = CalendarEventSummary(
            id: "gif-evt-imminent",
            title: "产品交互与动效评审",
            startDate: notifNow.addingTimeInterval(158),
            endDate: notifNow.addingTimeInterval(45 * 60),
            isAllDay: false,
            calendarTitle: "Work",
            colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98,
            location: "Studio A",
            meetingURL: "https://meet.example.com/saum"
        )

        await captureSequence(
            subdir: "seq_notifications_schedule",
            totalFrames: 204,
            events: [
                8: { controller.injectBenchNotificationStack(count: 2) },
                60: { controller.previewCollapse() },
                76: {
                    controller.injectBenchSampleData(focusActive: false, sampleEvents: [imminentMeeting])
                    controller.previewSchedulePeek(countdown: true)
                },
                126: { controller.previewCollapse() },
                140: { controller.performSampleEffect(.timerComplete) },
                186: { controller.previewCollapse() }
            ]
        )

        // 9. Expanded Workspace & 7-Day Agenda + Focus Timer + Synced Menu Bar Icons
        let now = Date()
        let cal = Calendar.current
        let tomorrowNoon = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!.addingTimeInterval(10 * 3600)
        let showcaseEvents: [CalendarEventSummary] = [
            CalendarEventSummary(
                id: "gif-evt-1",
                title: "产品交互与动效评审",
                startDate: now.addingTimeInterval(-18 * 60),
                endDate: now.addingTimeInterval(42 * 60),
                isAllDay: false,
                calendarTitle: "Work",
                colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98,
                location: "Studio A"
            ),
            CalendarEventSummary(
                id: "gif-evt-2",
                title: "系统性能基线同步",
                startDate: now.addingTimeInterval(95 * 60),
                endDate: now.addingTimeInterval(140 * 60),
                isAllDay: false,
                calendarTitle: "Work",
                colorRed: 0.24, colorGreen: 0.82, colorBlue: 0.48,
                location: "线上会议"
            ),
            CalendarEventSummary(
                id: "gif-evt-3",
                title: "macOS 26 架构复盘",
                startDate: tomorrowNoon,
                endDate: tomorrowNoon.addingTimeInterval(3600),
                isAllDay: false,
                calendarTitle: "Work",
                colorRed: 0.72, colorGreen: 0.48, colorBlue: 0.98,
                location: "Room 302"
            )
        ]
        controller.injectBenchSampleData(focusActive: true, sampleEvents: showcaseEvents)
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(450))

        await captureSequence(
            subdir: "seq_workspace",
            totalFrames: 158,
            events: [
                12: { controller.previewHoverPeek() },
                28: { controller.previewExpand() },
                58: { controller.previewSelectDayOffset(1) },
                84: { controller.previewSelectDayOffset(0) },
                106: { controller.startTimer(duration: 25 * 60) },
                134: { controller.previewCollapse() }
            ]
        )

        // 10. Downloads Progress Wings -> Live Download Card -> Completed Card
        controller.cancelTimer()
        controller.model.privacySensorSnapshot = PrivacySensorSnapshot()
        controller.model.isCapsLockActive = false
        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        let dlDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let dmgURL = dlDir.appendingPathComponent("Saum-1.1.0-macos-arm64.dmg")
        let dlStart = Date()
        func makeDownload(_ mb: Int64, speed: Double?, phase: DownloadPhase) -> DownloadProgressItem {
            DownloadProgressItem(
                id: "Saum-1.1.0-macos-arm64.dmg", displayName: "Saum-1.1.0-macos-arm64.dmg",
                destinationURL: dmgURL, folderURL: dlDir, bytesReceived: mb * 1_000_000,
                totalBytes: 24_000_000, bytesPerSecond: speed.map { $0 * 1_000_000 }, phase: phase,
                startedAt: dlStart, updatedAt: Date(), completedAt: phase == .completed ? Date() : nil, sourceKind: .safari, isPreview: true
            )
        }
        await captureSequence(
            subdir: "seq_downloads",
            totalFrames: 196,
            events: [
                8: {
                    controller.model.downloadSelection.update(active: [makeDownload(4, speed: 6, phase: .downloading)], completed: [], displayed: nil)
                },
                24: { controller.model.downloadSelection.update(active: [makeDownload(9, speed: 9, phase: .downloading)], completed: [], displayed: nil) },
                42: { controller.model.downloadSelection.update(active: [makeDownload(14, speed: 11, phase: .downloading)], completed: [], displayed: nil) },
                58: {
                    let item = makeDownload(16, speed: 12, phase: .downloading)
                    controller.model.downloadSelection.update(active: [item], completed: [], displayed: nil)
                    controller.showDownload(item)
                },
                78: {
                    let item = makeDownload(20, speed: 13, phase: .downloading)
                    controller.model.downloadSelection.update(active: [item], completed: [], displayed: nil)
                    controller.model.downloadCardItem = item
                },
                98: {
                    let item = makeDownload(23, speed: 12, phase: .downloading)
                    controller.model.downloadSelection.update(active: [item], completed: [], displayed: nil)
                    controller.model.downloadCardItem = item
                },
                114: {
                    controller.model.downloadSelection = DownloadSelectionState()
                    controller.showDownload(makeDownload(24, speed: nil, phase: .completed))
                },
                172: { controller.previewCollapse() }
            ]
        )

        controller.model.downloadSelection = DownloadSelectionState()
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        await captureSequence(subdir: "seq_airpods_3d", totalFrames: 210, compositeSceneKit: true, events: [
            8: { controller.performSampleEffect(.airPodsCaseOpen) },
            112: { controller.previewCollapse() },
            126: { controller.performSampleEffect(.airPodsMaxShowcase) },
            192: { controller.previewCollapse() }
        ])
        appState.language = savedLang
        appState.prefs = savedPrefs
        hooks.syncNotchState()
        log("GIF_SHOWCASE_DONE")
    }

    /// Captures live QQ Music Apple Music Sing lyrics + AirPods sequential & listening-mode GIF frames.
    func runGifMusicAndAirPods() async {
        guard let dir = captureDirectory,
              let hooks = featureHooks,
              appState.hasHardwareNotchScreen else {
            log("GIF_LIVE skipped (requires --ui-bench-capture and notched display)")
            return
        }
        let savedLang = appState.language
        let savedPrefs = appState.prefs
        closeAction()
        appState.language = .zhHans
        appState.prefs.notchIslandEnabled = true
        appState.prefs.notchShowAudioConnections = true
        appState.prefs.notchShowNowPlaying = true
        appState.prefs.notchShowLyrics = true
        appState.prefs.notchShowCollapsedLyrics = true
        appState.prefs.notchOnlineArtwork = true
        hooks.syncNotchState()
        try? await Task.sleep(for: .milliseconds(300))

        guard let controller = hooks.notchController(),
              let view = controller.panelContentViewForBench else {
            appState.language = savedLang
            appState.prefs = savedPrefs
            hooks.syncNotchState()
            log("GIF_LIVE missing_controller")
            return
        }
        controller.model.showLyrics = true
        controller.model.showCollapsedLyrics = true

        func captureSequence(
            subdir: String,
            totalFrames: Int,
            intervalMs: Int = 40,
            events: [Int: () -> Void]
        ) async {
            await captureGifSequence(
                view: view,
                dir: dir,
                subdir: subdir,
                totalFrames: totalFrames,
                intervalMs: intervalMs,
                logTag: "GIF_LIVE_SEQ",
                events: events
            )
        }

        // 1. Live QQ Music Song with Real Album Cover + Real QRC Word-Timed Apple Music Sing Lyrics
        var liveTrack: NowPlayingTrack?
        var liveArt: NSImage?
        var liveTint: NSColor?
        var liveLyrics: SongLyrics?

        if let qqApp = NSRunningApplication.runningApplications(withBundleIdentifier: NowPlayingSource.qqMusic.bundleIdentifier).first {
            let reader = DesktopPlayerReader()
            if let sampled = await reader.read([.qqMusic: qqApp.processIdentifier])[.qqMusic] {
                let catalog = DesktopMusicCatalog.shared
                let rec = try? await catalog.recording(for: sampled)
                let qrc = try? await catalog.wordTimedLyrics(for: sampled)
                let fallbackLrc = (qrc == nil) ? (try? await catalog.lyrics(for: sampled)) : nil
                let rawLoaded = qrc ?? fallbackLrc
                if let loaded = rawLoaded,
                   let cue = sampled.liveLyric,
                   loaded.lines.contains(where: { SongLyrics.detectsTraditionalPreference(displayed: cue.text, source: $0.text) == true }) {
                    liveLyrics = loaded.convertingToTraditionalChinese()
                } else {
                    liveLyrics = rawLoaded
                }

                if let artURL = rec?.artwork {
                    let cfg = URLSessionConfiguration.ephemeral
                    cfg.timeoutIntervalForRequest = 6
                    if let (data, resp) = try? await URLSession(configuration: cfg).data(from: artURL),
                       (resp as? HTTPURLResponse)?.statusCode == 200,
                       let img = NSImage(data: data) {
                        liveArt = img
                        liveTint = NotchNowPlayingMonitor.extractAccentColor(from: img) ?? .systemGreen
                    }
                }
                let duration = max(sampled.duration, rec?.duration ?? 0, 200)
                let startElapsed: TimeInterval = {
                    guard let lines = liveLyrics?.lines, !lines.isEmpty else { return max(12, sampled.elapsedAtSnapshot) }
                    func isCreditLine(_ s: String) -> Bool {
                        s.contains("：") || s.contains(":") || s.contains(" - ")
                            || s.contains("作词") || s.contains("作曲") || s.contains("编曲") || s.contains("制作")
                    }
                    if sampled.isPlaying, sampled.elapsedAtSnapshot > 14,
                       let frame = liveLyrics?.frame(at: sampled.elapsedAtSnapshot, trackDuration: duration),
                       !frame.isInterlude, let activeText = frame.activeText, !isCreditLine(activeText) {
                        return max(0, frame.lineStart - 0.12)
                    }
                    // Prefer 3 consecutive back-to-back vocal verse/chorus phrases (>15s) with QRC word timings
                    // and no interlude gap so collapsed chin -> hover -> expanded card flows without dots.
                    for maxSpan in [3.8, 5.8] {
                        for minTime in [15.0, 0.0] {
                            for i in 0..<max(0, lines.count - 3) {
                                let a = lines[i], b = lines[i + 1], c = lines[i + 2]
                                let aEnd = a.words.last?.end ?? (a.time + 2.5)
                                let bEnd = b.words.last?.end ?? (b.time + 2.5)
                                if a.time >= minTime && !a.words.isEmpty && !b.words.isEmpty && !c.words.isEmpty
                                    && !isCreditLine(a.text) && !isCreditLine(b.text) && !isCreditLine(c.text)
                                    && a.text.count >= 5 && b.text.count >= 5
                                    && (b.time - a.time) >= 1.8 && (b.time - a.time) <= maxSpan
                                    && (c.time - b.time) >= 1.8 && (c.time - b.time) <= maxSpan
                                    && (b.time - aEnd) <= 1.2 && (c.time - bEnd) <= 1.2 {
                                    return max(0, a.time - 0.08)
                                }
                            }
                        }
                    }
                    return max(0, (lines.first(where: { !$0.text.isEmpty && !isCreditLine($0.text) })?.time ?? 15) - 0.10)
                }()
                liveTrack = NowPlayingTrack(
                    source: .qqMusic,
                    trackID: sampled.trackID,
                    title: sampled.title,
                    artist: sampled.artist,
                    album: rec?.album ?? sampled.album,
                    duration: duration,
                    elapsedAtSnapshot: startElapsed,
                    snapshotDate: Date(),
                    isPlaying: true,
                    canSeek: sampled.canSeek
                )
                log("GIF_LIVE_TRACK title=\(sampled.title) artist=\(sampled.artist) album=\(rec?.album ?? "") wordTimed=\(liveLyrics?.lines.contains { !$0.words.isEmpty } == true) start=\(String(format: "%.2f", startElapsed))")
            }
        }

        let fallbackCover = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
        let baseTrack = liveTrack ?? NowPlayingTrack(
            source: .appleMusic,
            trackID: "gif-live:fallback",
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            duration: 243,
            elapsedAtSnapshot: 78,
            snapshotDate: Date(),
            isPlaying: true
        )
        let art = liveArt ?? fallbackCover.image
        let tint = liveTint ?? fallbackCover.accent
        let showcaseLyrics = liveLyrics ?? NotchNowPlayingCardView.previewSyncedLyrics(for: baseTrack, language: .zhHans)

        controller.injectBenchSampleData(focusActive: false, sampleEvents: [])
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))

        await captureSequence(
            subdir: "seq_now_playing_live",
            totalFrames: 256,
            events: [
                4: {
                    let anchored = baseTrack.updating(elapsed: baseTrack.elapsedAtSnapshot, snapshotDate: Date())
                    controller.injectBenchNowPlaying(track: anchored, artwork: art, accent: tint, lyrics: showcaseLyrics)
                },
                48: { controller.previewHoverPeek() },
                70: { controller.openNowPlayingForBench() },
                214: { controller.previewCollapse() },
                244: { controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil, lyrics: nil) }
            ]
        )

        // 2. AirPods Sequential Wear / Case Return + Listening Mode (ANC -> Transparency -> Adaptive) + Wired Headphones
        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(320))
        let airPodsID = "gif-airpods"
        let airPodsBat = NotchAudioNotice.Battery(leftPercent: 82, rightPercent: 85, casePercent: 41)
        let leftOnly = NotchAudioNotice.Placement(left: true, right: false)
        let bothEars = NotchAudioNotice.Placement(left: true, right: true)
        let rightOnly = NotchAudioNotice.Placement(left: false, right: true)
        let inCase = NotchAudioNotice.Placement(left: false, right: false)

        await captureSequence(
            subdir: "seq_airpods_modes",
            totalFrames: 240,
            events: [
                6: { controller.receiveAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: leftOnly)) },
                22: { controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: bothEars, previousPlacement: leftOnly)) },
                42: { controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: rightOnly, previousPlacement: bothEars)) },
                58: { controller.updateAudioEvent(.init(id: airPodsID, kind: .airPods, displayName: "AirPods Pro", battery: airPodsBat, placement: inCase, previousPlacement: rightOnly)) },
                80: { controller.previewCollapse() },
                92: {
                    controller.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: "gif-mode", deviceName: "AirPods Pro", mode: .noiseCancellation, previousMode: .off)),
                        forceImmediate: true
                    )
                },
                118: {
                    controller.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: "gif-mode", deviceName: "AirPods Pro", mode: .transparency, previousMode: .noiseCancellation)),
                        forceImmediate: true
                    )
                },
                144: {
                    controller.receiveSystemEvent(
                        .listeningMode(AirPodsListeningModeNotice(deviceKey: "gif-mode", deviceName: "AirPods Pro", mode: .adaptive, previousMode: .transparency)),
                        forceImmediate: true
                    )
                },
                172: { controller.previewCollapse() },
                186: { controller.receiveAudioEvent(NotchAudioNotice(id: "gif-wired", kind: .headphones)) },
                224: { controller.previewCollapse() }
            ]
        )

        controller.previewCollapse()
        controller.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil, lyrics: nil)
        try? await Task.sleep(for: .milliseconds(250))
        appState.language = savedLang
        appState.prefs = savedPrefs
        hooks.syncNotchState()
        log("GIF_LIVE_DONE dir=\(dir.path)")
    }

}
