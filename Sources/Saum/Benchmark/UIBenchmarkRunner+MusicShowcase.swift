import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

/// Records live or deterministic music and AirPods showcase sequences. Diagnose
/// missing motion from GIF_LIVE_* logs and compare the saved sequence folder.
extension UIBenchmarkRunner {
    func runGifMusicAndAirPods() async {
        guard let dir = captureDirectory,
              let hooks = featureHooks,
              appState.hasHardwareNotchScreen else {
            log("GIF_LIVE skipped (requires --ui-bench-capture and notched display)")
            return
        }
        let restoreState = [
            benchmarkRestoration(appState, \.language),
            benchmarkRestoration(appState, \.prefs)
        ]
        func restore() {
            restoreState.forEach { $0() }
            hooks.syncNotchState()
        }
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
            restore()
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
                log(
                    "GIF_LIVE_TRACK title=\(sampled.title) artist=\(sampled.artist) " +
                        "album=\(rec?.album ?? "") wordTimed=\(liveLyrics?.lines.contains { !$0.words.isEmpty } == true) " +
                        "start=\(String(format: "%.2f", startElapsed))"
                )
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

        clearBenchmarkSampleData(controller)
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
        restore()
        log("GIF_LIVE_DONE dir=\(dir.path)")
    }
}
