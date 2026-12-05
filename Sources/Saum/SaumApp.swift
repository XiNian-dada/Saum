import AppKit
import Darwin
import Observation
import QuartzCore
import SwiftUI
import SaumCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let primaryAutosaveName = "Saum.Primary"
    private static let barrierAutosaveName = "Saum.Barrier"
    private static let savedAppendPrimaryPosKey = "Saum.savedAppendPrimaryPosition"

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
    private var cleanMinimalAutoRealignAttempts = 0
    private var reopenAfterMenuBarLayout = false
    private var barrierMoveObserver: NSObjectProtocol?
    private var mainStatusMoveObserver: NSObjectProtocol?
    private var overflowController: MenuBarOverflowController?
    private var notchIslandController: NotchIslandController?
    private var settingsWindowController: SettingsWindowController?
    private var onboardingController: OnboardingWindowController?
    private let hotkeyManager = GlobalHotkeyManager()
    private let screenshotCoordinator = ScreenshotCoordinator()
    private var yieldRestoreTask: Task<Void, Never>?
    private var popover: NSPopover?
    private static let benchmarkBundleID = "com.leeinx.saum.benchmark"
    private var benchmarkAppsObservation: NSKeyValueObservation?
    private var isBenchMode = false
    private var terminationSignalSources: [DispatchSourceSignal] = []
    private var isFinalizingTermination = false
    private var barrierLayoutSettleTask: Task<Void, Never>?
    private var lastRenderedImage: NSImage?
    private var lastRenderedImageWidth: CGFloat = 0
    private var appearanceObservation: NSKeyValueObservation?
    private var unmountPopoverTask: Task<Void, Never>?
    private var suppressToggleUntil: CFAbsoluteTime = 0
    private var isTrackingStatusBar = false
    private var statusBarObservationGeneration: UInt64 = 0

    private static let sharedDelegate = AppDelegate()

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

    private static var hasRunningBenchmark: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == benchmarkBundleID }
    }

    private static var benchArgument: String? {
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

        let initialCleanMinimal = (state.prefs.menuBarShelfMode != .off) && (state.prefs.menuBarLayoutStyle == .cleanMinimal)
        lastAppliedCleanMinimalActive = initialCleanMinimal
        if initialCleanMinimal && !isBenchMode {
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

        let item = buildPrimaryStatusItem()
        self.statusItem = item

        let overflow = MenuBarOverflowController(state: state)
        overflow.attach(statusItem: item, barrierStatusItem: nil)
        overflow.onRequestYieldSpace = { [weak self] active, scheduleAutoRestore in
            self?.setYieldMenuBarSpace(active, scheduleAutoRestore: active && scheduleAutoRestore)
        }
        overflow.onRequestBarrierOnlyUnfold = { [weak self] unfolded in
            self?.setBarrierTemporarilyUnfolded(unfolded)
        }
        overflow.onOpenOverflowSettings = { [weak self] in
            guard let st = self?.appState else { return }
            st.selectedSettingsSection = .menuBar
            st.showSettings = true
        }
        self.overflowController = overflow

        state.onToggleYieldSpace = { [weak self] in
            self?.toggleYieldMenuBarSpace()
        }
        state.onOverflowIdleDelayChanged = { [weak overflow] in overflow?.resetIdleCountdown() }
        state.onPreviewOverflowBar = { [weak self] in
            self?.overflowController?.show(asSettingsPreview: true)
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
            guard let st = self?.appState else { return }
            st.showSettings = true
        }
        notch.onTriggerMenuBarShelf = { [weak self] in
            self?.handleSecondaryStatusBarClick()
        }
        notch.onCaptureScreenshot = { [weak self] in
            self?.triggerScreenshotCapture()
        }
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
                  num > 0,
                  let wid = CGWindowID(exactly: num) else { return nil }
            return wid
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
        state.onPreviewNotchEffect = { [weak notch] effect in
            notch?.playSettingsPreview(effect)
        }
        state.onNotchAlertNotification = { [weak self] anomaly in
            self?.notchIslandController?.presentSaumAlert(anomaly)
        }
        state.onProcessExitCompleted = { [weak self] notice in
            self?.notchIslandController?.presentProcessExitNotice(notice)
        }
        state.onKeepAwakeStateChanged = { [weak self] keepAwake in
            self?.notchIslandController?.syncKeepAwakeState(keepAwake)
        }
        state.onKeepAwakeReleased = { [weak self] notice in
            self?.notchIslandController?.presentKeepAwakeReleaseNotice(notice)
        }
        state.onRequestCalendarAccess = { [weak self] in
            self?.notchIslandController?.requestCalendarAccess()
        }
        state.onRequestWeatherLocationAccess = { [weak self] in
            self?.notchIslandController?.requestWeatherLocationAccess()
        }
        state.onRefreshWeatherGreetingNow = { [weak self] in
            self?.notchIslandController?.refreshWeatherGreetingNow()
        }
        state.onSearchWeatherCities = { [weak self] query in
            await self?.notchIslandController?.searchWeatherCities(query: query) ?? []
        }
        state.onRefreshNotchStatus = { [weak self] in
            self?.appState?.refreshConflictAppsStatus()
            self?.overflowController?.refreshPermissionAndScreenInfo()
            self?.notchIslandController?.refreshPermissions(includeLocationStatus: true)
        }
        state.onShowOnboarding = { [weak self] in
            self?.presentOnboarding(initialStep: .welcome, activateApp: true)
        }
        state.refreshConflictAppsStatus()
        notch.refreshPermissions()
        notch.syncEnabledState()

        observeAppearance(for: item)

        hotkeyManager.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .togglePopover:
                self.togglePopover(nil)
            case .toggleOverflowShelf:
                self.handleSecondaryStatusBarClick(takingKeyboardFocus: true)
            case .toggleFocusTimer:
                self.notchIslandController?.toggleDefaultFocusTimer()
            case .toggleCollapsedLyrics:
                self.notchIslandController?.toggleCollapsedLyrics()
            case .captureScreenshot:
                self.triggerScreenshotCapture()
            }
        }
        hotkeyManager.sync(prefs: state.prefs, isBenchMode: isBenchMode)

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
                    statusBarButton: { [weak self] in self?.statusItem?.button },
                    setYieldSpace: { [weak self] active in
                        self?.setYieldMenuBarSpace(active, scheduleAutoRestore: false)
                    },
                    toggleOverflowBar: { [weak self] in
                        self?.handleSecondaryStatusBarClick()
                    },
                    overflowPanelViewProvider: { [weak self] in
                        self?.overflowController?.panelContentViewForBench
                    },
                    shelfScanFinished: { [weak self] in self?.overflowController?.shelfScanFinishedForBench == true },
                    setShelfBenchPointer: { [weak self] point in
                        guard let shelf = self?.overflowController else { return }
                        shelf.pointerLocation = { point ?? NSEvent.mouseLocation }
                        shelf.resetIdleCountdown()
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
                    notchController: { [weak notch] in notch },
                    settingsPreviewPhase: { [weak notch] in notch?.settingsPreviewPhase },
                    settingsPreviewController: { [weak notch] in notch?.settingsPreview },
                    endSettingsPreview: { [weak notch] in notch?.endSettingsPreview() },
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
                    openOnboarding: { [weak self] step in
                        self?.presentOnboarding(initialStep: step, activateApp: false)
                    },
                    selectOnboardingStep: { [weak self] step in
                        self?.onboardingController?.model.currentStep = step
                    },
                    closeOnboarding: { [weak self] in
                        self?.onboardingController?.dismiss(markCompleted: false, completedNormally: false)
                    },
                    onboardingWindowProvider: { [weak self] in
                        self?.onboardingController?.windowForBench
                    },
                    isOnboardingAlive: { [weak self] in
                        self?.onboardingController?.isWindowAlive ?? false
                    },
                    settingsWindowProvider: { [weak self] in
                        self?.settingsWindowController?.windowForBench
                    },
                    isSettingsWindowAlive: { [weak self] in
                        self?.settingsWindowController?.isWindowAlive ?? false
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

    private func presentSettingsWindow(activateApp: Bool = true) {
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

    private func presentOnboarding(initialStep: OnboardingStep = .welcome, activateApp: Bool = true) {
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

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            self?.removeHideBarrier()
            self?.removePrimaryStatusItem()
            try? await Task.sleep(for: .milliseconds(100))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func installTerminationSignalHandlers() {
        guard terminationSignalSources.isEmpty else { return }
        for sig in [SIGTERM, SIGINT] {
            Darwin.signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            terminationSignalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for source in terminationSignalSources {
            source.cancel()
        }
        terminationSignalSources.removeAll()
        barrierLayoutSettleTask?.cancel()
        barrierLayoutSettleTask = nil
        benchmarkAppsObservation?.invalidate()
        benchmarkAppsObservation = nil
        appState?.shutdownBackgroundResources()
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
        // Remove both status items cleanly while preserving their `Preferred Position` defaults
        // so ControlCenter on macOS 26 does not retain orphaned proxy or barrier windows across restarts.
        removeHideBarrier()
        removePrimaryStatusItem()
        isTrackingStatusBar = false
        statusBarObservationGeneration &+= 1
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

    private func triggerScreenshotCapture() {
        guard !isBenchMode, let state = appState else { return }
        popover?.performClose(nil)
        overflowController?.close()
        screenshotCoordinator.startCapture(
            language: state.language,
            notchController: notchIslandController
        ) { [weak self] in
            guard let self, let state = self.appState else { return }
            self.overflowController?.requestScreenRecordingPermission()
            state.refreshConflictAppsStatus()
        }
    }

    private func handlePrimaryStatusBarClick() {
        guard let state = appState else { return }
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

    private func installFreshPrimaryStatusItem() {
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

    private func readSystemMenuBarSuites() -> [(domain: String, values: [String: Any])] {
        let suiteNames = [
            "com.apple.controlcenter",
            "com.apple.TextInputMenuAgent",
            "com.apple.systemuiserver",
            "com.apple.Spotlight",
            "com.apple.Siri"
        ]
        return suiteNames.compactMap { name in
            guard let dict = UserDefaults(suiteName: name)?.dictionaryRepresentation() else { return nil }
            return (domain: name, values: dict)
        }
    }

    private func primaryDisplayQuartzBounds() -> CGRect {
        let size = NSScreen.screens.first?.frame.size ?? NSScreen.main?.frame.size ?? CGSize(width: 1728, height: 1117)
        return CGRect(origin: .zero, size: size)
    }

    private func cocoaToQuartz(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    @discardableResult
    private func seedCleanMinimalPreferredPositions(saveExistingPrimary: Bool) -> Double {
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

    private func refreshBarrierPreferredPositionNearPrimary(seededPrimary: Double) {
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

    private func verifyCleanMinimalSystemIconsVisible(allowAutoRetry: Bool) {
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

    private func applyCleanMinimalLayout(reopenPopoverIfWasOpen: Bool, isAutoRetry: Bool = false) {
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

    private func restoreAppendLayout(reopenPopoverIfWasOpen: Bool) {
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

    private func preparePopoverForMenuBarLayout(reopen: Bool) {
        guard reopen, let popover, popover.isShown else { return }
        reopenAfterMenuBarLayout = true
        popover.close()
    }

    private func finishMenuBarLayout() {
        reopenAfterMenuBarLayout = false
        openPopoverProgrammatically(activateApp: true)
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
                    btn.imageScaling = .scaleNone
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

    private func handleMainStatusWindowMoved() {
        updateHideBarrierLayout()
        notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 140)
    }

    private func updateHideBarrierLayout(allowSettleRetry: Bool = true) {
        guard let state = appState, let barrier = barrierStatusItem, let btn = barrier.button else { return }
        guard let barrierWin = btn.window, let mainWin = statusItem?.button?.window else { return }

        // Note: Do NOT compare `barrierWin.screen != mainWin.screen` — an offscreen barrier window
        // (pushed past x < 0 when expanded or displaced) reports `screen == nil` in AppKit while
        // still sharing the exact same `minY` menu bar strip as `mainWin`.
        if !MenuBarOverflowPlanner.areOnSameMenuBarStrip(
            barrierFrame: barrierWin.frame,
            mainFrame: mainWin.frame
        ) {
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
        let expectedLength: CGFloat = safeLeft ? (unfolded ? 0 : 10000) : 22
        let nextVisual = (safeLeft: safeLeft, unfolded: unfolded)
        if let prev = lastBarrierVisualState,
           prev.safeLeft == nextVisual.safeLeft,
           prev.unfolded == nextVisual.unfolded,
           abs(barrier.length - expectedLength) < 0.5 {
            return
        }
        lastBarrierVisualState = nextVisual

        if safeLeft {
            if unfolded {
                barrier.length = 0
                btn.image = nil
                btn.toolTip = nil
            } else {
                barrier.length = 10000
                btn.image = nil
                btn.toolTip = nil
            }
        } else {
            barrier.length = 22
            let config = NSImage.SymbolConfiguration(pointSize: 12.0, weight: .semibold).applying(.preferringMonochrome())
            btn.image = NSImage(systemSymbolName: "arrow.left.to.line", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            btn.image?.isTemplate = true
            btn.toolTip = state.t("overflow.barrier.tooltip_place_left")
        }
        notchIslandController?.scheduleRestingSideClearanceRefresh(delayMs: 180)
    }

    @objc private func barrierClicked(_ sender: AnyObject?) {
        guard let state = appState else { return }
        if state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded {
            isBarrierTemporarilyUnfolded = false
            setYieldMenuBarSpace(false, scheduleAutoRestore: false)
        } else {
            setYieldMenuBarSpace(true, scheduleAutoRestore: true)
        }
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
        restartStatusBarObservation()
    }

    private func restartStatusBarObservation() {
        statusBarObservationGeneration &+= 1
        observeStatusBarTick(generation: statusBarObservationGeneration)
    }

    private func observeStatusBarTick(generation: UInt64) {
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

    private func refreshStatusBarImageNow() {
        guard let state = appState else { return }
        renderStatusBar(from: state)
    }

    private func renderStatusBar(from state: AppState) {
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
        _ = state.prefs.notchIslandEnabled
        _ = state.prefs.notchHoverToExpand
        _ = state.prefs.notchShowFocusPrompts
        _ = state.prefs.notchShowUSBConnections
        _ = state.prefs.notchShowDisplayConnections
        _ = state.prefs.notchShowAudioConnections
        _ = state.prefs.notchAirPodsCaseOpenPopup
        _ = state.prefs.notchShowWeatherGreeting
        _ = state.prefs.notchShowBatteryMilestones
        _ = state.prefs.notchShowBluetoothPeripherals
        _ = state.prefs.notchShowVolumeHUD
        _ = state.prefs.notchShowBrightnessHUD
        _ = state.prefs.notchShowPrivacyIndicators
        _ = state.prefs.notchDropShelfEnabled
        _ = state.prefs.notchOnlineArtwork
        _ = state.prefs.notchShowLyrics
        _ = state.prefs.notchShowCollapsedLyrics
        _ = state.prefs.notchShowNowPlaying
        _ = state.prefs.notchShowNetworkStatus
        _ = state.prefs.weatherLocationMode
        _ = state.prefs.weatherGreetingCadence
        _ = state.prefs.notchWeatherChangeAlerts
        _ = (state.prefs.weatherManualCity?.id.isEmpty == false)
        _ = state.prefs.notchShowCalendar
        _ = state.prefs.notchShowCountdownHints
        _ = state.prefs.notchShowSystemPulse
        _ = state.prefs.notchNotificationMode
        _ = state.prefs.notchNotificationHidePreview
        _ = state.prefs.notchNotificationMuteInFocus
        _ = state.prefs.notchNotificationIncludeMirroredDevices
        _ = state.language
        _ = state.prefs.globalHotkeysEnabled
        _ = state.prefs.hotkeyTogglePopover
        _ = state.prefs.hotkeyToggleShelf
        _ = state.prefs.hotkeyToggleFocusTimer
        _ = state.prefs.hotkeyToggleCollapsedLyrics
        hotkeyManager.sync(prefs: state.prefs, isBenchMode: isBenchMode)
        notchIslandController?.syncEnabledState()
        notchIslandController?.syncDynamicTelemetryHints()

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
            if let v = state.vitals {
                if state.prefs.showMenuBarCPU { append(.cpu(v.cpuTotalPercent)) }
                if state.prefs.showMenuBarMemory { append(.memory(v.memoryUsedPercent, v.memoryPressure)) }
                if state.prefs.showMenuBarGPU, let gpu = v.gpuUtilizationPercent { append(.gpu(gpu)) }
                if state.prefs.showMenuBarBattery, let bat = state.battery {
                    let batteryState = MenuBarReading.batteryState(
                        for: bat,
                        isDischargeActive: state.isDischargeActive,
                        chargeLimitEnabled: state.prefs.chargeLimitEnabled
                    )
                    append(.battery(bat.chargePercent, batteryState))
                }
                if state.prefs.showMenuBarPowerWatts, let watts = v.systemPowerW { append(.power(watts)) }
                if state.prefs.showMenuBarTemp, let degrees = v.socPeakTempC { append(.temperature(degrees)) }
            }
            if state.prefs.showMenuBarFanRPM, let fan = state.fans.first {
                append(.fan(rpm: fan.actualRPM, maximum: fan.maxRPM, manual: state.hasManualFans))
            }
            if state.prefs.showMenuBarNetwork, let v = state.vitals {
                append(.network(rxBytesPerSec: v.netRxBytesPerSec, txBytesPerSec: v.netTxBytesPerSec))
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

    private static func buildMenuBarToolTip(from state: AppState, readouts: [String]) -> String {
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

    private static func tearDownDecks(in view: NSView) {
        if let deck = view as? AppKitTabDeckNSView {
            deck.tearDownAll()
        }
        for sub in view.subviews {
            tearDownDecks(in: sub)
        }
    }
}
