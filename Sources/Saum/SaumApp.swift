import AppKit
import Darwin
import Observation
import QuartzCore
import SwiftUI
import SaumCore

/// Primary application coordinator owning AppKit window/status-item lifecycles and optional feature controllers.
///
/// Module Map:
/// - `SaumApp.swift`: App launch, popover presentation, 12-second idle UI cache reclaim, and subsystem wiring.
/// - `SaumApp+StatusBar.swift` & `SaumApp+StatusBarRendering.swift`: Pure AppKit status-item layout, barrier item,
///   and pre-rasterized `MenuBarRenderer` updates (never embed SwiftUI hosting views inside `NSStatusItem`).
/// - `SaumApp+Menus.swift`, `+Clipboard.swift`, `+CleaningMode.swift`, `+BenchmarkAndTermination.swift`: Feature glue.
///
/// Troubleshooting:
/// - High idle memory after closing the popover: inspect `unmountPopoverTask` (12s timer) and `releaseClosedUICaches()`.
/// - Status item hidden behind the hardware notch: inspect `barrierStatusItem` width & `cleanMinimalAlignTask` in
///   `SaumApp+StatusBar.swift`.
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
    var autoClosedPopoverPress: Int?
    var isTrackingStatusBar = false
    var statusBarObservationGeneration: UInt64 = 0
    var lastStatusBarFeatureSyncKey: StatusBarFeatureSyncKey?

    static let sharedDelegate = AppDelegate()

    static func main() {
        if CommandLine.arguments.contains("--saum-trusted-apple-device-probe") {
            TrustedAppleDeviceProbe.emitJSON()
            return
        }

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
        let benchMode: UIBenchMode
        do {
            benchMode = try UIBenchMode.parse(arguments: CommandLine.arguments)
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(64)
        }
        if !isBenchMode {
            UserPreferences.migrateLegacyDefaultsIfNeeded()
            installTerminationSignalHandlers()
        }

        let state = AppState(isBenchMode: isBenchMode)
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
            launchBenchmark(benchArg: benchArg, state: state, notch: notch, mode: benchMode)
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
        state.onPreviewOverflowBar = { [weak self] in self?.showOverflowBar(asSettingsPreview: true) }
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
            case .togglePopover: self.togglePopover()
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
                self?.scheduleAuxiliaryWindowReclaim()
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
            created.model.openPanel = { [weak self] in
                guard let self else { return }
                self.openPopoverProgrammatically(activateApp: !self.isBenchMode)
            }
            created.onFinished = { [weak self] completedNormally in
                guard let self else { return }
                self.onboardingController = nil
                self.notchIslandController?.endSettingsPreview()
                self.scheduleAuxiliaryWindowReclaim()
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
        controller.model.updateStatus(from: statusItem?.button)
        controller.show(initialStep: initialStep, activateApp: activateApp)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !isBenchMode else { return false }
        openPopoverProgrammatically(activateApp: true)
        return false
    }

    func ensurePopover() -> NSPopover {
        if let existing = popover {
            return existing
        }
        let pop = NSPopover()
        pop.contentSize = NSSize(width: 480, height: 610)
        pop.behavior = isBenchMode ? .applicationDefined : .transient
        pop.animates = false // The window fade and content glide already handle entry.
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
            capturesSystemAudio: state.prefs.screenRecordingCapturesSystemAudio,
            onSystemAudioPreferenceChanged: { [weak state] enabled in
                state?.prefs.screenRecordingCapturesSystemAudio = enabled
            },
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

    func handlePrimaryStatusBarClick(press: Int? = nil) {
        guard let state = appState else { return }
        defer { autoClosedPopoverPress = nil }
        if let press, press == autoClosedPopoverPress { return }
        if state.isYieldingMenuBarSpace || isBarrierTemporarilyUnfolded {
            setYieldMenuBarSpace(false, scheduleAutoRestore: false)
            return
        }
        togglePopover()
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
            if overflowController?.isShown == true {
                overflowController?.close()
            } else {
                showOverflowBar(takingKeyboardFocus: takingKeyboardFocus)
            }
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
