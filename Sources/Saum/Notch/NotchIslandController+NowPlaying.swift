import AppKit
import QuickLookThumbnailing
import SwiftUI
import SaumCore
import UniformTypeIdentifiers

@MainActor
private enum NotchTelemetryBindingRegistry {
    static let controllers = NSMapTable<AnyObject, NSNumber>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
}

extension NotchIslandController {
    func bindTelemetryRunModeIfNeeded() {
        guard !isPreviewSurface, NotchTelemetryBindingRegistry.controllers.object(forKey: self) == nil else { return }
        NotchTelemetryBindingRegistry.controllers.setObject(1, forKey: self)
        let previous = appState.onTelemetryRunModeChanged
        appState.onTelemetryRunModeChanged = { [weak self] mode, generation in
            previous?(mode, generation)
            self?.handleTelemetryRunModeChanged(mode, generation: generation)
        }
        nowPlayingMonitor.setTelemetryRunMode(appState.telemetryRunMode)
    }

    private func handleTelemetryRunModeChanged(_ mode: TelemetryRunMode, generation: UInt64) {
        _ = generation
        nowPlayingMonitor.setTelemetryRunMode(mode)
        guard mode == .active else {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            rawNowPlayingLyrics = nil
            model.setNowPlayingLyrics(nil)
            model.nowPlayingLyricsFailed = false
            NotchLyricLayoutCache.clear()
            syncNowPlayingTick()
            return
        }
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
    }

    // MARK: - Direct Tap Dispatch & Sanctioned Now Playing Card

    func handleDirectNotchTap() {
        guard isSurfaceActive else { return }
        switch model.phase {
        case .collapsed, .hoverPeek:
            let mouse = NSEvent.mouseLocation
            let offset = CGPoint(x: mouse.x - cachedPanelMidX - model.currentHorizontalOffset, y: cachedPanelTopY - mouse.y)
            let defaultToMusic = model.nowPlayingTrack?.isPlaying == true
                || (model.nowPlayingTrack != nil && !model.hasScheduleBadge && !model.hasTimerBadge)
            let left: IslandTapTarget = model.showsNowPlayingArtworkOnLeftEar ? .music : .overview
            let right: IslandTapTarget = model.showsNowPlayingSpectrumOnRightEar ? .music : .overview
            let target = IslandTapTarget.resolve(
                offset: offset, notchWidth: model.notchWidth, bandHeight: model.hasCollapsedChinContent ? model.notchHeight : model.currentHeight,
                layout: model.restingLayout(isHovering: model.phase == .hoverPeek),
                left: model.hasLeftEarContent ? (model.showsDownloadWings ? .download : left) : nil,
                right: model.hasRightEarContent ? (model.showsDownloadWings ? .download : right) : nil,
                center: defaultToMusic ? .music : .overview
            )
            switch target {
            case .music: openNowPlaying()
            case .overview: expand()
            case .download: openActiveDownload()
            }
        case .focusHUD, .volumeHUD:
            expand()
        case .weatherGreeting:
            collapse(userInitiated: true)
        case .systemEvent:
            if case .timerComplete = model.systemEvent { break }
            collapse(userInitiated: true)
        case .downloadProgress, .schedulePeek, .notificationStack, .expanded, .dropShelf, .nowPlaying, .mirror,
             .usbConnection, .audioConnection, .airPodsShowcase:
            break
        }
    }

