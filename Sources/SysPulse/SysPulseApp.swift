import AppKit
import Darwin
import Observation
import QuartzCore
import SwiftUI
import SysPulseCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let primaryAutosaveName = "SysPulse.Primary"
    private static let barrierAutosaveName = "SysPulse.Barrier"
    private static let savedAppendPrimaryPosKey = "SysPulse.savedAppendPrimaryPosition"

    private var appState: AppState?
    private var statusItem: NSStatusItem?
    private var forceTouchOverlay: StatusBarForceTouchOverlayView?
    private var barrierStatusItem: NSStatusItem?
    private var lastBarrierVisualState: (safeLeft: Bool, unfolded: Bool)?
    private var isBarrierTemporarilyUnfolded = false
    private var lastAppliedCleanMinimalActive: Bool?
    private var statusItemAXLanguage: AppLanguage?
    private var statusItemAXEnabled: Bool?
    private var isAligningCleanMinimal = false
    private var cleanMinimalAlignTask: Task<Void, Never>?
    private var barrierMoveObserver: NSObjectProtocol?
    private var mainStatusMoveObserver: NSObjectProtocol?
    private var overflowController: MenuBarOverflowController?
    private var notchIslandController: NotchIslandController?
    private var yieldRestoreTask: Task<Void, Never>?
    private var popover: NSPopover?
    private var isBenchMode = false
    private var lastRenderedImage: NSImage?
    private var appearanceObservation: NSKeyValueObservation?
    private var unmountPopoverTask: Task<Void, Never>?
    private var suppressToggleUntil: CFAbsoluteTime = 0
    private var isTrackingStatusBar = false

    private static let sharedDelegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = sharedDelegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let benchArg = CommandLine.arguments.first(where: { $0 == "--ui-bench" || $0.hasPrefix("--ui-bench=") })
        isBenchMode = (benchArg != nil)

        let state = AppState()
        if isBenchMode {
            state.suppressPreferencesPersistence = true
            state.hardwareControlEnabled = false
        }
        self.appState = state

        let initialCleanMinimal = (state.prefs.menuBarShelfMode != .off) && (state.prefs.menuBarLayoutStyle == .cleanMinimal)
        lastAppliedCleanMinimalActive = initialCleanMinimal
        if initialCleanMinimal && !isBenchMode {
            seedCleanMinimalPreferredPositions(saveExistingPrimary: false)
            isAligningCleanMinimal = true
            cleanMinimalAlignTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self else { return }
                if let st = self.appState,
                   st.prefs.menuBarShelfMode != .off,
                   st.prefs.menuBarLayoutStyle == .cleanMinimal {
                    self.syncHideBarrier(enabled: true)
                    try? await Task.sleep(for: .milliseconds(160))
                    guard !Task.isCancelled else { return }
                    self.updateHideBarrierLayout()
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled else { return }
                }
                self.isAligningCleanMinimal = false
                self.refreshStatusBarImageNow()
            }
        }

        let item = buildPrimaryStatusItem()
        self.statusItem = item

        let overflow = MenuBarOverflowController(state: state)
        overflow.tracksExternalDismissal = !isBenchMode
        overflow.attach(statusItem: item, barrierStatusItem: nil)
        overflow.onRequestYieldSpace = { [weak self] active, scheduleAutoRestore in
            self?.setYieldMenuBarSpace(active, scheduleAutoRestore: active && scheduleAutoRestore)
        }
        overflow.onRequestBarrierOnlyUnfold = { [weak self] unfolded in
            self?.setBarrierTemporarilyUnfolded(unfolded)
        }
        overflow.onOpenOverflowSettings = { [weak self] in
            guard let self, let st = self.appState else { return }
            st.selectedSettingsSection = .menuBar
            st.showSettings = true
            self.openPopoverProgrammatically(activateApp: true)
        }
        self.overflowController = overflow

        state.onToggleYieldSpace = { [weak self] in
            self?.toggleYieldMenuBarSpace()
        }
        state.onPreviewOverflowBar = { [weak self] in
            self?.popover?.performClose(nil)
            self?.overflowController?.show(takingKeyboardFocus: true, asSettingsPreview: true)
        }
        state.onRefreshOverflowPermissions = { [weak self] in
            self?.overflowController?.refreshPermissionAndScreenInfo()
        }
        state.onRequestScreenRecordingPermission = { [weak self] in
            self?.overflowController?.requestScreenRecordingPermission()
        }
        state.onRequestAccessibilityPermission = { [weak self] in
            self?.overflowController?.requestAccessibilityPermission()
        }
        state.onAutoFitRightZone = { [weak self] in
            self?.overflowController?.autoFitRightZoneWidth()
        }
        state.onRealignCleanMenuBar = { [weak self] in
            self?.applyCleanMinimalLayout(reopenPopoverIfWasOpen: true)
        }
        overflow.refreshPermissionAndScreenInfo()

        let notch = NotchIslandController(appState: state)
        notch.onOpenMainPopover = { [weak self] in
            self?.openPopoverProgrammatically(activateApp: true)
        }
        notch.onOpenSettings = { [weak self] in
            guard let self, let st = self.appState else { return }
            st.showSettings = true
            self.openPopoverProgrammatically(activateApp: true)
        }
        notch.onTriggerMenuBarShelf = { [weak self] in
            self?.handleSecondaryStatusBarClick()
        }
        notch.onNotificationAccessChanged = { [weak self] axGranted, dbGranted in
            guard let st = self?.appState else { return }
            if st.hasAccessibilityPermission != axGranted {
                st.hasAccessibilityPermission = axGranted
            }
            if st.hasNotchNotificationDBAccess != dbGranted {
                st.hasNotchNotificationDBAccess = dbGranted
            }
        }
        self.notchIslandController = notch

        state.onPreviewNotchExpand = { [weak self] in
            self?.popover?.performClose(nil)
            self?.notchIslandController?.previewExpand()
        }
        state.onPreviewNotchFocusHUD = { [weak self] in
            self?.popover?.performClose(nil)
            self?.notchIslandController?.previewFocusHUD()
        }
        state.onPreviewNotchSchedulePeek = { [weak self] in
            self?.popover?.performClose(nil)
            self?.notchIslandController?.previewSchedulePeek()
        }
        state.onPreviewNotchNotificationSingle = { [weak self] in
            self?.popover?.performClose(nil)
            self?.notchIslandController?.previewSingleNotification()
        }
        state.onPreviewNotchNotificationStack = { [weak self] in
            self?.popover?.performClose(nil)
            self?.notchIslandController?.previewStackedNotifications()
        }
        state.onNotchAlertNotification = { [weak self] anomaly in
            self?.notchIslandController?.presentSysPulseAlert(anomaly)
        }
        state.onRequestCalendarAccess = { [weak self] in
            self?.notchIslandController?.requestCalendarAccess()
        }
        state.onRefreshNotchStatus = { [weak self] in
            self?.appState?.refreshConflictAppsStatus()
            self?.overflowController?.refreshPermissionAndScreenInfo()
            self?.notchIslandController?.refreshPermissions()
        }
        state.refreshConflictAppsStatus()
        notch.refreshPermissions()
        notch.syncEnabledState()

        observeAppearance(for: item)

        startStatusBarObservation()

        if let benchArg {
            let filter: String? = benchArg.hasPrefix("--ui-bench=")
                ? String(benchArg.dropFirst("--ui-bench=".count))
                : nil
            let captureDir: URL? = CommandLine.arguments
                .first(where: { $0.hasPrefix("--ui-bench-capture=") })
                .map { URL(fileURLWithPath: String($0.dropFirst("--ui-bench-capture=".count))) }
            Task { @MainActor [weak self] in
                guard let self, let state = self.appState else { return }
                let featureHooks = UIBenchmarkRunner.FeatureHooks(
                    statusBarWidthProvider: { [weak self] in
                        self?.statusItem?.button?.image?.size.width ?? self?.statusItem?.button?.bounds.width ?? 0
                    },
                    setYieldSpace: { [weak self] active in
                        self?.setYieldMenuBarSpace(active, scheduleAutoRestore: false)
                    },
                    showOverflowBar: { [weak self] in
                        self?.overflowController?.show()
                    },
                    closeOverflowBar: { [weak self] in
                        self?.overflowController?.close()
                    },
                    overflowPanelViewProvider: { [weak self] in
                        self?.overflowController?.panelContentViewForBench
                    },
                    verifyUnavailableOverflowTarget: { [weak self] in
                        await self?.overflowController?.verifyUnavailableTargetForBench() ?? false
                    },
                    syncNotchState: { [weak self] in
                        self?.notchIslandController?.syncEnabledState()
                    },
                    isNotchPanelAlive: { [weak self] in
                        self?.notchIslandController?.isPanelAlive ?? false
                    },
                    isNotchIgnoringMouseEvents: { [weak self] in
                        self?.notchIslandController?.isPanelIgnoringMouseEvents ?? true
                    },
                    notchPanelViewProvider: { [weak self] in
                        self?.notchIslandController?.panelContentViewForBench
                    },
                    expandNotch: { [weak self] in
                        self?.notchIslandController?.previewExpand()
                    },
                    collapseNotch: { [weak self] in
                        self?.notchIslandController?.previewCollapse()
                    },
                    previewNotchHoverPeek: { [weak self] in
                        self?.notchIslandController?.previewHoverPeek()
                    },
                    previewNotchFocusHUD: { [weak self] in
                        self?.notchIslandController?.previewFocusHUD()
                    },
                    previewNotchSchedulePeek: { [weak self] in
                        self?.notchIslandController?.previewSchedulePeek()
                    },
                    injectNotchSample: { [weak self] focusActive, events in
                        self?.notchIslandController?.injectBenchSampleData(focusActive: focusActive, sampleEvents: events)
                    },
                    selectNotchDayOffset: { [weak self] offset in
                        self?.notchIslandController?.previewSelectDayOffset(offset)
                    },
                    previewNotchNotificationStack: { [weak self] count in
                        self?.notchIslandController?.injectBenchNotificationStack(count: count)
                    },
                    notchMenuBarClearanceProvider: { [weak self] in
                        guard let self,
                              let (notchScreen, minX, maxX) = self.notchIslandController?.collapsedHorizontalBoundsOnScreen,
                              let win = self.statusItem?.button?.window,
                              win.isVisible,
                              win.screen == notchScreen else {
                            return nil
                        }
                        return (
                            islandMinX: minX,
                            islandMaxX: maxX,
                            statusMinX: win.frame.minX,
                            statusMaxX: win.frame.maxX
                        )
                    }
                )
                let runner = UIBenchmarkRunner(
                    appState: state,
                    popoverProvider: { [weak self] in self?.popover },
                    openAction: { [weak self] in self?.openPopoverProgrammatically() },
                    closeAction: { [weak self] in
                        guard let pop = self?.popover else { return }
                        pop.animates = false
                        pop.close()
                        pop.animates = true
                    },
                    reclaimAction: { [weak self] in await self?.performIdleMemoryReclaimNow() },
                    featureHooks: featureHooks,
                    captureDirectory: captureDir
                )
                await runner.run(filter: filter)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.flushPendingPreferencesSave()
        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        yieldRestoreTask?.cancel()
        yieldRestoreTask = nil
        overflowController?.tearDown()
        overflowController = nil
        notchIslandController?.stop()
        notchIslandController = nil
        // Collapse length on exit without mutating `isVisible = false` (which persists `VisibleCC = 0`),
        // without stripping `autosaveName`, and without calling `removeStatusItem` so ControlCenter tears
        // down `SysPulse.Barrier` cleanly while keeping `Preferred Position SysPulse.Barrier`.
        isBarrierTemporarilyUnfolded = false
        if let obs = barrierMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            barrierMoveObserver = nil
        }
        barrierStatusItem?.length = 0
        barrierStatusItem = nil
        lastBarrierVisualState = nil
        if let obs = mainStatusMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            mainStatusMoveObserver = nil
        }
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        isTrackingStatusBar = false
    }

    private func ensurePopover() -> NSPopover {
        if let existing = popover {
            return existing
        }
        let pop = NSPopover()
        pop.contentSize = NSSize(width: 480, height: 610)
        pop.behavior = isBenchMode ? .applicationDefined : .transient
        pop.animates = true
        pop.delegate = self
        self.popover = pop
        return pop
    }

    private func makePopoverContentController(state: AppState) -> PopoverContentViewController {
        PopoverContentViewController(state: state)
    }

    private func handlePrimaryStatusBarClick() {
        guard let state = appState else { return }
        if overflowController?.isShown == true {
            overflowController?.close()
        }
        if state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded {
            isBarrierTemporarilyUnfolded = false
            setYieldMenuBarSpace(false, scheduleAutoRestore: false)
            return
        }
        togglePopover(nil)
    }

    private func handleSecondaryStatusBarClick(takingKeyboardFocus: Bool = false) {
        guard let state = appState else { return }
        switch state.prefs.menuBarShelfMode {
        case .off:
            handlePrimaryStatusBarClick()
        case .yieldSpace:
            overflowController?.close()
            popover?.performClose(nil)
            toggleYieldMenuBarSpace()
        case .bartenderBar:
            popover?.performClose(nil)
            if state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded {
                isBarrierTemporarilyUnfolded = false
                setYieldMenuBarSpace(false, scheduleAutoRestore: false)
            }
            overflowController?.toggle(takingKeyboardFocus: takingKeyboardFocus)
        }
    }

    private func toggleYieldMenuBarSpace() {
        guard let state = appState else { return }
        setYieldMenuBarSpace(!state.isYieldingMenuBarSpace, scheduleAutoRestore: !state.isYieldingMenuBarSpace)
    }

    private func setBarrierTemporarilyUnfolded(_ unfolded: Bool) {
        guard isBarrierTemporarilyUnfolded != unfolded else { return }
        isBarrierTemporarilyUnfolded = unfolded
        updateHideBarrierLayout()
    }

    private func setYieldMenuBarSpace(_ active: Bool, scheduleAutoRestore: Bool) {
        guard let state = appState else { return }
        yieldRestoreTask?.cancel()
        yieldRestoreTask = nil

        if active {
            popover?.performClose(nil)
        } else {
            isBarrierTemporarilyUnfolded = false
        }
        if state.isYieldingMenuBarSpace != active {
            state.isYieldingMenuBarSpace = active
        }
        updateHideBarrierLayout()

        if active && scheduleAutoRestore {
            let seconds = state.prefs.menuBarYieldAutoRestoreSeconds
            if seconds > 0 {
                yieldRestoreTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled else { return }
                    self?.setYieldMenuBarSpace(false, scheduleAutoRestore: false)
                }
            }
        }
    }

    // MARK: - Primary Status Item & Clean Minimal Auto-Anchor

    private func ensureStatusItemVisible(_ item: NSStatusItem, autosaveName: String) {
        if !isBenchMode {
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: "NSStatusItem VisibleCC \(autosaveName)")
            defaults.removeObject(forKey: "NSStatusItem Visible \(autosaveName)")
            item.autosaveName = autosaveName
        }
        item.isVisible = true
    }

    private func buildPrimaryStatusItem() -> NSStatusItem {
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

    @objc private func activateStatusBarButton() {
        handlePrimaryStatusBarClick()
    }

    private func observeAppearance(for item: NSStatusItem) {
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

    private func removePrimaryStatusItem() {
        if let obs = mainStatusMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            mainStatusMoveObserver = nil
        }
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        forceTouchOverlay?.removeFromSuperview()
        forceTouchOverlay = nil
        if let old = statusItem {
            // Clear `autosaveName` BEFORE `removeStatusItem` so AppKit does not delete our saved/seeded Preferred Position key!
            old.autosaveName = nil
            NSStatusBar.system.removeStatusItem(old)
            statusItem = nil
        }
        lastRenderedImage = nil
    }

    private func installFreshPrimaryStatusItem() {
        let fresh = buildPrimaryStatusItem()
        statusItem = fresh
        observeAppearance(for: fresh)
        overflowController?.attach(statusItem: fresh, barrierStatusItem: barrierStatusItem)
        refreshStatusBarImageNow()
    }

    private func readSystemMenuBarSuites() -> [[String: Any]] {
        let suiteNames = [
            "com.apple.controlcenter",
            "com.apple.TextInputMenuAgent",
            "com.apple.systemuiserver",
            "com.apple.Spotlight",
            "com.apple.Siri"
        ]
        return suiteNames.compactMap { UserDefaults(suiteName: $0)?.dictionaryRepresentation() }
    }

    private func seedCleanMinimalPreferredPositions(saveExistingPrimary: Bool) {
        let defaults = UserDefaults.standard
        let primaryPosKey = "NSStatusItem Preferred Position \(Self.primaryAutosaveName)"
        let barrierPosKey = "NSStatusItem Preferred Position \(Self.barrierAutosaveName)"

        if saveExistingPrimary && defaults.object(forKey: Self.savedAppendPrimaryPosKey) == nil,
           let existing = defaults.object(forKey: primaryPosKey) {
            defaults.set(existing, forKey: Self.savedAppendPrimaryPosKey)
        }

        let boundary = MenuBarOverflowPlanner.systemLeftBoundaryPreferredPosition(fromSuites: readSystemMenuBarSuites())
        let anchors = MenuBarOverflowPlanner.cleanMinimalAnchorPositions(systemLeftBoundary: boundary)
        defaults.set(anchors.primary, forKey: primaryPosKey)
        defaults.set(anchors.barrier, forKey: barrierPosKey)
    }

    private func applyCleanMinimalLayout(reopenPopoverIfWasOpen: Bool) {
        cleanMinimalAlignTask?.cancel()
        cleanMinimalAlignTask = nil

        guard !isBenchMode else {
            syncHideBarrier(enabled: true)
            return
        }

        let wasPopoverOpen = reopenPopoverIfWasOpen && (popover?.isShown ?? false)
        if wasPopoverOpen {
            popover?.performClose(nil)
        }
        overflowController?.close()

        isAligningCleanMinimal = true
        // Tear down BOTH old items (with `autosaveName = nil`) BEFORE writing Preferred Positions,
        // otherwise `removeStatusItem` wipes the newly written keys from `UserDefaults`.
        removeHideBarrier()
        removePrimaryStatusItem()
        seedCleanMinimalPreferredPositions(saveExistingPrimary: true)
        installFreshPrimaryStatusItem()

        cleanMinimalAlignTask = Task { [weak self] in
            // Keep Primary compact while ControlCenter places it beside system icons and snaps the barrier left of it.
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            self.syncHideBarrier(enabled: true)

            // Re-verify barrier geometry after ControlCenter settles its frame so the 10,000pt barrier engages immediately.
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self.updateHideBarrierLayout()

            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            self.isAligningCleanMinimal = false
            self.refreshStatusBarImageNow()

            if wasPopoverOpen {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                self.openPopoverProgrammatically(activateApp: true)
            }
        }
    }

    private func restoreAppendLayout(reopenPopoverIfWasOpen: Bool) {
        cleanMinimalAlignTask?.cancel()
        cleanMinimalAlignTask = nil
        isAligningCleanMinimal = false

        guard !isBenchMode else {
            let keepBarrier = (appState?.prefs.menuBarShelfMode != .off) && (appState?.prefs.menuBarUseHideBarrier == true)
            syncHideBarrier(enabled: keepBarrier)
            return
        }

        let wasPopoverOpen = reopenPopoverIfWasOpen && (popover?.isShown ?? false)
        if wasPopoverOpen {
            popover?.performClose(nil)
        }
        overflowController?.close()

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
        if wasPopoverOpen {
            cleanMinimalAlignTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled, let self else { return }
                self.openPopoverProgrammatically(activateApp: true)
            }
        }
    }

    private func syncHideBarrier(enabled: Bool) {
        if enabled {
            if barrierStatusItem == nil {
                let barrier = NSStatusBar.system.statusItem(withLength: 22)
                ensureStatusItemVisible(barrier, autosaveName: Self.barrierAutosaveName)
                if let btn = barrier.button {
                    btn.target = self
                    btn.action = #selector(barrierClicked(_:))
                    btn.sendAction(on: [.leftMouseDown, .rightMouseDown])
                    btn.imagePosition = .imageOnly
                }
                barrierStatusItem = barrier
                overflowController?.attach(statusItem: statusItem, barrierStatusItem: barrier)
                if let win = barrier.button?.window {
                    barrierMoveObserver = NotificationCenter.default.addObserver(
                        forName: NSWindow.didMoveNotification,
                        object: win,
                        queue: .main
                    ) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            self?.updateHideBarrierLayout()
                        }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    self?.updateHideBarrierLayout()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                    self?.updateHideBarrierLayout()
                }
            } else {
                updateHideBarrierLayout()
            }
        } else {
            removeHideBarrier()
        }
    }

    private func removeHideBarrier() {
        isBarrierTemporarilyUnfolded = false
        if let obs = barrierMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            barrierMoveObserver = nil
        }
        if let barrier = barrierStatusItem {
            barrier.length = 0
            barrier.autosaveName = nil
            NSStatusBar.system.removeStatusItem(barrier)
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

    private func handleMainStatusWindowMoved() {
        updateHideBarrierLayout()
    }

    private func updateHideBarrierLayout() {
        guard let state = appState, let barrier = barrierStatusItem, let btn = barrier.button else { return }
        guard let barrierWin = btn.window, let mainWin = statusItem?.button?.window else { return }

        let safeLeft = MenuBarOverflowPlanner.canSafelyCollapseBarrier(
            barrierMinX: barrierWin.frame.minX,
            mainItemMinX: mainWin.frame.minX
        )
        if state.hideBarrierPlacedSafely != safeLeft {
            Task { @MainActor in
                state.hideBarrierPlacedSafely = safeLeft
            }
        }

        let unfolded = state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded
        let nextVisual = (safeLeft: safeLeft, unfolded: unfolded)
        if let prev = lastBarrierVisualState, prev.safeLeft == nextVisual.safeLeft && prev.unfolded == nextVisual.unfolded {
            return
        }
        lastBarrierVisualState = nextVisual

        if safeLeft {
            if unfolded {
                barrier.length = 18
                btn.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold))
                btn.image?.isTemplate = true
                btn.toolTip = state.t("overflow.barrier.tooltip_expanded")
            } else {
                barrier.length = 10000
                btn.image = nil
                btn.toolTip = nil
            }
        } else {
            barrier.length = 22
            btn.image = NSImage(systemSymbolName: "arrow.left.to.line", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.0, weight: .semibold))
            btn.image?.isTemplate = true
            btn.toolTip = state.t("overflow.barrier.tooltip_place_left")
        }
    }

    @objc private func barrierClicked(_ sender: AnyObject?) {
        toggleYieldMenuBarSpace()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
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

    private func openPopoverProgrammatically(activateApp: Bool = false) {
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
        overflowController?.close()
        overflowController?.refreshPermissionAndScreenInfo()
        appState?.setPopoverOpen(true)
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
        appState?.setPopoverOpen(false)

        // Keep popover warm for 12s for quick re-opens, then destroy `_NSPopoverWindow` (reclaiming ~5MB IOSurfaces),
        // release UI process/icon caches, and return freed malloc pages to macOS.
        unmountPopoverTask?.cancel()
        unmountPopoverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, !(self.popover?.isShown ?? false) else { return }
            await self.performIdleMemoryReclaimNow()
        }
    }

    private func performIdleMemoryReclaimNow() async {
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
            CATransaction.flush()
        }
        // Let RunLoop & CoreAnimation release deferred window/IOSurface/AttributeGraph backing stores,
        // then return freed malloc pages to the kernel.
        try? await Task.sleep(for: .milliseconds(180))
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - Direct AppKit Status Item Observation (Zero SwiftUI Hosting Overhead in Menu Bar)

    private func startStatusBarObservation() {
        isTrackingStatusBar = true
        observeStatusBarTick()
    }

    private func observeStatusBarTick() {
        guard isTrackingStatusBar, let state = appState else { return }
        withObservationTracking {
            renderStatusBar(from: state)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeStatusBarTick()
            }
        }
    }

    private func refreshStatusBarImageNow() {
        guard let state = appState else { return }
        renderStatusBar(from: state)
    }

    private func renderStatusBar(from state: AppState) {
        guard let button = statusItem?.button else { return }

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
        _ = state.prefs.notchIslandEnabled
        _ = state.prefs.notchHoverToExpand
        _ = state.prefs.notchShowFocusPrompts
        _ = state.prefs.notchShowCalendar
        _ = state.prefs.notchShowSystemPulse
        _ = state.prefs.notchNotificationMode
        _ = state.prefs.notchNotificationHidePreview
        _ = state.prefs.notchNotificationMuteInFocus
        _ = state.prefs.notchNotificationIncludeMirroredDevices
        _ = state.language
        notchIslandController?.syncEnabledState()
        notchIslandController?.syncDynamicTelemetryHints()

        if state.isYieldingMenuBarSpace || isAligningCleanMinimal {
            let yieldTone: MenuBarRenderer.StatusTone = switch state.healthLevel {
            case .critical: .red
            case .warning: .orange
            case .healthy: .cyan
            }
            let rendered = MenuBarRenderer.render(
                statusSymbol: isAligningCleanMinimal ? "waveform.path.ecg" : "chevron.right.2",
                tone: yieldTone,
                alertSummary: nil,
                items: [],
                appearance: button.effectiveAppearance
            )
            if rendered !== lastRenderedImage {
                lastRenderedImage = rendered
                button.image = rendered
            }
            if let overlay = forceTouchOverlay, overlay.frame != button.bounds {
                overlay.frame = button.bounds
            }
            let tip = isAligningCleanMinimal ? state.t("app.title") : state.t("overflow.yield.tooltip")
            if button.toolTip != tip {
                button.toolTip = tip
            }
            return
        }

        var items: [MenuBarRenderer.MetricItem] = []
        if !state.prefs.menuBarDotOnly {
            if let v = state.vitals {
                if state.prefs.showMenuBarCPU {
                    let cpu = v.cpuTotalPercent
                    let cpuSymbol = cpu >= 60 ? "cpu.fill" : "cpu"
                    let cpuTone: MenuBarRenderer.StatusTone = cpu >= 85 ? .red : (cpu >= 72 ? .orange : .monochrome)
                    items.append(.init(
                        symbolName: cpuSymbol,
                        symbolTone: cpuTone,
                        text: String(format: "%.0f%%", cpu)
                    ))
                }
                if state.prefs.showMenuBarMemory {
                    let memPct = v.memoryUsedPercent
                    let memSymbol = (memPct >= 70 || v.memoryPressure != .normal) ? "memorychip.fill" : "memorychip"
                    let memOverlay: String?
                    let memTone: MenuBarRenderer.StatusTone
                    switch v.memoryPressure {
                    case .critical:
                        memOverlay = "exclamationmark.circle.fill"
                        memTone = .red
                    case .warning:
                        memOverlay = "exclamationmark.circle.fill"
                        memTone = .orange
                    case .normal, .unknown:
                        if memPct >= 82 {
                            memOverlay = "exclamationmark.circle.fill"
                            memTone = .orange
                        } else {
                            memOverlay = nil
                            memTone = .monochrome
                        }
                    }
                    items.append(.init(
                        symbolName: memSymbol,
                        overlaySymbol: memOverlay,
                        symbolTone: memTone,
                        text: String(format: "%.0f%%", memPct)
                    ))
                }
                if state.prefs.showMenuBarBattery, let bat = state.battery {
                    let levelSym = Self.batteryLevelSymbol(for: bat.chargePercent)
                    let batSym: String
                    let batOverlay: String?
                    let batTone: MenuBarRenderer.StatusTone

                    if bat.isAdapterInhibitedSMC || state.isDischargeActive {
                        // Forced discharge while plugged in
                        batSym = levelSym
                        batOverlay = "bolt.slash.circle.fill"
                        batTone = .orange
                    } else if bat.isCharging {
                        // Actively charging
                        batSym = "battery.100percent.bolt"
                        batOverlay = nil
                        batTone = .green
                    } else if bat.isExternalConnected {
                        if bat.isChargingInhibitedSMC || (state.prefs.chargeLimitEnabled && bat.chargePercent < 99) {
                            // Plugged in, charging paused at limit
                            batSym = levelSym
                            batOverlay = "pause.circle.fill"
                            batTone = .cyan
                        } else {
                            // Plugged in on AC power (full / holding)
                            batSym = levelSym
                            batOverlay = "powerplug.fill"
                            batTone = .monochrome
                        }
                    } else {
                        // Running on battery (unplugged)
                        batSym = levelSym
                        batOverlay = nil
                        batTone = bat.chargePercent <= 15 ? .red : (bat.chargePercent <= 25 ? .orange : .monochrome)
                    }

                    items.append(.init(
                        symbolName: batSym,
                        overlaySymbol: batOverlay,
                        symbolTone: batTone,
                        text: "\(bat.chargePercent)%"
                    ))
                }
                if state.prefs.showMenuBarPowerWatts, let pwr = v.systemPowerW {
                    let pwrSym = pwr >= 20 ? "bolt.fill" : "bolt"
                    let pwrTone: MenuBarRenderer.StatusTone = pwr >= 45 ? .orange : .monochrome
                    items.append(.init(
                        symbolName: pwrSym,
                        symbolTone: pwrTone,
                        text: String(format: "%.0fW", pwr)
                    ))
                }
                if state.prefs.showMenuBarTemp, let temp = v.socPeakTempC {
                    let tempSym = temp >= 78 ? "thermometer.high" : (temp >= 60 ? "thermometer.medium" : "thermometer.low")
                    let tempTone: MenuBarRenderer.StatusTone = temp >= 88 ? .red : (temp >= 75 ? .orange : .monochrome)
                    items.append(.init(
                        symbolName: tempSym,
                        symbolTone: tempTone,
                        text: String(format: "%.0f°", temp)
                    ))
                }
            }
            if state.prefs.showMenuBarFanRPM, let fan = state.fans.first {
                let isManual = state.hasManualFans
                let fanSym = (isManual || fan.actualRPM >= 2600) ? "fan.fill" : "fan"
                let fanTone: MenuBarRenderer.StatusTone = isManual ? .orange : .monochrome
                items.append(.init(
                    symbolName: fanSym,
                    symbolTone: fanTone,
                    text: String(format: "%.0f", fan.actualRPM)
                ))
            }
        }

        let alertSummary = MenuBarRenderer.AlertSummary(
            criticalCount: state.criticalAnomalyCount,
            warningCount: state.warningAnomalyCount
        )

        let symbolName: String = if state.hasManualFans {
            "fan.fill"
        } else if state.hasActiveBatteryOverride {
            "bolt.slash.fill"
        } else {
            Self.gaugeNeedleSymbol(vitals: state.vitals)
        }

        let tone: MenuBarRenderer.StatusTone = (state.hasManualFans || state.hasActiveBatteryOverride)
            ? .orange
            : .monochrome

        let showLeadingStatus = state.prefs.menuBarDotOnly
            || items.isEmpty
            || state.hasManualFans
            || state.hasActiveBatteryOverride

        let rendered = MenuBarRenderer.render(
            statusSymbol: (alertSummary.isEmpty && showLeadingStatus) ? symbolName : nil,
            tone: tone,
            alertSummary: alertSummary.isEmpty ? nil : alertSummary,
            items: items,
            appearance: button.effectiveAppearance
        )

        if rendered !== lastRenderedImage {
            lastRenderedImage = rendered
            button.image = rendered
        }
        if let overlay = forceTouchOverlay, overlay.frame != button.bounds {
            overlay.frame = button.bounds
        }

        let nextToolTip = Self.buildMenuBarToolTip(from: state)
        if button.toolTip != nextToolTip {
            button.toolTip = nextToolTip
        }
    }

    private static func buildMenuBarToolTip(from state: AppState) -> String {
        let appTitle = state.t("app.title")
        let anomalies = state.anomalies
        guard !anomalies.isEmpty else {
            return "\(appTitle) · \(state.t("health.healthy"))"
        }

        var parts: [String] = []
        if state.criticalAnomalyCount > 0 {
            parts.append(state.f("health.critical_count", state.criticalAnomalyCount))
        }
        if state.warningAnomalyCount > 0 {
            parts.append(state.f("health.warning_count", state.warningAnomalyCount))
        }
        var lines: [String] = ["\(appTitle) · \(parts.joined(separator: " · "))"]
        for anomaly in anomalies.prefix(5) {
            let sev = anomaly.severity.localizedLabel(language: state.language)
            lines.append("• [\(sev)] \(anomaly.title)")
        }
        if anomalies.count > 5 {
            lines.append(state.f("menubar.tooltip.more_fmt", anomalies.count - 5))
        }
        return lines.joined(separator: "\n")
    }

    private static func batteryLevelSymbol(for percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case 13..<38: return "battery.25percent"
        case 38..<63: return "battery.50percent"
        case 63..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private static func gaugeNeedleSymbol(vitals: SystemVitals?) -> String {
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

/// Thin AppKit container around `NSHostingController` so the pop-open entrance animation runs
/// 100% on a CoreAnimation GPU layer without touching `NSWindow.frame` or SwiftUI `AttributeGraph`.
@MainActor
private final class PopoverContentViewController: NSViewController {
    private let hostingController: NSHostingController<AnyView>
    private let animatedHostView = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 610))

    init(state: AppState) {
        let hc = NSHostingController(
            rootView: AnyView(
                PopoverRootView(state: state)
                    .frame(width: 480, height: 610)
            )
        )
        hc.sizingOptions = []
        self.hostingController = hc
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 610))
        root.wantsLayer = true

        animatedHostView.wantsLayer = true
        animatedHostView.frame = root.bounds
        animatedHostView.autoresizingMask = [.width, .height]
        root.addSubview(animatedHostView)

        addChild(hostingController)
        hostingController.view.frame = animatedHostView.bounds
        hostingController.view.autoresizingMask = [.width, .height]
        animatedHostView.addSubview(hostingController.view)

        self.view = root
    }

    func playEntranceAnimation() {
        guard let layer = animatedHostView.layer else { return }
        layer.removeAnimation(forKey: "popoverEntrance")

        let cx = layer.bounds.width * 0.5
        let topY = layer.bounds.height
        var from = CATransform3DIdentity
        from = CATransform3DTranslate(from, cx, topY, 0)
        from = CATransform3DScale(from, 0.985, 0.985, 1.0)
        from = CATransform3DTranslate(from, -cx, -topY + 6.0, 0)

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: from)
        anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        anim.duration = 0.20
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
        layer.add(anim, forKey: "popoverEntrance")
    }

    func tearDown() {
        Self.tearDownDecks(in: hostingController.view)
        hostingController.rootView = AnyView(EmptyView())
        hostingController.view.removeFromSuperview()
        hostingController.removeFromParent()
        animatedHostView.removeFromSuperview()
    }

    private static func tearDownDecks(in view: NSView) {
        if let deck = view as? AppKitTabDeckNSView {
            deck.tearDownAll()
        }
        for sub in view.subviews {
            tearDownDecks(in: sub)
        }
    }
}
