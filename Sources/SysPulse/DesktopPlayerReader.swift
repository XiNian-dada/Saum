import AppKit
import ApplicationServices
import SysPulseCore

enum DesktopPlayerCommand { case toggle, next, previous }

/// The client owns both the song labels and the menu commands. AX calls run off the UI actor.
actor DesktopPlayerReader {
    private let play = ["播放", "继续播放", "开始播放", "Play", "Resume"]
    private let pause = ["暂停", "暂停播放", "Pause"]

    func read(_ sessions: [NowPlayingSource: pid_t]) -> [NowPlayingSource: NowPlayingTrack] {
        guard AXIsProcessTrusted() else { return [:] }
        var results: [NowPlayingSource: NowPlayingTrack] = [:]
        for (source, pid) in sessions {
            guard let root = application(source, pid), let track = snapshot(root, source) else { continue }
            results[source] = track
        }
        return results
    }

    func press(_ command: DesktopPlayerCommand, for track: NowPlayingTrack, pid: pid_t) {
        guard AXIsProcessTrusted(), let root = application(track.source, pid),
              let live = snapshot(root, track.source), live.trackID == track.trackID else { return }
        if command == .toggle, live.isPlaying != track.isPlaying { return }
        // QQ changes the bar label before updating the menu title. Both labels refer to its same toggle.
        let titles: [String] = switch command {
        case .toggle: play + pause
        case .previous: ["上一个", "上一首", "上一曲", "Previous", "Previous Track"]
        case .next: ["下一个", "下一首", "下一曲", "Next", "Next Track"]
        }
        let matches = playbackMenu(root).filter { titles.contains(string($0, "AXTitle")) }
        guard matches.count == 1, let item = matches.first, attribute(item, "AXEnabled") as? Bool == true else { return }
        AXUIElementPerformAction(item, kAXPressAction as CFString)
    }

    private func application(_ source: NowPlayingSource, _ pid: pid_t) -> AXUIElement? {
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == source.bundleIdentifier else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.12)
        return root
    }

    private func snapshot(_ root: AXUIElement, _ source: NowPlayingSource) -> NowPlayingTrack? {
        let windows = attribute(root, "AXWindows") as? [AXUIElement] ?? []
        var song: (title: String, artist: String)?
        var controls: [String] = []
        switch source {
        case .qqMusic:
            for window in windows {
                guard let bar = children(window).first(where: { ["播放控制栏", "Playback controls"].contains(string($0, "AXDescription")) }) else { continue }
                controls = children(bar).map { string($0, "AXDescription") }
                song = controls.lazy.compactMap { DesktopPlayerMetadata.song($0, source: .qqMusic) }.first
                if song != nil { break }
            }
        case .netEase:
            for window in windows {
                song = DesktopPlayerMetadata.song(string(window, "AXTitle"), source: .netEase) ?? netEaseHeading(window)
                if song != nil { break }
            }
        default: return nil
        }
        guard let song else { return nil }
        if !controls.contains(where: (play + pause).contains) {
            controls = playbackMenu(root).map { string($0, "AXTitle") }
        }
        let hasPause = controls.contains(where: pause.contains)
        guard hasPause != controls.contains(where: play.contains) else { return nil }
        return NowPlayingTrack(source: source, trackID: "\(source.rawValue):\(song.title.utf8.count):\(song.title)\(song.artist)",
                               title: song.title, artist: song.artist, duration: 0, elapsedAtSnapshot: 0, isPlaying: hasPause)
    }

    private func netEaseHeading(_ window: AXUIElement) -> (String, String)? {
        // Some versions expose the bottom player's heading with its artist as a child link.
        // Ignore unrelated page headings and keep AX traffic bounded on large playlists.
        var pending = [window]
        let deadline = ContinuousClock.now + .milliseconds(180)
        var visited = 0
        while let node = pending.popLast(), visited < 180, ContinuousClock.now < deadline {
            visited += 1
            let role = string(node, "AXRole")
            if ["AXTable", "AXOutline", "AXList"].contains(role) { continue }
            let nested = children(node)
            if role == "AXHeading" {
                let title = ["AXTitle", "AXValue", "AXDescription"].lazy.map { self.string(node, $0) }.first { !$0.isEmpty } ?? ""
                if let song = DesktopPlayerMetadata.song(title, source: .netEase),
                   nested.contains(where: { child in
                       let artist = string(child, "AXTitle")
                       return !artist.isEmpty && song.artist.components(separatedBy: " / ").contains(artist)
                   }) { return song }
            }
            pending.append(contentsOf: nested.suffix(32))
        }
        return nil
    }

    private func playbackMenu(_ root: AXUIElement) -> [AXUIElement] {
        guard let menuBar = attribute(root, "AXMenuBar"), CFGetTypeID(menuBar) == AXUIElementGetTypeID() else { return [] }
        let names = ["播放控制", "播放", "控制", "Controls", "Playback", "Player"]
        guard let item = children(menuBar as! AXUIElement).first(where: { names.contains(string($0, "AXTitle")) }),
              let menu = children(item).first else { return [] }
        return children(menu)
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, "AXChildren") as? [AXUIElement] ?? []
    }

    private func string(_ element: AXUIElement, _ key: String) -> String {
        attribute(element, key) as? String ?? ""
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
}
