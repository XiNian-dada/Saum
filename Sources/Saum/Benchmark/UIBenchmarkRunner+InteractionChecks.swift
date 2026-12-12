import AppKit

extension UIBenchmarkRunner {
    func verifyMusicPreview(_ preview: NotchIslandController) async {
        guard preview.isPreviewSurface, preview.model.showLyrics,
              let track = preview.model.nowPlayingTrack, track.isPlaying,
              let view = preview.panelContentViewForBench else {
            recordAssertionFailure("now playing preview missing active track, lyrics or surface")
            return
        }
        try? await Task.sleep(for: .milliseconds(360))
        captureViewSnapshot(view, filename: "02_music_nowPlaying.png")
        for playing in [false, true] {
            preview.toggleNowPlayingPlayPause()
            try? await Task.sleep(for: .milliseconds(300))
            guard let current = preview.model.nowPlayingTrack, current.trackID == track.trackID,
                  current.isPlaying == playing, preview.model.phase == .nowPlaying else {
                recordAssertionFailure("preview playback did not settle on the same track, playing=\(playing)")
                return
            }
            captureViewSnapshot(view, filename: playing ? "02_music_resumed.png" : "02_music_paused.png")
        }
    }

    func verifyTabBounce() -> String {
        guard let root = popoverProvider()?.contentViewController?.view,
              let deck = tabDeck(in: root),
              deck.mountedTab == .processes,
              deck.hosts.count == 2,
              deck.subviews.count == 1,
              let active = deck.hosts[.processes],
              active.superview === deck, !active.isHidden,
              let layer = active.layer,
              (layer.presentation() ?? layer).opacity == 1,
              abs((layer.presentation() ?? layer).transform.m41) < 0.1 else {
            recordAssertionFailure("tab_switch interrupted bounce did not settle on processes")
            return "switches=12 settled=false"
        }
        return "switches=12 settled=true"
    }
}
