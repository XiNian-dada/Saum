import AppKit
import SwiftUI
import SaumCore
import UniformTypeIdentifiers

extension NotchIslandController {
    // MARK: - Lifecycle & Multi-Screen Notched-Only Display Binding

    func start() {
        isStarted = true
        _ = displayDevices.update(Self.externalDisplays())
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                refreshDisplayBinding()
                displayChangeTask?.cancel()
                displayChangeTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(260))
                    guard !Task.isCancelled, let self, isStarted else { return }
                    let changes = displayDevices.update(Self.externalDisplays())
                    if isSurfaceActive, appState.prefs.notchShowDisplayConnections {
                        for notice in changes { presentUSBConnection(notice) }
                    }
                }
            }
        }
        refreshDisplayBinding()
    }

    static func externalDisplays() -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayIsBuiltin(number.uint32Value) == 0 else { continue }
            result[number.uint32Value] = screen.localizedName
        }
        return result
    }

    /// Binds Notch Island strictly to an active hardware-notched display.
    /// Automatically sleeps and releases all windows/monitors in clamshell or external-only mode,
    /// and resumes seamlessly the moment a notched display becomes active again.
    func refreshDisplayBinding() {
        guard isStarted else { return }
        let notchedScreen = targetNotchScreen()
        let hasNotch = (notchedScreen != nil)
        if appState.hasHardwareNotchScreen != hasNotch {
            appState.hasHardwareNotchScreen = hasNotch
        }

        guard let screen = notchedScreen else {
            removeSettingsPreview()
            if isSurfaceActive {
                deactivateSurface()
            }
            return
        }

        cachedOtherScreenFrames = NSScreen.screens
            .filter { $0 !== screen }
            .map(\.frame)

        if let preview = settingsPreview {
            preview.updateScreenGeometry(for: screen)
            preview.positionPanel(on: screen)
        }

        if !isSurfaceActive {
            activateSurface(on: screen)
        } else {
            updateScreenGeometry(for: screen)
            positionPanel(on: screen)
            syncPanelVisibility()
        }
    }

    func activateSurface(on screen: NSScreen) {
        isSurfaceActive = true
        updateScreenGeometry(for: screen)
        ensurePanel()
        model.language = appState.language
        focusMonitor.setLanguage(appState.language)
        focusMonitor.start()
        syncUSBMonitor()
        syncDownloadMonitorState()
        syncAudioMonitor()
        syncWeatherMonitor()
        syncSystemEventMonitors()
        model.showCalendarSection = appState.prefs.notchShowCalendar
        if appState.prefs.notchShowCalendar {
            calendarMonitor.start()
        } else {
            model.calendarAccess = CalendarEventMonitor.currentAccessStatus()
            model.scheduleDigest = .empty
            model.visibleEventCount = 0
        }
        let initialCaps = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
        lastObservedCapsLock = initialCaps
        model.isCapsLockActive = initialCaps
        model.hideNotificationPreview = appState.prefs.notchNotificationHidePreview
        applyNotificationPrivacy(appState.prefs.notchNotificationPrivacyMode || presentationPolicy.redact)
        syncNotificationMonitor()
        syncKeepAwakeState(appState.keepAwakeState)
        positionPanel(on: screen)
        installPointerMonitors()
        syncPanelVisibility()
    }

    func deactivateSurface() {
        isSurfaceActive = false
        presentationObservation = nil
        appliedPolicy = nil
        syncDownloadMonitorState()
        isPointerInsideIsland = false
        cachedOtherScreenFrames = []
        cancelDetailsRevealTask()
        cancelPendingTimers()
        removePointerMonitors()
        removeDismissMonitors()
        focusMonitor.stop()
        calendarMonitor.stop()
        usbMonitor.stop()
        audioMonitor.stop()
        airPodsProximityMonitor.stop()
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        weatherMonitor.stop()
        volumeMonitor.stop()
        brightnessMonitor.stop()
        privacySensorMonitor.stop()
        networkMonitor.stop()
        bluetoothHIDMonitor.stop()
        nowPlayingMonitor.stop()
        if !isPreviewSurface { appState.onMusicSamplingTick = nil }
        nowPlayingTickTask?.cancel()
        nowPlayingTickTask = nil
        batteryMilestoneTracker.reset()
        timerTickTask?.cancel()
        timerTickTask = nil
        keepAwakeTickTask?.cancel()
        keepAwakeTickTask = nil
        countdownHintTask?.cancel()
        countdownHintTask = nil
        countdownHintDismissTask?.cancel()
        countdownHintDismissTask = nil
        triggeredCountdownHintKeys.removeAll()
        volumePreviewTask?.cancel()
        volumePreviewTask = nil
        pendingWeather = nil
        clearPendingSystemEvents()
        pendingAudio = nil
        pendingAirPodsHandoffNotice = nil
        airPodsMorphStartedAt = nil
        audioShownAt = nil
        clearDeferredEjections()
        pendingUSB = PendingUSBNotices()
        notificationMonitor.stop()
        notificationQueue.clearAll()
        axBannerByNotificationID.removeAll(keepingCapacity: false)

        stopMirrorIfNeeded()
        dropShelfGIFExportTask?.cancel()
        dropShelfGIFExportTask = nil
        isAudioOutputMenuPresented = false
        model.audioRoutingSnapshot = .empty
        commitDropShelfClearUndo()
        tearDownDropSensorPanel()
        dropUntargetTask?.cancel()
        dropUntargetTask = nil
        rubberBandResetTask?.cancel()
        rubberBandResetTask = nil
        sensorDropTargeted = false
        panelDropTargeted = false

        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel?.contentView = nil
        panel = nil
        model.phase = .collapsed
        model.rubberBandStretch = 0
        model.clearTransientPayloads([.allTransients, .expandedControls], resetAuxiliaryLayout: true, resetDayOffset: true)
        model.activeTimer = nil
        model.keepAwakeState = nil
        model.activeCountdownHint = nil
        clearDropShelfContents()
        model.clearDropShelfPresentation()
        lyricsLoadTask?.cancel()
        lyricsLoadTask = nil
        lyricsLoadingKey = nil
        rawNowPlayingLyrics = nil
        model.clearNowPlayingPresentation()
        model.holdCollapsedLyricChin = false
        model.isCapsLockActive = false
        model.privacySensorSnapshot = PrivacySensorSnapshot()
        notificationIcons.removeAll(keepingCapacity: false)
        model.scheduleDigest = .empty
        model.dayAgendas = []
        model.visibleEventCount = 0
        lastObservedExternalPower = nil
        lastObservedCapsLock = nil
        CATransaction.flush()
    }

    func ensurePanel() {
        if panel != nil { return }

        let rect = NSRect(x: 0, y: 0, width: Self.canvasWidth, height: Self.canvasHeight)
        let p = NotchGesturePanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configureGesturePanel(p)

        let hosting = NSHostingView(rootView: makeLiveSurfaceView())
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]

        let dropContainer = NotchDropHostingContainerView(frame: rect)
        dropContainer.autoresizingMask = [.width, .height]
        dropContainer.isDropEnabled = { [weak self] in
            guard let self else { return false }
            return self.isSurfaceActive
                && !self.isPreviewSurface
                && self.appState.prefs.notchDropShelfEnabled
                && !NotchDropShelfOutgoingDragState.isDraggingOut
        }
        dropContainer.isDropPointAccepted = { [weak self] screenPoint in
            guard let self else { return false }
            let centerX = self.cachedPanelMidX + self.model.currentHorizontalOffset
            if self.model.phase == .dropShelf {
                return NotchDropShelfHitPolicy.isPointerInsideOpenDropShelf(
                    point: screenPoint,
                    centerX: centerX,
                    screenTopY: self.cachedPanelTopY,
                    islandWidth: self.model.currentWidth,
                    islandHeight: self.model.currentHeight
                )
            }
            return NotchDropShelfHitPolicy.isPointerInCollapsedTriggerZone(
                point: screenPoint,
                notchCenterX: self.cachedPanelMidX + self.model.hardwareNotchCenterOffset,
                screenTopY: self.cachedPanelTopY,
                notchWidth: self.model.notchWidth,
                notchHeight: self.model.notchHeight
            )
        }
        dropContainer.onDragHoverChanged = { [weak self] targeted in
            self?.handleDropShelfHoverChanged(targeted, fromSensor: false)
        }
        dropContainer.onFilesDropped = { [weak self] urls in
            self?.handleDroppedFiles(urls)
        }
        dropContainer.addSubview(hosting)
        p.contentView = dropContainer
        self.panel = p
    }

    private func configureGesturePanel(_ p: NotchGesturePanel) {
        if isPreviewSurface { p.setAccessibilityIdentifier("SaumNotchPreview") }
        p.onVerticalSwipeDelta = { [weak self] deltaY, isContinuous in
            self?.handleScrollGesture(deltaY: deltaY, isContinuous: isContinuous)
        }
        p.onHorizontalDayStep = { [weak self] step in self?.handleHorizontalSwipe(step) }
        p.interceptsHorizontalScrollProvider = { [weak self] in
            guard let self else { return false }
            return (model.phase == .expanded && appState.prefs.notchShowCalendar) || model.phase == .nowPlaying
        }
        p.canRubberBandProvider = { [weak self] in
            guard let self, self.isSurfaceActive, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                return false
            }
            switch self.model.phase {
            case .dropShelf:
                return true
            case .nowPlaying:
                return !self.model.showLyrics
            case .expanded:
                return !self.model.showCalendarSection
                    || self.model.calendarAccess != .authorized
                    || self.model.currentDayAgenda.totalCount <= 3
            default:
                return false
            }
        }
        p.onRubberBandChange = { [weak self] stretch, isDiscreteWheel in
            self?.handleRubberBandChange(stretch, isDiscreteWheel: isDiscreteWheel)
        }
        p.onKeyboardFocusLost = { [weak self] in
            guard let self, self.isSurfaceActive, !self.isPointerInsideIsland, self.model.phase.acceptsKeyboardFocus else { return }
            self.handlePointerExitedIsland()
        }
        p.onDirectNotchClick = { [weak self] in self?.handleDirectNotchTap() }
        p.onLocalEscape = { [weak self] in self?.collapse(userInitiated: true) }
        p.onRightClickDismiss = { [weak self] in
            guard let self, self.isSurfaceActive else { return false }
            let phase: NotchRightClickPhase = switch self.model.phase {
            case .collapsed: .collapsed
            case .hoverPeek: .hoverPeek
            case .focusHUD: .focusHUD
            case .schedulePeek: .schedulePeek
            case .usbConnection: .usbConnection
            case .audioConnection: .audioConnection
            case .airPodsShowcase: .airPodsShowcase
            case .weatherGreeting: .weatherGreeting
            case .volumeHUD: .volumeHUD
            case .systemEvent: .systemEvent
            case .notificationStack: .notificationStack
            case .dropShelf: .dropShelf
            case .nowPlaying: .nowPlaying
            case .downloadProgress: .downloadProgress
            case .mirror: .mirror
            case .expanded: .expanded
            }
            let context = NotchRightClickDismissContext(
                isDownloadInteractionActive: self.model.isDownloadInteractionActive,
                isAudioOutputMenuPresented: self.isAudioOutputMenuPresented,
                isDropShelfPreviewing: DropShelfTileActions.isPreviewing(in: self.panel),
                isMirrorRequestingPermission: self.mirrorController.status == .requestingPermission
            )
            switch NotchRightClickDismissAction.resolve(phase: phase, context: context) {
            case .ignore:
                return false
            case .collapse:
                self.collapse(userInitiated: true)
                return true
            case .dismissSchedulePeek:
                self.dismissSchedulePeek(suppressPersistent: true)
                return true
            case .dismissAllNotifications:
                self.dismissAllNotifications(userInitiated: true)
                return true
            case .dismissAirPodsShowcase:
                self.dismissAirPodsShowcase(userInitiated: true)
                return true
            case .dismissDropShelfPreview:
                let dismissed = DropShelfTileActions.dismissPreview(in: self.panel)
                if dismissed { self.syncPanelMousePassThrough() }
                return dismissed
            }
        }
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isMovable = false
        // Start completely click/pressure transparent until the pointer actually enters the notch silhouette.
        p.ignoresMouseEvents = true
    }

    private func makeLiveSurfaceView() -> NotchIslandSurfaceView {
        let actions = makeLiveNotchSurfaceActions()
        return NotchIslandSurfaceView(
            configuration: NotchSurfaceConfiguration(
                previewMusic: isPreviewSurface || appState.suppressPreferencesPersistence,
                isBenchMode: appState.suppressPreferencesPersistence,
                reduceMotionOverride: nil
            ),
            services: NotchSurfaceServices(
                mirrorController: mirrorController,
                audioOutputDevicesProvider: { [weak self] in self?.audioOutputDevicesForMenu() ?? [] }
            ),
            actions: actions,
            appState: appState,
            model: model
        )
    }

    func updateScreenGeometry(for screen: NSScreen) {
        let geo = NotchSchedulePlanner.notchGeometry(
            screenFrame: screen.frame,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
        model.hasHardwareNotch = geo.hasHardwareNotch
        model.notchWidth = geo.notchWidth
        // Prefer exact safeAreaInsets.top when present (matches hardware bezel bottom to the pixel).
        let safeTop = screen.safeAreaInsets.top
        model.notchHeight = (geo.hasHardwareNotch && safeTop >= 22 && safeTop <= 50) ? safeTop : geo.notchHeight
        if let coordinates = notchMenuBarCoordinates(on: screen),
           isTransientOverflowRevealActiveProvider?() != true || model.restingSideClearance == .greatestFiniteMagnitude {
            model.restingSideClearance = NotchRestingLayout.sideClearance(
                cutout: coordinates.cutout, menuBar: coordinates.bar,
                statusFrames: MenuBarOverflowController.visibleStatusFrames(excludingWindowIDs: excludedBarrierWindowIDs())
            )
        }
    }

    /// Resolves the active hardware-notched screen's top-bar and camera cutout coordinates in Quartz space.
    /// Always prefers a screen with valid auxiliary cutout areas so a non-notched secondary display can never
    /// cause transient cards or resting clearance queries to collapse to `nil`.
    func resolvedNotchedScreen() -> NSScreen? {
        if let screen = panel?.screen, screen.auxiliaryTopLeftArea != nil, screen.auxiliaryTopRightArea != nil {
            return screen
        }
        return targetNotchScreen()
    }

    /// Physical display top-bar geometry for transient 2.6–5.4s floating Notch cards (`.systemEvent`,
    /// `.audioConnection`, `.weatherGreeting`, `.usbConnection`). Because these cards live on
    /// `statusWindow + 3` just like Volume/Focus/Notification/Music HUDs, they size their wings against
    /// the physical display space flanking the camera rather than letting `Saum.Primary` or transient
    /// Control Center icons crush them into the narrow below-notch fallback.
    func peripheralMenuBarGeometry() -> (cutout: CGRect, bar: CGRect, statusFrames: [CGRect])? {
        if isEmbeddedShowcase {
            let cutout = CGRect(x: 560, y: 0, width: model.notchWidth, height: model.notchHeight)
            let bar = CGRect(x: 0, y: 0, width: 1304, height: model.notchHeight)
            return (cutout, bar, [])
        }
        guard let screen = resolvedNotchedScreen(),
              let coordinates = notchMenuBarCoordinates(on: screen) else { return nil }
        return (coordinates.cutout, coordinates.bar, [])
    }

    func notchMenuBarCoordinates(on screen: NSScreen) -> (cutout: CGRect, bar: CGRect)? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        let display = CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        let bar = CGRect(x: display.minX, y: display.minY, width: display.width, height: model.notchHeight)
        let cutout = CGRect(x: display.minX + left.maxX - screen.frame.minX, y: bar.minY,
                            width: right.minX - left.maxX, height: bar.height)
        return (cutout, bar)
    }

    func positionPanel(on screen: NSScreen) {
        guard let p = panel else { return }
        let trueNotchCenterX = NotchSchedulePlanner.notchCenterX(
            screenFrame: screen.frame,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
        let originX = round(trueNotchCenterX - Self.canvasWidth * 0.5)
        let originY = round(screen.frame.maxY - Self.canvasHeight)
        p.setFrame(
            NSRect(x: originX, y: originY, width: Self.canvasWidth, height: Self.canvasHeight),
            display: false
        )
        // Read back actual frame coordinates (constrainFrameRect is bypassed by NotchGesturePanel)
        cachedPanelMidX = p.frame.midX
        cachedPanelTopY = p.frame.maxY
        model.hardwareNotchCenterOffset = trueNotchCenterX - cachedPanelMidX
        positionDropSensorPanel(on: screen)
    }

    /// Maintains a tiny native `NSDraggingDestination` sensor panel strictly inside the physical
    /// camera notch cutout (1 level below `panel`) so Finder/Desktop CoreDrag sessions always hit-test
    /// immediately even when the main panel is collapsed (`ignoresMouseEvents = true`) or CoreDrag
    /// suppresses global `.leftMouseDragged` events. Destroyed completely when disabled.
    func syncDropSensorPanel() {
        let shouldExist = isSurfaceActive
            && !isPreviewSurface
            && !appState.suppressPreferencesPersistence
            && settingsPreview == nil
            && appState.prefs.notchDropShelfEnabled
            && model.hasHardwareNotch
        guard shouldExist, let screen = targetNotchScreen() ?? panel?.screen else {
            tearDownDropSensorPanel()
            return
        }

        if dropSensorPanel == nil {
            let sensor = NotchDropSensorPanel(
                contentRect: NSRect(x: 0, y: 0, width: max(model.notchWidth, 160), height: max(model.notchHeight, 28)),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            sensor.isOpaque = false
            // 2% black alpha is invisible behind the black hardware camera bezel while guaranteeing
            // WindowServer / CoreDrag hit-tests the entire notch cutout across SDR & EDR displays.
            sensor.backgroundColor = NSColor.black.withAlphaComponent(0.02)
            sensor.hasShadow = false
            sensor.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
            sensor.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            sensor.hidesOnDeactivate = false
            sensor.isMovable = false
            sensor.ignoresMouseEvents = false
            sensor.onDirectNotchClick = { [weak self] in
                self?.handleDirectNotchTap()
            }

            let container = NotchDropHostingContainerView(frame: NSRect(origin: .zero, size: sensor.frame.size))
            container.autoresizingMask = [.width, .height]
            container.isDropEnabled = { [weak self] in
                guard let self else { return false }
                return self.isSurfaceActive
                    && !self.isPreviewSurface
                    && self.settingsPreview == nil
                    && self.appState.prefs.notchDropShelfEnabled
                    && !NotchDropShelfOutgoingDragState.isDraggingOut
            }
            container.onDragHoverChanged = { [weak self] targeted in
                self?.handleDropShelfHoverChanged(targeted, fromSensor: true)
            }
            container.onFilesDropped = { [weak self] urls in
                self?.handleDroppedFiles(urls)
            }
            sensor.contentView = container
            dropSensorPanel = sensor
        }

        positionDropSensorPanel(on: screen)
        if let sensor = dropSensorPanel, !sensor.isVisible {
            sensor.orderFrontRegardless()
        }
    }

    func positionDropSensorPanel(on screen: NSScreen) {
        guard let sensor = dropSensorPanel else { return }
        let trueNotchCenterX = NotchSchedulePlanner.notchCenterX(
            screenFrame: screen.frame,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
        let width = round(max(model.notchWidth, 140))
        let height = round(max(model.notchHeight, 28))
        let originX = round(trueNotchCenterX - width * 0.5)
        let originY = round(screen.frame.maxY - height)
        sensor.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: false)
    }

    func tearDownDropSensorPanel() {
        sensorDropTargeted = false
        dropSensorPanel?.orderOut(nil)
        dropSensorPanel?.contentView = nil
        dropSensorPanel = nil
    }

    func targetNotchScreen() -> NSScreen? {
        Self.selectPhysicalNotchScreen()
    }

    static func selectPhysicalNotchScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        var byID: [String: NSScreen] = [:]
        var descriptors: [DisplayScreenDescriptor] = []
        descriptors.reserveCapacity(screens.count)

        for (index, screen) in screens.enumerated() {
            let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let displayID = num.map { CGDirectDisplayID($0.uint32Value) }
            let id = displayID.map { String($0) } ?? "screen-\(index)"
            let isBuiltIn = displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false
            byID[id] = screen
            descriptors.append(
                DisplayScreenDescriptor(
                    id: id,
                    frame: screen.frame,
                    auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
                    auxiliaryTopRight: screen.auxiliaryTopRightArea,
                    safeAreaTop: screen.safeAreaInsets.top,
                    isBuiltIn: isBuiltIn
                )
            )
        }

        guard let selected = NotchSchedulePlanner.selectNotchedScreen(from: descriptors) else {
            return nil
        }
        return byID[selected.id]
    }

}
