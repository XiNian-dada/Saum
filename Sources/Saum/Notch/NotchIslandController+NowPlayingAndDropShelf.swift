import AppKit
import QuickLookThumbnailing
import SwiftUI
import SaumCore
import UniformTypeIdentifiers

extension NotchIslandController {
    // MARK: - Direct Tap Dispatch & Sanctioned Now Playing Card

    func handleDirectNotchTap() {
        guard isSurfaceActive else { return }
        switch model.phase {
        case .collapsed, .hoverPeek:
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            if model.nowPlayingTrack?.isPlaying == true
                || (model.nowPlayingTrack != nil && !model.hasScheduleBadge && !model.hasTimerBadge) {
                openNowPlaying()
            } else {
                expand()
            }
        case .focusHUD, .volumeHUD:
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            expand()
        case .weatherGreeting:
            collapse(userInitiated: true)
        case .systemEvent:
            if case .timerComplete = model.systemEvent { break }
            collapse(userInitiated: true)
        case .schedulePeek, .notificationStack, .expanded, .dropShelf, .nowPlaying, .usbConnection, .audioConnection, .airPodsShowcase:
            break
        }
    }

    func handleNowPlayingUpdate(track: NowPlayingTrack?, artwork: NSImage?, tint: NSColor?) {
        guard isSurfaceActive else { return }
        let hadTrack = model.nowPlayingTrack != nil
        let hasTrack = track != nil
        let wasPlaying = model.nowPlayingTrack?.isPlaying == true
        let nextPlaying = track?.isPlaying == true
        let changedTrack = model.nowPlayingTrack?.trackID != track?.trackID
        let shouldAnimate = (hadTrack != hasTrack) || (wasPlaying != nextPlaying) || (model.phase == .nowPlaying && changedTrack)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if (!hadTrack && hasTrack) || (!wasPlaying && nextPlaying) {
            refreshRestingSideClearance()
        }

        let wasHoldingChin = model.hasCollapsedLyricContent
        let apply = {
            self.model.nowPlayingTrack = track
            self.model.nowPlayingArtwork = artwork
            if let tint {
                self.model.nowPlayingAccentColor = tint
            }
            if track == nil {
                self.model.holdCollapsedLyricChin = false
                self.model.nowPlayingLyrics = nil
                self.model.nowPlayingLyricsFailed = false
            } else if changedTrack {
                // Keep the collapsed chin steadily open across track skips while the next song's lyrics load
                // so the peninsula never retracts and re-expands on F9 / Next / Previous.
                self.model.holdCollapsedLyricChin = wasHoldingChin
                self.model.nowPlayingLyricsFailed = false
                if let nextTrack = track, self.model.nowPlayingLyrics?.id != MusicRecordingKey(nextTrack) {
                    self.model.nowPlayingLyrics = nil
                }
            }
            self.model.clockTick = Date()
        }
        if shouldAnimate {
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                apply()
            }
        } else {
            apply()
        }

        if track == nil {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            rawNowPlayingLyrics = nil
        } else if let track {
            if changedTrack, rawNowPlayingLyrics?.id != MusicRecordingKey(track) {
                rawNowPlayingLyrics = nil
            }
            observeQQMusicLyricScriptIfAvailable(for: track)
        }
        syncNowPlayingLyricsIfNeeded()

