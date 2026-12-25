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
                guard !Task.isCancelled else { return }
                let outcome = await Self.queryPlaybackBaseline(source: source)
                guard !Task.isCancelled, let self, isRunning, baselineGate.acceptsBaseline(for: source, capturedGeneration: generation) else { return }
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
                guard let self, self.isRunning else { return }
                if let oldPID = self.desktopSessions[source], oldPID != app.processIdentifier {
                    self.removeDesktopSession(source, pid: oldPID)
                }
                self.desktopSessions[source] = app.processIdentifier
                self.desktopRead?.cancel()
                self.desktopRead = nil
                self.sampleDesktopPlayers()
            }
        }
        sampleDesktopPlayers()
        installMediaKeyMonitor()
        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                if let source = self.desktopSessions.keys.first(where: { $0.bundleIdentifier == bid }) {
                    guard self.desktopSessions[source] == pid else { return }
                    self.removeDesktopSession(source, pid: pid)
                } else if let source = [NowPlayingSource.appleMusic, .spotify].first(where: { $0.bundleIdentifier == bid }) {
                    self.baselineGate.noteUpdate(for: source)
                    self.baselineTasks.removeValue(forKey: source)?.cancel()
                    if self.currentTrack?.source == source { self.clearTrackForTransport() }
                }
            }
        }
    }

    private func removeDesktopSession(_ source: NowPlayingSource, pid: pid_t) {
        removeDesktopObserver(pid)
        desktopSessions[source] = nil
        desktopSnapshots[source] = nil
        windowlessDesktopSources.remove(source)
        desktopClockCalibrator.reset(source: source)
        missingDesktopSince[source] = nil
        if source == .qqMusic { cancelDesktopFallback() }
        if currentTrack?.source == source { clearTrackForTransport() }
    }


    private func invalidateWindowlessTrack(for source: NowPlayingSource) {
        guard windowlessDesktopSources.contains(source) else { return }
        desktopSnapshots[source] = nil
        desktopClockCalibrator.reset(source: source)
        missingDesktopSince[source] = nil
        // A suspended read may still hold the old track and project it again after a skip.
        desktopRead?.cancel()
        desktopRead = nil
        cancelDesktopFallback()
        if currentTrack?.source == source { clearTrackForTransport() }
    }

    func cancelTransportTasks() {
        latestCommandID = nil
        for task in pendingCommands.values { task.cancel() }
        pendingCommands.removeAll()
        commandConfirmation?.cancel()
        commandConfirmation = nil
    }

    private func confirmTransport(_ action: DesktopPlayerCommand, previous: NowPlayingTrack?, delays: [Duration]) {
        let sessions = desktopSessions
        commandConfirmation?.cancel()
        commandConfirmation = Task { [weak self] in
            defer { if !Task.isCancelled { self?.commandConfirmation = nil } }
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, isRunning, !isDisplayAsleep, !desktopSessions.isEmpty else { return }
                if let source = previous?.source, desktopSessions[source] != sessions[source] { return }
                // A skip deliberately clears windowless presentation. Only a real sample can confirm it.
                if let current = currentTrack {
                    if current.source != previous?.source || current.trackID != previous?.trackID { return }
                    if action == .toggle, current.isPlaying != previous?.isPlaying { return }
                }
                sampleDesktopPlayers()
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
        cancelTransportTasks()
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
        cancelDesktopFallback()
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
                guard monitor.isRunning, !monitor.isDisplayAsleep, monitor.eventRefresh == nil else { return }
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
        guard isRunning, !isDisplayAsleep, !desktopSessions.isEmpty else { return }
        let previous = currentTrack
        if let previous, !previous.source.usesAccessibility { return }
        if action != .toggle { invalidateWindowlessTrack(for: .qqMusic) }

        latestCommandID = nil
        commandConfirmation?.cancel()
        let pid = windowlessDesktopSources.contains(.qqMusic) ? desktopSessions[.qqMusic] : nil
        commandConfirmation = Task { [weak self, desktopReader] in
            guard !Task.isCancelled else { return }
            if let pid { await desktopReader.invalidateWindowlessQQSample(for: pid) }
            guard !Task.isCancelled, let self, isRunning, !isDisplayAsleep else { return }
            confirmTransport(action, previous: previous, delays: [.milliseconds(75), .milliseconds(180), .milliseconds(360), .milliseconds(750)])
        }
    }

    /// Keeps a windowless QQ transport state fresh between MediaRemote reads. The reader still
    /// throttles the Perl adapter to one query per five seconds; these one-second retries use the
    /// cached snapshot and native Accessibility menu state, so pause/resume does not wait for it.
    func scheduleDesktopFallbackRetry() {
        guard pollsWindowlessQQ, desktopRead == nil, desktopFallbackRetry == nil else { return }
        desktopFallbackRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            desktopFallbackRetry = nil
            guard pollsWindowlessQQ else { return }
            sampleDesktopPlayers()
        }
    }

    private func desktopControl(_ command: DesktopPlayerCommand, track: NowPlayingTrack) {
        guard let pid = desktopSessions[track.source] else { return }
        if command != .toggle { invalidateWindowlessTrack(for: track.source) }
        // Preserve consecutive presses, but only the newest command owns a confirmation timer.
        let id = UUID()
        latestCommandID = id
        commandConfirmation?.cancel()
        commandConfirmation = nil
        pendingCommands[id] = Task { [weak self, desktopReader] in
            defer { self?.pendingCommands[id] = nil }
            guard !Task.isCancelled else { return }
            if track.source == .qqMusic { await desktopReader.invalidateWindowlessQQSample(for: pid) }
            guard !Task.isCancelled, self?.desktopSessions[track.source] == pid else { return }
            await desktopReader.press(command, source: track.source, pid: pid)
            guard !Task.isCancelled, let self, isRunning, !isDisplayAsleep,
                  latestCommandID == id, desktopSessions[track.source] == pid else { return }
            confirmTransport(command, previous: track, delays: [
                .milliseconds(0), .milliseconds(60), .milliseconds(100), .milliseconds(160),
                .milliseconds(260), .milliseconds(400), .milliseconds(700), .milliseconds(1_000),
                .milliseconds(1_500), .milliseconds(1_500)
            ])
        }
    }

    private func runAppleScriptForTransport(_ script: String) {
        let id = UUID()
        pendingCommands[id] = Task(priority: .userInitiated) { [weak self] in
            defer { self?.pendingCommands[id] = nil }
            guard !Task.isCancelled else { return }
            _ = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.5, maxOutputBytes: 4096)
        }
    }

    // MARK: - Playback Controls (Official AppleEvents, Only If Source App Is Running)

    func togglePlayPause() {
        guard isRunning, !isDisplayAsleep, let track = currentTrack, isAppRunningForTransport(track.source.bundleIdentifier) else { return }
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
        guard isRunning, !isDisplayAsleep, let track = currentTrack, isAppRunningForTransport(track.source.bundleIdentifier) else { return }
        if track.source.usesAccessibility {
            desktopControl(direction, track: track)
        } else {
            let action = direction == .next ? "next track" : "previous track"
            runAppleScriptForTransport(#"tell application id "\#(track.source.bundleIdentifier)" to \#(action)"#)
        }
    }

}