    func handleNowPlayingUpdate(track: NowPlayingTrack?, artwork: NSImage?, tint: NSColor?) {
        bindTelemetryRunModeIfNeeded()
        guard isSurfaceActive else { return }
        guard let track else {
            dismissNowPlayingAndClearTrack()
            return
        }
        let hadTrack = model.nowPlayingTrack != nil
        let wasPlaying = model.nowPlayingTrack?.isPlaying == true
        let nextPlaying = track.isPlaying
        let changedTrack = model.nowPlayingTrack?.trackID != track.trackID
        let shouldAnimate = !hadTrack || (wasPlaying != nextPlaying) || (model.phase == .nowPlaying && changedTrack)

        if !hadTrack || (!wasPlaying && nextPlaying) {
            refreshRestingSideClearance()
        }

        let wasHoldingChin = model.hasCollapsedLyricContent
        let apply = {
            self.model.nowPlayingTrack = track
            self.model.nowPlayingArtwork = artwork
            if let tint {
                self.model.nowPlayingAccentColor = tint
            }
            if changedTrack {
                // Keep the collapsed chin steadily open across track skips while the next song's lyrics load
                // so the peninsula never retracts and re-expands on F9 / Next / Previous.
                self.model.holdCollapsedLyricChin = wasHoldingChin
                self.model.nowPlayingLyricsFailed = false
                let matchingLyrics = self.model.nowPlayingLyrics?.id == MusicRecordingKey(track)
                    ? self.model.nowPlayingLyrics : nil
                self.model.setNowPlayingLyrics(matchingLyrics, forceRevision: true)
            }
            self.model.clockTick = Date()
        }
        if shouldAnimate {
            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                apply()
            }
        } else {
            apply()
        }

