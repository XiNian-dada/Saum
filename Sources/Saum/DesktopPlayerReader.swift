import AppKit
import ApplicationServices
import SaumCore

enum DesktopPlayerCommand { case toggle, next, previous }

struct DesktopPlayerReadResult: Sendable {
    let tracks: [NowPlayingSource: NowPlayingTrack]
    let windowlessSources: Set<NowPlayingSource>
    let mediaRemoteSources: Set<NowPlayingSource>
}

private enum WindowlessQQReadResult {
    case mediaRemote(NowPlayingTrack)
    case inactive
    case unavailable
}

/// The client owns both the song labels and the menu commands. AX calls run off the UI actor.
actor DesktopPlayerReader {
    private let play = ["播放", "继续播放", "开始播放", "Play", "Resume"]
    private let pause = ["暂停", "暂停播放", "Pause"]
    private var mediaRemoteLibraryCopy: URL?
    private var mediaRemoteProcessIdentifier: pid_t?
    private var mediaRemoteLastAttemptUptime: TimeInterval?
    private var cachedMediaRemoteTrack: NowPlayingTrack?
    private let mediaRemoteMinimumRefreshInterval: TimeInterval = 5
    private var mediaRemoteRefreshInterval: TimeInterval = 5
    private var mediaRemoteWasInactive = false
    private var lastWindowlessQQPlaybackState: Bool?
    private var mediaRemoteGeneration: UInt64 = 0

    func read(_ sessions: [NowPlayingSource: pid_t], includeLyrics: Bool = false) async -> [NowPlayingSource: NowPlayingTrack] {
        await readRetainingWindowlessQQ(sessions, includeLyrics: includeLyrics, previousTracks: [:]).tracks
    }

    func readRetainingWindowlessQQ(
        _ sessions: [NowPlayingSource: pid_t],
        includeLyrics: Bool,
        previousTracks: [NowPlayingSource: NowPlayingTrack]
    ) async -> DesktopPlayerReadResult {
        let canReadAccessibility = AXIsProcessTrusted()
        var results: [NowPlayingSource: NowPlayingTrack] = [:]
        var windowlessSources = Set<NowPlayingSource>()
        var mediaRemoteSources = Set<NowPlayingSource>()

        for (source, pid) in sessions {
            guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == source.bundleIdentifier else { continue }
            let root = canReadAccessibility ? application(source, pid) : nil
            if let root, let track = snapshot(root, source, includeLyrics: includeLyrics) {
                results[source] = track
                if source == .qqMusic { invalidateWindowlessQQSample(for: pid) }
                continue
            }

            guard source == .qqMusic else { continue }
            windowlessSources.insert(source)
            let playbackLabels = root.map { playbackMenu($0).map { string($0, "AXTitle") } } ?? []
            let playbackState = DesktopPlayerMetadata.qqPlaybackState(from: playbackLabels)
            switch await readWindowlessQQ(pid: pid, playbackState: playbackState) {
            case .mediaRemote(let track):
                results[source] = track
                mediaRemoteSources.insert(source)
            case .inactive:
                // MediaRemote confirmed a different current player. Do not resurrect stale QQ data.
                break
            case .unavailable:
                if let previous = previousTracks[source],
                   let track = DesktopPlayerMetadata.windowlessQQTrack(
                       from: previous,
                       playbackLabels: playbackLabels,
                       sampledAt: Date()
                   ) {
                    // Keep the existing grace-path if this macOS version does not expose MediaRemote.
                    results[source] = track
                }
            }
        }
        return DesktopPlayerReadResult(
            tracks: results,
            windowlessSources: windowlessSources,
            mediaRemoteSources: mediaRemoteSources
        )
    }

    private func readWindowlessQQ(pid: pid_t, playbackState: Bool?) async -> WindowlessQQReadResult {
        if mediaRemoteProcessIdentifier != pid {
            mediaRemoteProcessIdentifier = pid
            invalidateWindowlessQQSample(for: pid)
        }
        if let playbackState {
            if playbackState {
                mediaRemoteRefreshInterval = mediaRemoteMinimumRefreshInterval
                if lastWindowlessQQPlaybackState != true { mediaRemoteLastAttemptUptime = nil }
            }
            lastWindowlessQQPlaybackState = playbackState
        }

        let uptime = ProcessInfo.processInfo.systemUptime
        if let mediaRemoteLastAttemptUptime,
           uptime - mediaRemoteLastAttemptUptime < mediaRemoteRefreshInterval {
            guard let cachedTrack = cachedMediaRemoteTrack else {
                return mediaRemoteWasInactive ? .inactive : .unavailable
            }
            let now = Date()
            let cached = cachedTrack.updating(
                isPlaying: playbackState ?? cachedTrack.isPlaying,
                elapsed: cachedTrack.estimatedElapsed(at: now),
                snapshotDate: now
            )
            cachedMediaRemoteTrack = cached
            return .mediaRemote(cached)
        }
        mediaRemoteLastAttemptUptime = uptime

        guard let resources = Bundle.main.resourceURL,
              let frameworks = Bundle.main.privateFrameworksURL else {
            return finishWindowlessQQRead(.unavailable, playbackState: playbackState)
        }
        let script = resources.appendingPathComponent("mediaremote-qq-helper.pl")
        let bundledLibrary = frameworks.appendingPathComponent("libSaumMediaRemote.dylib")
        guard FileManager.default.isReadableFile(atPath: script.path),
              let library = prepareMediaRemoteLibraryCopy(from: bundledLibrary) else {
            return finishWindowlessQQRead(.unavailable, playbackState: playbackState)
        }

        let generation = mediaRemoteGeneration
        let result = await CommandRunner.run(
            executable: "/usr/bin/perl",
            arguments: [script.path, library.path, String(pid)],
            timeout: 2.5,
            captureStderr: false,
            maxOutputBytes: 16 * 1024,
            qos: .utility
        )
        guard generation == mediaRemoteGeneration else { return .unavailable }
        guard result.exitCode == 0, !result.timedOut, !result.truncated, !result.cancelled,
              let data = result.stdout.data(using: .utf8),
              let response = try? JSONDecoder().decode(DesktopNowPlayingResponse.self, from: data),
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == NowPlayingSource.qqMusic.bundleIdentifier
        else {
            return finishWindowlessQQRead(.unavailable, playbackState: playbackState)
        }

        switch response.status {
        case .inactive:
            return finishWindowlessQQRead(.inactive, playbackState: playbackState)
        case .unavailable:
            return finishWindowlessQQRead(.unavailable, playbackState: playbackState)
        case .available:
            guard let snapshot = response.snapshot,
                  let track = DesktopPlayerMetadata.qqWindowlessTrack(
                      from: snapshot,
                      expectedProcessIdentifier: pid,
                      sampledAt: Date(),
                      playbackState: playbackState,
                      previous: cachedMediaRemoteTrack
                  ) else {
                return finishWindowlessQQRead(.unavailable, playbackState: playbackState)
            }
            return finishWindowlessQQRead(.mediaRemote(track), playbackState: playbackState)
        }
    }

    private func finishWindowlessQQRead(
        _ result: WindowlessQQReadResult,
        playbackState: Bool?
    ) -> WindowlessQQReadResult {
        mediaRemoteWasInactive = false
        switch result {
        case .mediaRemote(let track):
            cachedMediaRemoteTrack = track
            mediaRemoteRefreshInterval = track.isPlaying
                ? mediaRemoteMinimumRefreshInterval : min(mediaRemoteRefreshInterval * 3, 60)
        case .inactive, .unavailable:
            cachedMediaRemoteTrack = nil
            mediaRemoteRefreshInterval = min(mediaRemoteRefreshInterval * 3, 60)
            if case .inactive = result { mediaRemoteWasInactive = true }
        }
        if playbackState == true { mediaRemoteRefreshInterval = mediaRemoteMinimumRefreshInterval }
        return result
    }

    func invalidateWindowlessQQSample(for pid: pid_t) {
        guard mediaRemoteProcessIdentifier == pid else { return }
        mediaRemoteGeneration &+= 1
        mediaRemoteLastAttemptUptime = nil
        cachedMediaRemoteTrack = nil
        mediaRemoteRefreshInterval = mediaRemoteMinimumRefreshInterval
        mediaRemoteWasInactive = false
        lastWindowlessQQPlaybackState = nil
    }

    private func prepareMediaRemoteLibraryCopy(from source: URL) -> URL? {
        if let mediaRemoteLibraryCopy,
           FileManager.default.isReadableFile(atPath: mediaRemoteLibraryCopy.path) {
            return mediaRemoteLibraryCopy
        }

        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(
            "SaumMediaRemote-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
            isDirectory: true
        )
        let copy = directory.appendingPathComponent("libSaumMediaRemote.dylib")
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false,
                                           attributes: [.posixPermissions: 0o700])
            try fileManager.copyItem(at: source, to: copy)
            guard fileManager.contentsEqual(atPath: source.path, andPath: copy.path) else {
                try fileManager.removeItem(at: directory)
                return nil
            }
            try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: copy.path)
            mediaRemoteLibraryCopy = copy
            return copy
        } catch {
            try? fileManager.removeItem(at: directory)
            return nil
        }
    }

    deinit {
        if let mediaRemoteLibraryCopy {
            try? FileManager.default.removeItem(at: mediaRemoteLibraryCopy.deletingLastPathComponent())
        }
    }

    func press(_ command: DesktopPlayerCommand, source: NowPlayingSource, pid: pid_t) {
        guard AXIsProcessTrusted(), let root = application(source, pid) else { return }
        // Consecutive commands target the same player's queue, even while its song label is changing.
        // QQ's play and pause menu titles both refer to the same toggle.
        let titles: [String] = switch command {
        case .toggle: play + pause
        case .previous: ["上一个", "上一首", "上一曲", "Previous", "Previous Track"]
        case .next: ["下一个", "下一首", "下一曲", "Next", "Next Track"]
        }
        let matches = playbackMenu(root).filter { titles.contains(string($0, "AXTitle")) }
        guard matches.count == 1, let item = matches.first, attribute(item, "AXEnabled") as? Bool == true else { return }
        AXUIElementPerformAction(item, kAXPressAction as CFString)
    }

    /// Seeks desktop players that expose a settable Accessibility playback `AXSlider` (e.g. NetEase Cloud Music).
    /// Returns `false` cleanly for clients whose custom playback bar exposes no settable slider (e.g. QQ Music macOS).
    func seek(to fraction: Double, duration: TimeInterval, source: NowPlayingSource, pid: pid_t) -> Bool {
        guard AXIsProcessTrusted(), let root = application(source, pid) else { return false }
        let clamped = min(max(fraction, 0), 1)
        var slider: AXUIElement?
        for window in children(root, "AXWindows") {
            switch source {
            case .netEase:
                slider = netEaseProgress(in: window)?.slider
            case .qqMusic:
                guard let bar = playbackBar(in: window) else { continue }
                slider = children(bar).first { string($0, "AXRole") == "AXSlider" && isAttributeSettable($0, kAXValueAttribute) }
            default:
                return false
            }
            if slider != nil { break }
        }
        guard let slider, isAttributeSettable(slider, kAXValueAttribute) else { return false }
        let minVal = numeric(slider, kAXMinValueAttribute) ?? 0
        let maxVal = numeric(slider, kAXMaxValueAttribute) ?? (duration > 0 ? duration : 1.0)
        guard maxVal > minVal else { return false }
        let target = minVal + clamped * (maxVal - minVal)
        return AXUIElementSetAttributeValue(slider, kAXValueAttribute as CFString, NSNumber(value: target)) == .success
    }

    private func application(_ source: NowPlayingSource, _ pid: pid_t) -> AXUIElement? {
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == source.bundleIdentifier else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.12)
        return root
    }

    private func snapshot(_ root: AXUIElement, _ source: NowPlayingSource, includeLyrics: Bool) -> NowPlayingTrack? {
        let windows = children(root, "AXWindows")
        var song: (title: String, artist: String)?
        var controls: [String] = []
        var timing: (elapsed: TimeInterval, duration: TimeInterval)?
        var timingSampledAt: Date?
        var canSeek = false
        var liveLyric: PlayerLyricCue?
        switch source {
        case .qqMusic:
            for window in windows {
                guard let bar = playbackBar(in: window) else { continue }
                let barChildren = children(bar)
                controls = barChildren.map { string($0, "AXDescription") }
                song = controls.lazy.compactMap { DesktopPlayerMetadata.song($0, source: .qqMusic) }.first
                if let song {
                    if includeLyrics { liveLyric = qqLyric(in: window, title: song.title) }
                    timing = qqClock(in: bar, window: window) ?? qqClock(in: bar, window: root)
                    timingSampledAt = Date()
                    canSeek = barChildren.contains { string($0, "AXRole") == "AXSlider" && isAttributeSettable($0, kAXValueAttribute) }
                    break
                }
            }
        case .netEase:
            for window in windows {
                song = DesktopPlayerMetadata.song(string(window, "AXTitle"), source: .netEase) ?? netEaseHeading(window)
                if song != nil {
                    if let progress = netEaseProgress(in: window) {
                        timing = progress.times
                        timingSampledAt = Date()
                        if let slider = progress.slider {
                            canSeek = isAttributeSettable(slider, kAXValueAttribute)
                        }
                    }
                    break
                }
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
                               title: song.title, artist: song.artist, duration: timing?.duration ?? 0,
                               elapsedAtSnapshot: timing?.elapsed ?? 0, snapshotDate: timingSampledAt ?? Date(),
                               isPlaying: hasPause, canSeek: canSeek, liveLyric: liveLyric)
    }

    /// QQ's album view hides the transport bar but exposes each visible lyric as styled static text.
    private func qqLyric(in window: AXUIElement, title: String) -> PlayerLyricCue? {
        let content = children(window)
        guard content.contains(where: { string($0, "AXRole") == "AXStaticText" && string($0, "AXValue") == title }),
              let scroll = content.first(where: { string($0, "AXRole") == "AXScrollArea" }),
              let table = children(scroll).first(where: { string($0, "AXRole") == "AXTable" }),
              let rows = attribute(table, "AXVisibleRows") as? [AXUIElement], rows.count <= 24 else { return nil }
        var range = CFRange(location: 0, length: 1)
        guard let firstCharacter = AXValueCreate(.cfRange, &range) else { return nil }
        var texts: [Int: String] = [:]
        var active: Int?
        for row in rows {
            guard let index = attribute(row, "AXIndex") as? Int,
                  let cell = children(row).first, let wrapper = children(cell).first, let label = children(wrapper).first,
                  string(label, "AXRole") == "AXStaticText" else { continue }
            let text = string(label, "AXValue")
            guard !text.isEmpty, text.utf8.count <= 2048 else { continue }
            texts[index] = text
            var value: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(label, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                             firstCharacter, &value) == .success,
                  let styled = value as? NSAttributedString, styled.length > 0,
                  let font = styled.attribute(.init("AXFont"), at: 0, effectiveRange: nil) as? [String: Any],
                  let name = font["AXFontName"] as? String, name.localizedCaseInsensitiveContains("bold") else { continue }
            guard active == nil else { return nil }
            active = index
        }
        guard let index = active, let text = texts[index] else { return nil }
        return PlayerLyricCue(index: index, text: text, previous: texts[index - 1], next: texts[index + 1])
    }

    /// QQ exposes its two time labels to AX hit testing, but omits them from AXChildren.
    /// Hit-testing `window` (instead of app `root`) continues reading timestamps even when QQ Music is minimized.
    private func qqClock(in bar: AXUIElement, window target: AXUIElement) -> (TimeInterval, TimeInterval)? {
        guard let value = attribute(bar, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &frame), frame.width > 0 else { return nil }
        func label(at x: CGFloat) -> TimeInterval? {
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(target, Float(x), Float(frame.maxY - frame.height * 0.26), &element) == .success,
                  let element, string(element, "AXRole") == "AXStaticText",
                  let parent = attribute(element, "AXParent"), CFEqual(parent, bar) else { return nil }
            return DesktopPlayerMetadata.clock(string(element, "AXValue"))
        }
        for inset in [frame.width * 0.17, 138, frame.width * 0.23] {
            if let elapsed = label(at: frame.midX - inset), let total = label(at: frame.midX + inset),
               total > 0, elapsed <= total { return (elapsed, total) }
        }
        return nil
    }

    private func netEaseProgress(in window: AXUIElement) -> (times: (TimeInterval, TimeInterval), slider: AXUIElement?)? {
        // WebKit can expose the time pair as one text value or as siblings of the progress slider.
        // Skip playlists and never interpret a volume percentage as a position.
        var pending = [window]
        let deadline = ContinuousClock.now + .milliseconds(80)
        var visited = 0
        while let node = pending.popLast(), visited < 80, ContinuousClock.now < deadline {
            visited += 1
            let role = string(node, "AXRole")
            if ["AXTable", "AXOutline", "AXList", "AXRow"].contains(role) { continue }
            if role == "AXSlider" {
                for key in ["AXValueDescription", "AXValue"] {
                    if let times = DesktopPlayerMetadata.playbackTimes(string(node, key)) { return (times, node) }
                }
                if let parent = element(node, "AXParent") {
                    let labels = children(parent).filter { string($0, "AXRole") == "AXStaticText" }
                    let clocks = labels.map { string($0, "AXValue") }.filter { DesktopPlayerMetadata.clock($0) != nil }
                    if clocks.count == 2, let times = DesktopPlayerMetadata.playbackTimes(clocks.joined(separator: "/")) { return (times, node) }
                }
            } else if role == "AXStaticText" {
                if let times = DesktopPlayerMetadata.playbackTimes(string(node, "AXValue")) { return (times, nil) }
            } else {
                pending.append(contentsOf: children(node).suffix(24))
            }
        }
        return nil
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
        guard let menuBar = element(root, "AXMenuBar") else { return [] }
        let names = ["播放控制", "播放", "控制", "Controls", "Playback", "Player"]
        guard let item = children(menuBar).first(where: { names.contains(string($0, "AXTitle")) }),
              let menu = children(item).first else { return [] }
        return children(menu)
    }

    private func playbackBar(in window: AXUIElement) -> AXUIElement? {
        children(window).first { ["播放控制栏", "Playback controls"].contains(string($0, "AXDescription")) }
    }

    private func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func children(_ element: AXUIElement, _ key: String = "AXChildren") -> [AXUIElement] {
        attribute(element, key) as? [AXUIElement] ?? []
    }

    private func string(_ element: AXUIElement, _ key: String) -> String {
        attribute(element, key) as? String ?? ""
    }

    private func numeric(_ element: AXUIElement, _ key: String) -> Double? {
        let value = attribute(element, key)
        let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    private func isAttributeSettable(_ element: AXUIElement, _ key: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, key as CFString, &settable) == .success && settable.boolValue
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
}
