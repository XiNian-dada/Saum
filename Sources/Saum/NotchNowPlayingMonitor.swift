import AppKit
import Foundation
import SaumCore

/// Event-driven Now Playing coordinator unifying Apple Music, Spotify, and desktop Chinese music players
/// (QQ Music / NetEase / Kugou / Kuwo via `DesktopPlayerReader` AX inspection + distributed notifications).
///
/// Architecture & Troubleshooting:
/// - `NotchNowPlayingMonitor.swift`: Track state acceptance, lyric-clock fallback, and cover-art/tint enrichment.
/// - `+TransportAndObservers.swift`: DistributedNotification observers, transport commands (play/pause/next/seek),
///   and windowless background-player probing.
/// - Progress bar jumps after seek or pause: inspect elapsed snapshot gating and `desktopClockCalibrator`.
@MainActor
final class NotchNowPlayingMonitor {
    static let pauseTuckDelay: Duration = .seconds(12)

    var onTrackChanged: ((NowPlayingTrack?, NSImage?, NSColor?) -> Void)?
    var isCardExpanded: (() -> Bool)?

    var shouldReadDesktopLyrics: (() -> Bool)?
    private var lyricTimeline: (id: String, timeline: PlayerLyricTimeline)?

    func setLyricTimeline(_ timeline: PlayerLyricTimeline, for id: String) {
        guard currentTrack?.trackID == id, shouldReadDesktopLyrics?() == true else { return }
        lyricTimeline = (id, timeline)
        if let cur = currentTrack, cur.duration == 0 {
            if let est = timeline.provisionalElapsed(for: cur) {
                accept(cur.updating(
                    elapsed: est,
                    snapshotDate: cur.snapshotDate,
                    duration: timeline.duration,
                    usesLyricClock: true
                ))
            } else {
                sampleDesktopPlayers()
            }
        }
    }

