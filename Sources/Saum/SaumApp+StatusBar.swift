import AppKit
import Darwin
import Observation
import QuartzCore
import SwiftUI
import SaumCore

struct StatusBarFeatureSyncKey: Equatable {
    let flags: [Bool]
    let language: AppLanguage
    let weatherMode: WeatherLocationMode
    let weatherCadence: WeatherGreetingCadence
    let weatherCity: SavedWeatherCity?
    let notificationMode: NotchNotificationMode

    init(prefs: UserPreferences, language: AppLanguage, isBenchMode: Bool) {
        flags = [
            isBenchMode, prefs.notchIslandEnabled, prefs.notchHoverToExpand, prefs.notchShowFocusPrompts,
            prefs.notchShowUSBConnections, prefs.notchShowDisplayConnections, prefs.notchShowAudioConnections,
            prefs.notchAirPodsCaseOpenPopup, prefs.notchShowWeatherGreeting, prefs.notchShowBatteryMilestones,
            prefs.notchShowBluetoothPeripherals, prefs.notchShowVolumeHUD, prefs.notchShowBrightnessHUD,
            prefs.notchShowPrivacyIndicators, prefs.notchDropShelfEnabled, prefs.notchOnlineArtwork,
            prefs.notchShowLyrics, prefs.notchShowCollapsedLyrics, prefs.notchShowNowPlaying, prefs.notchShowNetworkStatus,
            prefs.notchWeatherChangeAlerts, prefs.notchShowCalendar, prefs.notchShowCountdownHints, prefs.notchShowSystemPulse,
            prefs.notchNotificationHidePreview, prefs.notchNotificationPrivacyMode, prefs.notchNotificationMuteInFocus,
            prefs.notchNotificationIncludeMirroredDevices, prefs.globalHotkeysEnabled, prefs.hotkeyTogglePopover,
            prefs.hotkeyToggleShelf, prefs.hotkeyToggleFocusTimer, prefs.hotkeyToggleCollapsedLyrics,
            prefs.hotkeyToggleClipboard, prefs.hotkeyCaptureScreenshot
        ]
        self.language = language
        weatherMode = prefs.weatherLocationMode
        weatherCadence = prefs.weatherGreetingCadence
        weatherCity = prefs.weatherManualCity
        notificationMode = prefs.notchNotificationMode
    }
}

extension AppDelegate {
    // MARK: - Primary Status Item & Clean Minimal Auto-Anchor

