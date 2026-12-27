import AppKit
import OSLog
import QuartzCore
import SwiftUI
import SaumCore

/// Manages the pure-black Notch Island (`NSPanel`), hardware notch geometry tracking, peripheral/context monitors,
/// and zero-interference mouse pass-through (`ignoresMouseEvents = true` whenever the pointer is outside the active
/// notch silhouette so menu-bar clicks and Force Touch are never intercepted).
///
/// Extension Map:
/// - `+PanelLifecycle`: Screen-change geometry, `NSPanel` creation/teardown, and `NotchSurfaceActions` wiring.
/// - `+Interaction`: Hover dwell, scroll-wheel rubber-band stretch, direct tap routing, and auto-collapse guards.
/// - `+SystemEvents` & `+SystemEventQueue`: Ordered HUD queue for volume, brightness, privacy, USB, audio, and BLE.
/// - `+NowPlaying`, `+Lyrics`, `+Downloads`, `+NotificationsAndSchedule`, `+DropShelf`, `+Timers`: Feature surfaces.
///
/// Troubleshooting:
/// - Island refuses to collapse: check `isPointerInsideIsland`, `isAudioOutputMenuPresented`, `suppressHoverUntil`,
///   and active transient HUD tasks in `NotchIslandController+Interaction.swift`.
/// - Flash/blank frame on collapse: ensure outgoing card payload is cleared inside the same `withAnimation` block
///   or after transition settle, never synchronously on frame 0 before phase change.
@MainActor
final class NotchIslandController {
    static let canvasWidth: CGFloat = 544
    static let canvasHeight: CGFloat = 336

    // Apple Dynamic Island physics (WWDC23 Springs: dampingRatio = 1 - bounce):
    // aliases to `SaumMotion.Notch` so outer container and internal subviews share one motion ramp.
    static let hoverPeekSpring: Animation = SaumMotion.Notch.hoverPeek
    static let expandSpring: Animation = SaumMotion.Notch.expand
    static let collapseSpring: Animation = SaumMotion.Notch.collapse
    static let hudSpring: Animation = SaumMotion.Notch.hud
    static let morphSpring: Animation = SaumMotion.Notch.morph