    var isRunning = false {
        didSet {
            guard oldValue != isRunning else { return }
            updateDesktopActivationObserver()
        }
    }
    var musicObserver: NSObjectProtocol?
    var spotifyObserver: NSObjectProtocol?
    var terminateObserver: NSObjectProtocol?
    var currentTrack: NowPlayingTrack?
    var currentArtwork: NSImage?
    var currentTint: NSColor?
    private var enrichTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var positionGate = NowPlayingPositionGate()
    private var pauseTuckTask: Task<Void, Never>?
    private let urlSession: URLSession
    var desktopSessions: [NowPlayingSource: pid_t] = [:]
    var desktopSnapshots: [NowPlayingSource: NowPlayingTrack] = [:]
    var windowlessDesktopSources: Set<NowPlayingSource> = []
    var desktopClockCalibrator = DesktopClockCalibrator()
    var missingDesktopSince: [NowPlayingSource: Date] = [:]
    var desktopRead: Task<Void, Never>?
    var desktopFallbackRetry: Task<Void, Never>?
    var launchObserver: NSObjectProtocol?
    private var desktopActivationObserver: NSObjectProtocol?
    let desktopReader = DesktopPlayerReader()
    private let coverCache = LRUCache<URL, NSImage>(capacity: 16)
    var desktopArtworkEnabled = false {
        didSet {
            guard oldValue != desktopArtworkEnabled, let track = currentTrack, track.source.usesAccessibility else { return }
            if desktopArtworkEnabled {
                enrichMetadata(for: track)
            } else {
                enrichTask?.cancel()
                currentArtwork = nil
                currentTint = Self.defaultTint(for: track.source)
                onTrackChanged?(track, nil, currentTint)
            }
        }
    }
    var commandConfirmation: Task<Void, Never>?
    var mediaKeyConfirmation: Task<Void, Never>?
    var mediaKeyMonitor: Any?
    var eventRefresh: Task<Void, Never>?
    var desktopObservers: [pid_t: AXObserver] = [:]
    var baselineTasks: [NowPlayingSource: Task<Void, Never>] = [:]
    var baselineGate = NowPlayingBaselineGate()

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 6
        cfg.urlCache = nil
        cfg.httpCookieAcceptPolicy = .never
        self.urlSession = URLSession(configuration: cfg)
    }

    private func updateDesktopActivationObserver() {
        let center = NSWorkspace.shared.notificationCenter
        if let desktopActivationObserver { center.removeObserver(desktopActivationObserver) }
        desktopActivationObserver = nil
        guard isRunning else { return }
        desktopActivationObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == NowPlayingSource.qqMusic.bundleIdentifier else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.desktopSessions[.qqMusic] == pid else { return }
                Task { [weak self, desktopReader = self.desktopReader] in
                    await desktopReader.invalidateWindowlessQQSample(for: pid)
                    guard let self, self.isRunning, self.desktopSessions[.qqMusic] == pid else { return }
                    self.desktopFallbackRetry?.cancel()
                    self.desktopFallbackRetry = nil
                    self.sampleDesktopPlayers()
                }
            }
        }
    }

    func sampleDesktopPlayers() {
        guard isRunning, desktopRead == nil, !desktopSessions.isEmpty else { return }
        let sessions = desktopSessions
        let previousTracks = desktopSnapshots
        for pid in sessions.values { observeDesktopPlayer(pid) }
        let includeLyrics = shouldReadDesktopLyrics?() == true
        desktopRead = Task { [weak self, desktopReader, positionGate] in
            let readings = await desktopReader.readRetainingWindowlessQQ(
                sessions,
                includeLyrics: includeLyrics,
                previousTracks: previousTracks
            )
            guard !Task.isCancelled, let self, isRunning else { return }
            desktopRead = nil
            windowlessDesktopSources = readings.windowlessSources
            for source in [NowPlayingSource.qqMusic, .netEase] where sessions[source] != nil && sessions[source] == desktopSessions[source] {
                guard self.positionGate.accepts(read: positionGate, for: source) else { continue }
                let previous = desktopSnapshots[source]
                let reading = readings.tracks[source]
                guard let reading else {
                    // QQ can temporarily remove its entire bar while buffering the next song.
                    let firstMiss = missingDesktopSince[source] ?? Date()
                    missingDesktopSince[source] = firstMiss
                    if Date().timeIntervalSince(firstMiss) >= 5 {
                        desktopSnapshots[source] = nil
                        desktopClockCalibrator.reset(source: source)
                        if currentTrack?.source == source { clearTrack() }
                    }
                    continue
                }
                missingDesktopSince[source] = nil
                desktopSnapshots[source] = reading
                let changed = previous?.trackID != reading.trackID
                    || previous?.isPlaying != reading.isPlaying
                    || previous?.playbackRate != reading.playbackRate
                    || previous?.canSeek != reading.canSeek
                    || previous?.liveLyric != reading.liveLyric
                let active = currentTrack
                let isSameActive = active?.trackID == reading.trackID
                if readings.windowlessSources.contains(source), let active, isSameActive {
                    if !reading.isPlaying, !active.isPlaying { continue }
                    let timeline = lyricTimeline.flatMap { $0.id == reading.trackID ? $0.timeline : nil }
                    let duration = max(active.duration, reading.duration, timeline?.duration ?? 0)
                    let retained: NowPlayingTrack
                    if duration > 0 {
                        retained = active.updating(
                            isPlaying: reading.isPlaying,
                            elapsed: readings.mediaRemoteSources.contains(source)
                                ? reading.elapsedAtSnapshot
                                : active.estimatedElapsed(at: reading.snapshotDate),
                            snapshotDate: reading.snapshotDate,
                            duration: duration,
                            liveLyric: .some(nil),
                            usesLyricClock: active.usesLyricClock || active.duration == 0
                        )
                    } else {
                        // If no independent lyric timeline is available, retain QQ's last live line
                        // rather than replacing it with an empty surface while its own window is hidden.
                        retained = active.updating(
                            isPlaying: reading.isPlaying,
                            snapshotDate: reading.snapshotDate,
                            liveLyric: .some(active.liveLyric)
                        )
                    }
                    desktopSnapshots[source] = retained
                    accept(retained)
                    continue
                }
                let isMediaRemote = readings.mediaRemoteSources.contains(source)
                let calibration: DesktopClockCalibrator.Calibration?
                if isMediaRemote {
                    desktopClockCalibrator.reset(source: source)
                    calibration = nil
                } else {
                    calibration = desktopClockCalibrator.evaluate(
                        source: source,
                        trackID: reading.trackID,
                        rawElapsed: reading.elapsedAtSnapshot,
                        duration: reading.duration,
                        isPlaying: reading.isPlaying,
                        currentEstimatedElapsed: isSameActive ? active?.estimatedElapsed(at: reading.snapshotDate) : nil,
                        sampledAt: reading.snapshotDate
                    )
                }
                let cueElapsed: TimeInterval? = if reading.duration == 0, let lyricTimeline, lyricTimeline.id == reading.trackID {
                    lyricTimeline.timeline.elapsed(previous: previous, current: reading)
                } else { nil }
                let provisionalElapsed: TimeInterval? = if reading.duration == 0,
                                                           cueElapsed == nil,
                                                           let lyricTimeline,
                                                           lyricTimeline.id == reading.trackID,
                                                           (active == nil || !isSameActive || active?.duration == 0
                                                            || (active?.usesLyricClock == true && previous?.liveLyric?.index != reading.liveLyric?.index)) {
                    lyricTimeline.timeline.provisionalElapsed(for: reading)
                } else { nil }
                let correctedClock = isSameActive && reading.duration > 0
                    && (active?.duration != reading.duration || active?.usesLyricClock == true || calibration?.shouldSnap == true)
                guard changed || correctedClock || provisionalElapsed != nil || (active == nil && reading.isPlaying) else { continue }
                guard reading.isPlaying || currentTrack?.source == source else { continue }
                if let anchoredElapsed = cueElapsed ?? provisionalElapsed,
                   let lyricTimeline,
                   (!isSameActive || active?.duration == 0 || active?.usesLyricClock == true) {
                    accept(reading.updating(
                        elapsed: anchoredElapsed,
                        snapshotDate: reading.snapshotDate,
                        album: isSameActive ? active?.album : nil,
                        duration: lyricTimeline.timeline.duration,
                        usesLyricClock: true
                    ))
                } else if reading.duration == 0, let active, isSameActive, active.duration > 0,
                          !active.usesLyricClock || (reading.liveLyric != nil && previous?.liveLyric?.index == reading.liveLyric?.index) {
                    accept(active.updating(isPlaying: reading.isPlaying, snapshotDate: reading.snapshotDate,
                                           canSeek: reading.canSeek, liveLyric: .some(reading.liveLyric)))
                } else {
                    let calibratedElapsed = isMediaRemote
                        ? reading.elapsedAtSnapshot
                        : (reading.duration > 0 ? calibration?.elapsed ?? reading.elapsedAtSnapshot : reading.elapsedAtSnapshot)
                    let preservedAlbum = (isSameActive && !(active?.album.isEmpty ?? true)) ? active?.album : nil
                    accept(reading.updating(
                        elapsed: calibratedElapsed,
                        snapshotDate: reading.snapshotDate,
                        album: preservedAlbum,
                        canSeek: reading.canSeek
                    ))
                }
            }
            if readings.windowlessSources.contains(.qqMusic), currentTrack?.source == .qqMusic {
                scheduleDesktopFallbackRetry()
            } else {
                desktopFallbackRetry?.cancel()
                desktopFallbackRetry = nil
            }
        }
    }

    func acceptTransportTrack(_ track: NowPlayingTrack) { accept(track) }

    nonisolated func handleObserverNotification(source: NowPlayingSource, userInfo: [AnyHashable: Any]?) {
        let payload = Self.extractSendablePayload(userInfo)
        MainActor.assumeIsolated {
            self.handleDistributedNotification(source: source, payload: payload)
        }
    }

    func queryBaselineForObserver(source: NowPlayingSource) async -> NowPlayingNotificationParser.ParseOutcome {
        await Self.queryPlaybackBaseline(source: source)
    }

    func schedulePauseTuckForTransport(_ track: NowPlayingTrack) {
        schedulePauseTuckIfNeeded(for: track)
    }

    func clearTrackForTransport(notify: Bool = true) {
        clearTrack(notify: notify)
    }

    func isAppRunningForTransport(_ bundleID: String) -> Bool {
        isAppRunning(bundleID)
    }

    func runAppleScriptForTransport(_ script: String) {
        runAppleScriptFireAndForget(script)
    }

    func seek(to fraction: Double) {
        guard fraction.isFinite, let track = currentTrack, track.canSeek, track.duration > 1.0,
              !track.source.usesAccessibility || desktopSessions[track.source] != nil,
              isAppRunning(track.source.bundleIdentifier) else { return }
        let clamped = min(max(fraction, 0), 1)
        let targetSeconds = clamped * track.duration
        let updated = track.updating(elapsed: targetSeconds, snapshotDate: Date())
        seekTask?.cancel()
        positionGate.beginSeek(for: track.source)
        currentTrack = updated
        onTrackChanged?(updated, currentArtwork, currentTint)

        let pid = desktopSessions[track.source]
        seekTask = Task { [weak self, desktopReader] in
            guard !Task.isCancelled else { return }
            let succeeded: Bool
            if let pid {
                succeeded = await desktopReader.seek(to: clamped, duration: track.duration, source: track.source, pid: pid)
                if track.source == .qqMusic { await desktopReader.invalidateWindowlessQQSample(for: pid) }
                // The player's displayed integer clock can lag the AX write by several frames.
                try? await Task.sleep(for: .milliseconds(120))
            } else {
                let formatted = String(format: "%.2f", targetSeconds)
                let script = #"tell application id "\#(track.source.bundleIdentifier)" to set player position to \#(formatted)"#
                let result = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.5, maxOutputBytes: 4096)
                succeeded = result.exitCode == 0 && !result.timedOut && !result.cancelled
            }
            guard !Task.isCancelled, let self, isRunning, let currentTrack else { return }
            positionGate.finishSeek()
            seekTask = nil
            if !succeeded {
                let now = Date()
                let restored = currentTrack.updating(elapsed: track.estimatedElapsed(at: now), snapshotDate: now)
                self.currentTrack = restored
                onTrackChanged?(restored, currentArtwork, currentTint)
            }
            if pid != nil { sampleDesktopPlayers() }
        }
    }

    private func cancelSeek() {
        seekTask?.cancel()
        seekTask = nil
        positionGate.finishSeek()
    }

    /// Re-arms the pause-tuck grace countdown when the user collapses an open music card while paused.
    func armPauseTuckIfPaused() {
        guard isRunning, let track = currentTrack, !track.isPlaying else { return }
        schedulePauseTuckIfNeeded(for: track)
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
        if source == .appleMusic || source == .spotify {
            baselineGate.noteUpdate(for: source)
            baselineTasks[source]?.cancel()
            baselineTasks[source] = nil
        }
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
            if positionGate.isSeeking(source), let currentTrack, currentTrack.trackID == track.trackID {
                accept(track.updating(elapsed: currentTrack.estimatedElapsed(at: now), snapshotDate: now))
            } else {
                accept(track)
            }
        }
    }

    private nonisolated static func queryPlaybackBaseline(source: NowPlayingSource) async -> NowPlayingNotificationParser.ParseOutcome {
        let script: String
        switch source {
        case .appleMusic:
            script = """
            try {
              var app = Application("com.apple.Music")
              if (!app.running()) { "unavailable" }
              else {
                var s = String(app.playerState())
                if (s === "stopped") { "stopped" }
                else {
                  var t = app.currentTrack()
                  [s, t.name(), t.artist(), t.album(), t.persistentID(), t.duration(), app.playerPosition()].join("\\t")
                }
              }
            } catch (e) { "unavailable" }
            """
        case .spotify:
            script = """
            try {
              var app = Application("com.spotify.client")
              if (!app.running()) { "unavailable" }
              else {
                var s = String(app.playerState())
                if (s === "stopped") { "stopped" }
                else {
                  var t = app.currentTrack()
                  [s, t.name(), t.artist(), t.album(), t.id(), t.duration(), app.playerPosition()].join("\\t")
                }
              }
            } catch (e) { "unavailable" }
            """
        default: return .ignored
        }
        let result = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-l", "JavaScript", "-e", script], timeout: 2, maxOutputBytes: 2048)
        guard result.exitCode == 0, !result.timedOut, !result.cancelled else { return .ignored }
        return NowPlayingBaselineGate.parseBaselineOutput(source: source, stdout: result.stdout)
    }

    private func accept(_ track: NowPlayingTrack) {
        let changed = currentTrack?.trackID != track.trackID || currentTrack?.source != track.source
        let receivedDuration = (currentTrack?.duration ?? 0) == 0 && track.duration > 0
        let willFetchArtwork = track.source.usesAccessibility
            ? (desktopArtworkEnabled && (changed || (receivedDuration && currentArtwork == nil && enrichTask == nil)))
            : (changed || currentArtwork == nil)
        if changed {
            cancelSeek()
            lyricTimeline = nil
            enrichTask?.cancel()
            enrichTask = nil
            currentArtwork = nil
            // Never flash neon player-default green while the next album cover is loading:
            // preserve the previous album accent until the new cover confirms (or use neutral platinum on first track).
            if willFetchArtwork {
                if currentTint == nil {
                    currentTint = Self.neutralLoadingTint
                }
            } else {
                currentTint = Self.defaultTint(for: track.source)
            }
        }
        currentTrack = track
        schedulePauseTuckIfNeeded(for: track)
        onTrackChanged?(track, currentArtwork, currentTint)
        if willFetchArtwork {
            enrichMetadata(for: track)
        }
    }

    private func schedulePauseTuckIfNeeded(for track: NowPlayingTrack) {
        pauseTuckTask?.cancel()
        pauseTuckTask = nil
        guard !track.isPlaying else { return }
        let trackID = track.trackID
        pauseTuckTask = Task { [weak self] in
            // Keep paused track gently accessible on the resting ears for a brief grace window,
            // then tuck smoothly back to 0-frame idle (and yield immediately if user is still viewing the open card).
            try? await Task.sleep(for: Self.pauseTuckDelay)
            guard !Task.isCancelled, let self, self.isRunning,
                  let cur = self.currentTrack, cur.trackID == trackID, !cur.isPlaying else { return }
            if self.isCardExpanded?() == true { return }
            self.clearTrack()
        }
    }

    private func clearTrack(notify: Bool = true) {
        cancelSeek()
        enrichTask?.cancel()
        enrichTask = nil
        pauseTuckTask?.cancel()
        pauseTuckTask = nil
        currentTrack = nil
        lyricTimeline = nil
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

        enrichTask = Task { [weak self, positionGate] in
            var fetchedArt: NSImage?
            var fetchedAlbum: String?

            if source == .appleMusic {
                let result = await Self.queryAppleMusicPositionAndArtwork()
                self?.applyPosition(result.position, requestedFor: track, read: positionGate)
                fetchedArt = result.artwork
            } else if source == .spotify {
                let result = await Self.querySpotifyPositionAndArtworkURL()
                guard !Task.isCancelled else { return }
                self?.applyPosition(result.position, requestedFor: track, read: positionGate)
                if let url = result.artworkURL ?? artworkURL, url.scheme == "https" {
                    fetchedArt = await Self.downloadArtwork(url: url, session: session)
                }
            }

            if source.usesAccessibility, let record = try? await DesktopMusicCatalog.shared.recording(for: track) {
                guard !Task.isCancelled else { return }
                fetchedAlbum = record.album
                if let url = record.artwork {
                    if let cached = self?.coverCache.get(url) { fetchedArt = cached }
                    else if let image = await Self.downloadArtwork(url: url, session: session) {
                        self?.coverCache.set(url, value: image)
                        fetchedArt = image
                    }
                }
            }

            guard !Task.isCancelled, let self, self.isRunning,
                  var cur = self.currentTrack, cur.source == source, cur.trackID == expectedID else { return }
            self.enrichTask = nil

            var changed = false
            if let album = fetchedAlbum, !album.isEmpty, cur.album != album {
                cur = cur.updating(snapshotDate: cur.snapshotDate, album: album)
                self.currentTrack = cur
                changed = true
            }
            if let art = fetchedArt {
                self.currentArtwork = art
                self.currentTint = Self.extractAccentColor(from: art) ?? Self.neutralLoadingTint
                changed = true
            } else if self.currentArtwork == nil, cur.duration > 0 {
                // Only settle away from the held previous accent once the track metadata is complete
                // and confirmed to have no cover, use calm neutral platinum instead of jarring player green.
                if self.currentTint != Self.neutralLoadingTint {
                    self.currentTint = Self.neutralLoadingTint
                    changed = true
                }
            }
            if changed {
                self.onTrackChanged?(cur, self.currentArtwork, self.currentTint)
            }
        }
    }

    private func applyPosition(_ sample: NowPlayingPositionSample?, requestedFor track: NowPlayingTrack, read: NowPlayingPositionGate) {
        guard !Task.isCancelled, isRunning, positionGate.accepts(read: read, for: track.source),
              let currentTrack, let updated = sample?.applying(to: currentTrack, requestedFor: track) else { return }
        self.currentTrack = updated
        onTrackChanged?(updated, currentArtwork, currentTint)
    }

    private func isAppRunning(_ bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    private func runAppleScriptFireAndForget(_ script: String) {
        Task.detached(priority: .userInitiated) {
            _ = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.5, maxOutputBytes: 4096)
        }
    }
}