        if changedTrack, rawNowPlayingLyrics?.id != MusicRecordingKey(track) {
            rawNowPlayingLyrics = nil
        }
        if updateQQMusicLyricPreference(for: track), let raw = rawNowPlayingLyrics {
            model.setNowPlayingLyrics((raw.id, displayedLyrics(raw.lyrics, for: track)))
        }
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
        syncPanelMousePassThrough()
    }

    func dismissNowPlayingAndClearTrack() {
        let closingMusic = model.phase == .nowPlaying
        withAnimation(notchAnimation(closingMusic ? SaumMotion.Notch.collapse : SaumMotion.Notch.morph)) {
            model.holdCollapsedLyricChin = false
            model.clearNowPlayingPresentation()
            if closingMusic { collapse() }
        }
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
        syncPanelMousePassThrough()
    }

    func openNowPlaying() {
        guard isSurfaceActive, model.nowPlayingTrack != nil else { return }
        stopMirrorIfNeeded()
        refreshAudioRoutingSnapshot()
        resetRubberBandStretch(animated: false)
        let previousPhase = model.phase
        let previousWidth = model.currentWidth
        let previousHeight = model.currentHeight
        cancelTransientPhaseTasks(includeDelayedNotifications: true)

        let isLateralSheetSwap = (previousPhase == .expanded || previousPhase == .dropShelf || previousPhase == .mirror)
        withAnimation(notchAnimation(isLateralSheetSwap ? SaumMotion.Notch.morph : SaumMotion.Notch.expand)) {
            model.clearTransientPayloads([.allTransients, .expandedControls])
            model.clockTick = Date()
            model.phase = .nowPlaying
        }
        armCardShrinkAnchorIfNeeded(
            fromPreviousPhase: previousPhase,
            previousWidth: previousWidth,
            previousHeight: previousHeight
        )
        syncPanelMousePassThrough()
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
        if model.nowPlayingTrack?.source.usesAccessibility == true,
           !isPreviewSurface,
           !appState.suppressPreferencesPersistence {
            nowPlayingMonitor.sampleDesktopPlayers()
        }
        if !isPreviewSurface && !appState.suppressPreferencesPersistence { installDismissMonitors() }
    }

    private var shouldPollDesktopPlayer: Bool {
        !isPreviewSurface && !appState.suppressPreferencesPersistence && !nowPlayingMonitor.pollsWindowlessQQ
    }

    private var nowPlayingTickInterval: Duration? {
        guard appState.telemetryRunMode == .active,
              isSurfaceActive, !nowPlayingMonitor.isDisplayAsleep, let track = model.nowPlayingTrack else { return nil }
        if model.phase == .nowPlaying {
            if track.source.usesAccessibility {
                // The expanded clock still advances locally when the monitor owns windowless sampling.
                if track.isPlaying { return .milliseconds(200) }
                return shouldPollDesktopPlayer ? .seconds(2) : nil
            }
            return track.isPlaying && track.duration > 0 ? .seconds(1) : nil
        }
        guard model.isResting, model.showCollapsedLyrics, track.source.usesAccessibility,
              track.isPlaying, shouldPollDesktopPlayer else { return nil }
        return .seconds(1)
    }

    func syncNowPlayingTick() {
        bindTelemetryRunModeIfNeeded()
        if nowPlayingMonitor.onPollingStateChanged == nil {
            nowPlayingMonitor.onPollingStateChanged = { [weak self] in self?.syncNowPlayingTick() }
        }
        guard nowPlayingTickInterval != nil else {
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
            return
        }
        guard nowPlayingTickTask == nil else { return }
        nowPlayingTickTask = Task { [weak self] in
            var lastDesktopSampleAt = ContinuousClock.now
            while !Task.isCancelled, let interval = self?.nowPlayingTickInterval {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                guard nowPlayingTickInterval != nil, let current = model.nowPlayingTrack else { break }
                if current.source.usesAccessibility && shouldPollDesktopPlayer {
                    let sampleInterval: Duration = current.isPlaying ? .seconds(1) : .seconds(2)
                    let now = ContinuousClock.now
                    if lastDesktopSampleAt.duration(to: now) >= sampleInterval {
                        lastDesktopSampleAt = now
                        nowPlayingMonitor.sampleDesktopPlayers()
                    }
                }
                if model.phase == .nowPlaying {
                    updateNowPlayingClockIfNeeded(current)
                }
            }
            if !Task.isCancelled { self?.nowPlayingTickTask = nil }
        }
    }

    private func updateNowPlayingClockIfNeeded(_ track: NowPlayingTrack) {
        let now = Date()
        if track.isPlaying && Int(track.estimatedElapsed(at: now)) != Int(track.estimatedElapsed(at: model.clockTick)) {
            model.clockTick = now
        }
    }

    func toggleNowPlayingPlayPause() {
        guard isSurfaceActive, let cur = model.nowPlayingTrack else { return }
        if isPreviewSurface || appState.suppressPreferencesPersistence {
            let next = cur.updating(isPlaying: !cur.isPlaying, snapshotDate: Date())
            handleNowPlayingUpdate(track: next, artwork: model.nowPlayingArtwork, tint: model.nowPlayingAccentColor)
        } else {
            nowPlayingMonitor.togglePlayPause()
        }
    }

    func nextNowPlayingTrack() {
        guard isSurfaceActive else { return }
        model.nowPlayingSkipDirection = 1
        if isPreviewSurface {
            cyclePreviewMusicTrack()
        } else {
            nowPlayingMonitor.nextTrack()
        }
    }

    func previousNowPlayingTrack() {
        guard isSurfaceActive else { return }
        model.nowPlayingSkipDirection = -1
        if isPreviewSurface {
            cyclePreviewMusicTrack()
        } else {
            nowPlayingMonitor.previousTrack()
        }
    }

    func toggleNowPlayingLyrics() {
        guard !presentationPolicy.redact else { return }
        guard isSurfaceActive else { return }
        let previousPhase = model.phase
        let previousWidth = model.currentWidth
        let previousHeight = model.currentHeight
        if isPreviewSurface {
            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                model.showLyrics.toggle()
            }
        } else {
            let next = !appState.prefs.notchShowLyrics
            appState.prefs.notchShowLyrics = next
            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                model.showLyrics = next
            }
        }
        armCardShrinkAnchorIfNeeded(
            fromPreviousPhase: previousPhase,
            previousWidth: previousWidth,
            previousHeight: previousHeight
        )
        syncNowPlayingLyricsIfNeeded()
        syncPanelMousePassThrough()
    }

    func toggleCollapsedLyrics() {
        guard !presentationPolicy.redact, !presentationPolicy.quiet else { return }
        guard isSurfaceActive, appState.prefs.notchIslandEnabled, appState.prefs.notchShowNowPlaying else { return }
        let next = !appState.prefs.notchShowCollapsedLyrics
        appState.prefs.notchShowCollapsedLyrics = next
        withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
            model.showCollapsedLyrics = next
            if !next { model.holdCollapsedLyricChin = false }
        }
        syncNowPlayingLyricsIfNeeded()
        syncNowPlayingTick()
        syncPanelMousePassThrough()
    }

    enum SharedLyricLookupResult: Sendable {
        case line(SongLyrics?), words(SongLyrics?), failed
    }

    /// Loads timed lyrics once per recording whenever either the expanded lyrics stage or the
    /// collapsed chin lyric strip needs them, sharing the result across both surfaces with zero duplicate requests.
    func syncNowPlayingLyricsIfNeeded() {
        bindTelemetryRunModeIfNeeded()
        guard appState.telemetryRunMode == .active else {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            rawNowPlayingLyrics = nil
            model.setNowPlayingLyrics(nil)
            model.nowPlayingLyricsFailed = false
            return
        }
        if !appState.suppressPreferencesPersistence && !isPreviewSurface {
            qqPrefersTraditionalLyrics = UserDefaults.standard.bool(forKey: Self.qqTraditionalLyricsKey)
        }
        guard isSurfaceActive, let track = model.nowPlayingTrack else {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            rawNowPlayingLyrics = nil
            model.setNowPlayingLyrics(nil)
            model.nowPlayingLyricsFailed = false
            return
        }
        let needsLyrics = model.showCollapsedLyrics || (model.phase == .nowPlaying && model.showLyrics)
        guard needsLyrics else {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            return
        }
        let key = MusicRecordingKey(track)
        if let benchLyrics = model.benchLyrics {
            if model.nowPlayingLyrics?.id != key || model.nowPlayingLyrics?.lyrics != benchLyrics {
                applyLoadedLyrics((key, benchLyrics), failed: false)
            }
            return
        }
        if isPreviewSurface || appState.suppressPreferencesPersistence {
            if model.nowPlayingLyrics?.id != key {
                let preview = NotchNowPlayingCardView.previewSyncedLyrics(for: track, language: appState.language)
                applyLoadedLyrics((key, preview), failed: false)
            }
            return
        }
        if model.nowPlayingLyrics?.id == key {
            if model.holdCollapsedLyricChin && track.duration > 1.0 {
                withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                    model.holdCollapsedLyricChin = false
                }
                syncPanelMousePassThrough()
            }
            return
        }
        if lyricsLoadingKey == key {
            return
        }

        lyricsLoadTask?.cancel()
        lyricsLoadingKey = key
        model.nowPlayingLyricsFailed = false
        lyricsLoadTask = Task { [weak self] in
            var loaded: SongLyrics?
            var failed = false
            await withTaskGroup(of: SharedLyricLookupResult.self) { group in
                group.addTask {
                    do { return .line(try await NotchLyrics.shared.lookup(track)) }
                    catch { return .failed }
                }
                if track.source.usesAccessibility {
                    group.addTask { .words(try? await NotchLyrics.shared.wordTiming(track)) }
                }
                for await result in group {
                    guard !Task.isCancelled else {
                        group.cancelAll()
                        return
                    }
                    switch result {
                    case .words(let lyrics?):
                        loaded = lyrics
                        await self?.publishLoadedLyrics(lyrics, for: track, key: key)
                        group.cancelAll()
                        return
                    case .line(let lyrics?):
                        loaded = lyrics
                        await self?.publishLoadedLyrics(lyrics, for: track, key: key)
                    case .failed:
                        failed = true
                    default:
                        break
                    }
                }
            }
            guard !Task.isCancelled, let self, self.lyricsLoadingKey == key else { return }
            self.lyricsLoadingKey = nil
            self.lyricsLoadTask = nil
            if loaded == nil {
                self.applyLoadedLyrics((key, nil), failed: failed)
            }
        }
    }

    func publishLoadedLyrics(_ lyrics: SongLyrics, for track: NowPlayingTrack, key: MusicRecordingKey) async {
        guard !Task.isCancelled, isSurfaceActive, model.nowPlayingTrack.map(MusicRecordingKey.init) == key else { return }
        applyLoadedLyrics((key, lyrics), failed: false)
        if track.source == .qqMusic, track.duration == 0 || track.usesLyricClock, !lyrics.lines.isEmpty,
           let timeline = await NotchLyrics.shared.timeline(lyrics, for: track), !Task.isCancelled {
            nowPlayingMonitor.setLyricTimeline(timeline, for: track.trackID)
        }
    }

    func applyLoadedLyrics(_ entry: (id: MusicRecordingKey, lyrics: SongLyrics?), failed: Bool) {
        rawNowPlayingLyrics = entry
        if let track = model.nowPlayingTrack {
            _ = updateQQMusicLyricPreference(for: track)
        }
        let displayedEntry = (id: entry.id, lyrics: displayedLyrics(entry.lyrics, for: model.nowPlayingTrack))
        let hasTimedLyrics = displayedEntry.lyrics.map { !$0.lines.isEmpty } ?? false
        let durationReady = (model.nowPlayingTrack?.duration ?? 0) > 1.0
        let shouldReleaseHold = hasTimedLyrics || durationReady
        let shouldAnimateChin = model.isResting && model.showCollapsedLyrics
        if shouldAnimateChin {
            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                model.nowPlayingLyricsFailed = failed
                model.setNowPlayingLyrics(displayedEntry)
                if shouldReleaseHold { model.holdCollapsedLyricChin = false }
            }
        } else {
            model.nowPlayingLyricsFailed = failed
            model.setNowPlayingLyrics(displayedEntry)
            if shouldReleaseHold { model.holdCollapsedLyricChin = false }
        }
        syncPanelMousePassThrough()
    }

    private func displayedLyrics(_ raw: SongLyrics?, for track: NowPlayingTrack?) -> SongLyrics? {
        guard track?.source == .qqMusic, qqPrefersTraditionalLyrics else { return raw }
        return raw?.convertingToTraditionalChinese()
    }

    /// Learn the visible QQ script without publishing. The caller owns conversion and the UI transaction.
    private func updateQQMusicLyricPreference(for track: NowPlayingTrack) -> Bool {
        guard track.source == .qqMusic,
              let cue = track.liveLyric,
              let rawEntry = rawNowPlayingLyrics,
              rawEntry.id == MusicRecordingKey(track),
              let rawLyrics = rawEntry.lyrics,
              !rawLyrics.lines.isEmpty else { return false }
        let elapsed = track.estimatedElapsed(at: Date())
        let nearLines: [SongLyrics.Line] = {
            if let idx = rawLyrics.frame(at: elapsed, trackDuration: track.duration)?.activeIndex {
                return [idx, idx + 1, idx - 1]
                    .filter { $0 >= 0 && $0 < rawLyrics.lines.count }
                    .map { rawLyrics.lines[$0] }
            }
            return Array(rawLyrics.lines.prefix(24))
        }()
        for line in nearLines {
            if let prefersTraditional = SongLyrics.detectsTraditionalPreference(displayed: cue.text, source: line.text) {
                guard qqPrefersTraditionalLyrics != prefersTraditional else { return false }
                qqPrefersTraditionalLyrics = prefersTraditional
                if !appState.suppressPreferencesPersistence && !isPreviewSurface {
                    UserDefaults.standard.set(prefersTraditional, forKey: Self.qqTraditionalLyricsKey)
                }
                return true
            }
        }
        return false
    }

    func excludedBarrierWindowIDs() -> Set<CGWindowID> {
        guard let wid = excludedBarrierWindowIDProvider?(), wid != 0 else { return [] }
        return [wid]
    }

    func scheduleRestingSideClearanceRefresh(delayMs: Int = 140) {
        guard isSurfaceActive, !isPreviewSurface else { return }
        if isTransientOverflowRevealActiveProvider?() == true { return }
        restingClearanceRefreshTask?.cancel()
        restingClearanceRefreshTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.isSurfaceActive else { return }
            if self.isTransientOverflowRevealActiveProvider?() == true { return }
            self.refreshRestingSideClearance(animated: true)
        }
    }

    func refreshRestingSideClearance(animated: Bool = false) {
        if isTransientOverflowRevealActiveProvider?() == true,
           model.restingSideClearance < .greatestFiniteMagnitude {
            return
        }
        guard let screen = resolvedNotchedScreen(),
              let coordinates = notchMenuBarCoordinates(on: screen) else { return }
        let next = NotchRestingLayout.sideClearance(
            cutout: coordinates.cutout, menuBar: coordinates.bar,
            statusFrames: MenuBarOverflowController.visibleStatusFrames(excludingWindowIDs: excludedBarrierWindowIDs())
        )
        guard abs(next - model.restingSideClearance) >= 1.0 else { return }
        if animated && (model.isResting || (model.phase == .focusHUD && model.powerLayout != nil)) {
            withAnimation(notchAnimation(SaumMotion.Notch.morph)) {
                model.restingSideClearance = next
            }
        } else {
            model.restingSideClearance = next
        }
        syncPanelMousePassThrough()
    }

    static func makePreviewNowPlayingTrack(variant: Int) -> NowPlayingTrack {
        variant == 1
            ? NowPlayingTrack(
                source: .spotify,
                trackID: "preview:starlight",
                title: "Starlight",
                artist: "Muse",
                album: "Black Holes and Revelations",
                duration: 240,
                elapsedAtSnapshot: 42,
                snapshotDate: Date(),
                isPlaying: true
            )
            : NowPlayingTrack(
                source: .appleMusic,
                trackID: "preview:midnight-city",
                title: "Midnight City",
                artist: "M83",
                album: "Hurry Up, We're Dreaming",
                duration: 243,
                elapsedAtSnapshot: 78,
                snapshotDate: Date(),
                isPlaying: true
            )
    }

    func cyclePreviewMusicTrack() {
        let isFirst = model.nowPlayingTrack?.trackID == "preview:midnight-city"
        let variant = isFirst ? 1 : 0
        let cover = NotchNowPlayingArtworkFactory.previewCover(variant: variant)
        let track = Self.makePreviewNowPlayingTrack(variant: variant)
        handleNowPlayingUpdate(track: track, artwork: cover.image, tint: cover.accent)
    }

    func seekNowPlaying(to fraction: Double) {
        guard isSurfaceActive, let cur = model.nowPlayingTrack, cur.duration > 1.0 else { return }
        let clamped = min(max(fraction, 0), 1)
        performNotchHaptic(clamped == 0 || clamped == 1 ? .levelChange : .alignment)
        if isPreviewSurface || appState.suppressPreferencesPersistence {
            let next = cur.updating(elapsed: clamped * cur.duration, snapshotDate: Date())
            handleNowPlayingUpdate(track: next, artwork: model.nowPlayingArtwork, tint: model.nowPlayingAccentColor)
        } else {
            nowPlayingMonitor.seek(to: clamped)
        }
    }

    func openNowPlayingApp() {
        guard !isPreviewSurface else { return }
        nowPlayingMonitor.openSourceApp()
        collapse(userInitiated: true)
    }

}
