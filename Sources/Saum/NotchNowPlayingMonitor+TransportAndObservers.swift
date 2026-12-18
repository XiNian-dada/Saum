import AppKit
import Foundation
import SaumCore

@MainActor
extension NotchNowPlayingMonitor {
    func start() {
        guard !isRunning else { return }
        isRunning = true

        let dnc = DistributedNotificationCenter.default()
        musicObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleObserverNotification(source: .appleMusic, userInfo: note.userInfo)
        }

        spotifyObserver = dnc.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleObserverNotification(source: .spotify, userInfo: note.userInfo)
        }

        for source in [NowPlayingSource.appleMusic, .spotify] {
            guard NowPlayingBaselineGate.shouldQuery(isPlayerRunning: !NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).isEmpty) else { continue }
            let generation = baselineGate.generation(for: source)
            baselineTasks[source] = Task { [weak self] in
                guard let self else { return }
                let outcome = await self.queryBaselineForObserver(source: source)
                guard !Task.isCancelled, self.isRunning, self.baselineGate.acceptsBaseline(for: source, capturedGeneration: generation) else { return }
                self.baselineTasks[source] = nil
                switch outcome {
                case .track(let track): self.acceptTransportTrack(track)
                case .stopped where self.currentTrack?.source == source: self.clearTrackForTransport()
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
                self.clearTrackForTransport()
            }
        }
    }


    private func invalidateWindowlessTrack(for source: NowPlayingSource) {
        guard windowlessDesktopSources.contains(source) else { return }
        desktopSnapshots[source] = nil
        desktopClockCalibrator.reset(source: source)
        missingDesktopSince[source] = nil
        desktopFallbackRetry?.cancel()
        desktopFallbackRetry = nil
        if currentTrack?.source == source {
            clearTrackForTransport()
        }
    }

    private func confirmationTask(
        delays: [Duration],
        isValid: @escaping @MainActor () -> Bool,
        isConfirmed: @escaping @MainActor () -> Bool
    ) -> Task<Void, Never> {
        Task { [weak self] in
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, isValid(), let self else { return }
                if isConfirmed() { return }
                self.sampleDesktopPlayers()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for task in baselineTasks.values { task.cancel() }
        baselineTasks.removeAll()
        let dnc = DistributedNotificationCenter.default()
        if let obs = musicObserver {
            dnc.removeObserver(obs)
            musicObserver = nil
        }
        if let obs = spotifyObserver {
            dnc.removeObserver(obs)
            spotifyObserver = nil
        }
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
        clearTrackForTransport(notify: false)
    }

    func observeDesktopPlayer(_ pid: pid_t) {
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

    func removeDesktopObserver(_ pid: pid_t) {
        if let observer = desktopObservers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    /// Observes hardware media keys (F7/F8/F9) via public AppKit `.systemDefined` global monitoring
    /// so desktop players (QQ Music / NetEase) react immediately to keyboard play/pause or skip —
    /// and windowless QQ Music never keeps rolling stale lyrics after a hardware skip.
    func installMediaKeyMonitor() {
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

        if action == .next || action == .previous {
            invalidateWindowlessTrack(for: .qqMusic)
        }

        let previousTrackID = currentTrack?.trackID
        let previousPlaying = currentTrack?.isPlaying
        mediaKeyConfirmation?.cancel()
        let refreshWindowlessQQ = windowlessDesktopSources.contains(.qqMusic)
        mediaKeyConfirmation = Task { [weak self, desktopReader] in
            if refreshWindowlessQQ, let pid = self?.desktopSessions[.qqMusic] {
                await desktopReader.invalidateWindowlessQQSample(for: pid)
            }
            guard !Task.isCancelled, let self else { return }
            mediaKeyConfirmation = confirmationTask(
                delays: [.milliseconds(75), .milliseconds(180), .milliseconds(360), .milliseconds(750)],
                isValid: { [weak self] in
                    guard let self else { return false }
                    return self.isRunning && !self.desktopSessions.isEmpty
                },
                isConfirmed: { [weak self] in
                    guard let self else { return false }
                    if action == .toggle { return self.currentTrack?.isPlaying != previousPlaying }
                    return previousTrackID.map { self.currentTrack?.trackID != $0 } ?? false
                }
            )
        }
    }

    /// Keeps a windowless QQ transport state fresh between MediaRemote reads. The reader still
    /// throttles the Perl adapter to one query per five seconds; these one-second retries use the
    /// cached snapshot and native Accessibility menu state, so pause/resume does not wait for it.
    func scheduleDesktopFallbackRetry() {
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
        if command == .next || command == .previous {
            invalidateWindowlessTrack(for: track.source)
        }
        Task { [weak self, desktopReader] in
            if track.source == .qqMusic {
                await desktopReader.invalidateWindowlessQQSample(for: pid)
            }
            await desktopReader.press(command, source: track.source, pid: pid)
            guard let self, isRunning, desktopSessions[track.source] == pid else { return }
            commandConfirmation?.cancel()
            commandConfirmation = confirmationTask(
                delays: [
                    .milliseconds(0), .milliseconds(60), .milliseconds(100), .milliseconds(160),
                    .milliseconds(260), .milliseconds(400), .milliseconds(700), .milliseconds(1_000),
                    .milliseconds(1_500), .milliseconds(1_500)
                ],
                isValid: { [weak self] in
                    self?.isRunning == true && self?.desktopSessions[track.source] == pid
                },
                isConfirmed: { [weak self] in
                    guard let self else { return false }
                    return self.currentTrack?.trackID != track.trackID
                        || (command == .toggle && self.currentTrack?.isPlaying != track.isPlaying)
                }
            )
        }
    }

    // MARK: - Playback Controls (Official AppleEvents, Only If Source App Is Running)

    func togglePlayPause() {
        guard let track = currentTrack, isAppRunningForTransport(track.source.bundleIdentifier) else { return }
        if track.source.usesAccessibility {
            desktopControl(.toggle, track: track)
            return
        }
        let nextPlaying = !track.isPlaying
        let updated = track.updating(isPlaying: nextPlaying, snapshotDate: Date())
        currentTrack = updated
        schedulePauseTuckForTransport(updated)
        onTrackChanged?(updated, currentArtwork, currentTint)

        runAppleScriptForTransport(#"tell application id "\#(track.source.bundleIdentifier)" to playpause"#)
    }

    func nextTrack() { skip(.next) }
    func previousTrack() { skip(.previous) }

    private func skip(_ direction: DesktopPlayerCommand) {
        guard let track = currentTrack, isAppRunningForTransport(track.source.bundleIdentifier) else { return }
        if track.source.usesAccessibility {
            desktopControl(direction, track: track)
        } else {
            let action = direction == .next ? "next track" : "previous track"
            runAppleScriptForTransport(#"tell application id "\#(track.source.bundleIdentifier)" to \#(action)"#)
        }
    }

}