    func ensureStatusItemVisible(_ item: NSStatusItem, autosaveName: String) {
        if !isBenchMode {
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: "NSStatusItem VisibleCC \(autosaveName)")
            defaults.removeObject(forKey: "NSStatusItem Visible \(autosaveName)")
            item.autosaveName = autosaveName
        }
        item.isVisible = true
    }

    func buildPrimaryStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItemAXEnabled = nil
        ensureStatusItemVisible(item, autosaveName: Self.primaryAutosaveName)
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(activateStatusBarButton)
            button.setAccessibilityLabel(appState?.t("app.title"))

            let overlay = StatusBarForceTouchOverlayView(frame: button.bounds)
            overlay.autoresizingMask = [.width, .height]
            overlay.hostButton = button
            overlay.onPrimaryClick = { [weak self] in
                self?.handlePrimaryStatusBarClick()
            }
            overlay.onForceOrSecondaryClick = { [weak self] in
                self?.handleSecondaryStatusBarClick()
            }
            button.addSubview(overlay)
            self.forceTouchOverlay = overlay

            if let win = button.window {
                mainStatusMoveObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didMoveNotification,
                    object: win,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleMainStatusWindowMoved()
                    }
                }
            }
        }
        return item
    }

    @objc func activateStatusBarButton() {
        handlePrimaryStatusBarClick()
    }

    func observeAppearance(for item: NSStatusItem) {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        if let button = item.button {
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshStatusBarImageNow()
                }
            }
        } else {
            appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshStatusBarImageNow()
                }
            }
        }
    }

    func removePrimaryStatusItem() {
        if let obs = mainStatusMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            mainStatusMoveObserver = nil
        }
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        forceTouchOverlay?.removeFromSuperview()
        forceTouchOverlay = nil
        if let old = statusItem {
            let defaults = UserDefaults.standard
            let primaryPosKey = "NSStatusItem Preferred Position \(Self.primaryAutosaveName)"
            let savedPos = defaults.object(forKey: primaryPosKey)
            old.length = 0
            old.button?.image = nil
            // Keep `autosaveName` intact during `removeStatusItem` so macOS Control Center
            // tears down the slot cleanly instead of leaking an anonymous `Item-0` ghost window.
            NSStatusBar.system.removeStatusItem(old)
            if let savedPos {
                defaults.set(savedPos, forKey: primaryPosKey)
            }
            statusItem = nil
        }
        lastRenderedImage = nil
    }

    func installFreshPrimaryStatusItem() {
        let fresh = buildPrimaryStatusItem()
        statusItem = fresh
        observeAppearance(for: fresh)
        overflowController?.attach(statusItem: fresh, barrierStatusItem: barrierStatusItem)
        if isTrackingStatusBar {
            restartStatusBarObservation()
        } else {
            refreshStatusBarImageNow()
        }
    }

    func readSystemMenuBarSuites() -> [(domain: String, values: [String: Any])] {
        let suiteNames = [
            "com.apple.controlcenter", "com.apple.TextInputMenuAgent",
            "com.apple.systemuiserver", "com.apple.Spotlight", "com.apple.Siri"
        ]
        return suiteNames.compactMap { name in
            guard let dict = UserDefaults(suiteName: name)?.dictionaryRepresentation() else { return nil }
            return (domain: name, values: dict)
        }
    }

    func primaryDisplayQuartzBounds() -> CGRect {
        let size = NSScreen.screens.first?.frame.size ?? NSScreen.main?.frame.size ?? CGSize(width: 1728, height: 1117)
        return CGRect(origin: .zero, size: size)
    }

    func cocoaToQuartz(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    @discardableResult
    func seedCleanMinimalPreferredPositions(saveExistingPrimary: Bool) -> Double {
        let defaults = UserDefaults.standard
        let primaryPosKey = "NSStatusItem Preferred Position \(Self.primaryAutosaveName)"
        let barrierPosKey = "NSStatusItem Preferred Position \(Self.barrierAutosaveName)"

        if saveExistingPrimary && defaults.object(forKey: Self.savedAppendPrimaryPosKey) == nil,
           let existing = defaults.object(forKey: primaryPosKey) {
            defaults.set(existing, forKey: Self.savedAppendPrimaryPosKey)
        }

        let liveWindows = MenuBarOverflowController.scanRawStatusWindows()
        let anchors = MenuBarOverflowPlanner.cleanMinimalAnchorPositions(
            fromSuites: readSystemMenuBarSuites(),
            liveWindows: liveWindows,
            primaryDisplayBounds: primaryDisplayQuartzBounds()
        )
        defaults.set(anchors.primary, forKey: primaryPosKey)
        defaults.set(anchors.barrier, forKey: barrierPosKey)
        return anchors.primary
    }

    func refreshBarrierPreferredPositionNearPrimary(seededPrimary: Double) {
        let defaults = UserDefaults.standard
        let primaryPosKey = "NSStatusItem Preferred Position \(Self.primaryAutosaveName)"
        let barrierPosKey = "NSStatusItem Preferred Position \(Self.barrierAutosaveName)"
        let currentPrimary = (defaults.object(forKey: primaryPosKey) as? NSNumber)?.doubleValue
        let primaryWidth = Double(statusItem?.button?.window?.frame.width ?? 24.0)
        let freshAnchors = MenuBarOverflowPlanner.cleanMinimalAnchorPositions(
            fromSuites: readSystemMenuBarSuites(),
            liveWindows: MenuBarOverflowController.scanRawStatusWindows(),
            primaryDisplayBounds: primaryDisplayQuartzBounds()
        )
        let nextBarrier = MenuBarOverflowPlanner.barrierPreferredPositionAfterPrimaryPlaced(
            seededPrimary: seededPrimary,
            currentPrimaryPreferredPosition: currentPrimary,
            primaryWidth: primaryWidth,
            freshSystemPrimaryBoundary: freshAnchors.primary
        )
        defaults.set(nextBarrier, forKey: barrierPosKey)
    }

    func verifyCleanMinimalSystemIconsVisible(allowAutoRetry: Bool) {
        guard !isBenchMode,
              let state = appState,
              state.prefs.menuBarShelfMode != .off,
              state.prefs.menuBarLayoutStyle == .cleanMinimal,
              !state.isYieldingMenuBarSpace,
              !isBarrierTemporarilyUnfolded,
              let primaryFrame = statusItem?.button?.window?.frame else {
            return
        }
        let displayBounds = primaryDisplayQuartzBounds()
        let primaryQuartz = cocoaToQuartz(primaryFrame)
        let barrierQuartz = barrierStatusItem?.button?.window.map { cocoaToQuartz($0.frame) }
        let hiddenSystem = MenuBarOverflowPlanner.hiddenBuiltInSystemItems(
            in: MenuBarOverflowController.scanRawStatusWindows(),
            displayBounds: displayBounds,
            barrierBounds: barrierQuartz,
            primaryBounds: primaryQuartz
        )
        guard !hiddenSystem.isEmpty else {
            cleanMinimalAutoRealignAttempts = 0
            return
        }
        if allowAutoRetry && cleanMinimalAutoRealignAttempts < 1 {
            cleanMinimalAutoRealignAttempts += 1
            applyCleanMinimalLayout(reopenPopoverIfWasOpen: false, isAutoRetry: true)
        } else if state.hideBarrierPlacedSafely {
            state.hideBarrierPlacedSafely = false
        }
    }

    func applyCleanMinimalLayout(reopenPopoverIfWasOpen: Bool, isAutoRetry: Bool = false) {
        cleanMinimalAlignTask?.cancel()
        cleanMinimalAlignTask = nil
        if !isAutoRetry {
            cleanMinimalAutoRealignAttempts = 0
        }

        guard !isBenchMode else {
            syncHideBarrier(enabled: true)
            return
        }

        preparePopoverForMenuBarLayout(reopen: reopenPopoverIfWasOpen)
        overflowController?.close(animated: false)

        isAligningCleanMinimal = true
        // Collapse the barrier length first so Control Center releases offscreen icons before removal,
        // keeping autosave names intact inside `removeStatusItem` to avoid leaked ghost slots.
        barrierStatusItem?.length = 0

        cleanMinimalAlignTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            self.removeHideBarrier()
            self.removePrimaryStatusItem()

            // Give Control Center time to clear the old barrier and slide system icons back onscreen.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let seededPrimary = self.seedCleanMinimalPreferredPositions(saveExistingPrimary: true)
            self.installFreshPrimaryStatusItem()

            // Keep Primary compact while ControlCenter places it beside system icons and snaps the barrier left of it.
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            self.refreshBarrierPreferredPositionNearPrimary(seededPrimary: seededPrimary)
            self.syncHideBarrier(enabled: true)

            // Re-verify barrier geometry after ControlCenter settles its frame so the 10,000pt barrier engages immediately.
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self.updateHideBarrierLayout()

            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            self.isAligningCleanMinimal = false
            self.refreshStatusBarImageNow()
            self.notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 220)

            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self.verifyCleanMinimalSystemIconsVisible(allowAutoRetry: !isAutoRetry)

            if self.reopenAfterMenuBarLayout {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                self.finishMenuBarLayout()
            }
        }
    }

    func restoreAppendLayout(reopenPopoverIfWasOpen: Bool) {
        cleanMinimalAlignTask?.cancel()
        cleanMinimalAlignTask = nil
        isAligningCleanMinimal = false

        guard !isBenchMode else {
            let keepBarrier = (appState?.prefs.menuBarShelfMode != .off) && (appState?.prefs.menuBarUseHideBarrier == true)
            syncHideBarrier(enabled: keepBarrier)
            return
        }

        preparePopoverForMenuBarLayout(reopen: reopenPopoverIfWasOpen)
        overflowController?.close(animated: false)

        removeHideBarrier()
        removePrimaryStatusItem()
        let defaults = UserDefaults.standard
        let primaryPosKey = "NSStatusItem Preferred Position \(Self.primaryAutosaveName)"
        let barrierPosKey = "NSStatusItem Preferred Position \(Self.barrierAutosaveName)"
        defaults.removeObject(forKey: barrierPosKey)
        if let saved = defaults.object(forKey: Self.savedAppendPrimaryPosKey) {
            defaults.set(saved, forKey: primaryPosKey)
            defaults.removeObject(forKey: Self.savedAppendPrimaryPosKey)
        } else {
            defaults.removeObject(forKey: primaryPosKey)
        }
        installFreshPrimaryStatusItem()

        let keepBarrier = (appState?.prefs.menuBarShelfMode != .off) && (appState?.prefs.menuBarUseHideBarrier == true)
        if keepBarrier {
            syncHideBarrier(enabled: true)
        }
        notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 240)
        if reopenAfterMenuBarLayout {
            cleanMinimalAlignTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled, let self else { return }
                self.finishMenuBarLayout()
            }
        }
    }

    func preparePopoverForMenuBarLayout(reopen: Bool) {
        guard reopen, let popover, popover.isShown else { return }
        reopenAfterMenuBarLayout = true
        popover.close()
    }

    func finishMenuBarLayout() {
        reopenAfterMenuBarLayout = false
        openPopoverProgrammatically(activateApp: true)
    }

    func syncHideBarrier(enabled: Bool) {
        if enabled {
            if barrierStatusItem == nil {
                let barrier = NSStatusBar.system.statusItem(withLength: 22)
                ensureStatusItemVisible(barrier, autosaveName: Self.barrierAutosaveName)
                if let btn = barrier.button {
                    btn.target = self
                    btn.action = #selector(barrierClicked(_:))
                    btn.sendAction(on: [.leftMouseDown, .rightMouseDown])
                    btn.imagePosition = .imageOnly
                    btn.imageScaling = .scaleNone
                }
                barrierStatusItem = barrier
                overflowController?.attach(statusItem: statusItem, barrierStatusItem: barrier)
                if let win = barrier.button?.window {
                    barrierMoveObserver = NotificationCenter.default.addObserver(
                        forName: NSWindow.didMoveNotification, object: win, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.updateHideBarrierLayout() }
                    }
                }
                DispatchQueue.main.async { [weak self] in self?.updateHideBarrierLayout() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in self?.updateHideBarrierLayout() }
            } else {
                updateHideBarrierLayout()
            }
            if barrierScreenObserver == nil {
                barrierScreenObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateHideBarrierLayout() }
                }
            }
        } else {
            removeHideBarrier()
        }
    }

    func removeHideBarrier() {
        isBarrierTemporarilyUnfolded = false
        for obs in [barrierMoveObserver, barrierScreenObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(obs)
        }
        barrierMoveObserver = nil
        barrierScreenObserver = nil
        if let barrier = barrierStatusItem {
            let defaults = UserDefaults.standard
            let barrierPosKey = "NSStatusItem Preferred Position \(Self.barrierAutosaveName)"
            let savedPos = defaults.object(forKey: barrierPosKey)
            barrier.length = 0
            barrier.button?.image = nil
            NSStatusBar.system.removeStatusItem(barrier)
            if let savedPos {
                defaults.set(savedPos, forKey: barrierPosKey)
            }
            barrierStatusItem = nil
            lastBarrierVisualState = nil
            overflowController?.attach(statusItem: statusItem, barrierStatusItem: nil)
        }
        if let state = appState, state.hideBarrierPlacedSafely {
            Task { @MainActor in
                state.hideBarrierPlacedSafely = false
            }
        }
    }

    func handleMainStatusWindowMoved() {
        updateHideBarrierLayout()
        notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 140)
    }

    static func collapsedHideBarrierLength(for mainWindow: NSWindow) -> CGFloat {
        let width = (mainWindow.screen ?? NSScreen.main ?? NSScreen.screens.first)?.frame.width ?? 2560
        return min(5120, max(1280, ceil(width + 64)))
    }

    func updateHideBarrierLayout(allowSettleRetry: Bool = true) {
        guard let state = appState, let barrier = barrierStatusItem, let btn = barrier.button else { return }
        guard let barrierWin = btn.window, let mainWin = statusItem?.button?.window else { return }

        // Note: Do NOT compare `barrierWin.screen != mainWin.screen` — an offscreen barrier window
        // (pushed past x < 0 when expanded or displaced) reports `screen == nil` in AppKit while
        // still sharing the exact same `minY` menu bar strip as `mainWin`.
        if !MenuBarOverflowPlanner.areOnSameMenuBarStrip(barrierFrame: barrierWin.frame, mainFrame: mainWin.frame) {
            barrierLayoutSettleTask?.cancel()
            barrierLayoutSettleTask = nil
            if allowSettleRetry {
                barrierLayoutSettleTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    self?.barrierLayoutSettleTask = nil
                    self?.updateHideBarrierLayout(allowSettleRetry: false)
                }
            }
            return
        }
        barrierLayoutSettleTask?.cancel()
        barrierLayoutSettleTask = nil

        let safeLeft = MenuBarOverflowPlanner.canSafelyCollapseBarrier(barrierMinX: barrierWin.frame.minX, mainItemMinX: mainWin.frame.minX)
        if state.hideBarrierPlacedSafely != safeLeft {
            Task { @MainActor in
                state.hideBarrierPlacedSafely = safeLeft
            }
        }

        let collapsedLength = Self.collapsedHideBarrierLength(for: mainWin)
        let unfolded = state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded
        let expectedLength: CGFloat = safeLeft ? (unfolded ? 0 : collapsedLength) : 22
        let nextVisual = (safeLeft: safeLeft, unfolded: unfolded)
        if let prev = lastBarrierVisualState,
           prev.safeLeft == nextVisual.safeLeft,
           prev.unfolded == nextVisual.unfolded,
           abs(barrier.length - expectedLength) < 0.5 {
            return
        }
        lastBarrierVisualState = nextVisual

        if safeLeft {
            barrier.length = unfolded ? 0 : collapsedLength
            btn.image = nil
            btn.toolTip = nil
        } else {
            barrier.length = 22
            let config = NSImage.SymbolConfiguration(pointSize: 12.0, weight: .semibold).applying(.preferringMonochrome())
            btn.image = NSImage(systemSymbolName: "arrow.left.to.line", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            btn.image?.isTemplate = true
            btn.toolTip = state.t("overflow.barrier.tooltip_place_left")
        }
        if !isBarrierTemporarilyUnfolded {
            notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 180)
        }
    }

    @objc func barrierClicked(_ sender: AnyObject?) {
        guard let state = appState else { return }
        if state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded {
            isBarrierTemporarilyUnfolded = false
            setYieldMenuBarSpace(false, scheduleAutoRestore: false)
        } else {
            setYieldMenuBarSpace(true, scheduleAutoRestore: true)
        }
    }

    @objc func togglePopover(_ sender: AnyObject?) {
        let now = CFAbsoluteTimeGetCurrent()
        if !(popover?.isShown ?? false) && now < suppressToggleUntil {
            suppressToggleUntil = 0
            return
        }

        if let pop = popover, pop.isShown {
            pop.performClose(sender)
            return
        }

        openPopoverProgrammatically(activateApp: true)
    }

    func openPopoverProgrammatically(activateApp: Bool = false) {
        guard let button = statusItem?.button, let state = appState else { return }
        let pop = ensurePopover()
        if pop.isShown { return }

        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        if pop.contentViewController == nil {
            pop.contentViewController = makePopoverContentController(state: state)
        }

        if activateApp {
            NSApp.activate()
        }
        if let buttonWin = button.window, let screen = buttonWin.screen ?? NSScreen.main {
            let onVisibleMenuBar = buttonWin.frame.width > 1
                && buttonWin.frame.minX >= screen.frame.minX
                && buttonWin.frame.maxY >= screen.frame.maxY - 64
            if !onVisibleMenuBar {
                statusItem?.isVisible = true
            }
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let popWindow = pop.contentViewController?.view.window, !onVisibleMenuBar {
                let targetOrigin = NSPoint(
                    x: screen.visibleFrame.maxX - popWindow.frame.width - 12,
                    y: screen.visibleFrame.maxY - popWindow.frame.height - 8
                )
                popWindow.setFrameOrigin(targetOrigin)
            }
        } else {
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }

        if let popWindow = pop.contentViewController?.view.window {
            if activateApp {
                popWindow.makeKey()
            }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                popWindow.alphaValue = 1.0
            } else {
                // Pure GPU WindowServer opacity fade + CoreAnimation content glide (0 NSWindow frame/layout passes).
                popWindow.alphaValue = 0.0
                (pop.contentViewController as? PopoverContentViewController)?.playEntranceAnimation()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.20
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                    popWindow.animator().alphaValue = 1.0
                }
            }
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        overflowController?.refreshPermissionAndScreenInfo()
        appState?.setPopoverOpen(true)
    }

    func popoverDidShow(_ notification: Notification) {
        statusItem?.button?.highlight(true)
    }

    func popoverWillClose(_ notification: Notification) {
        // Prevent `.transient` auto-close on status bar click from immediately re-opening the popover.
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown || event.type == .rightMouseDown,
           let buttonWindow = statusItem?.button?.window,
           event.window === buttonWindow
        {
            suppressToggleUntil = CFAbsoluteTimeGetCurrent() + 0.30
        }
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem?.button?.highlight(false)
        appState?.setPopoverOpen(false, preservingSettings: reopenAfterMenuBarLayout)

        // Keep popover warm for 12s for quick re-opens, then destroy `_NSPopoverWindow` (reclaiming ~5MB IOSurfaces),
        // release UI process/icon caches, and return freed malloc pages to macOS.
        unmountPopoverTask?.cancel()
        unmountPopoverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, !(self.popover?.isShown ?? false) else { return }
            await self.performIdleMemoryReclaimNow()
        }
    }

    func performIdleMemoryReclaimNow() async {
        guard !(popover?.isShown ?? false) else { return }
        autoreleasepool {
            if let pop = popover {
                (pop.contentViewController as? PopoverContentViewController)?.tearDown()
                pop.delegate = nil
                pop.contentViewController = nil
                self.popover = nil
            }
            appState?.releaseClosedUICaches()
            overflowController?.releaseIdleResources()
            notchIslandController?.releaseIdleCaches()
            MenuBarRenderer.releaseIdleCaches()
            CATransaction.flush()
        }
        // Let RunLoop & CoreAnimation release deferred window/IOSurface/AttributeGraph backing stores,
        // then return freed malloc pages to the kernel.
        try? await Task.sleep(for: .milliseconds(180))
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - Direct AppKit Status Item Observation (Zero SwiftUI Hosting Overhead in Menu Bar)

    func startStatusBarObservation() {
        isTrackingStatusBar = true
        restartStatusBarObservation()
    }

    func restartStatusBarObservation() {
        statusBarObservationGeneration &+= 1
        observeStatusBarTick(generation: statusBarObservationGeneration)
    }

    func observeStatusBarTick(generation: UInt64) {
        guard isTrackingStatusBar, generation == statusBarObservationGeneration,
              statusItem?.button != nil, let state = appState else { return }
        withObservationTracking {
            renderStatusBar(from: state)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isTrackingStatusBar,
                      self.statusBarObservationGeneration == generation else { return }
                self.observeStatusBarTick(generation: generation)
            }
        }
    }

    func refreshStatusBarImageNow() {
        if isTrackingStatusBar { restartStatusBarObservation() } else if let state = appState { renderStatusBar(from: state) }
    }

    func renderStatusBar(from state: AppState) {
        guard let button = statusItem?.button else { return }

        if state.prefs.menuBarShelfMode != .bartenderBar, overflowController?.isShown == true {
            overflowController?.close()
        }
        let secondaryEnabled = state.prefs.menuBarShelfMode != .off
        if statusItemAXLanguage != state.language || statusItemAXEnabled != secondaryEnabled {
            statusItemAXLanguage = state.language
            statusItemAXEnabled = secondaryEnabled
            let showShelf = NSAccessibilityCustomAction(name: state.t("overflow.action.accessible")) { [weak self] in
                guard let self else { return false }
                self.handleSecondaryStatusBarClick(takingKeyboardFocus: true)
                return true
            }
            button.setAccessibilityCustomActions(secondaryEnabled ? [showShelf] : [])
        }
        forceTouchOverlay?.isSecondaryActionEnabled = secondaryEnabled
        let cleanMinimalActive = secondaryEnabled && (state.prefs.menuBarLayoutStyle == .cleanMinimal)
        let shouldUseBarrier = secondaryEnabled && (cleanMinimalActive || state.prefs.menuBarUseHideBarrier)
        if lastAppliedCleanMinimalActive != cleanMinimalActive {
            lastAppliedCleanMinimalActive = cleanMinimalActive
            let targetClean = cleanMinimalActive
            Task { @MainActor [weak self] in
                guard let self else { return }
                if targetClean {
                    self.applyCleanMinimalLayout(reopenPopoverIfWasOpen: true)
                } else {
                    self.restoreAppendLayout(reopenPopoverIfWasOpen: true)
                }
            }
        } else if !isAligningCleanMinimal {
            syncHideBarrier(enabled: shouldUseBarrier)
        }
        let featureKey = StatusBarFeatureSyncKey(prefs: state.prefs, language: state.language, isBenchMode: isBenchMode)
        if featureKey != lastStatusBarFeatureSyncKey {
            lastStatusBarFeatureSyncKey = featureKey
            hotkeyManager.sync(prefs: state.prefs, isBenchMode: isBenchMode)
            notchIslandController?.syncEnabledState()
            notchIslandController?.syncDynamicTelemetryHints()
        }

        if state.isYieldingMenuBarSpace || isAligningCleanMinimal {
            let yieldTone: MenuBarRenderer.StatusTone = switch state.healthLevel {
            case .critical: .red
            case .warning: .orange
            case .healthy: .monochrome
            }
            let rendered = MenuBarRenderer.render(
                statusSymbol: isAligningCleanMinimal ? "waveform.path.ecg" : "chevron.right.2",
                tone: yieldTone,
                alertSummary: nil,
                items: [],
                appearance: button.effectiveAppearance,
                scale: button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            )
            if rendered !== lastRenderedImage {
                let widthChanged = abs(rendered.size.width - lastRenderedImageWidth) >= 1.0
                lastRenderedImage = rendered
                lastRenderedImageWidth = rendered.size.width
                button.image = rendered
                if widthChanged {
                    notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 140)
                }
            }
            if let overlay = forceTouchOverlay, overlay.frame != button.bounds {
                overlay.frame = button.bounds
            }
            let tip = isAligningCleanMinimal ? state.t("app.title") : state.t("overflow.yield.tooltip")
            if button.toolTip != tip {
                button.toolTip = tip
                button.setAccessibilityHelp(tip)
            }
            return
        }

        var items: [MenuBarRenderer.MetricItem] = []
        var readouts: [String] = []
        func append(_ reading: MenuBarReading) {
            let metric = reading.metric
            let item = reading.item(icon: state.prefs.menuBarIcons[metric])
            items.append(item)
            let unit = metric == .fan ? " \(state.t("overview.fans_rpm_suffix"))" : ""
            readouts.append("\(state.t(metric.titleKey)) \(item.text)\(unit)")
        }
        if !state.prefs.menuBarDotOnly {
            let v = state.vitals
            if let v {
                if state.prefs.showMenuBarCPU { append(.cpu(v.cpuTotalPercent)) }
                if state.prefs.showMenuBarMemory { append(.memory(v.memoryUsedPercent, v.memoryPressure)) }
                if state.prefs.showMenuBarGPU, let gpu = v.gpuUtilizationPercent { append(.gpu(gpu)) }
            }
            if state.prefs.showMenuBarBattery, let bat = state.battery {
                let bState = MenuBarReading.batteryState(
                    for: bat, isDischargeActive: state.isDischargeActive, chargeLimitEnabled: state.prefs.chargeLimitEnabled
                )
                append(.battery(bat.chargePercent, bState))
            }
            if let v {
                if state.prefs.showMenuBarPowerWatts, let watts = v.systemPowerW { append(.power(watts)) }
                if state.prefs.showMenuBarTemp, let degrees = v.socPeakTempC { append(.temperature(degrees)) }
            }
            if state.prefs.showMenuBarFanRPM, let fan = state.fans.first {
                append(.fan(rpm: fan.actualRPM, maximum: fan.maxRPM, manual: state.hasManualFans))
            }
            if state.prefs.showMenuBarNetwork, let v {
                append(.network(rxBytesPerSec: v.netRxBytesPerSec, txBytesPerSec: v.netTxBytesPerSec))
            }
        }

        let alertSummary = MenuBarRenderer.AlertSummary(criticalCount: state.criticalAnomalyCount, warningCount: state.warningAnomalyCount)

        let symbolName: String = if state.hasManualFans {
            "fan.fill"
        } else if state.hasActiveBatteryOverride {
            "bolt.slash.fill"
        } else {
            Self.gaugeNeedleSymbol(vitals: state.vitals)
        }

        let tone: MenuBarRenderer.StatusTone = .monochrome

        let showLeadingStatus = state.prefs.menuBarDotOnly
            || items.isEmpty
            || state.hasManualFans
            || state.hasActiveBatteryOverride

        let rendered = MenuBarRenderer.render(
            statusSymbol: (alertSummary.isEmpty && showLeadingStatus) ? symbolName : nil,
            tone: tone,
            alertSummary: alertSummary.isEmpty ? nil : alertSummary,
            items: items,
            appearance: button.effectiveAppearance,
            scale: button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        )

        if rendered !== lastRenderedImage {
            let widthChanged = abs(rendered.size.width - lastRenderedImageWidth) >= 1.0
            lastRenderedImage = rendered
            lastRenderedImageWidth = rendered.size.width
            button.image = rendered
            if widthChanged {
                notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 140)
            }
        }
        if let overlay = forceTouchOverlay, overlay.frame != button.bounds {
            overlay.frame = button.bounds
        }

        let nextToolTip = Self.buildMenuBarToolTip(from: state, readouts: readouts)
        if button.toolTip != nextToolTip {
            button.toolTip = nextToolTip
            button.setAccessibilityHelp(nextToolTip)
        }
    }

    static func buildMenuBarToolTip(from state: AppState, readouts: [String]) -> String {
        let appTitle = state.t("app.title")
        let anomalies = state.anomalies
        var parts: [String] = []
        if state.criticalAnomalyCount > 0 {
            parts.append(state.f("health.critical_count", state.criticalAnomalyCount))
        }
        if state.warningAnomalyCount > 0 {
            parts.append(state.f("health.warning_count", state.warningAnomalyCount))
        }
        if anomalies.isEmpty { parts.append(state.t("health.healthy")) }
        var lines = ["\(appTitle) · \(parts.joined(separator: " · "))"]
        if !readouts.isEmpty { lines.append(readouts.joined(separator: " · ")) }
        for anomaly in anomalies.prefix(5) {
            let sev = anomaly.severity.localizedLabel(language: state.language)
            lines.append("• [\(sev)] \(anomaly.title)")
        }
        if anomalies.count > 5 {
            lines.append(state.f("menubar.tooltip.more_fmt", anomalies.count - 5))
        }
        return lines.joined(separator: "\n")
    }

    static func gaugeNeedleSymbol(vitals: SystemVitals?) -> String {
        guard let v = vitals else { return "gauge.with.dots.needle.33percent" }
        let load = max(v.cpuTotalPercent, v.memoryUsedPercent * 0.75)
        switch load {
        case ..<20: return "gauge.with.dots.needle.0percent"
        case 20..<42: return "gauge.with.dots.needle.33percent"
        case 42..<65: return "gauge.with.dots.needle.50percent"
        case 65..<85: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }
}
