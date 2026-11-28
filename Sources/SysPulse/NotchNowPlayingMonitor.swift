import AppKit
import Foundation
import SysPulseCore

@MainActor
final class NotchNowPlayingMonitor {
    var onTrackChanged: ((NowPlayingTrack?, NSImage?, NSColor?) -> Void)?

    private var isRunning = false
    private var musicObserver: NSObjectProtocol?
    private var spotifyObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var currentTrack: NowPlayingTrack?
    private var currentArtwork: NSImage?
    private var currentTint: NSColor?
    private var enrichTask: Task<Void, Never>?
    private var pauseTuckTask: Task<Void, Never>?
    private let urlSession: URLSession
    private var desktopSessions: [NowPlayingSource: pid_t] = [:]
    private var desktopSnapshots: [NowPlayingSource: NowPlayingTrack] = [:]
    private var desktopRead: Task<Void, Never>?
    private var launchObserver: NSObjectProtocol?
    private let desktopReader = DesktopPlayerReader()

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 6
        cfg.urlCache = nil
        cfg.httpCookieAcceptPolicy = .never
        self.urlSession = URLSession(configuration: cfg)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let dnc = DistributedNotificationCenter.default()
        musicObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let snapshot = Self.extractSendablePayload(note.userInfo)
            MainActor.assumeIsolated {
                self?.handleDistributedNotification(source: .appleMusic, payload: snapshot)
            }
        }

        spotifyObserver = dnc.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let snapshot = Self.extractSendablePayload(note.userInfo)
            MainActor.assumeIsolated {
                self?.handleDistributedNotification(source: .spotify, payload: snapshot)
            }
        }

        for source in [NowPlayingSource.qqMusic, .netEase] {
            desktopSessions[source] = NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).first?.processIdentifier
        }
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let source = [NowPlayingSource.qqMusic, .netEase].first(where: { $0.bundleIdentifier == app.bundleIdentifier }) else { return }
            MainActor.assumeIsolated { self?.desktopSessions[source] = app.processIdentifier }
        }
        sampleDesktopPlayers()
        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, let bid else { return }
                if let source = self.desktopSessions.keys.first(where: { $0.bundleIdentifier == bid }) {
                    self.desktopSessions[source] = nil
                    self.desktopSnapshots[source] = nil
                }
                guard self.currentTrack?.source.bundleIdentifier == bid else { return }
                self.clearTrack()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        let dnc = DistributedNotificationCenter.default()
        if let obs = musicObserver { dnc.removeObserver(obs); musicObserver = nil }
        if let obs = spotifyObserver { dnc.removeObserver(obs); spotifyObserver = nil }
        if let obs = terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            terminateObserver = nil
        }
        if let launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(launchObserver) }
        launchObserver = nil
        desktopRead?.cancel()
        desktopRead = nil
        desktopSessions.removeAll()
        desktopSnapshots.removeAll()
        clearTrack(notify: false)
    }

    func sampleDesktopPlayers() {
        guard isRunning, desktopRead == nil, !desktopSessions.isEmpty else { return }
        let sessions = desktopSessions
        desktopRead = Task { [weak self, desktopReader] in
            let readings = await desktopReader.read(sessions)
            guard !Task.isCancelled, let self, isRunning else { return }
            desktopRead = nil
            for source in [NowPlayingSource.qqMusic, .netEase] where sessions[source] != nil && sessions[source] == desktopSessions[source] {
                let previous = desktopSnapshots[source]
                let reading = readings[source]
                desktopSnapshots[source] = reading
                guard let reading else {
                    if currentTrack?.source == source { clearTrack() }
                    continue
                }
                let changed = previous?.trackID != reading.trackID || previous?.isPlaying != reading.isPlaying
                guard changed || (currentTrack == nil && reading.isPlaying) else { continue }
                guard reading.isPlaying || currentTrack?.source == source else { continue }
                accept(reading)
            }
        }
    }

    private func desktopControl(_ command: DesktopPlayerCommand, track: NowPlayingTrack) {
        guard let pid = desktopSessions[track.source] else { return }
        Task { [weak self, desktopReader] in
            await desktopReader.press(command, for: track, pid: pid)
            self?.sampleDesktopPlayers()
        }
    }

    // MARK: - Playback Controls (Official AppleEvents, Only If Source App Is Running)

    func togglePlayPause() {
        guard let track = currentTrack, isAppRunning(track.source.bundleIdentifier) else { return }
        if track.source.usesAccessibility { desktopControl(.toggle, track: track); return }
        let nextPlaying = !track.isPlaying
        let updated = track.updating(isPlaying: nextPlaying, snapshotDate: Date())
        currentTrack = updated
        schedulePauseTuckIfNeeded(for: updated)
        onTrackChanged?(updated, currentArtwork, currentTint)

        runAppleScriptFireAndForget(#"tell application id "\#(track.source.bundleIdentifier)" to playpause"#)
    }

    func nextTrack() { skip(.next) }
    func previousTrack() { skip(.previous) }

    private func skip(_ direction: DesktopPlayerCommand) {
        guard let track = currentTrack, isAppRunning(track.source.bundleIdentifier) else { return }
        if track.source.usesAccessibility {
            desktopControl(direction, track: track)
        } else {
            let action = direction == .next ? "next track" : "previous track"
            runAppleScriptFireAndForget(#"tell application id "\#(track.source.bundleIdentifier)" to \#(action)"#)
        }
    }

    func seek(to fraction: Double) {
        guard let track = currentTrack, !track.source.usesAccessibility, track.duration > 1.0, isAppRunning(track.source.bundleIdentifier) else { return }
        let clamped = min(max(fraction, 0), 1)
        let targetSeconds = clamped * track.duration
        let updated = track.updating(elapsed: targetSeconds, snapshotDate: Date())
        currentTrack = updated
        onTrackChanged?(updated, currentArtwork, currentTint)

        let formatted = String(format: "%.2f", targetSeconds)
        runAppleScriptFireAndForget(#"tell application id "\#(track.source.bundleIdentifier)" to set player position to \#(formatted)"#)
    }

    func openSourceApp() {
        guard let source = currentTrack?.source,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else {
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - Notification Ingestion & On-Demand Metadata Enrichment

    private struct SendableNotificationPayload: Sendable {
        var strings: [String: String] = [:]
        var doubles: [String: Double] = [:]

        var asUserInfo: [AnyHashable: Any] {
            var out: [AnyHashable: Any] = [:]
            for (k, v) in strings { out[k] = v }
            for (k, v) in doubles { out[k] = v }
            return out
        }
    }

    private nonisolated static func extractSendablePayload(_ userInfo: [AnyHashable: Any]?) -> SendableNotificationPayload {
        var out = SendableNotificationPayload()
        guard let userInfo else { return out }
        let stringKeys = ["Player State", "Name", "Artist", "Album", "Track ID", "Artwork URL"]
        for key in stringKeys {
            if let s = userInfo[key] as? String {
                out.strings[key] = s
            }
        }
        if let pidNum = userInfo["PersistentID"] as? NSNumber {
            out.strings["PersistentID"] = "\(pidNum.int64Value)"
        } else if let pidStr = userInfo["PersistentID"] as? String {
            out.strings["PersistentID"] = pidStr
        }
        let numberKeys = ["Total Time", "Duration", "Playback Position"]
        for key in numberKeys {
            if let d = userInfo[key] as? Double {
                out.doubles[key] = d
            } else if let n = userInfo[key] as? NSNumber {
                out.doubles[key] = n.doubleValue
            } else if let s = userInfo[key] as? String, let d = Double(s) {
                out.doubles[key] = d
            }
        }
        return out
    }

    private func handleDistributedNotification(source: NowPlayingSource, payload: SendableNotificationPayload) {
        guard isRunning else { return }
        let userInfo = payload.asUserInfo
        let now = Date()
        let outcome: NowPlayingNotificationParser.ParseOutcome = switch source {
        case .qqMusic, .netEase: .ignored
        case .appleMusic:
            NowPlayingNotificationParser.parseAppleMusic(userInfo: userInfo, now: now, previousTrack: currentTrack)
        case .spotify:
            NowPlayingNotificationParser.parseSpotify(userInfo: userInfo, now: now, previousTrack: currentTrack)
        }

        switch outcome {
        case .ignored:
            return
        case .stopped:
            if currentTrack?.source == source {
                clearTrack()
            }
        case .track(let track):
            guard track.isPlaying || currentTrack == nil || currentTrack?.source == source else { return }
            accept(track)
        }
    }

    private func accept(_ track: NowPlayingTrack) {
        let changed = currentTrack?.trackID != track.trackID || currentTrack?.source != track.source
        if changed {
            enrichTask?.cancel()
            currentArtwork = nil
            currentTint = Self.defaultTint(for: track.source)
        }
        currentTrack = track
        schedulePauseTuckIfNeeded(for: track)
        onTrackChanged?(track, currentArtwork, currentTint)
        if !track.source.usesAccessibility && (changed || currentArtwork == nil) { enrichMetadata(for: track) }
    }

    private func schedulePauseTuckIfNeeded(for track: NowPlayingTrack) {
        pauseTuckTask?.cancel()
        pauseTuckTask = nil
        guard !track.isPlaying else { return }
        let trackID = track.trackID
        pauseTuckTask = Task { [weak self] in
            // Keep paused track accessible briefly, then tuck back to 0-frame idle automatically.
            try? await Task.sleep(for: .seconds(28))
            guard !Task.isCancelled, let self, self.isRunning,
                  let cur = self.currentTrack, cur.trackID == trackID, !cur.isPlaying else { return }
            self.clearTrack()
        }
    }

    private func clearTrack(notify: Bool = true) {
        enrichTask?.cancel()
        enrichTask = nil
        pauseTuckTask?.cancel()
        pauseTuckTask = nil
        currentTrack = nil
        currentArtwork = nil
        currentTint = nil
        if notify {
            onTrackChanged?(nil, nil, nil)
        }
    }

    private func enrichMetadata(for track: NowPlayingTrack) {
        enrichTask?.cancel()
        let expectedID = track.trackID
        let source = track.source
        let artworkURL = track.artworkURL
        let session = urlSession

        enrichTask = Task { [weak self] in
            // Fetch real playback position & cover art once per track change without blocking UI.
            var fetchedPos: TimeInterval?
            var fetchedArt: NSImage?

            if source == .appleMusic {
                let result = await Self.queryAppleMusicPositionAndArtwork()
                fetchedPos = result.position
                fetchedArt = result.artwork
            } else if source == .spotify {
                let result = await Self.querySpotifyPositionAndArtworkURL()
                fetchedPos = result.position
                if let url = result.artworkURL ?? artworkURL, url.scheme == "https" {
                    fetchedArt = await Self.downloadArtwork(url: url, session: session)
                }
            }

            guard !Task.isCancelled, let self, self.isRunning,
                  var cur = self.currentTrack, cur.trackID == expectedID else { return }

            var changed = false
            if let pos = fetchedPos, pos.isFinite, pos >= 0 {
                cur = cur.updating(elapsed: pos, snapshotDate: Date())
                self.currentTrack = cur
                changed = true
            }
            if let art = fetchedArt {
                self.currentArtwork = art
                self.currentTint = Self.extractAccentColor(from: art) ?? Self.defaultTint(for: source)
                changed = true
            }
            if changed {
                self.onTrackChanged?(cur, self.currentArtwork, self.currentTint)
            }
        }
    }

    private func isAppRunning(_ bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    private func runAppleScriptFireAndForget(_ script: String) {
        Task.detached(priority: .userInitiated) {
            _ = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.5, maxOutputBytes: 4096)
        }
    }

    private nonisolated static func queryAppleMusicPositionAndArtwork() async -> (position: TimeInterval?, artwork: NSImage?) {
        let tempPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("syspulse-am-art-\(UUID().uuidString).dat")
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let script = """
        tell application id "com.apple.Music"
            if player state is stopped then return ""
            set posVal to player position
            try
                if (count of artworks of current track) > 0 then
                    set rawData to raw data of artwork 1 of current track
                    set fRef to open for access POSIX file "\(tempPath)" with write permission
                    set eof fRef to 0
                    write rawData to fRef
                    close access fRef
                end if
            end try
            return (posVal as string)
        end tell
        """
        let res = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.8, maxOutputBytes: 1024)
        let ok = (res.exitCode == 0 && !res.timedOut && !res.cancelled)
        let pos = ok ? Double(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        var image: NSImage?
        if let data = try? Data(contentsOf: URL(fileURLWithPath: tempPath)),
           data.count > 64 && data.count <= 4 * 1024 * 1024,
           let rawImg = NSImage(data: data) {
            image = downscaleArtwork(rawImg, maxSide: 128)
        }
        return (pos, image)
    }

    private nonisolated static func querySpotifyPositionAndArtworkURL() async -> (position: TimeInterval?, artworkURL: URL?) {
        let script = """
        tell application id "com.spotify.client"
            if player state is stopped then return ""
            set posVal to player position
            set artUrl to artwork url of current track
            return (posVal as string) & "|" & artUrl
        end tell
        """
        let res = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.8, maxOutputBytes: 4096)
        guard res.exitCode == 0 && !res.timedOut && !res.cancelled else { return (nil, nil) }
        let parts = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|", maxSplits: 1)
        let pos = parts.first.flatMap { Double($0) }
        let url = parts.count > 1 ? URL(string: String(parts[1])) : nil
        return (pos, url)
    }

    private nonisolated static func downloadArtwork(url: URL, session: URLSession) async -> NSImage? {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              data.count > 64 && data.count <= 1024 * 1024,
              let raw = NSImage(data: data) else {
            return nil
        }
        return downscaleArtwork(raw, maxSide: 128)
    }

    private nonisolated static func downscaleArtwork(_ image: NSImage, maxSide: CGFloat) -> NSImage {
        let target = NSSize(width: maxSide, height: maxSide)
        let out = NSImage(size: target)
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        let src = image.size
        if src.width > 0 && src.height > 0 {
            let scale = max(target.width / src.width, target.height / src.height)
            let w = src.width * scale
            let h = src.height * scale
            image.draw(in: NSRect(x: (target.width - w) * 0.5, y: (target.height - h) * 0.5, width: w, height: h))
        }
        out.unlockFocus()
        return out
    }

    private nonisolated static func defaultTint(for source: NowPlayingSource) -> NSColor {
        switch source {
        case .qqMusic: return .systemGreen
        case .netEase: return .systemRed
        case .appleMusic: return NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        case .spotify: return NSColor(red: 0.18, green: 0.84, blue: 0.44, alpha: 1.0)
        }
    }

    /// Lightweight average vibrant-pixel sampler on an 8x8 downsampled bitmap so the spectrum and glow harmonize with the cover.
    nonisolated static func extractAccentColor(from image: NSImage) -> NSColor? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let dim = 8
        var pixels = [UInt8](repeating: 0, count: dim * dim * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        var bestScore: CGFloat = -1
        var bestR: CGFloat = 0.95
        var bestG: CGFloat = 0.38
        var bestB: CGFloat = 0.52
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = CGFloat(pixels[i]) / 255.0
            let g = CGFloat(pixels[i + 1]) / 255.0
            let b = CGFloat(pixels[i + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0.01 ? (maxC - minC) / maxC : 0
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let score = sat * 1.4 + (1.0 - abs(lum - 0.58)) * 0.6
            if lum > 0.24 && score > bestScore {
                bestScore = score
                bestR = r; bestG = g; bestB = b
            }
        }
        guard bestScore > 0 else { return nil }
        // Lift brightness slightly so it stays legible against pure black Notch surfaces.
        let lifted = NSColor(red: min(1, bestR * 1.15 + 0.08), green: min(1, bestG * 1.15 + 0.08), blue: min(1, bestB * 1.15 + 0.08), alpha: 1.0)
        return lifted
    }
}