        if track == nil && model.phase == .nowPlaying {
            collapse()
        } else {
            syncNowPlayingTick()
        }
        syncPanelMousePassThrough()
    }

    func openNowPlaying() {
        guard isSurfaceActive, model.nowPlayingTrack != nil else { return }
        let previousPhase = model.phase
        let previousWidth = model.currentWidth
        let previousHeight = model.currentHeight
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        countdownTickTask?.cancel()
        countdownTickTask = nil
        delayedNotificationTask?.cancel()

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.16) : Self.expandSpring) {
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.audioInitialPose = nil
            model.audioPlacementSteps = []
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.showTimerPresetBar = false
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.isNotificationStackHovered = false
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

    func syncNowPlayingTick() {
        guard isSurfaceActive, let track = model.nowPlayingTrack else {
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
            return
        }
        let expandedNeedsTick = model.phase == .nowPlaying
            && (track.source.usesAccessibility || (track.isPlaying && track.duration > 0))
        let collapsedNeedsDesktopSync = model.isResting
            && model.showCollapsedLyrics
            && track.source.usesAccessibility
            && track.isPlaying
            && !isPreviewSurface
            && !appState.suppressPreferencesPersistence
        guard expandedNeedsTick || collapsedNeedsDesktopSync else {
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
            return
        }
        guard nowPlayingTickTask == nil else { return }
        nowPlayingTickTask = Task { [weak self] in
            while !Task.isCancelled {
                let desktop = self?.model.nowPlayingTrack?.source.usesAccessibility == true
                let isExpanded = self?.model.phase == .nowPlaying
                try? await Task.sleep(for: desktop ? .milliseconds(isExpanded ? 200 : 250) : .seconds(1))
                guard !Task.isCancelled, let self else { return }
                guard isSurfaceActive, let current = model.nowPlayingTrack else {
                    nowPlayingTickTask = nil
                    return
                }
                let stillExpanded = model.phase == .nowPlaying
                    && (current.source.usesAccessibility || (current.isPlaying && current.duration > 0))
                let stillCollapsedDesktop = model.isResting
                    && model.showCollapsedLyrics
                    && current.source.usesAccessibility
                    && current.isPlaying
                    && !isPreviewSurface
                    && !appState.suppressPreferencesPersistence
                guard stillExpanded || stillCollapsedDesktop else {
                    nowPlayingTickTask = nil
                    return
                }
                if desktop && !isPreviewSurface && !appState.suppressPreferencesPersistence {
                    nowPlayingMonitor.sampleDesktopPlayers()
                }
                if model.phase == .nowPlaying {
                    let now = Date()
                    if current.isPlaying && Int(current.estimatedElapsed(at: now)) != Int(current.estimatedElapsed(at: model.clockTick)) {
                        model.clockTick = now
                    }
                }
            }
        }
    }

    func toggleNowPlayingPlayPause() {
        guard isSurfaceActive, let cur = model.nowPlayingTrack else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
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
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if isPreviewSurface {
            cyclePreviewMusicTrack()
        } else {
            nowPlayingMonitor.nextTrack()
        }
    }

    func previousNowPlayingTrack() {
        guard isSurfaceActive else { return }
        model.nowPlayingSkipDirection = -1
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        if isPreviewSurface {
            cyclePreviewMusicTrack()
        } else {
            nowPlayingMonitor.previousTrack()
        }
    }

    func toggleNowPlayingLyrics() {
        guard isSurfaceActive else { return }
        let previousPhase = model.phase
        let previousWidth = model.currentWidth
        let previousHeight = model.currentHeight
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if isPreviewSurface {
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.showLyrics.toggle()
            }
        } else {
            let next = !appState.prefs.notchShowLyrics
            appState.prefs.notchShowLyrics = next
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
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
        guard isSurfaceActive, appState.prefs.notchIslandEnabled, appState.prefs.notchShowNowPlaying else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let next = !appState.prefs.notchShowCollapsedLyrics
        appState.prefs.notchShowCollapsedLyrics = next
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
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
        if !appState.suppressPreferencesPersistence && !isPreviewSurface {
            qqPrefersTraditionalLyrics = UserDefaults.standard.bool(forKey: Self.qqTraditionalLyricsKey)
        }
        guard isSurfaceActive, let track = model.nowPlayingTrack else {
            lyricsLoadTask?.cancel()
            lyricsLoadTask = nil
            lyricsLoadingKey = nil
            rawNowPlayingLyrics = nil
            model.nowPlayingLyrics = nil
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
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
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
                    guard !Task.isCancelled else { group.cancelAll(); return }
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
        if let track = model.nowPlayingTrack, MusicRecordingKey(track) == entry.id {
            observeQQMusicLyricScriptIfAvailable(for: track)
        }
        let displayedLyrics: SongLyrics? = {
            guard let raw = entry.lyrics else { return nil }
            if model.nowPlayingTrack?.source == .qqMusic && qqPrefersTraditionalLyrics {
                return raw.convertingToTraditionalChinese()
            }
            return raw
        }()
        let displayedEntry = (id: entry.id, lyrics: displayedLyrics)
        let hasTimedLyrics = displayedLyrics.map { !$0.lines.isEmpty } ?? false
        let durationReady = (model.nowPlayingTrack?.duration ?? 0) > 1.0
        let shouldReleaseHold = hasTimedLyrics || durationReady
        let shouldAnimateChin = model.isResting && model.showCollapsedLyrics
        if shouldAnimateChin {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.nowPlayingLyricsFailed = failed
                model.nowPlayingLyrics = displayedEntry
                if shouldReleaseHold { model.holdCollapsedLyricChin = false }
            }
        } else {
            model.nowPlayingLyricsFailed = failed
            model.nowPlayingLyrics = displayedEntry
            if shouldReleaseHold { model.holdCollapsedLyricChin = false }
        }
        syncPanelMousePassThrough()
    }

    /// Automatically tracks whether QQ Music is configured for Traditional Chinese lyrics whenever
    /// its foreground lyric table is visible, so minimizing QQ Music preserves Traditional script seamlessly.
    func observeQQMusicLyricScriptIfAvailable(for track: NowPlayingTrack) {
        guard track.source == .qqMusic,
              let cue = track.liveLyric,
              let rawEntry = rawNowPlayingLyrics,
              rawEntry.id == MusicRecordingKey(track),
              let rawLyrics = rawEntry.lyrics,
              !rawLyrics.lines.isEmpty else { return }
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
                if qqPrefersTraditionalLyrics != prefersTraditional {
                    qqPrefersTraditionalLyrics = prefersTraditional
                    if !appState.suppressPreferencesPersistence && !isPreviewSurface {
                        UserDefaults.standard.set(prefersTraditional, forKey: Self.qqTraditionalLyricsKey)
                    }
                    let refreshed = prefersTraditional ? rawLyrics.convertingToTraditionalChinese() : rawLyrics
                    model.nowPlayingLyrics = (rawEntry.id, refreshed)
                }
                return
            }
        }
    }

    func excludedBarrierWindowIDs() -> Set<CGWindowID> {
        guard let wid = excludedBarrierWindowIDProvider?(), wid != 0 else { return [] }
        return [wid]
    }

    func scheduleRestingSideClearanceRefresh(delayMs: Int = 140) {
        guard isSurfaceActive, !isPreviewSurface else { return }
        restingClearanceRefreshTask?.cancel()
        restingClearanceRefreshTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, self.isSurfaceActive else { return }
            self.refreshRestingSideClearance(animated: true)
        }
    }

    func refreshRestingSideClearance(animated: Bool = false) {
        guard let screen = resolvedNotchedScreen(),
              let coordinates = notchMenuBarCoordinates(on: screen) else { return }
        let next = NotchRestingLayout.sideClearance(
            cutout: coordinates.cutout, menuBar: coordinates.bar,
            statusFrames: MenuBarOverflowController.visibleStatusFrames(excludingWindowIDs: excludedBarrierWindowIDs())
        )
        guard abs(next - model.restingSideClearance) >= 1.0 else { return }
        if animated && model.isResting {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
                model.restingSideClearance = next
            }
        } else {
            model.restingSideClearance = next
        }
        syncPanelMousePassThrough()
    }

    func cyclePreviewMusicTrack() {
        let isFirst = model.nowPlayingTrack?.trackID == "preview:midnight-city"
        let cover = NotchNowPlayingArtworkFactory.previewCover(variant: isFirst ? 1 : 0)
        let track: NowPlayingTrack = isFirst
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
        handleNowPlayingUpdate(track: track, artwork: cover.image, tint: cover.accent)
    }

    func seekNowPlaying(to fraction: Double) {
        guard isSurfaceActive, let cur = model.nowPlayingTrack, cur.duration > 1.0 else { return }
        let clamped = min(max(fraction, 0), 1)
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

    // MARK: - Notch Drop Shelf (Zero-Overhead File Drop Tray)

    static var clipboardStagingDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SaumDropShelfClipboard", isDirectory: true)
    }

    func openDropShelf(targeted: Bool) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchDropShelfEnabled else { return }
        if !didPruneStaleClipboardStaging && !isPreviewSurface && !appState.suppressPreferencesPersistence {
            didPruneStaleClipboardStaging = true
            pruneStaleClipboardStagingFiles()
        }
        let previousPhase = model.phase
        let previousWidth = model.currentWidth
        let previousHeight = model.currentHeight
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.expandSpring) {
            model.audioNotice = nil
            model.audioCardSessionID = nil
            model.usbNotice = nil
            model.weatherNotice = nil
            model.volumeState = nil
            model.systemEvent = nil
            model.focusHUD = nil
            model.previewEvent = nil
            model.isPersistentSchedulePeek = false
            model.showTimerPresetBar = false
            model.visibleNotifications = []
            model.notificationOverflowCount = 0
            model.dropShelfStatusMessage = nil
            model.isDropTargeted = targeted
            model.phase = .dropShelf
        }
        armCardShrinkAnchorIfNeeded(
            fromPreviousPhase: previousPhase,
            previousWidth: previousWidth,
            previousHeight: previousHeight
        )
        syncPanelMousePassThrough()
        if !isPreviewSurface { installDismissMonitors() }
    }

    func handleDropShelfHoverChanged(_ targeted: Bool, fromSensor: Bool) {
        guard isSurfaceActive, appState.prefs.notchDropShelfEnabled else { return }
        if fromSensor {
            sensorDropTargeted = targeted
        } else {
            panelDropTargeted = targeted
        }
        let combined = sensorDropTargeted || panelDropTargeted
        if combined {
            dropUntargetTask?.cancel()
            dropUntargetTask = nil
            dropReleaseCleanupTask?.cancel()
            hoverLeaveTask?.cancel()
            panel?.ignoresMouseEvents = false
            isPointerInsideIsland = true
            if model.phase != .dropShelf {
                openDropShelf(targeted: true)
            } else if !model.isDropTargeted {
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
                    model.isDropTargeted = true
                }
            }
        } else {
            // Brief 80ms handoff grace so moving a drag from `dropSensorPanel` onto the newly bloomed
            // main `panel` never flickers `isDropTargeted` off between `draggingExited` and `draggingEntered`.
            dropUntargetTask?.cancel()
            dropUntargetTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, self.isSurfaceActive, !self.sensorDropTargeted, !self.panelDropTargeted else { return }
                self.isPointerInsideIsland = self.isPointInsideIsland(NSEvent.mouseLocation, currentlyInside: false)
                let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
                    self.model.isDropTargeted = false
                }
                self.syncPanelMousePassThrough()
                if self.model.phase == .dropShelf && self.model.dropShelfItems.isEmpty {
                    self.hoverLeaveTask?.cancel()
                    self.hoverLeaveTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(260))
                        guard !Task.isCancelled, let self,
                              self.model.phase == .dropShelf,
                              !self.model.isDropTargeted,
                              !self.sensorDropTargeted,
                              !self.panelDropTargeted,
                              self.model.dropShelfItems.isEmpty else { return }
                        self.collapse()
                    }
                }
            }
        }
    }

    func handleDroppedFiles(_ urls: [URL]) {
        guard isSurfaceActive, appState.prefs.notchDropShelfEnabled else { return }
        dropUntargetTask?.cancel()
        dropUntargetTask = nil
        dropReleaseCleanupTask?.cancel()
        dropReleaseCleanupTask = nil
        sensorDropTargeted = false
        panelDropTargeted = false
        let incoming: [NotchDropItem] = urls.map { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedNameKey])
            return NotchDropItem(
                url: url,
                fileName: values?.localizedName ?? url.lastPathComponent,
                isDirectory: values?.isDirectory ?? false,
                fileSizeBytes: values?.fileSize.map(Int64.init)
            )
        }
        let result = dropShelfQueue.addReturningEvicted(incoming)
        deleteManagedTempFiles(result.evicted)
        guard result.addedCount > 0 else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        syncDropShelfModel()
        if model.phase != .dropShelf {
            openDropShelf(targeted: false)
        } else {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
                model.isDropTargeted = false
                model.dropShelfStatusMessage = nil
            }
        }
    }

    /// Pastes local files or image data (PNG, JPEG, GIF, HEIC, WebP, or TIFF converted losslessly to PNG)
    /// from the system pasteboard into the Drop Shelf. Deduplicates repeated pastes of the same image bytes
    /// and stages temporary image files cleanly under `$TMPDIR/SaumDropShelfClipboard`.
    @discardableResult
    func pasteFromClipboardToDropShelf(from pasteboard: NSPasteboard = .general) -> Bool {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchDropShelfEnabled else { return false }

        // 1. Prefer existing local file URLs (e.g., copied from Finder) without creating duplicate temp copies.
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            let existing = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                handleDroppedFiles(existing)
                return true
            }
        }
        if let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            let existing = paths
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                handleDroppedFiles(existing)
                return true
            }
        }

        // 2. Otherwise extract image payload from pasteboard (preserving lossless PNG/GIF/JPEG/HEIC/WebP bytes,
        //    and converting uncompressed macOS TIFF clipboard captures into compact lossless PNG).
        guard let extracted = Self.extractImagePayload(from: pasteboard),
              extracted.data.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
              extracted.data.count <= NotchDropClipboardPlanner.maxClipboardImageBytes,
              let decodedImage = NSImage(data: extracted.data),
              decodedImage.size.width >= 1,
              decodedImage.size.height >= 1 else {
            showDropShelfTransientStatus(appState.t("notch.drop.paste_empty"))
            return false
        }

        let hash = NotchDropClipboardPlanner.contentFingerprint(for: extracted.data)
        if let existing = dropShelfQueue.existingItem(matchingContentHash: hash),
           FileManager.default.fileExists(atPath: existing.url.path) {
            let promoted = dropShelfQueue.addReturningEvicted([existing])
            deleteManagedTempFiles(promoted.evicted)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            model.dropShelfStatusMessage = nil
            syncDropShelfModel()
            return true
        }

        let stagingDir = Self.clipboardStagingDirectory
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            showDropShelfTransientStatus(appState.t("notch.drop.paste_empty"))
            return false
        }

        let now = Date()
        var fileName = NotchDropClipboardPlanner.suggestedFileName(
            format: extracted.format,
            at: now,
            language: appState.language
        )
        var destURL = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        if fm.fileExists(atPath: destURL.path) {
            fileName = NotchDropClipboardPlanner.suggestedFileName(
                format: extracted.format,
                at: now,
                language: appState.language,
                collisionSuffix: String(hash.prefix(6))
            )
            destURL = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        }

        do {
            try extracted.data.write(to: destURL, options: .atomic)
        } catch {
            showDropShelfTransientStatus(appState.t("notch.drop.paste_empty"))
            return false
        }

        let item = NotchDropItem(
            url: destURL,
            fileName: fileName,
            isDirectory: false,
            fileSizeBytes: Int64(extracted.data.count),
            addedAt: now,
            isManagedTempFile: true,
            contentHash: hash
        )

        // Pre-render a crisp square preview thumbnail immediately so Frame 0 never flashes a generic icon.
        let previewThumb = Self.makeSquareThumbnail(from: decodedImage, pixelSide: 136)
        model.dropShelfIcons[item.id] = previewThumb
        model.dropShelfThumbnailIDs.insert(item.id)

        let result = dropShelfQueue.addReturningEvicted([item])
        deleteManagedTempFiles(result.evicted)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        model.dropShelfStatusMessage = nil
        syncDropShelfModel()
        if model.phase != .dropShelf {
            openDropShelf(targeted: false)
        }
        return true
    }

    /// Stages a captured screenshot PNG into `$TMPDIR/SaumDropShelfClipboard`, pre-renders its Drop Shelf
    /// thumbnail immediately, and reveals the Drop Shelf when Notch Island Drop Shelf is enabled.
    @discardableResult
    func ingestScreenshotData(_ pngData: Data, image: NSImage, at now: Date = Date()) -> Bool {
        guard pngData.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
              pngData.count <= NotchDropClipboardPlanner.maxClipboardImageBytes,
              image.size.width >= 1,
              image.size.height >= 1 else {
            return false
        }

        let hash = NotchDropClipboardPlanner.contentFingerprint(for: pngData)
        if let existing = dropShelfQueue.existingItem(matchingContentHash: hash),
           FileManager.default.fileExists(atPath: existing.url.path) {
            let promoted = dropShelfQueue.addReturningEvicted([existing])
            deleteManagedTempFiles(promoted.evicted)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            model.dropShelfStatusMessage = nil
            syncDropShelfModel()
            revealDropShelfAfterScreenshotIngestIfEnabled()
            return true
        }

        let stagingDir = Self.clipboardStagingDirectory
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            return false
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH-mm-ss"
        let stamp = formatter.string(from: now)
        let prefix = AppLanguage.resolveCode(for: appState.language) == "zh-Hans" ? "截图" : "Screenshot"
        var fileName = "\(prefix)_\(stamp).png"
        var destURL = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        if fm.fileExists(atPath: destURL.path) {
            fileName = "\(prefix)_\(stamp)_\(String(hash.prefix(6))).png"
            destURL = stagingDir.appendingPathComponent(fileName, isDirectory: false)
        }

        do {
            try pngData.write(to: destURL, options: .atomic)
        } catch {
            return false
        }

        let item = NotchDropItem(
            url: destURL,
            fileName: fileName,
            isDirectory: false,
            fileSizeBytes: Int64(pngData.count),
            addedAt: now,
            isManagedTempFile: true,
            contentHash: hash
        )

        // Pre-render a crisp square preview thumbnail immediately so Frame 0 never flashes a generic icon.
        let previewThumb = Self.makeSquareThumbnail(from: image, pixelSide: 136)
        model.dropShelfIcons[item.id] = previewThumb
        model.dropShelfThumbnailIDs.insert(item.id)

        let result = dropShelfQueue.addReturningEvicted([item])
        deleteManagedTempFiles(result.evicted)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        model.dropShelfStatusMessage = nil
        syncDropShelfModel()
        revealDropShelfAfterScreenshotIngestIfEnabled()
        return true
    }

    private func revealDropShelfAfterScreenshotIngestIfEnabled() {
        guard appState.prefs.notchDropShelfEnabled && appState.prefs.notchIslandEnabled else { return }
        if !isSurfaceActive {
            syncEnabledState()
        }
        guard isSurfaceActive else { return }
        if model.phase != .dropShelf {
            openDropShelf(targeted: false)
        } else {
            let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(rm ? .easeOut(duration: 0.12) : .spring(duration: 0.22, bounce: 0.12)) {
                model.isDropTargeted = false
                model.dropShelfStatusMessage = nil
            }
            syncPanelMousePassThrough()
        }
    }

    /// Computes a compact target rect anchored in the Notch Island's left wing for screenshot fly-in animations.
    func screenshotFlyInTargetRect(forScreen screen: NSScreen? = nil) -> NSRect {
        let targetScreen = resolvedNotchedScreen() ?? targetNotchScreen() ?? screen ?? NSScreen.main
        let size = NSSize(width: 28, height: 22)
        guard let targetScreen else {
            return NSRect(origin: .zero, size: size)
        }

        let centerX: CGFloat
        let notchWidth: CGFloat
        let notchHeight: CGFloat
        if isSurfaceActive && panel?.screen == targetScreen && cachedPanelMidX > 0 {
            centerX = cachedPanelMidX + model.currentHorizontalOffset
            notchWidth = model.notchWidth
            notchHeight = model.notchHeight
        } else {
            centerX = NotchSchedulePlanner.notchCenterX(
                screenFrame: targetScreen.frame,
                auxiliaryTopLeft: targetScreen.auxiliaryTopLeftArea,
                auxiliaryTopRight: targetScreen.auxiliaryTopRightArea
            )
            let geo = NotchSchedulePlanner.notchGeometry(
                screenFrame: targetScreen.frame,
                auxiliaryTopLeft: targetScreen.auxiliaryTopLeftArea,
                auxiliaryTopRight: targetScreen.auxiliaryTopRightArea
            )
            notchWidth = geo.notchWidth
            let safeTop = targetScreen.safeAreaInsets.top
            notchHeight = (geo.hasHardwareNotch && safeTop >= 22 && safeTop <= 50) ? safeTop : geo.notchHeight
        }

        let topY = round(targetScreen.frame.maxY)
        let targetCenterX = centerX - notchWidth * 0.5 - 18
        let targetCenterY = topY - notchHeight * 0.5
        return NSRect(
            x: round(targetCenterX - size.width * 0.5),
            y: round(targetCenterY - size.height * 0.5),
            width: size.width,
            height: size.height
        )
    }

    private func showDropShelfTransientStatus(_ message: String) {
        dropShelfStatusTask?.cancel()
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.12) : .easeOut(duration: 0.16)) {
            model.dropShelfStatusMessage = message
        }
        dropShelfStatusTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, let self, self.model.dropShelfStatusMessage == message else { return }
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.20)) {
                self.model.dropShelfStatusMessage = nil
            }
        }
    }

    private static func extractImagePayload(
        from pasteboard: NSPasteboard
    ) -> (data: Data, format: NotchDropClipboardPlanner.ImageFormat)? {
        let directCandidates: [(NSPasteboard.PasteboardType, NotchDropClipboardPlanner.ImageFormat)] = [
            (.png, .png),
            (NSPasteboard.PasteboardType("com.compuserve.gif"), .gif),
            (NSPasteboard.PasteboardType("public.jpeg"), .jpeg),
            (NSPasteboard.PasteboardType("public.heic"), .heic),
            (NSPasteboard.PasteboardType("org.webmproject.webp"), .webp)
        ]
        for (type, format) in directCandidates {
            if let data = pasteboard.data(forType: type),
               data.count >= NotchDropClipboardPlanner.minClipboardImageBytes,
               data.count <= NotchDropClipboardPlanner.maxClipboardImageBytes {
                return (data, format)
            }
        }
        if let tiffData = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]),
           !pngData.isEmpty {
            return (pngData, .png)
        }
        if let img = NSImage(pasteboard: pasteboard),
           let tiffData = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]),
           !pngData.isEmpty {
            return (pngData, .png)
        }
        return nil
    }

    private static func makeSquareThumbnail(from image: NSImage, pixelSide: CGFloat) -> NSImage {
        let side = max(34, pixelSide)
        let targetSize = NSSize(width: side, height: side)
        let src = image.size
        return NSImage(size: targetSize, flipped: false) { _ in
            NSGraphicsContext.current?.imageInterpolation = .high
            if src.width > 0 && src.height > 0 {
                let scale = max(side / src.width, side / src.height)
                let drawW = src.width * scale
                let drawH = src.height * scale
                let rect = NSRect(x: (side - drawW) * 0.5, y: (side - drawH) * 0.5, width: drawW, height: drawH)
                image.draw(in: rect, from: .zero, operation: .copy, fraction: 1.0)
            }
            return true
        }
    }

    func deleteManagedTempFiles(_ items: [NotchDropItem]) {
        guard !items.isEmpty else { return }
        let stagingDir = Self.clipboardStagingDirectory
        let activePaths = Set(dropShelfQueue.items.map(\.canonicalPath))
        for item in items {
            guard !activePaths.contains(item.canonicalPath),
                  NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
                      url: item.url,
                      stagingDirectory: stagingDir,
                      isManagedTempFile: item.isManagedTempFile
                  ) else {
                continue
            }
            try? FileManager.default.removeItem(at: item.url)
        }
    }

    private func pruneStaleClipboardStagingFiles() {
        let stagingDir = Self.clipboardStagingDirectory
        let activePaths = Set(dropShelfQueue.items.map(\.canonicalPath))
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: stagingDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for url in files {
                let path = url.standardizedFileURL.path
                guard !activePaths.contains(path),
                      NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
                          url: url,
                          stagingDirectory: stagingDir,
                          isManagedTempFile: true
                      ) else {
                    continue
                }
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                if let modified = values?.contentModificationDate, modified < cutoff {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    func syncDropShelfModel() {
        let items = dropShelfQueue.items
        var icons = model.dropShelfIcons
        let validIDs = Set(items.map(\.id))
        icons = icons.filter { validIDs.contains($0.key) }
        let thumbIDs = model.dropShelfThumbnailIDs.intersection(validIDs)

        for (id, task) in dropShelfThumbnailTasks where !validIDs.contains(id) {
            task.cancel()
            dropShelfThumbnailTasks.removeValue(forKey: id)
        }

        for item in items where icons[item.id] == nil {
            let icon = NSWorkspace.shared.icon(forFile: item.url.path)
            let sized = (icon.copy() as? NSImage) ?? icon
            sized.size = NSSize(width: 34, height: 34)
            icons[item.id] = sized
        }

        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(rm ? .easeOut(duration: 0.14) : Self.morphSpring) {
            model.dropShelfItems = items
            model.dropShelfIcons = icons
            model.dropShelfThumbnailIDs = thumbIDs
        }

        // On-demand native QuickLook thumbnail upgrade for stowed images/PDFs/videos (zero polling, auto-cancelled on removal).
        guard !isPreviewSurface, !appState.suppressPreferencesPersistence else { return }
        let scale = max(1.0, panel?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        for item in items where !item.isDirectory && !thumbIDs.contains(item.id) && dropShelfThumbnailTasks[item.id] == nil {
            guard FileManager.default.fileExists(atPath: item.url.path) else { continue }
            let itemID = item.id
            let fileURL = item.url
            dropShelfThumbnailTasks[itemID] = Task { [weak self] in
                let request = QLThumbnailGenerator.Request(
                    fileAt: fileURL,
                    size: CGSize(width: 68, height: 68),
                    scale: scale,
                    representationTypes: .thumbnail
                )
                let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                guard !Task.isCancelled, let self else { return }
                self.dropShelfThumbnailTasks.removeValue(forKey: itemID)
                guard let rep, rep.type == .thumbnail,
                      self.dropShelfQueue.items.contains(where: { $0.id == itemID }) else { return }
                let img = rep.nsImage
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                    self.model.dropShelfIcons[itemID] = img
                    self.model.dropShelfThumbnailIDs.insert(itemID)
                }
            }
        }
    }

    func cancelDropShelfThumbnailTasks() {
        for task in dropShelfThumbnailTasks.values {
            task.cancel()
        }
        dropShelfThumbnailTasks.removeAll(keepingCapacity: false)
    }

    func revealDropShelfItem(_ item: NotchDropItem) {
        guard !isPreviewSurface else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func removeDropShelfItem(id: UUID) {
        dropShelfThumbnailTasks.removeValue(forKey: id)?.cancel()
        if let removed = dropShelfQueue.remove(id: id) {
            deleteManagedTempFiles([removed])
        }
        syncDropShelfModel()
        if dropShelfQueue.isEmpty && model.phase == .dropShelf {
            collapse(userInitiated: true)
        }
    }

    func clearDropShelf() {
        cancelDropShelfThumbnailTasks()
        let removed = dropShelfQueue.clear()
        deleteManagedTempFiles(removed)
        model.dropShelfItems = []
        model.dropShelfIcons.removeAll(keepingCapacity: false)
        model.dropShelfThumbnailIDs.removeAll(keepingCapacity: false)
        model.isDropTargeted = false
        model.dropShelfStatusMessage = nil
        if model.phase == .dropShelf {
            collapse(userInitiated: true)
        }
    }

    func airDropShelfItems() {
        guard !isPreviewSurface else { return }
        let urls = dropShelfQueue.urls
        guard !urls.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else {
            return
        }
        service.perform(withItems: urls)
    }

}
