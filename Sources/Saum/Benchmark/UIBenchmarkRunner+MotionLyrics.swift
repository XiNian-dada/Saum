import AppKit
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionLyrics(_ c: NotchIslandController, _ island: NSWindow) async {
        let showLyrics = c.model.showLyrics
        let showCollapsedLyrics = c.model.showCollapsedLyrics
        let cover = NotchNowPlayingArtworkFactory.previewCover(variant: 0)
        let sample = NotchIslandController.makePreviewNowPlayingTrack(variant: 0)
        guard let lyrics = NotchNowPlayingCardView.previewSyncedLyrics(for: sample, language: appState.language),
              lyrics.lines.count >= 3 else {
            recordAssertionFailure("motion lyrics missing timed sample lines")
            return
        }
        let first = lyrics.lines[0].time
        let second = lyrics.lines[1].time
        let third = lyrics.lines[2].time
        var track = sample.updating(isPlaying: false, elapsed: first + 0.2)

        // Reanchor only this injected sample. Transport APIs can dispatch to a real player.
        func publish(playing: Bool? = nil, elapsed: TimeInterval? = nil) {
            track = track.updating(isPlaying: playing, elapsed: elapsed, snapshotDate: Date())
            c.injectBenchNowPlaying(track: track, artwork: cover.image, accent: cover.accent, lyrics: lyrics)
        }

        c.previewCollapse()
        c.model.showLyrics = true
        c.model.showCollapsedLyrics = true
        publish()
        c.openNowPlayingForBench()
        defer {
            c.injectBenchNowPlaying(track: nil, artwork: nil, accent: nil)
            c.previewCollapse()
            c.model.showLyrics = showLyrics
            c.model.showCollapsedLyrics = showCollapsedLyrics
        }
        await motionPause(400)

        await recordMotion("lyrics", island, [
            (350, "play-line-1", { publish(playing: true) }),
            (2800, "pause-before-line-2", { publish(playing: false) }),
            (1300, "resume-before-line-2", { publish(playing: true) }),
            (1200, "advance-line-2", { publish() }),
            (3400, "advance-line-3", { publish() }),
            (850, "seek-back-line-1", { publish(elapsed: first + 0.25) }),
            (900, "seek-forward-line-3", { publish(elapsed: third + 0.4) }),
            (110, "reverse-line-2", { publish(elapsed: second + 0.3) }),
            (90, "reverse-line-1", { publish(elapsed: first + 0.3) }),
            (110, "forward-line-2", { publish(elapsed: second + 0.4) }),
            (950, "pause-line-2", { publish(playing: false) }),
            (1200, "paused-seek-forward", { publish(elapsed: third + 0.6) }),
            (950, "paused-seek-back", { publish(elapsed: first + 0.6) }),
            (900, "resume-after-seek", { publish(playing: true) }),
            (1100, "seek-before-line-2", { publish(elapsed: second - 0.4) }),
            (1000, "advance-after-seek", { publish() }),
            (900, "seek-before-line-3", { publish(elapsed: third - 0.4) }),
            (1000, "advance-final-line", { publish() }),
            (900, "pause-final-line", { publish(playing: false) })
        ])
    }
}
