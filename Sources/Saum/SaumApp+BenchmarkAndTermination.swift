import AppKit
import Darwin
import Foundation
import SaumCore

extension AppDelegate {
    func launchBenchmark(benchArg: String, state: AppState, notch: NotchIslandController, mode: UIBenchMode) {
        let filter: String? = benchArg.hasPrefix("--ui-bench=")
            ? String(benchArg.dropFirst("--ui-bench=".count))
            : nil
        let captureDir: URL? = CommandLine.arguments
            .first(where: { $0.hasPrefix("--ui-bench-capture=") })
            .map { URL(fileURLWithPath: String($0.dropFirst("--ui-bench-capture=".count))) }
        let windowHost = BenchWindowHost(mode: mode)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let featureHooks = makeBenchmarkFeatureHooks(notch: notch)
            let runner = UIBenchmarkRunner(
                appState: state,
                popoverProvider: { [weak self] in self?.popover },
                openAction: { [weak self, windowHost] in
                    guard let self else { return }
                    if mode == .background {
                        self.prepareBackgroundBenchmarkSurface(state: state, host: windowHost)
                    } else {
                        self.openPopoverProgrammatically()
                    }
                },
                prepareBackgroundAction: { [weak self, windowHost] in
                    self?.prepareBackgroundBenchmarkSurface(state: state, host: windowHost)
                },
                closeAction: { [weak self] in
                    guard let self, let pop = self.popover else { return }
                    let animates = pop.animates
                    pop.animates = false
                    pop.close()
                    pop.animates = animates
                    if mode == .background { windowHost.closeAll() }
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
                    windowHost.closeAll()
                    // Allow macOS 26 Control Center a brief beat to purge throwaway SaumBench proxy windows before POSIX exit.
                    try? await Task.sleep(for: .milliseconds(80))
                },
                featureHooks: featureHooks,
                captureDirectory: captureDir,
                uiBenchMode: mode,
                benchmarkWindowHost: windowHost
            )
            await runner.run(filter: filter)
        }
    }

    private func prepareBackgroundBenchmarkSurface(state: AppState, host: BenchWindowHost) {
        guard modeIsBackground(host) else { return }
        let pop = ensurePopover()
        statusItem?.isVisible = false
        barrierStatusItem?.isVisible = false
        if pop.isShown { return }
        if pop.contentViewController == nil {
            pop.contentViewController = makePopoverContentController(state: state)
        }
        let anchor = host.makePanel(
            contentRect: NSRect(x: 240, y: 240, width: 2, height: 2),
            placement: .background(anchorWindowNumber: nil)
        )
        let anchorView = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
        anchor.contentView = anchorView
        host.present(anchor, placement: .background(anchorWindowNumber: nil))
        pop.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
        if let popoverWindow = pop.contentViewController?.view.window {
            host.configureExistingWindow(
                popoverWindow,
                placement: .background(anchorWindowNumber: anchor.windowNumber)
            )
            _ = host.assertBackgroundInvariants(popoverWindow)
        }
    }

    private func modeIsBackground(_ host: BenchWindowHost) -> Bool {
        host.mode == .background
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
                shelf.pointerLocation = { point ?? .zero }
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
            previewExperience: { [weak self] choice in self?.onboardingController?.model.experience = choice },
            closeOnboarding: { [weak self] in self?.onboardingController?.dismiss(markCompleted: false, completedNormally: false) },
            onboardingWindowProvider: { [weak self] in self?.onboardingController?.windowForBench },
            isOnboardingAlive: { [weak self] in self?.onboardingController?.isWindowAlive ?? false },
            settingsWindowProvider: { [weak self] in self?.settingsWindowController?.windowForBench },
            isSettingsWindowAlive: { [weak self] in self?.settingsWindowController?.isWindowAlive ?? false }
        )
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isBenchMode {
            return .terminateNow
        }
        if isFinalizingTermination {
            return .terminateLater
        }
        guard screenshotCoordinator.canTerminate() else {
            appState?.keepOverridesOnTermination = false
            return .terminateCancel
        }
        if let state = appState,
           (state.hasManualFans || state.isDischargeActive || state.hasActiveBatteryOverride || state.batteryActionIsError),
           !state.keepOverridesOnTermination {
            requestQuit()
            return .terminateCancel
        }
        if barrierStatusItem == nil && statusItem == nil {
            isFinalizingTermination = true
            Task { @MainActor [weak self] in
                guard let self else {
                    sender.reply(toApplicationShouldTerminate: true)
                    return
                }
                await self.screenshotCoordinator.cleanupRecordingForTermination()
                await self.notchIslandController?.waitForPendingDropShelfImagePastes()
                await self.notchIslandController?.pruneStaleClipboardStagingFiles(olderThan: 0, timeout: .seconds(1.5))
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }

        isFinalizingTermination = true
        cleanMinimalAlignTask?.cancel()
        cleanMinimalAlignTask = nil
        yieldRestoreTask?.cancel()
        yieldRestoreTask = nil
        barrierLayoutSettleTask?.cancel()
        barrierLayoutSettleTask = nil
        Task { @MainActor [weak self] in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            await self.screenshotCoordinator.cleanupRecordingForTermination()
            await self.notchIslandController?.waitForPendingDropShelfImagePastes()
            await self.notchIslandController?.pruneStaleClipboardStagingFiles(olderThan: 0, timeout: .seconds(1.5))
            Self.scheduleTerminationTimer(after: 0.01) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let restore = self.appState?.restoreTransientHardwareOverridesOnQuit()
                    if let restore, !restore.allRequestedSucceeded {
                        self.isFinalizingTermination = false
                        self.appState?.showQuitFanGuard = true
                        sender.reply(toApplicationShouldTerminate: false)
                        Task { @MainActor [weak self] in
                            self?.requestQuit()
                        }
                        return
                    }
                    // Restore first so a failure leaves the menu bar and its recovery controls usable.
                    // Collapse item lengths only after every requested hardware step is confirmed.
                    self.overflowController?.tearDown()
                    self.overflowController = nil
                    self.barrierStatusItem?.length = 0
                    self.statusItem?.length = 0
                    self.removeHideBarrier()
                    self.removePrimaryStatusItem()
                    Self.scheduleTerminationTimer(after: 0.10) {
                        MainActor.assumeIsolated {
                            sender.reply(toApplicationShouldTerminate: true)
                        }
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
        unmountPopoverTask?.cancel()
        unmountPopoverTask = nil
        // Remove both status items cleanly while preserving their `Preferred Position` defaults
        // so ControlCenter on macOS 26 does not retain orphaned proxy or barrier windows across restarts.
        removeHideBarrier()
        removePrimaryStatusItem()
        isTrackingStatusBar = false
        statusBarObservationGeneration &+= 1
    }

}
