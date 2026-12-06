import AppKit
import Foundation
import SaumCore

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
    private var windowlessDesktopSources: Set<NowPlayingSource> = []
    private var desktopClockCalibrator = DesktopClockCalibrator()
    private var missingDesktopSince: [NowPlayingSource: Date] = [:]
    private var desktopRead: Task<Void, Never>?
    private var desktopFallbackRetry: Task<Void, Never>?
    private var launchObserver: NSObjectProtocol?
    private let desktopReader = DesktopPlayerReader()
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
    private var commandConfirmation: Task<Void, Never>?
    private var mediaKeyConfirmation: Task<Void, Never>?
    private var mediaKeyMonitor: Any?
    private var eventRefresh: Task<Void, Never>?
    private var desktopObservers: [pid_t: AXObserver] = [:]
    private var baselineTasks: [NowPlayingSource: Task<Void, Never>] = [:]
    private var baselineGate = NowPlayingBaselineGate()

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

        for source in [NowPlayingSource.appleMusic, .spotify] {
            guard NowPlayingBaselineGate.shouldQuery(isPlayerRunning: !NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).isEmpty) else { continue }
            let generation = baselineGate.generation(for: source)
            baselineTasks[source] = Task { [weak self] in
                guard let self else { return }
                let outcome = await Self.queryPlaybackBaseline(source: source)
                guard !Task.isCancelled, self.isRunning, self.baselineGate.acceptsBaseline(for: source, capturedGeneration: generation) else { return }
                self.baselineTasks[source] = nil
                switch outcome {
                case .track(let track): self.accept(track)
                case .stopped where self.currentTrack?.source == source: self.clearTrack()
                case .stopped, .ignored: break
                }
            }
        }

        for source in [NowPlayingSource.qqMusic, .netEase] {
            desktopSessions[source] = NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).first?.processIdentifier
        }
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let source = [NowPlayingSource.qqMusic, .netEase].first(where: { $0.bundleIdentifier == app.bundleIdentifier }) else { return }
            MainActor.assumeIsolated {
                self?.desktopSessions[source] = app.processIdentifier
                self?.sampleDesktopPlayers()
            }
        }
        sampleDesktopPlayers()
        installMediaKeyMonitor()
        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, let bid else { return }
                if let source = self.desktopSessions.keys.first(where: { $0.bundleIdentifier == bid }) {
                    if let pid = self.desktopSessions[source] { self.removeDesktopObserver(pid) }
                    self.desktopSessions[source] = nil
                    self.desktopSnapshots[source] = nil
                    self.windowlessDesktopSources.remove(source)
                    self.desktopClockCalibrator.reset(source: source)
                    self.missingDesktopSince[source] = nil
                    if source == .qqMusic {
                        self.desktopFallbackRetry?.cancel()
                        self.desktopFallbackRetry = nil
                    }
                }
                guard self.currentTrack?.source.bundleIdentifier == bid else { return }
                self.clearTrack()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for task in baselineTasks.values { task.cancel() }
        baselineTasks.removeAll()
        let dnc = DistributedNotificationCenter.default()
        if let obs = musicObserver { dnc.removeObserver(obs); musicObserver = nil }
        if let obs = spotifyObserver { dnc.removeObserver(obs); spotifyObserver = nil }
        if let obs = terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            terminateObserver = nil
        }
        if let launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(launchObserver) }
        launchObserver = nil
        commandConfirmation?.cancel()
        commandConfirmation = nil
        mediaKeyConfirmation?.cancel()
        mediaKeyConfirmation = nil
        if let mediaKeyMonitor {
            NSEvent.removeMonitor(mediaKeyMonitor)
            self.mediaKeyMonitor = nil
        }
        missingDesktopSince.removeAll()
        eventRefresh?.cancel()
        eventRefresh = nil
        for pid in Array(desktopObservers.keys) { removeDesktopObserver(pid) }
        desktopRead?.cancel()
        desktopRead = nil
        desktopFallbackRetry?.cancel()
        desktopFallbackRetry = nil
        desktopSessions.removeAll()
        desktopSnapshots.removeAll()
        windowlessDesktopSources.removeAll()
        desktopClockCalibrator.resetAll()
        clearTrack(notify: false)
    }

    private func observeDesktopPlayer(_ pid: pid_t) {
        guard desktopObservers[pid] == nil, AXIsProcessTrusted() else { return }
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let monitor = Unmanaged<NotchNowPlayingMonitor>.fromOpaque(context).takeUnretainedValue()
                guard monitor.eventRefresh == nil else { return }
                monitor.eventRefresh = Task { [weak monitor] in
                    try? await Task.sleep(for: .milliseconds(45))
                    guard !Task.isCancelled, let monitor else { return }
                    monitor.eventRefresh = nil
                    monitor.sampleDesktopPlayers()
                }
            }
        }
        var observer: AXObserver?
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let root = AXUIElementCreateApplication(pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let registered = [kAXValueChangedNotification, kAXTitleChangedNotification, kAXWindowCreatedNotification].map {
            AXObserverAddNotification(observer, root, $0 as CFString, context)
        }
        guard registered.contains(.success) else { return }
        desktopObservers[pid] = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func removeDesktopObserver(_ pid: pid_t) {
        if let observer = desktopObservers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    /// Observes hardware media keys (F7/F8/F9) via public AppKit `.systemDefined` global monitoring
    /// so desktop players (QQ Music / NetEase) react immediately to keyboard play/pause or skip —
    /// and windowless QQ Music never keeps rolling stale lyrics after a hardware skip.
    private func installMediaKeyMonitor() {
        guard mediaKeyMonitor == nil else { return }
        mediaKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
            // NX_SUBTYPE_AUX_CONTROL_BUTTONS == 8
            guard event.subtype.rawValue == 8 else { return }
            let data1 = event.data1
            let keyCode = (data1 & 0xFFFF0000) >> 16
            let keyState = ((data1 & 0x0000FF00) >> 8)
            // 0x0A == key down (ignore key up 0x0B)
            guard keyState == 0x0A else { return }
            let action: DesktopPlayerCommand?
            switch keyCode {
            case 16: action = .toggle     // NX_KEYTYPE_PLAY (F8)
            case 17, 19: action = .next   // NX_KEYTYPE_NEXT / NX_KEYTYPE_FAST (F9)
            case 18, 20: action = .previous // NX_KEYTYPE_PREVIOUS / NX_KEYTYPE_REWIND (F7)
            default: action = nil
            }
            guard let action else { return }
            MainActor.assumeIsolated {
                self?.handleHardwareMediaKey(action)
            }
        }
    }

    private func handleHardwareMediaKey(_ action: DesktopPlayerCommand) {
        guard isRunning, !desktopSessions.isEmpty else { return }
        // Only act when a desktop player is active or retained (avoid interfering with Apple Music / Spotify).
        if let current = currentTrack, !current.source.usesAccessibility { return }

        if (action == .next || action == .previous), windowlessDesktopSources.contains(.qqMusic) {
            // Hardware skip while QQ Music's window is closed: immediately drop stale retained track/lyrics.
            desktopSnapshots[.qqMusic] = nil
            desktopClockCalibrator.reset(source: .qqMusic)
            missingDesktopSince[.qqMusic] = nil
            desktopFallbackRetry?.cancel()
            desktopFallbackRetry = nil
            if currentTrack?.source == .qqMusic {
                clearTrack()
            }
        }

        let previousTrackID = currentTrack?.trackID
        let previousPlaying = currentTrack?.isPlaying
        mediaKeyConfirmation?.cancel()
        let refreshWindowlessQQ = windowlessDesktopSources.contains(.qqMusic)
        mediaKeyConfirmation = Task { [weak self, desktopReader] in
            if refreshWindowlessQQ, let pid = self?.desktopSessions[.qqMusic] {
                await desktopReader.invalidateWindowlessQQSample(for: pid)
            }
            for delay in [75, 180, 360, 750] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.isRunning, !self.desktopSessions.isEmpty else { return }
                self.sampleDesktopPlayers()
                if action == .toggle, self.currentTrack?.isPlaying != previousPlaying { return }
                if (action == .next || action == .previous),
                   let prev = previousTrackID, self.currentTrack?.trackID != prev { return }
            }
        }
    }

    func sampleDesktopPlayers() {
        guard isRunning, desktopRead == nil, !desktopSessions.isEmpty else { return }
        let sessions = desktopSessions
        let previousTracks = desktopSnapshots
        for pid in sessions.values { observeDesktopPlayer(pid) }
        let includeLyrics = shouldReadDesktopLyrics?() == true
        desktopRead = Task { [weak self, desktopReader] in
            let readings = await desktopReader.readRetainingWindowlessQQ(
                sessions,
                includeLyrics: includeLyrics,
                previousTracks: previousTracks
            )
            guard !Task.isCancelled, let self, isRunning else { return }
            desktopRead = nil
            windowlessDesktopSources = readings.windowlessSources
            for source in [NowPlayingSource.qqMusic, .netEase] where sessions[source] != nil && sessions[source] == desktopSessions[source] {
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

    /// Keeps a windowless QQ transport state fresh between MediaRemote reads. The reader still
    /// throttles the Perl adapter to one query per five seconds; these one-second retries use the
    /// cached snapshot and native Accessibility menu state, so pause/resume does not wait for it.
    private func scheduleDesktopFallbackRetry() {
        guard desktopFallbackRetry == nil else { return }
        desktopFallbackRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, isRunning else { return }
            desktopFallbackRetry = nil
            sampleDesktopPlayers()
        }
    }

    private func desktopControl(_ command: DesktopPlayerCommand, track: NowPlayingTrack) {
        guard let pid = desktopSessions[track.source] else { return }
        if (command == .next || command == .previous), windowlessDesktopSources.contains(track.source) {
            // When QQ Music's main window is closed, macOS Accessibility exposes no new song title/clock;
            // invalidate the retained previous track immediately so we never keep singing the old song's lyrics.
            desktopSnapshots[track.source] = nil
            desktopClockCalibrator.reset(source: track.source)
            missingDesktopSince[track.source] = nil
            desktopFallbackRetry?.cancel()
            desktopFallbackRetry = nil
            if currentTrack?.source == track.source {
                clearTrack()
            }
        }
        Task { [weak self, desktopReader] in
            if track.source == .qqMusic {
                await desktopReader.invalidateWindowlessQQSample(for: pid)
            }
            await desktopReader.press(command, source: track.source, pid: pid)
            guard let self, isRunning, desktopSessions[track.source] == pid else { return }
            commandConfirmation?.cancel()
            commandConfirmation = Task { [weak self] in
                // The player dispatches AXPress before its labels settle. Stop as soon as it confirms.
                for delay in [0, 60, 100, 160, 260, 400, 700, 1_000, 1_500, 1_500] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let self, isRunning, desktopSessions[track.source] == pid else { return }
                    if currentTrack?.trackID != track.trackID || (command == .toggle && currentTrack?.isPlaying != track.isPlaying) { return }
                    sampleDesktopPlayers()
                }
            }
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
        guard let track = currentTrack, track.canSeek, track.duration > 1.0,
              isAppRunning(track.source.bundleIdentifier) else { return }
        let clamped = min(max(fraction, 0), 1)
        let targetSeconds = clamped * track.duration
        let updated = track.updating(elapsed: targetSeconds, snapshotDate: Date())
        currentTrack = updated
        onTrackChanged?(updated, currentArtwork, currentTint)

        if track.source.usesAccessibility {
            guard let pid = desktopSessions[track.source] else { return }
            let duration = track.duration
            Task { [weak self, desktopReader] in
                _ = await desktopReader.seek(to: clamped, duration: duration, source: track.source, pid: pid)
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self, self.isRunning, self.desktopSessions[track.source] == pid else { return }
                self.sampleDesktopPlayers()
            }
            return
        }

        let formatted = String(format: "%.2f", targetSeconds)
        runAppleScriptFireAndForget(#"tell application id "\#(track.source.bundleIdentifier)" to set player position to \#(formatted)"#)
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
            accept(track)
        }
    }

    private nonisolated static func queryPlaybackBaseline(source: NowPlayingSource) async -> NowPlayingNotificationParser.ParseOutcome {
        let script: String
        switch source {
        case .appleMusic:
            script = """
            try {
              var app = Application("com.apple.Music");
              if (!app.running()) { "unavailable"; }
              else {
                var s = String(app.playerState());
                if (s === "stopped") { "stopped"; }
                else {
                  var t = app.currentTrack();
                  [s, t.name(), t.artist(), t.album(), t.persistentID(), t.duration(), app.playerPosition()].join("\\t");
                }
              }
            } catch (e) { "unavailable"; }
            """
        case .spotify:
            script = """
            try {
              var app = Application("com.spotify.client");
              if (!app.running()) { "unavailable"; }
              else {
                var s = String(app.playerState());
                if (s === "stopped") { "stopped"; }
                else {
                  var t = app.currentTrack();
                  [s, t.name(), t.artist(), t.album(), t.id(), t.duration(), app.playerPosition()].join("\\t");
                }
              }
            } catch (e) { "unavailable"; }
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

        enrichTask = Task { [weak self] in
            // Fetch real playback position & cover art once per track change without blocking UI.
            var fetchedPos: TimeInterval?
            var fetchedArt: NSImage?
            var fetchedAlbum: String?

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
                  var cur = self.currentTrack, cur.trackID == expectedID else { return }
            self.enrichTask = nil

            var changed = false
            if let album = fetchedAlbum, !album.isEmpty, cur.album != album {
                cur = cur.updating(album: album)
                self.currentTrack = cur
                changed = true
            }
            if let pos = fetchedPos, pos.isFinite, pos >= 0 {
                cur = cur.updating(elapsed: pos, snapshotDate: Date())
                self.currentTrack = cur
                changed = true
            }
            if let art = fetchedArt {
                self.currentArtwork = art
                self.currentTint = Self.extractAccentColor(from: art) ?? Self.neutralLoadingTint
                changed = true
            } else if self.currentArtwork == nil, cur.duration > 0 {
                // Only settle away from the held previous accent once the track metadata is complete
                // and confirmed to have no cover; use calm neutral platinum instead of jarring player green.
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

    private func isAppRunning(_ bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    private func runAppleScriptFireAndForget(_ script: String) {
        Task.detached(priority: .userInitiated) {
            _ = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.5, maxOutputBytes: 4096)
        }
    }

    private nonisolated static func queryAppleMusicPositionAndArtwork() async -> (position: TimeInterval?, artwork: NSImage?) {
        let tempPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("saum-am-art-\(UUID().uuidString).dat")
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
        guard let data = try? await DesktopMusicCatalog.data(for: URLRequest(url: url), in: session, limit: 1024 * 1024),
              !Task.isCancelled, data.count > 64,
              let raw = NSImage(data: data) else {
            return nil
        }
        return downscaleArtwork(raw, maxSide: 128)
    }

    private nonisolated static func downscaleArtwork(_ image: NSImage, maxSide: CGFloat) -> NSImage {
        let side = max(1, Int(maxSide.rounded()))
        let target = NSSize(width: CGFloat(side), height: CGFloat(side))
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(
                  data: nil,
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        ctx.interpolationQuality = .high
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        if srcW > 0 && srcH > 0 {
            let scale = max(target.width / srcW, target.height / srcH)
            let w = srcW * scale
            let h = srcH * scale
            ctx.draw(cgImage, in: CGRect(x: (target.width - w) * 0.5, y: (target.height - h) * 0.5, width: w, height: h))
        }
        guard let scaledCG = ctx.makeImage() else { return image }
        return NSImage(cgImage: scaledCG, size: target)
    }

    private nonisolated static let neutralLoadingTint = NSColor(srgbRed: 0.82, green: 0.85, blue: 0.90, alpha: 1.0)

    private nonisolated static func defaultTint(for source: NowPlayingSource) -> NSColor {
        switch source {
        case .qqMusic: return .systemGreen
        case .netEase: return .systemRed
        case .appleMusic: return NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        case .spotify: return NSColor(red: 0.18, green: 0.84, blue: 0.44, alpha: 1.0)
        }
    }

    /// Hue-histogram dominant album accent sampler on a 16x16 sRGB bitmap.
    /// Requires a genuine color region (>= 3 pixels) so tiny stray badges/watermarks never hijack the theme,
    /// and returns a refined temperature-matched silver/platinum accent for monochrome covers instead of `nil`.
    nonisolated static func extractAccentColor(from image: NSImage) -> NSColor? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let dim = 16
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

        struct HueBin {
            var count: Int = 0
            var score: CGFloat = 0
            var sumR: CGFloat = 0
            var sumG: CGFloat = 0
            var sumB: CGFloat = 0
            var sumWeight: CGFloat = 0
        }

        var bins = Array(repeating: HueBin(), count: 12)
        var monoR: CGFloat = 0, monoB: CGFloat = 0, monoCount: CGFloat = 0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = CGFloat(pixels[i]) / 255.0
            let g = CGFloat(pixels[i + 1]) / 255.0
            let b = CGFloat(pixels[i + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let sat = maxC > 0.01 ? delta / maxC : 0
            let lum = 0.299 * r + 0.587 * g + 0.114 * b

            if lum > 0.08 && lum < 0.96 {
                monoR += r; monoB += b; monoCount += 1
            }
            guard lum > 0.10 && lum < 0.94, sat >= 0.14, delta > 0.01 else { continue }

            var hue: CGFloat
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }

            let binIdx = min(11, max(0, Int(hue * 12)))
            let lumWeight = 1.0 - abs(lum - 0.52) * 0.75
            let w = (0.35 + sat * 1.85) * max(0.35, lumWeight)
            bins[binIdx].count += 1
            bins[binIdx].score += w
            bins[binIdx].sumR += r * w
            bins[binIdx].sumG += g * w
            bins[binIdx].sumB += b * w
            bins[binIdx].sumWeight += w
        }

        if let winner = bins.filter({ $0.count >= 3 && $0.sumWeight > 0 }).max(by: { $0.score < $1.score }) {
            let avgR = winner.sumR / winner.sumWeight
            let avgG = winner.sumG / winner.sumWeight
            let avgB = winner.sumB / winner.sumWeight
            let rawColor = NSColor(srgbRed: avgR, green: avgG, blue: avgB, alpha: 1.0)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 1
            rawColor.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            let boostedSat = min(0.86, max(0.46, s * 1.20))
            let boostedBri = min(0.95, max(0.78, v * 1.12 + 0.12))
            return NSColor(hue: h, saturation: boostedSat, brightness: boostedBri, alpha: 1.0)
        }

        // Monochrome / grayscale cover: derive a tasteful warm-ivory or cool-platinum accent from cover tone.
        if monoCount > 0 {
            let avgR = monoR / monoCount
            let avgB = monoB / monoCount
            let warmth = max(-0.08, min(0.08, (avgR - avgB) * 0.6))
            return NSColor(
                srgbRed: min(0.92, max(0.76, 0.84 + warmth)),
                green: 0.85,
                blue: min(0.94, max(0.76, 0.88 - warmth)),
                alpha: 1.0
            )
        }
        return Self.neutralLoadingTint
    }
}
