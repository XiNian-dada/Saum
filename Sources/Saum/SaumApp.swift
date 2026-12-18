import AppKit
import Darwin
import Observation
import QuartzCore
import SwiftUI
import SaumCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    static let primaryAutosaveName = "Saum.Primary"
    static let barrierAutosaveName = "Saum.Barrier"
    static let savedAppendPrimaryPosKey = "Saum.savedAppendPrimaryPosition"

    var appState: AppState?
    var statusItem: NSStatusItem?
    var forceTouchOverlay: StatusBarForceTouchOverlayView?
    var barrierStatusItem: NSStatusItem?
    var lastBarrierVisualState: (safeLeft: Bool, unfolded: Bool)?
    var isBarrierTemporarilyUnfolded = false
    var lastAppliedCleanMinimalActive: Bool?
    var statusItemAXLanguage: AppLanguage?
    var statusItemAXEnabled: Bool?
    var isAligningCleanMinimal = false
    var cleanMinimalAlignTask: Task<Void, Never>?
    var cleanMinimalAutoRealignAttempts = 0
    var reopenAfterMenuBarLayout = false
    var barrierMoveObserver: NSObjectProtocol?
    var barrierScreenObserver: NSObjectProtocol?
    var mainStatusMoveObserver: NSObjectProtocol?
    var overflowController: MenuBarOverflowController?
    var notchIslandController: NotchIslandController?
    var clipboardMonitor: ClipboardMonitor?
    var clipboardPanelController: ClipboardPanelController?
    var settingsWindowController: SettingsWindowController?
    var onboardingController: OnboardingWindowController?
    let hotkeyManager = GlobalHotkeyManager()
    let screenshotCoordinator = ScreenshotCoordinator()
    var yieldRestoreTask: Task<Void, Never>?
    var popover: NSPopover?
    static let benchmarkBundleID = "com.leeinx.saum.benchmark"
    var benchmarkAppsObservation: NSKeyValueObservation?
    var isBenchMode = false
    var terminationSignalSources: [DispatchSourceSignal] = []
    var isFinalizingTermination = false
    var barrierLayoutSettleTask: Task<Void, Never>?
    var lastRenderedImage: NSImage?
    var lastRenderedImageWidth: CGFloat = 0
    var appearanceObservation: NSKeyValueObservation?
    let cleaningModeController = CleaningModeController()
    var unmountPopoverTask: Task<Void, Never>?
    var suppressToggleUntil: CFAbsoluteTime = 0
    var isTrackingStatusBar = false
    var statusBarObservationGeneration: UInt64 = 0
    var lastStatusBarFeatureSyncKey: StatusBarFeatureSyncKey?

    static let sharedDelegate = AppDelegate()

    static func main() {
        // Control Center associates status items with the launching app. A benchmark
        // sharing the daily bundle identity can hide the live menu item as well.
        let isBenchmarkBundle = Bundle.main.bundleIdentifier == benchmarkBundleID
        let wantsUIBench = benchArgument != nil
        let wantsGPUFrameBench = CommandLine.arguments.contains("--gpu-bench")
        guard isBenchmarkBundle == (wantsUIBench || wantsGPUFrameBench), !(wantsUIBench && wantsGPUFrameBench) else {
            FileHandle.standardError.write(Data("Use scripts/build-app.sh --benchmark with either --ui-bench or --gpu-bench.\n".utf8))
            exit(64)
        }
        if wantsGPUFrameBench {
            AirPodsGPUFrameBenchmark.run(arguments: CommandLine.arguments)
        }
        let app = NSApplication.shared
        app.delegate = sharedDelegate
        app.run()
    }

    static var hasRunningBenchmark: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == benchmarkBundleID }
    }

    static var benchArgument: String? {
        CommandLine.arguments.first { $0 == "--ui-bench" || $0.hasPrefix("--ui-bench=") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let benchArg = Self.benchArgument
        isBenchMode = (benchArg != nil)
        if !isBenchMode {
            UserPreferences.migrateLegacyDefaultsIfNeeded()
            installTerminationSignalHandlers()
        }

        let state = AppState()
        if isBenchMode {
            state.suppressPreferencesPersistence = true
            state.hardwareControlEnabled = false
            state.keepAwakeAssertionsEnabled = false
        }
        self.appState = state
        installMainMenu()

        scheduleInitialCleanMinimalAlignmentIfNeeded(state: state)

        let item = buildPrimaryStatusItem()
        self.statusItem = item

        setupOverflowController(state: state, statusItem: item)
        let notch = setupNotchIslandController(state: state)
        bindAppStateCallbacks(state: state, notch: notch)

        state.refreshConflictAppsStatus()
        notch.refreshPermissions()
        notch.syncEnabledState()

        observeAppearance(for: item)
        setupGlobalHotkeys(state: state)
        setupClipboard(state: state)
        startStatusBarObservation()

        if let benchArg {
            launchBenchmark(benchArg: benchArg, state: state, notch: notch)
        } else {
            if OnboardingStepPlanner.shouldPresentOnLaunch(
                hasCompletedOnboarding: state.prefs.hasCompletedOnboarding,
                isBenchMode: isBenchMode
            ) {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(380))
                    guard let self, let st = self.appState, !st.prefs.hasCompletedOnboarding else { return }
                    self.presentOnboarding(initialStep: .welcome, activateApp: true)
                }
            }
            state.scheduleAutomaticUpdateCheckIfNeeded()
        }
    }

    private func scheduleInitialCleanMinimalAlignmentIfNeeded(state: AppState) {
        let initialCleanMinimal = (state.prefs.menuBarShelfMode != .off) && (state.prefs.menuBarLayoutStyle == .cleanMinimal)
        lastAppliedCleanMinimalActive = initialCleanMinimal
        guard initialCleanMinimal && !isBenchMode else { return }
        let seededPrimary = seedCleanMinimalPreferredPositions(saveExistingPrimary: false)
        isAligningCleanMinimal = true
        cleanMinimalAlignTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            if let st = self.appState,
               st.prefs.menuBarShelfMode != .off,
               st.prefs.menuBarLayoutStyle == .cleanMinimal {
                self.refreshBarrierPreferredPositionNearPrimary(seededPrimary: seededPrimary)
                self.syncHideBarrier(enabled: true)
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                self.updateHideBarrierLayout()
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
            }
            self.isAligningCleanMinimal = false
            self.refreshStatusBarImageNow()
            self.notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 220)
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self.verifyCleanMinimalSystemIconsVisible(allowAutoRetry: true)
        }
    }

    private func setupOverflowController(state: AppState, statusItem: NSStatusItem) {
        let overflow = MenuBarOverflowController(state: state)
        overflow.attach(statusItem: statusItem, barrierStatusItem: nil)
        overflow.onRequestYieldSpace = { [weak self] active, scheduleAutoRestore in
            self?.setYieldMenuBarSpace(active, scheduleAutoRestore: active && scheduleAutoRestore)
        }
        overflow.onRequestBarrierOnlyUnfold = { [weak self] unfolded in
            self?.setBarrierTemporarilyUnfolded(unfolded)
        }
        overflow.onOpenOverflowSettings = { [weak self] in
            guard let st = self?.appState else { return }
            st.openSettings(section: .menuBar)
        }
        self.overflowController = overflow
        overflow.refreshPermissionAndScreenInfo()
    }

    private func setupNotchIslandController(state: AppState) -> NotchIslandController {
        let notch = NotchIslandController(appState: state)
        notch.onOpenMainPopover = { [weak self] in self?.openPopoverProgrammatically(activateApp: true) }
        notch.onOpenSettings = { [weak self] in self?.appState?.openSettings() }
        notch.onTriggerMenuBarShelf = { [weak self] in self?.handleSecondaryStatusBarClick() }
        notch.onCaptureScreenshot = { [weak self] in self?.triggerScreenshotCapture() }
        notch.onStartCleaningMode = { [weak self] in self?.toggleCleaningMode() }
        configureCleaningModeCallbacks()
        notch.onNotificationAccessChanged = { [weak self] axGranted, dbGranted in
            guard let st = self?.appState else { return }
            if let axGranted, st.hasAccessibilityPermission != axGranted {
                st.hasAccessibilityPermission = axGranted
            }
            if st.hasNotchNotificationDBAccess != dbGranted {
                st.hasNotchNotificationDBAccess = dbGranted
            }
        }
        notch.excludedBarrierWindowIDProvider = { [weak self] in
            guard let num = self?.barrierStatusItem?.button?.window?.windowNumber,
                  num > 0, let wid = CGWindowID(exactly: num) else { return nil }
            return wid
        }
        notch.isTransientOverflowRevealActiveProvider = { [weak self] in
            self?.isBarrierTemporarilyUnfolded == true || self?.overflowController?.forwardingReveal != nil
        }
        self.notchIslandController = notch
        if !isBenchMode {
            notch.setSuspendedForBenchmark(Self.hasRunningBenchmark)
            benchmarkAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak notch] _, _ in
                Task { @MainActor in
                    notch?.setSuspendedForBenchmark(Self.hasRunningBenchmark)
                }
            }
        }
        return notch
    }

    private func bindAppStateCallbacks(state: AppState, notch: NotchIslandController) {
        state.onBatteryTelemetrySampled = { [weak notch] _ in notch?.syncDynamicTelemetryHints() }
        state.onToggleYieldSpace = { [weak self] in self?.toggleYieldMenuBarSpace() }
        state.onOverflowIdleDelayChanged = { [weak self] in self?.overflowController?.resetIdleCountdown() }
        state.onPreviewOverflowBar = { [weak self] in self?.overflowController?.show(asSettingsPreview: true) }
        state.onRefreshOverflowPermissions = { [weak self] in self?.overflowController?.refreshPermissionAndScreenInfo() }
        state.onRequestScreenRecordingPermission = { [weak self] in self?.overflowController?.requestScreenRecordingPermission() }
        state.onRequestAccessibilityPermission = { [weak self] in self?.overflowController?.requestAccessibilityPermission() }
        state.onAutoFitRightZone = { [weak self] in self?.overflowController?.autoFitRightZoneWidth() }
        state.onRealignCleanMenuBar = { [weak self] in self?.applyCleanMinimalLayout(reopenPopoverIfWasOpen: true) }

        state.onSettingsVisibilityChanged = { [weak self] visible in
            guard let self else { return }
            if visible {
                self.presentSettingsWindow(activateApp: !self.isBenchMode)
            } else {
                self.settingsWindowController?.close()
                self.settingsWindowController = nil
                self.notchIslandController?.endSettingsPreview()
            }
        }
        state.onSettingsSectionChanged = { [weak self] section in
            self?.settingsWindowController?.syncSelectedSection(section)
            self?.settingsWindowController?.refreshLocalizedTitles()
        }
        state.onPreviewNotchEffect = { [weak notch] effect in notch?.playSettingsPreview(effect) }
        state.onNotchAlertNotification = { [weak self] anomaly in self?.notchIslandController?.presentSaumAlert(anomaly) }
        state.onProcessExitCompleted = { [weak self] notice in self?.notchIslandController?.presentProcessExitNotice(notice) }
        state.onKeepAwakeStateChanged = { [weak self] keepAwake in self?.notchIslandController?.syncKeepAwakeState(keepAwake) }
        state.onKeepAwakeReleased = { [weak self] notice in self?.notchIslandController?.presentKeepAwakeReleaseNotice(notice) }
        state.onRequestCalendarAccess = { [weak self] in self?.notchIslandController?.requestCalendarAccess() }
        state.onRequestWeatherLocationAccess = { [weak self] in self?.notchIslandController?.requestWeatherLocationAccess() }
        state.onRefreshWeatherGreetingNow = { [weak self] in self?.notchIslandController?.refreshWeatherGreetingNow() }
        state.onSearchWeatherCities = { [weak self] query in
            await self?.notchIslandController?.searchWeatherCities(query: query) ?? []
        }
        state.onRefreshNotchStatus = { [weak self] in
            self?.appState?.refreshConflictAppsStatus()
            self?.overflowController?.refreshPermissionAndScreenInfo()
            self?.notchIslandController?.refreshPermissions(includeLocationStatus: true)
        }
        state.onShowOnboarding = { [weak self] in self?.presentOnboarding(initialStep: .welcome, activateApp: true) }
    }

    private func setupGlobalHotkeys(state: AppState) {
        hotkeyManager.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .togglePopover: self.togglePopover(nil)
            case .toggleOverflowShelf: self.handleSecondaryStatusBarClick(takingKeyboardFocus: true)
            case .toggleFocusTimer: self.notchIslandController?.toggleDefaultFocusTimer()
            case .toggleCollapsedLyrics: self.notchIslandController?.toggleCollapsedLyrics()
            case .toggleClipboardHistory: self.toggleClipboardPanel()
            case .toggleCleaningMode: self.toggleCleaningMode()
            case .captureScreenshot: self.triggerScreenshotCapture()
            }
        }
        hotkeyManager.sync(prefs: state.prefs, isBenchMode: isBenchMode)
    }

    private func launchBenchmark(benchArg: String, state: AppState, notch: NotchIslandController) {
        let filter: String? = benchArg.hasPrefix("--ui-bench=")
            ? String(benchArg.dropFirst("--ui-bench=".count))
            : nil
        let captureDir: URL? = CommandLine.arguments
            .first(where: { $0.hasPrefix("--ui-bench-capture=") })
            .map { URL(fileURLWithPath: String($0.dropFirst("--ui-bench-capture=".count))) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let featureHooks = makeBenchmarkFeatureHooks(notch: notch)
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
                beforeExit: { [weak self] in
                    guard let self else { return }
                    self.overflowController?.tearDown()
                    self.overflowController = nil
                    if let barrier = self.barrierStatusItem {
                        barrier.length = 0
                        NSStatusBar.system.removeStatusItem(barrier)
                        self.barrierStatusItem = nil
                    }
                    if let main = self.statusItem {
                        NSStatusBar.system.removeStatusItem(main)
                        self.statusItem = nil
                    }
                    // Allow macOS 26 Control Center a brief beat to purge throwaway SaumBench proxy windows before POSIX exit.
                    try? await Task.sleep(for: .milliseconds(80))
                },
                featureHooks: featureHooks,
                captureDirectory: captureDir
            )
            await runner.run(filter: filter)
        }
    }

    private func makeBenchmarkFeatureHooks(notch: NotchIslandController) -> UIBenchmarkRunner.FeatureHooks {
        UIBenchmarkRunner.FeatureHooks(
            statusBarButton: { [weak self] in self?.statusItem?.button },
            setYieldSpace: { [weak self] active in self?.setYieldMenuBarSpace(active, scheduleAutoRestore: false) },
            toggleOverflowBar: { [weak self] in self?.handleSecondaryStatusBarClick() },
            overflowPanelViewProvider: { [weak self] in self?.overflowController?.panelContentViewForBench },
            shelfScanFinished: { [weak self] in self?.overflowController?.shelfScanFinishedForBench == true },
            setShelfBenchPointer: { [weak self] point in
                guard let shelf = self?.overflowController else { return }
                shelf.pointerLocation = { point ?? NSEvent.mouseLocation }
                shelf.resetIdleCountdown()
            },
            verifyUnavailableOverflowTarget: { [weak self] in
                await self?.overflowController?.verifyUnavailableTargetForBench() ?? false
            },
            syncNotchState: { [weak self] in self?.notchIslandController?.syncEnabledState() },
            isNotchPanelAlive: { [weak self] in self?.notchIslandController?.isPanelAlive ?? false },
            isNotchIgnoringMouseEvents: { [weak self] in self?.notchIslandController?.isPanelIgnoringMouseEvents ?? true },
            notchPanelViewProvider: { [weak self] in self?.notchIslandController?.panelContentViewForBench },
            notchController: { [weak notch] in notch },
            settingsPreviewPhase: { [weak notch] in notch?.settingsPreviewPhase },
            settingsPreviewController: { [weak notch] in notch?.settingsPreview },
            endSettingsPreview: { [weak notch] in notch?.endSettingsPreview() },
            expandNotch: { [weak self] in self?.notchIslandController?.previewExpand() },
            collapseNotch: { [weak self] in self?.notchIslandController?.previewCollapse() },
            previewNotchHoverPeek: { [weak self] in self?.notchIslandController?.previewHoverPeek() },
            previewNotchFocusHUD: { [weak self] in self?.notchIslandController?.previewFocusHUD() },
            previewNotchSchedulePeek: { [weak self] in self?.notchIslandController?.previewSchedulePeek() },
            injectNotchSample: { [weak self] focusActive, events in
                self?.notchIslandController?.injectBenchSampleData(focusActive: focusActive, sampleEvents: events)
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
            },
            openOnboarding: { [weak self] step in self?.presentOnboarding(initialStep: step, activateApp: false) },
            selectOnboardingStep: { [weak self] step in self?.onboardingController?.model.select(step) ?? false },
            closeOnboarding: { [weak self] in self?.onboardingController?.dismiss(markCompleted: false, completedNormally: false) },
            onboardingWindowProvider: { [weak self] in self?.onboardingController?.windowForBench },
            isOnboardingAlive: { [weak self] in self?.onboardingController?.isWindowAlive ?? false },
            settingsWindowProvider: { [weak self] in self?.settingsWindowController?.windowForBench },
            isSettingsWindowAlive: { [weak self] in self?.settingsWindowController?.isWindowAlive ?? false }
        )
    }

    func presentSettingsWindow(activateApp: Bool = true) {
        guard let state = appState else { return }
        if !isBenchMode, let pop = popover, pop.isShown {
            pop.performClose(nil)
        }
        let controller: SettingsWindowController
        if let existing = settingsWindowController {
            controller = existing
        } else {
            let created = SettingsWindowController(appState: state)
            created.onClose = { [weak self] in
                self?.settingsWindowController = nil
                self?.notchIslandController?.endSettingsPreview()
            }
            settingsWindowController = created
            controller = created
        }
        controller.show(activateApp: activateApp)
    }

    func presentOnboarding(initialStep: OnboardingStep = .welcome, activateApp: Bool = true) {
        guard let state = appState else { return }
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
        }
        let controller: OnboardingWindowController
        if let existing = onboardingController {
            controller = existing
        } else {
            let created = OnboardingWindowController(appState: state)
            created.onFinished = { [weak self] completedNormally in
                guard let self else { return }
                self.onboardingController = nil
                self.notchIslandController?.endSettingsPreview()
                if completedNormally,
                   !self.isBenchMode,
                   let st = self.appState,
                   st.prefs.notchIslandEnabled,
                   st.hasHardwareNotchScreen {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(260))
                        self?.notchIslandController?.previewHoverPeek()
                    }
                }
            }
            onboardingController = created
            controller = created
        }
        controller.show(initialStep: initialStep, activateApp: activateApp)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !isBenchMode else { return false }
        openPopoverProgrammatically(activateApp: true)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isBenchMode {
            return .terminateNow
        }
        if isFinalizingTermination {
            return .terminateLater
        }
        if barrierStatusItem == nil && statusItem == nil {
            return .terminateNow
        }

        isFinalizingTermination = true
        cleanMinimalAlignTask?.cancel()
        cleanMinimalAlignTask = nil
        yieldRestoreTask?.cancel()
        yieldRestoreTask = nil
        barrierLayoutSettleTask?.cancel()
        barrierLayoutSettleTask = nil
        overflowController?.tearDown()
        overflowController = nil

        // Collapse item lengths first, then allow Control Center XPC slot teardown to flush cleanly
        // so neither `Saum.Barrier` nor `Saum.Primary` leaves behind orphaned `Item-0` ghost windows.
        barrierStatusItem?.length = 0
        statusItem?.length = 0

        Self.scheduleTerminationTimer(after: 0.04) { [weak self] in
            MainActor.assumeIsolated {
                self?.removeHideBarrier()
                self?.removePrimaryStatusItem()
                Self.scheduleTerminationTimer(after: 0.10) {
                    MainActor.assumeIsolated {
                        sender.reply(toApplicationShouldTerminate: true)
                    }
                }
            }
        }
        return .terminateLater
    }

    private static func scheduleTerminationTimer(after delay: TimeInterval, action: @escaping @Sendable () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in action() }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
    }

    func installTerminationSignalHandlers() {
        guard terminationSignalSources.isEmpty else { return }
        let signalQueue = DispatchQueue.global(qos: .userInitiated)
        for sig in [SIGTERM, SIGINT] {
            Darwin.signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
            source.setEventHandler {
                let mainLoop = CFRunLoopGetMain()
                CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.commonModes.rawValue) {
                    MainActor.assumeIsolated {
                        NSApp.terminate(nil)
                    }
                }
                CFRunLoopWakeUp(mainLoop)
            }
            source.resume()
            terminationSignalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        cleaningModeController.exit()
        for source in terminationSignalSources {
            source.cancel()
        }
        terminationSignalSources.removeAll()
        barrierLayoutSettleTask?.cancel()
        barrierLayoutSettleTask = nil
        benchmarkAppsObservation?.invalidate()
        benchmarkAppsObservation = nil
        appState?.shutdownBackgroundResources()
        screenshotCoordinator.tearDown()
        appState?.restoreTransientHardwareOverridesOnQuit()
        appState?.flushPendingPreferencesSave()
        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        yieldRestoreTask?.cancel()
        yieldRestoreTask = nil
        overflowController?.tearDown()
        overflowController = nil
        notchIslandController?.stop()
        notchIslandController = nil
        settingsWindowController?.close()
        settingsWindowController = nil
        onboardingController?.dismiss(markCompleted: false, completedNormally: false)
        onboardingController = nil
        hotkeyManager.stop()
        tearDownClipboard()
        // Remove both status items cleanly while preserving their `Preferred Position` defaults
        // so ControlCenter on macOS 26 does not retain orphaned proxy or barrier windows across restarts.
        removeHideBarrier()
        removePrimaryStatusItem()
        isTrackingStatusBar = false
        statusBarObservationGeneration &+= 1
    }

    func ensurePopover() -> NSPopover {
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

    func makePopoverContentController(state: AppState) -> PopoverContentViewController {
        PopoverContentViewController(state: state)
    }

    func triggerScreenshotCapture() {
        guard !isBenchMode, let state = appState else { return }
        popover?.performClose(nil)
        overflowController?.close()
        screenshotCoordinator.startCapture(
            language: state.language,
            notchController: notchIslandController,
            onPermissionDenied: { [weak self] in
                guard let self, let state = self.appState else { return }
                self.overflowController?.requestScreenRecordingPermission()
                state.refreshConflictAppsStatus()
            },
            onColorPicked: { [weak self] formatted, _ in
                self?.clipboardMonitor?.recordExternalCopy(text: formatted)
            },
            onOCRRecognized: { [weak self] text in
                self?.clipboardMonitor?.recordExternalCopy(text: text)
            }
        )
    }

    func handlePrimaryStatusBarClick() {
        guard let state = appState else { return }
        if state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded {
            isBarrierTemporarilyUnfolded = false
            setYieldMenuBarSpace(false, scheduleAutoRestore: false)
            return
        }
        togglePopover(nil)
    }

    func handleSecondaryStatusBarClick(takingKeyboardFocus: Bool = false) {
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

    func toggleYieldMenuBarSpace() {
        guard let state = appState else { return }
        setYieldMenuBarSpace(!state.isYieldingMenuBarSpace, scheduleAutoRestore: !state.isYieldingMenuBarSpace)
    }

    func setBarrierTemporarilyUnfolded(_ unfolded: Bool) {
        guard isBarrierTemporarilyUnfolded != unfolded else { return }
        isBarrierTemporarilyUnfolded = unfolded
        updateHideBarrierLayout()
    }
    func setYieldMenuBarSpace(_ active: Bool, scheduleAutoRestore: Bool) {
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
}

/// Thin AppKit container around `NSHostingController` so the pop-open entrance animation runs
/// 100% on a CoreAnimation GPU layer without touching `NSWindow.frame` or SwiftUI `AttributeGraph`.
@MainActor
final class PopoverContentViewController: NSViewController {
    let hostingController: NSHostingController<AnyView>
    let animatedHostView = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 610))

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

        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduced {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0.0)
            fade.toValue = Float(1.0)
            fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "popoverEntrance")
            return
        }

        let cx = layer.bounds.width * 0.5
        let topY = layer.bounds.height
        var from = CATransform3DIdentity
        from = CATransform3DTranslate(from, cx, topY, 0)
        from = CATransform3DScale(from, 0.945, 0.945, 1.0)
        from = CATransform3DTranslate(from, -cx, -topY + 11.0, 0)

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1.0
        spring.stiffness = 340.0
        spring.damping = 25.0
        spring.initialVelocity = 0.0
        spring.duration = spring.settlingDuration

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(0.0)
        fade.toValue = Float(1.0)
        fade.duration = 0.13
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.animations = [spring, fade]
        group.duration = spring.settlingDuration
        layer.add(group, forKey: "popoverEntrance")
    }

    func tearDown() {
        Self.tearDownDecks(in: hostingController.view)
        hostingController.rootView = AnyView(EmptyView())
        hostingController.view.removeFromSuperview()
        hostingController.removeFromParent()
        animatedHostView.removeFromSuperview()
    }

    static func tearDownDecks(in view: NSView) {
        if let deck = view as? AppKitTabDeckNSView {
            deck.tearDownAll()
        }
        for sub in view.subviews {
            tearDownDecks(in: sub)
        }
    }
}