    var motionAccessibilityOverride: Bool?
    var effectiveReduceMotion: Bool { motionAccessibilityOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func notchAnimation(_ animation: Animation) -> Animation {
        SaumMotion.Notch.adaptive(animation, reduceMotion: effectiveReduceMotion)
    }

    let appState: AppState
    let model = NotchIslandModel()

    var onOpenMainPopover: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onTriggerMenuBarShelf: (() -> Void)?
    var onCaptureScreenshot: (() -> Void)?
    var onStartCleaningMode: (() -> Void)?
    var isSuppressedForCleaningMode = false
    var onNotificationAccessChanged: ((_ axGranted: Bool?, _ dbGranted: Bool) -> Void)?
    var excludedBarrierWindowIDProvider: (() -> CGWindowID?)?
    var isTransientOverflowRevealActiveProvider: (() -> Bool)?

    let focusMonitor: FocusModeMonitor
    let calendarMonitor = CalendarEventMonitor()
    let usbMonitor = NotchUSBMonitor()
    let audioMonitor = NotchAudioMonitor()
    let weatherMonitor: NotchWeatherMonitor
    let volumeMonitor = NotchVolumeMonitor()
    let brightnessMonitor = NotchBrightnessMonitor()
    let privacySensorMonitor = NotchPrivacySensorMonitor()
    let networkMonitor = NotchNetworkMonitor()
    let bluetoothHIDMonitor = NotchBluetoothHIDMonitor()
    let nowPlayingMonitor = NotchNowPlayingMonitor()
    let downloadMonitor = NotchDownloadMonitor()
    var downloadDismissTask: Task<Void, Never>?
    var pendingCompletedDownload: DownloadProgressItem?
    let airPodsProximityMonitor = AirPodsProximityMonitor()
    let audioRoutingController = NotchAudioRoutingController()
    let mirrorController = NotchMirrorSessionController()
    var isAudioOutputMenuPresented = false
    var mirrorPrivacySuppressionUntil: ContinuousClock.Instant?
    var dropShelfGIFExportTask: Task<Void, Never>?
    var airPodsMorphTask: Task<Void, Never>?
    var pendingAirPodsHandoffNotice: NotchAudioNotice? {
        get { model.airPodsShowcaseHandoffNotice }
        set { model.airPodsShowcaseHandoffNotice = newValue }
    }
    var airPodsMorphStartedAt: ContinuousClock.Instant?
    var nowPlayingTickTask: Task<Void, Never>?
    var batteryMilestoneTracker = BatteryMilestoneTracker()
    var pendingWeather: (notice: WeatherGreetingNotice, receivedAt: ContinuousClock.Instant)?
    var pendingSystemEvents: [NotchSystemEventQueue.Kind: (payload: NotchSystemEventPayload, receivedAt: ContinuousClock.Instant)] = [:]
    var systemEventQueue = NotchSystemEventQueue()
    var timerTickTask: Task<Void, Never>?
    var keepAwakeTickTask: Task<Void, Never>?
    var countdownHintTask: Task<Void, Never>?
    var countdownHintDismissTask: Task<Void, Never>?
    var triggeredCountdownHintKeys: Set<String> = []
    var lyricsLoadTask: Task<Void, Never>?
    var lyricsLoadingKey: MusicRecordingKey?
    var rawNowPlayingLyrics: (id: MusicRecordingKey, lyrics: SongLyrics?)?
    static let qqTraditionalLyricsKey = "Saum.qqMusicPrefersTraditionalLyrics"
    var qqPrefersTraditionalLyrics: Bool = false
    var volumePreviewTask: Task<Void, Never>?
    var volumeBoundaryStep = 0
    var dropShelfQueue = NotchDropShelfQueue()
    var dropShelfThumbnailTasks: [UUID: Task<Void, Never>] = [:]
    let dropShelfPasteHotkey = ScopedDropShelfPasteHotkey()
    var dropShelfStatusTask: Task<Void, Never>?
    var workspaceActivationObserver: NSObjectProtocol?
    var didPruneStaleClipboardStaging = false
    var dropSensorPanel: NotchDropSensorPanel?
    var sensorDropTargeted = false
    var panelDropTargeted = false
    var dropUntargetTask: Task<Void, Never>?
    var dragPasteboardChangeCountAtMouseDown: Int = -1
    var cachedDragPasteboardChangeCount: Int = -1
    var cachedDragHasFileURL: Bool = false
    var globalMouseUpMonitor: Any?
    var localMouseUpMonitor: Any?
    var dropReleaseCleanupTask: Task<Void, Never>?
    var pendingUSB = PendingUSBNotices()
    var usbShownAt: ContinuousClock.Instant?
    var audioShownAt: ContinuousClock.Instant?
    var audioHoldUntil: ContinuousClock.Instant?
    var audioReturning = false
    var audioDisconnectGraceTask: Task<Void, Never>?
    var pendingAudio: (
        notice: NotchAudioNotice,
        initialPose: NotchAudioNotice.Placement?,
        steps: [NotchAudioNotice.Placement],
        receivedAt: ContinuousClock.Instant
    )?
    var displayDevices = ExternalDisplayConnections()
    var displayChangeTask: Task<Void, Never>?
    var deferredEjections: [UInt64: Task<Void, Never>] = [:]
    var usbUpdateTask: Task<Void, Never>?
    var onPeripheralPreviewCollapsed: (() -> Void)?
    var delayedNotificationTask: Task<Void, Never>?
    let notificationMonitor = NotchNotificationMonitor()
    var notificationQueue = NotchNotificationQueue()
    var notificationIcons: [String: NSImage] = [:]
    func visibleNotificationRows() -> [NotchNotificationRow] {
        notificationQueue.visibleItems.map { NotchNotificationRow(item: $0, icon: notificationIcons[$0.id]) }
    }
    var axBannerByNotificationID: [String: AXUIElement] = [:]
    var notificationExpiryTask: Task<Void, Never>?
    var lastSyncedNotificationMode: NotchNotificationMode?

    var panel: NSPanel?
    var appliedPolicy: NotchPresentationPolicy?
    var presentationObservation: NSKeyValueObservation?
    var screenObserver: NSObjectProtocol?
    var globalMouseMoveMonitor: Any?
    var globalMouseDragMonitor: Any?
    var localMouseMoveMonitor: Any?
    var globalNotchClickMonitor: Any?
    var globalFlagsMonitor: Any?
    var localFlagsMonitor: Any?
    var globalClickMonitor: Any?
    var localKeyMonitor: Any?
    var hoverEnterTask: Task<Void, Never>?
    var rubberBandResetTask: Task<Void, Never>?
    var hoverAutoExpandTask: Task<Void, Never>?
    var hoverLeaveTask: Task<Void, Never>?
    var hudDismissTask: Task<Void, Never>?
    var detailsRevealTask: Task<Void, Never>?
    var restingClearanceRefreshTask: Task<Void, Never>?
    var countdownTickTask: Task<Void, Never>?
    var settingsPreview: NotchIslandController?
    var settingsPreviewTask: Task<Void, Never>?
    var previewIPhoneVariantIndex = 0
    var previewIPadVariantIndex = 0
    let isPreviewSurface: Bool
    let isEmbeddedShowcase: Bool
    var remindedEventIDs: Set<String> = []
    var remindedEventOrder = OrderedUniqueFIFO<String>(capacity: 96)
    var dismissedCountdownEventIDs: Set<String> = []
    /// True while the user has enabled Notch Island (keeps `screenObserver` alive across clamshell / hot-plug).
    var isStarted = false
    /// True ONLY while an active hardware-notched display is connected and the floating panel & monitors are live.
    var isSurfaceActive = false
    var isPointerInsideIsland = false
    var pointerApproach = IslandPointerApproach()
    var cardShrinkAnchorRect: CGRect?
    var lastSyncedShowCalendar: Bool?
    var lastSyncedLanguage: AppLanguage?
    var lastObservedExternalPower: Bool?
    var lastObservedCapsLock: Bool?
    var lastScrollGestureAt: CFAbsoluteTime = 0
    var suppressHoverUntil: CFAbsoluteTime = 0
    var cachedPanelMidX: CGFloat = 0
    var cachedPanelTopY: CGFloat = 0
    var cachedOtherScreenFrames: [CGRect] = []

    var isPanelAlive: Bool {
        panel != nil
    }

    var isPanelVisibleForBench: Bool {
        panel?.isVisible == true
    }

    var isPanelIgnoringMouseEvents: Bool {
        panel?.ignoresMouseEvents ?? true
    }

    /// Horizontal extent of the collapsed island at menu-bar glyph height.
    var collapsedHorizontalBoundsOnScreen: (screen: NSScreen, minX: CGFloat, maxX: CGFloat)? {
        guard isSurfaceActive, panel != nil, let screen = targetNotchScreen() else { return nil }
        let bodyHalfWidth = model.restingLayout(isHovering: false).bodyWidth * 0.5
        let center = cachedPanelMidX + model.currentHorizontalOffset
        return (screen, center - bodyHalfWidth, center + bodyHalfWidth)
    }

    var panelContentViewForBench: NSView? {
        panel?.contentView
    }

    var showingPeripheralNotice: Bool {
        model.phase == .usbConnection || model.phase == .audioConnection
    }

    init(appState: AppState, isPreviewSurface: Bool = false, isEmbeddedShowcase: Bool = false) {
        self.appState = appState
        self.model.language = appState.language
        self.focusMonitor = FocusModeMonitor(language: appState.language)
        self.weatherMonitor = NotchWeatherMonitor(language: appState.language)
        self.isPreviewSurface = isPreviewSurface || isEmbeddedShowcase
        self.isEmbeddedShowcase = isEmbeddedShowcase
        model.onLeaveInteractiveCard = { [weak self] in self?.removeDismissMonitors() }
        model.onNotificationsPayloadCleared = { [weak self] in
            self?.resumeNotificationExpirationAfterHover()
        }
        model.onDownloadInteractionChanged = { [weak self] active in
            guard let self, model.phase == .downloadProgress else { return }
            model.isDownloadInteractionActive = active
            scheduleDownloadDismiss()
        }
        notificationMonitor.onIconUpdated = { [weak self] id, icon in
            guard let self, self.notificationQueue.items.contains(where: { $0.id == id }) else { return }
            self.notificationIcons[id] = icon
            if let index = self.model.visibleNotifications.firstIndex(where: { $0.id == id }) {
                self.model.visibleNotifications[index].icon = icon
            }
        }
        guard !self.isPreviewSurface else { return }
        appState.hasHardwareNotchScreen = (Self.selectPhysicalNotchScreen() != nil)

        weatherMonitor.onGreetingReady = { [weak self] notice in
            self?.receiveWeatherGreeting(notice) ?? false
        }
        weatherMonitor.onLocationAccessChanged = { [weak self] status in
            guard let self else { return }
            if self.appState.weatherLocationAccessStatus != status {
                self.appState.weatherLocationAccessStatus = status
            }
        }
        weatherMonitor.onDetectedCityChanged = { [weak self] city in
            guard let self else { return }
            if self.appState.weatherDetectedCityName != city {
                self.appState.weatherDetectedCityName = city
            }
        }
        volumeMonitor.onVolumeChanged = { [weak self] state in
            self?.presentVolumeHUD(state)
        }
        brightnessMonitor.onBrightnessChanged = { [weak self] state in
            self?.presentVolumeHUD(state)
        }
        privacySensorMonitor.onSnapshotChanged = { [weak self] snapshot, notices in
            self?.handlePrivacySensorUpdate(snapshot: snapshot, notices: notices)
        }
        networkMonitor.onTransition = { [weak self] notice in
            self?.receiveSystemEvent(.network(notice))
        }
        bluetoothHIDMonitor.onNotice = { [weak self] notice in
            self?.receiveSystemEvent(.bluetooth(notice))
        }
        bindTelemetryRunModeIfNeeded()
        nowPlayingMonitor.onTrackChanged = { [weak self] track, artwork, tint in
            self?.handleNowPlayingUpdate(track: track, artwork: artwork, tint: tint)
        }
        nowPlayingMonitor.shouldReadDesktopLyrics = { [weak self] in
            guard let self else { return false }
            return (self.model.phase == .nowPlaying && self.model.showLyrics)
                || (self.model.isResting && self.model.showCollapsedLyrics)
        }
        nowPlayingMonitor.isCardExpanded = { [weak self] in
            self?.model.phase == .nowPlaying
        }

        usbMonitor.onNotice = { [weak self] notice in self?.receiveUSBEvent(notice) }
        usbMonitor.shouldSuppressAccessory = { [weak self] name in
            guard let self, appState.prefs.notchShowAudioConnections, !appState.suppressPreferencesPersistence else { return nil }
            return audioMonitor.recognizesUSBHeadphone(named: name)
        }
        audioMonitor.onNotice = { [weak self] notice in
            guard let self else { return }
            if self.model.phase == .airPodsShowcase,
               let showcase = self.model.airPodsShowcase,
               notice.kind == .airPods,
               (notice.model == nil || notice.model == showcase.packet.model) {
                self.airPodsProximityMonitor.noteAudioConnected(model: notice.model)
                self.handoffAirPodsShowcaseToConnected(showcase, overrideNotice: notice)
                return
            }
            if self.model.phase == .audioConnection,
               let current = self.model.audioNotice,
               current.kind == .airPods,
               current.id.hasPrefix("proximity-"),
               notice.kind == .airPods,
               (notice.model == nil || current.model == nil || notice.model == current.model) {
                self.airPodsProximityMonitor.noteAudioConnected(model: notice.model)
                self.adoptHALNoticeIntoActiveShowcaseCard(notice)
                return
            }
            self.airPodsProximityMonitor.noteAudioConnected(model: notice.model)
            self.receiveAudioEvent(notice)
        }
        audioMonitor.onUpdate = { [weak self] notice in self?.updateAudioEvent(notice) }
        audioMonitor.onRemoval = { [weak self] id in self?.removeAudioEvent(id: id) }
        audioMonitor.onListeningModeChanged = { [weak self] notice in
            self?.receiveSystemEvent(.listeningMode(notice))
        }
        airPodsProximityMonitor.onPresentShowcase = { [weak self] update in
            self?.presentAirPodsShowcase(update)
        }
        airPodsProximityMonitor.onUpdateShowcase = { [weak self] update in
            self?.updateAirPodsShowcase(update)
        }
        airPodsProximityMonitor.onHandoffToConnected = { [weak self] update in
            self?.handoffAirPodsShowcaseToConnected(update)
        }
        airPodsProximityMonitor.onDismissShowcase = { [weak self] in
            self?.dismissAirPodsShowcase()
        }
        focusMonitor.onDetailedAccessChanged = { [weak self] granted in
            guard let self else { return }
            if self.appState.hasDetailedFocusAccess != granted {
                self.appState.hasDetailedFocusAccess = granted
            }
        }
        focusMonitor.onStateChange = { [weak self] newState, isTransition in
            guard let self else { return }
            let changedEarPresence = (self.model.focusState.isActive != newState.isActive)
            if changedEarPresence {
                self.refreshRestingSideClearance(animated: false)
                withAnimation(self.notchAnimation(SaumMotion.Notch.hud)) {
                    self.model.focusState = newState
                }
            } else {
                self.model.focusState = newState
            }
            self.syncPanelMousePassThrough()
            self.applyScenePolicy()
            if isTransition && self.appState.prefs.notchShowFocusPrompts {
                self.presentFocusHUD(for: newState)
            }
        }

        calendarMonitor.onEventsUpdated = { [weak self] events, access in
            guard let self else { return }
            self.model.calendarAccess = access
            if self.appState.calendarAccessStatus != access {
                self.appState.calendarAccessStatus = access
            }
            self.updateScheduleDigest(from: events)
        }

        notificationMonitor.onAccessStatusChanged = { [weak self] axGranted, dbGranted in
            self?.onNotificationAccessChanged?(axGranted, dbGranted)
        }
        notificationMonitor.onAXSubscriptionChanged = { [weak self] subscribed in
            self?.appState.hasNotchNotificationAXSubscription = subscribed
        }
        notificationMonitor.onNotificationReceived = { [weak self] item, icon, axBanner in
            self?.handleIncomingNotification(item, icon: icon, axBanner: axBanner)
        }
    }

    var isSuspendedForBenchmark = false

    func setSuspendedForBenchmark(_ suspended: Bool) {
        guard isSuspendedForBenchmark != suspended else { return }
        isSuspendedForBenchmark = suspended
        if suspended { stop() } else { syncEnabledState() }
    }

    func syncEnabledState() {
        guard !isSuspendedForBenchmark else { return }
        let hasNotch = (Self.selectPhysicalNotchScreen() != nil)
        if appState.hasHardwareNotchScreen != hasNotch {
            appState.hasHardwareNotchScreen = hasNotch
        }

        let shouldRun = appState.prefs.notchIslandEnabled
        if shouldRun {
            let showCal = appState.prefs.notchShowCalendar
            let lang = appState.language
            if model.language != lang {
                model.language = lang
            }
            let notifMode = appState.prefs.notchNotificationMode
            if model.hideNotificationPreview != appState.prefs.notchNotificationHidePreview {
                model.hideNotificationPreview = appState.prefs.notchNotificationHidePreview
            }
            model.notificationPrivacyMode = appState.prefs.notchNotificationPrivacyMode || presentationPolicy.redact
            if !isStarted {
                lastSyncedShowCalendar = showCal
                lastSyncedLanguage = lang
                lastSyncedNotificationMode = notifMode
                start()
            } else {
                if isSurfaceActive {
                    syncUSBMonitor()
                    syncDownloadMonitorState()
                    syncAudioMonitor()
                    syncWeatherMonitor()
                    syncSystemEventMonitors()
                }
                if lastSyncedLanguage != lang {
                    lastSyncedLanguage = lang
                    focusMonitor.setLanguage(lang)
                }
                if lastSyncedNotificationMode != notifMode {
                    lastSyncedNotificationMode = notifMode
                    if isSurfaceActive {
                        syncNotificationMonitor()
                        if notifMode == .off && !notificationQueue.isEmpty {
                            dismissAllNotifications(userInitiated: false)
                        }
                    }
                }
                if lastSyncedShowCalendar != showCal {
                    lastSyncedShowCalendar = showCal
                    model.showCalendarSection = showCal
                    if isSurfaceActive {
                        if showCal {
                            calendarMonitor.start()
                        } else {
                            calendarMonitor.stop()
                            countdownTickTask?.cancel()
                            countdownTickTask = nil
                            if model.phase == .schedulePeek {
                                collapse()
                            }
                            model.scheduleDigest = .empty
                            model.dayAgendas = []
                            model.selectedDayOffset = 0
                            model.visibleEventCount = 0
                        }
                        syncPanelMousePassThrough()
                    }
                }
            }
        } else if isStarted {
            lastSyncedShowCalendar = nil
            lastSyncedLanguage = nil
            lastSyncedNotificationMode = nil
            stop()
        }
    }

    func syncDynamicTelemetryHints() {
        guard isSurfaceActive else { return }
        if let bat = appState.latestSampledBattery ?? appState.battery {
            if let prevAC = lastObservedExternalPower, prevAC != bat.isExternalConnected {
                lastObservedExternalPower = bat.isExternalConnected
                presentPowerChangeHUD(connected: bat.isExternalConnected, percent: bat.chargePercent)
            } else if lastObservedExternalPower == nil {
                lastObservedExternalPower = bat.isExternalConnected
            }
            if appState.prefs.notchShowBatteryMilestones && !appState.suppressPreferencesPersistence {
                if let milestone = batteryMilestoneTracker.update(
                    telemetry: bat,
                    chargeLimitEnabled: appState.prefs.chargeLimitEnabled,
                    chargeLimitPercent: appState.prefs.chargeLimitPercent
                ) {
                    receiveSystemEvent(.battery(milestone))
                }
            }
        }
    }

    func refreshPermissions(includeLocationStatus: Bool = false) {
        let hasNotch = (Self.selectPhysicalNotchScreen() != nil)
        if appState.hasHardwareNotchScreen != hasNotch {
            appState.hasHardwareNotchScreen = hasNotch
        }
        let calStatus = CalendarEventMonitor.currentAccessStatus()
        if appState.calendarAccessStatus != calStatus {
            appState.calendarAccessStatus = calStatus
        }
        model.calendarAccess = calStatus

        if !appState.suppressPreferencesPersistence,
           (includeLocationStatus || (appState.prefs.notchShowWeatherGreeting && appState.prefs.weatherLocationMode == .automatic)) {
            weatherMonitor.refreshLocationStatus()
        }

        guard appState.prefs.notchIslandEnabled else {
            syncNotificationMonitor()
            return
        }
        let wasSurfaceActive = isSurfaceActive
        refreshDisplayBinding()
        if wasSurfaceActive && isSurfaceActive {
            syncNotificationMonitor()
            focusMonitor.refreshNow()
            if appState.prefs.notchShowCalendar {
                calendarMonitor.refreshIfAuthorized(reload: true)
            }
        }
    }

    func requestWeatherLocationAccess() {
        guard !appState.suppressPreferencesPersistence else { return }
        weatherMonitor.requestLocationAccess()
    }

    func updateWeatherMonitorConfiguration() {
        weatherMonitor.updateConfiguration(
            mode: appState.prefs.weatherLocationMode,
            manualCity: appState.prefs.weatherManualCity,
            cadence: appState.prefs.weatherGreetingCadence,
            changeAlertsEnabled: appState.prefs.notchWeatherChangeAlerts,
            language: appState.language
        )
    }

    func refreshWeatherGreetingNow() {
        guard isSurfaceActive, !appState.suppressPreferencesPersistence else { return }
        updateWeatherMonitorConfiguration()
        weatherMonitor.refreshNow()
    }

    func searchWeatherCities(query: String) async -> [SavedWeatherCity] {
        guard !appState.suppressPreferencesPersistence else { return [] }
        return await weatherMonitor.searchCities(query: query, language: appState.language)
    }

    func syncNotificationMonitor() {
        let mode = appState.prefs.notchNotificationMode.activeMode(
            isIslandEnabled: appState.prefs.notchIslandEnabled,
            isSurfaceActive: isSurfaceActive && appState.hasHardwareNotchScreen
        )
        notificationMonitor.setMode(mode)
    }

    func requestCalendarAccess() {
        guard !appState.suppressPreferencesPersistence else { return }
        calendarMonitor.requestAccess()
    }


    @discardableResult
    func removeSettingsPreview() -> Bool {
        settingsPreviewTask?.cancel()
        settingsPreviewTask = nil
        guard let preview = settingsPreview else { return false }
        preview.cancelPendingTimers()
        preview.clearDeferredEjections()
        preview.notificationMonitor.stop()
        preview.notificationIcons.removeAll(keepingCapacity: false)
        preview.axBannerByNotificationID.removeAll(keepingCapacity: false)
        preview.clearDropShelfContents()
        preview.onPeripheralPreviewCollapsed = nil
        preview.isSurfaceActive = false
        preview.panel?.orderOut(nil)
        preview.panel?.contentView = nil
        preview.panel = nil
        settingsPreview = nil
        if !(model.phase == .nowPlaying && model.showLyrics) && !(model.isResting && model.hasCollapsedLyricContent) {
            NotchLyricGlyphCache.clear()
            NotchLyricLayoutCache.clear()
        }
        CATransaction.flush()
        if model.phase != .airPodsShowcase {
            // SwiftUI must dismantle the preview's SCNView before its stage cache can be released.
            Task { @MainActor in
                AirPodsSceneKitBuilder.releaseIdleCaches()
            }
        }
        return true
    }

    @MainActor
    func releaseIdleCaches() {
        // A popover can reach its idle deadline while onboarding or another surface is previewing.
        // Visible previews own their dismissal timer. Closing the host explicitly ends them.
        if let preview = settingsPreview, preview.panel?.isVisible != true, removeSettingsPreview() {
            syncPanelVisibility()
        }
        if model.phase != .airPodsShowcase && settingsPreview?.model.phase != .airPodsShowcase {
            AirPodsSceneKitBuilder.releaseIdleCaches()
        }
        if model.phase != .nowPlaying && !model.hasCollapsedLyricContent
            && settingsPreview?.model.phase != .nowPlaying
            && settingsPreview?.model.hasCollapsedLyricContent != true {
            NotchLyricGlyphCache.clear()
            NotchLyricLayoutCache.clear()
            Task { await NotchLyrics.shared.clearCaches() }
        }
        if model.phase != .notificationStack {
            notificationMonitor.trimIdleCaches()
            if notificationQueue.isEmpty {
                notificationIcons.removeAll(keepingCapacity: false)
                axBannerByNotificationID.removeAll(keepingCapacity: false)
            }
        }
    }

    func setSuppressedForCleaningMode(_ suppressed: Bool) {
        guard isSuppressedForCleaningMode != suppressed else { return }
        isSuppressedForCleaningMode = suppressed
        if suppressed { discardTransientBacklog() }
        applyScenePolicy()
        if suppressed && model.phase != .collapsed {
            collapse(userInitiated: true, allowCountdownRestore: false)
        }
        syncPanelVisibility()
        if !suppressed {
            presentPendingDownload()
            calendarMonitor.refreshIfAuthorized()
        }
    }

    func syncPanelVisibility() {
        defer { syncPointerTracking(evaluatePointer: false) }
        if isSuppressedForCleaningMode {
            if panel?.isVisible == true { panel?.orderOut(nil) }
            panel?.ignoresMouseEvents = true
            if dropSensorPanel?.isVisible == true { dropSensorPanel?.orderOut(nil) }
            if settingsPreview?.panel?.isVisible == true { settingsPreview?.panel?.orderOut(nil) }
            return
        }
        if let preview = settingsPreview {
            if panel?.isVisible == true { panel?.orderOut(nil) }
            panel?.ignoresMouseEvents = true
            if dropSensorPanel?.isVisible == true { dropSensorPanel?.orderOut(nil) }
            preview.showPanelIfNeeded()
        } else if isSurfaceActive {
            showPanelIfNeeded()
            syncDropSensorPanel()
            syncPanelMousePassThrough()
        }
    }

    func showPanelIfNeeded() {
        guard let panel, !panel.isVisible else { return }
        panel.displayIfNeeded()
        panel.orderFrontRegardless()
    }


    func cancelHoverAndDismissTasks() {
        hoverEnterTask?.cancel()
        hoverAutoExpandTask?.cancel()
        hoverLeaveTask?.cancel()
        hudDismissTask?.cancel()
        hudDismissTask = nil
    }

    func cancelDetailsRevealTask() {
        detailsRevealTask?.cancel()
        detailsRevealTask = nil
    }

    func cancelTransientPhaseTasks(
        includeDelayedNotifications: Bool = true,
        includeNowPlayingTick: Bool = false
    ) {
        cancelHoverAndDismissTasks()
        cancelDetailsRevealTask()
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        notificationExpiryTask?.cancel()
        notificationExpiryTask = nil
        countdownTickTask?.cancel()
        countdownTickTask = nil
        if includeNowPlayingTick {
            nowPlayingTickTask?.cancel()
            nowPlayingTickTask = nil
        }
        if includeDelayedNotifications {
            delayedNotificationTask?.cancel()
        }
    }

    func presentFocusStyleHUD(_ hud: NotchFocusHUD, duration: Duration) {
        guard isSurfaceActive, !presentationPolicy.quiet, model.phase != .audioConnection, model.phase != .usbConnection,
              model.phase != .dropShelf, model.phase != .airPodsShowcase, model.phase != .expanded,
              model.phase != .nowPlaying, model.phase != .mirror,
              model.phase != .notificationStack, !model.isPersistentSchedulePeek else { return }
        if model.phase == .systemEvent, case .timerComplete = model.systemEvent { return }
        hudDismissTask?.cancel()

        withAnimation(notchAnimation(SaumMotion.Notch.hud)) {
            model.clearTransientPayloads([.schedulePeek, .weather, .volume, .systemEvent])
            model.focusHUD = hud
            model.phase = .focusHUD
        }
        syncPanelMousePassThrough()

        let hudID = hud.id
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.model.focusHUD?.id == hudID else { return }
            if self.model.phase == .focusHUD {
                self.collapse()
            }
        }
    }

    func stop() {
        removeSettingsPreview()
        guard isStarted else { return }
        isStarted = false
        displayChangeTask?.cancel()
        displayDevices = ExternalDisplayConnections()
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        deactivateSurface()
        remindedEventIDs.removeAll(keepingCapacity: false)
        remindedEventOrder.removeAll()
        dismissedCountdownEventIDs.removeAll(keepingCapacity: false)
    }

}
