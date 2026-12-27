import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func runMenuBarAndNotchScenarios(filter: String?) async {
        let hooksOnlyScenarios = ["menubar_readouts", "menubar_appearance", "shelf_idle", "shelf_motion", "menubar_shelf", "notch_island", "onboarding"]
        for name in hooksOnlyScenarios where shouldRun(filter: filter, name) && featureHooks == nil {
            scenarioResults.append(.init(name: name, status: .skipped, reason: "missing_feature_hooks"))
        }
        let hardwareScenarios = ["usb_handoff", "audio_connection", "notch_symmetry"]
        for name in hardwareScenarios where shouldRun(filter: filter, name) && (!appState.hasHardwareNotchScreen || featureHooks == nil) {
            scenarioResults.append(.init(name: name, status: .skipped, reason: featureHooks == nil ? "missing_feature_hooks" : "missing_hardware_notch"))
        }
        if shouldRun(filter: filter, "menubar_readouts"), let hooks = featureHooks {
            await measure("9b_menubar_readouts_settings_position") {
                let (passed, note) = await verifyMenuBarReadouts(hooks)
                if !passed { recordAssertionFailure("menubar_readouts verification failed") }
                let (obsPassed, obsNote) = await verifyPostAlignmentStatusBarObservation(hooks)
                if !obsPassed { recordAssertionFailure("post_alignment_status_bar_observation failed: \(obsNote)") }
                return "\(note) \(obsNote)"
            }
        }

        if shouldRun(filter: filter, "menubar_appearance"), let hooks = featureHooks {
            await measure("9c_menubar_appearance") {
                let (passed, note) = await verifyMenuBarAppearance(hooks)
                if !passed { recordAssertionFailure("menubar_appearance verification failed") }
                return note
            }
        }

        if shouldRun(filter: filter, "shelf_idle"), let hooks = featureHooks {
            await measure("9d_shelf_idle_collapse") {
                let (passed, note) = await verifyShelfIdle(hooks)
                if !passed { recordAssertionFailure("shelf_idle verification failed") }
                return note
            }
        }

        if shouldRun(filter: filter, "shelf_motion"), let hooks = featureHooks {
            await measure("9e_shelf_dismissal_motion") {
                let (passed, note) = await verifyShelfMotion(hooks)
                if !passed { recordAssertionFailure("shelf_motion verification failed") }
                return note
            }
        }

        // 10. Menu Bar Shelf: Force-Touch yield width reduction, hide barrier lifecycle, and Bartender-style bar
        if shouldRun(filter: filter, "menubar_shelf"), uiBenchMode == .background {
            scenarioResults.append(.init(
                name: "10_menubar_shelf_yield_and_bar",
                status: .skipped,
                reason: "requires_interactive_mode"
            ))
            log("UI_BENCH_SKIPPED 10_menubar_shelf_yield_and_bar reason=requires_interactive_mode")
        } else if shouldRun(filter: filter, "menubar_shelf"), let hooks = featureHooks {
            let savedPrefs = appState.prefs
            var fallbackVerified = false
            var toggleVerified = true
            await measure("10_menubar_shelf_yield_and_bar") {
                appState.prefs.notchIslandEnabled = false
                hooks.syncNotchState()
                appState.prefs.menuBarDotOnly = false
                appState.prefs.showMenuBarCPU = true
                appState.prefs.showMenuBarMemory = true
                appState.prefs.menuBarShelfMode = .yieldSpace
                try? await Task.sleep(for: .milliseconds(220))
                // A new alert badge can change the normal width during the initial audit.
                var normalWidth = hooks.statusBarWidthProvider()
                var minYieldWidth = normalWidth
                var restoredWidth = normalWidth
                var compared = 0
                var yieldVerified = true
                for _ in 0..<6 {
                    let counts = (appState.warningAnomalyCount, appState.criticalAnomalyCount)
                    normalWidth = hooks.statusBarWidthProvider()
                    hooks.setYieldSpace(true)
                    try? await Task.sleep(for: .milliseconds(90))
                    let yielded = hooks.statusBarWidthProvider()
                    minYieldWidth = min(minYieldWidth, yielded)
                    hooks.setYieldSpace(false)
                    try? await Task.sleep(for: .milliseconds(90))
                    restoredWidth = hooks.statusBarWidthProvider()
                    guard counts == (appState.warningAnomalyCount, appState.criticalAnomalyCount) else { continue }
                    compared += 1
                    yieldVerified = yieldVerified && yielded < normalWidth - 20 && abs(restoredWidth - normalWidth) <= 24
                }
                yieldVerified = yieldVerified && compared > 0

                appState.prefs.menuBarUseHideBarrier = true
                try? await Task.sleep(for: .milliseconds(150))
                appState.prefs.menuBarUseHideBarrier = false
                try? await Task.sleep(for: .milliseconds(120))

                appState.prefs.menuBarShelfMode = .bartenderBar
                openAction()
                try? await Task.sleep(for: .milliseconds(260))
                guard popoverProvider()?.isShown == true else {
                    recordAssertionFailure("menubar_shelf missing initial popover")
                    appState.prefs = savedPrefs
                    return "missing popover"
                }
                var barOpen = false
                for cycle in 0..<3 {
                    hooks.toggleOverflowBar()
                    try? await Task.sleep(for: .milliseconds(cycle == 0 ? 400 : 180))
                    if let barView = hooks.overflowPanelViewProvider() {
                        barOpen = true
                        if cycle == 0 {
                            barView.window?.layoutIfNeeded()
                            barView.window?.displayIfNeeded()
                            captureViewSnapshot(barView, filename: "03_overflow_bar.png")
                            fallbackVerified = await hooks.verifyUnavailableOverflowTarget()
                            if let feedbackView = hooks.overflowPanelViewProvider() {
                                captureViewSnapshot(feedbackView, filename: "03b_overflow_click_unavailable.png")
                            }
                        }
                    }
                    if popoverProvider()?.isShown == true || hooks.statusBarButton()?.isHighlighted != true {
                        recordAssertionFailure("menubar_shelf expected exclusive highlighted shelf")
                    }
                    toggleVerified = toggleVerified && hooks.overflowPanelViewProvider() != nil
                    if cycle == 1 { openAction() } else { hooks.toggleOverflowBar() }
                    let released = await waitForShelfRelease(hooks)
                    toggleVerified = toggleVerified && released
                    if cycle == 1 { try? await Task.sleep(for: .milliseconds(260)) }
                    let visible = popoverProvider()?.contentViewController?.viewIfLoaded?.window?.isVisible == true
                    if visible != (cycle == 1) || (popoverProvider()?.isShown == true) != visible || hooks.statusBarButton()?.isHighlighted != visible {
                        recordAssertionFailure("menubar_shelf popover or highlight mismatch after cycle \(cycle)")
                    }
                }
                let barReleased = hooks.overflowPanelViewProvider() == nil

                appState.prefs = savedPrefs
                hooks.setYieldSpace(false)
                if !yieldVerified { recordAssertionFailure("menubar_shelf yield width did not shrink as expected") }
                if !toggleVerified { recordAssertionFailure("menubar_shelf secondary action did not toggle the shelf") }
                if !fallbackVerified { recordAssertionFailure("menubar_shelf unavailable icon did not keep the shelf open with feedback") }
                return String(
                    format: "normalW=%.0f yieldW=%.0f restoredW=%.0f yieldOK=%@ barOpen=%@ barReleased=%@ fallbackVerified=%@",
                    normalWidth, minYieldWidth, restoredWidth,
                    yieldVerified ? "true" : "false",
                    barOpen ? "true" : "false",
                    barReleased ? "true" : "false",
                    fallbackVerified ? "true" : "false"
                )
            }
        }

        if shouldRun(filter: filter, "usb_handoff"), let hooks = featureHooks, appState.hasHardwareNotchScreen {
            let savedPrefs = appState.prefs
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowUSBConnections = true
            hooks.syncNotchState()
            await measure("10b_usb_notification_handoff") {
                guard let controller = hooks.notchController() else {
                    recordAssertionFailure("usb_handoff missing notch controller")
                    return "missing_controller"
                }
                controller.previewCollapse()
                let id = UInt64.max - 1
                let port: UInt32 = 0x2210000
                let connected = USBConnectionNotice(id: id, name: "AS2115", kind: .storageConnected, port: port)
                let ready = USBConnectionNotice(id: id, name: appState.t("notch.usb.sample_drive"), kind: .volumeReady, port: port,
                    usage: .init(total: 128_000_000_000, available: 82_000_000_000))
                // A physical reconnect always has a fresh registry ID, even on the same USB port.
                controller.receiveUSBEvent(USBConnectionNotice(id: id - 1, name: ready.name, kind: .disconnected, port: port))
                controller.receiveUSBEvent(connected)
                let reconnected = controller.model.usbNotice == connected
                let wing = controller.model.usbLayout?.wing ?? 0
                let centered = abs(controller.model.currentHorizontalOffset - controller.model.hardwareNotchCenterOffset) < 0.01
                    && abs(controller.model.currentWidth - controller.model.notchWidth - 2 * wing) < 0.01
                let introducedAt = ContinuousClock.now
                await captureUSBInsertion(controller, prefix: "04_drive")
                try? await Task.sleep(until: introducedAt.advanced(by: .milliseconds(480)), clock: .continuous)
                if let view = controller.panelContentViewForBench { captureViewSnapshot(view, filename: "04_usb_connected.png") }
                controller.receiveUSBEvent(ready)
                let held = controller.model.phase == .usbConnection && controller.model.usbNotice == connected
                await observeUSBMount(controller, prefix: "04_usb")
                let mounted = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                if let view = controller.panelContentViewForBench { captureViewSnapshot(view, filename: "04_usb_ready.png") }
                controller.previewSingleNotification()
                let readable = controller.model.phase == .usbConnection
                try? await Task.sleep(for: .milliseconds(1050))
                let notificationShown = controller.model.phase == .notificationStack
                controller.receiveUSBEvent(connected)
                controller.receiveUSBEvent(ready)
                let queued = controller.model.phase == .notificationStack
                controller.previewCollapse()
                // The mount was confirmed while the notification was still visible.
                let introduced = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                try? await Task.sleep(for: .milliseconds(1100))
                let handedOff = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                let ejected = USBConnectionNotice(id: id, name: ready.name, kind: .ejected, port: port)
                controller.receiveUSBEvent(ejected)
                try? await Task.sleep(for: .milliseconds(310))
                let ejectionShown = controller.model.phase == .usbConnection && controller.model.usbNotice == ejected
                let unplugged = USBConnectionNotice(id: id, name: ready.name, kind: .disconnected, port: port, isStorageDevice: true)
                controller.receiveUSBEvent(ejected)
                controller.receiveUSBEvent(unplugged)
                try? await Task.sleep(for: .milliseconds(420))
                let removed = controller.model.phase == .usbConnection && controller.model.usbNotice == unplugged
                if let view = controller.panelContentViewForBench { captureViewSnapshot(view, filename: "04_usb_disconnected.png") }
                let serial = USBConnectionNotice(id: id - 2, name: "CP2102 USB to UART Bridge", kind: .accessory, port: port)
                controller.receiveUSBEvent(serial)
                let serialShown = controller.model.phase == .usbConnection && controller.model.usbNotice == serial
                await captureUSBInsertion(controller, prefix: "04_cable")
                controller.previewCollapse()
                controller.previewExpand()
                controller.receiveUSBEvent(connected)
                let unsafe = USBConnectionNotice(id: id, name: ready.name, kind: .unsafeRemoval, port: port)
                controller.receiveUSBEvent(unsafe)
                controller.previewCollapse()
                let warningShown = controller.model.phase == .usbConnection && controller.model.usbNotice == unsafe
                controller.previewCollapse()
                let cancelled = controller.model.phase == .collapsed
                controller.receiveUSBEvent(ready)
                let directMount = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                controller.previewCollapse()
                controller.receiveUSBEvent(connected)
                try? await Task.sleep(for: .milliseconds(70))
                controller.receiveUSBEvent(ready)
                let fastMounted = controller.model.phase == .usbConnection && controller.model.usbNotice == ready
                controller.previewCollapse()
                // Replaying a preview must start a fresh attachment, even for synchronous mounts.
                appState.onPreviewNotchEffect?(.usbDrive)
                let firstPreviewID = hooks.settingsPreviewController()?.model.usbNotice?.id
                appState.onPreviewNotchEffect?(.usbDrive)
                guard let preview = hooks.settingsPreviewController() else {
                    recordAssertionFailure("usb_handoff missing settings preview")
                    return "missing_preview"
                }
                let previewConnected = preview.model.usbNotice
                let replayed = previewConnected?.kind == .volumeReady && firstPreviewID != nil && previewConnected?.id != firstPreviewID
                try? await Task.sleep(for: .milliseconds(320))
                if let view = preview.panelContentViewForBench { captureViewSnapshot(view, filename: "04_preview_fast_mount.png") }
                await observeUSBMount(preview, prefix: "04_preview")
                let previewMounted = preview.model.usbNotice?.id == previewConnected?.id && preview.model.usbNotice?.kind == .volumeReady
                if let view = preview.panelContentViewForBench { captureViewSnapshot(view, filename: "04_preview_ready.png") }
                controller.endSettingsPreview()
                let checks = [reconnected, centered, held, mounted, readable, notificationShown, queued, introduced, handedOff,
                              ejectionShown, removed, serialShown, warningShown, cancelled, directMount, fastMounted, replayed, previewMounted]
                if checks.contains(false) { recordAssertionFailure("usb_handoff state checks failed") }
                return "reconnected=\(reconnected) wing=\(wing) centered=\(centered) held=\(held) " +
                    "mounted=\(mounted) readable=\(readable) notification=\(notificationShown) queued=\(queued) introduced=\(introduced) handedOff=\(handedOff) " +
                    "ejected=\(ejectionShown) removed=\(removed) warning=\(warningShown) serial=\(serialShown) cancelled=\(cancelled) directMount=\(directMount) " +
                    "replayed=\(replayed) previewMounted=\(previewMounted)"
            }
            appState.prefs = savedPrefs
            hooks.syncNotchState()
        }

        if shouldRun(filter: filter, "audio_connection"), let hooks = featureHooks, appState.hasHardwareNotchScreen {
            let savedPrefs = appState.prefs
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowAudioConnections = false
            appState.prefs.notchNotificationMode = .off
            appState.prefs.notchShowSystemPulse = false
            appState.prefs.notchShowCalendar = false
            hooks.syncNotchState()
            await measure("10c_audio_connection") {
                guard let controller = hooks.notchController() else {
                    recordAssertionFailure("menubar_readouts verification failed2")
                    return "missing_controller"
                }
                let wired = NotchAudioNotice(id: "bench-wired", kind: .headphones)
                let wireless = NotchAudioNotice(id: "bench-airpods", kind: .airPods)
                controller.previewCollapse()
                controller.receiveAudioEvent(wired)
                let disabled = controller.model.phase == .collapsed

                var previewVerified = true
                var exclusiveVisibility = controller.isPanelVisibleForBench
                let now = Date()
                let residentCountdown = CalendarEventSummary(
                    id: "bench-resident-countdown",
                    title: appState.t("notch.preview.sample_event_title"),
                    startDate: now.addingTimeInterval(90),
                    endDate: now.addingTimeInterval(1800),
                    isAllDay: false,
                    calendarTitle: appState.t("settings.notch.preview.agenda"),
                    colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98
                )
                controller.injectBenchSampleData(focusActive: false, sampleEvents: [residentCountdown])
                controller.previewSchedulePeek(countdown: true)
                let residentEvent = controller.model.previewEvent?.id
                let cases: [(NotchPreviewEffect, NotchAudioNotice.Kind, Bool, String)] = [
                    (.headphonesConnect, .headphones, false, "wired"),
                    (.airPodsConnect, .airPods, false, "airpods"),
                    (.headphonesConnect, .headphones, true, "wired_reduce_motion"),
                    (.airPodsConnect, .airPods, true, "airpods_reduce_motion")
                ]
                for (effect, kind, reducedMotion, name) in cases {
                    controller.playSettingsPreview(effect, reduceAudioMotion: reducedMotion)
                    guard let preview = hooks.settingsPreviewController(),
                          let view = preview.panelContentViewForBench,
                          preview.model.phase == .audioConnection,
                          preview.model.audioWingWidth != nil,
                          preview.model.audioNotice?.kind == kind,
                          preview.model.reduceAudioPreviewMotion == reducedMotion else {
                        previewVerified = false
                        continue
                    }
                    exclusiveVisibility = exclusiveVisibility && preview.isPanelVisibleForBench && !controller.isPanelVisibleForBench
                    // Exercise the same rebinding entry point used for display/Space changes.
                    controller.refreshDisplayBinding()
                    exclusiveVisibility = exclusiveVisibility && preview.isPanelVisibleForBench && !controller.isPanelVisibleForBench
                        && controller.isPanelIgnoringMouseEvents
                    if captureDirectory != nil {
                        let start = ContinuousClock.now
                        for (ms, step) in [(105, "early"), (220, "mid"), (470, "connected")] {
                            try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
                            exclusiveVisibility = exclusiveVisibility && preview.isPanelVisibleForBench && !controller.isPanelVisibleForBench
                            captureViewSnapshot(view, filename: "audio_\(name)_\(step).png")
                        }
                    }
                    controller.endSettingsPreview()
                    exclusiveVisibility = exclusiveVisibility && !preview.isPanelVisibleForBench && controller.isPanelVisibleForBench
                }
                controller.endSettingsPreview()
                let manualRestore = residentEvent != nil && controller.model.phase == .schedulePeek
                    && controller.model.previewEvent?.id == residentEvent

                controller.previewSchedulePeek(countdown: true)
                controller.playSettingsPreview(.headphonesConnect)
                let replacedPreview = hooks.settingsPreviewController()
                controller.releaseIdleCaches()
                checkBenchmark(replacedPreview != nil && replacedPreview === hooks.settingsPreviewController()
                               && replacedPreview?.isPanelVisibleForBench == true, "Idle reclaim interrupted the visible preview")
                controller.playSettingsPreview(.airPodsConnect)
                let replayExclusive = replacedPreview != nil && replacedPreview === hooks.settingsPreviewController()
                    && replacedPreview?.isPanelVisibleForBench == true && !controller.isPanelVisibleForBench
                let dismissDeadline = ContinuousClock.now.advanced(by: .seconds(4))
                while hooks.settingsPreviewController() != nil, ContinuousClock.now < dismissDeadline {
                    try? await Task.sleep(for: .milliseconds(40))
                    if hooks.settingsPreviewController() != nil {
                        exclusiveVisibility = exclusiveVisibility && !controller.isPanelVisibleForBench
                    }
                }
                let naturalRestore = hooks.settingsPreviewController() == nil && controller.isPanelVisibleForBench
                    && replacedPreview?.isPanelVisibleForBench == false && controller.model.phase == .schedulePeek
                controller.endSettingsPreview()
                controller.previewCollapse()

                appState.prefs.notchShowAudioConnections = true
                hooks.syncNotchState()
                if !(await verifyResidentAudioConnection(controller)) { recordAssertionFailure("audio_connection verification failed") }
                controller.receiveAudioEvent(wired)
                controller.receiveAudioEvent(wireless)
                let holdsFirst = controller.model.audioNotice == wired
                controller.removeAudioEvent(id: wired.id)
                let handedOff = controller.model.phase == .audioConnection && controller.model.audioNotice == wireless
                // Synthetic in-window notification, with the external backend disabled above.
                controller.previewSingleNotification()
                let readable = controller.model.phase == .audioConnection
                try? await Task.sleep(for: .milliseconds(1350))
                let notificationShown = controller.model.phase == .notificationStack
                controller.receiveAudioEvent(wired)
                controller.removeAudioEvent(id: wired.id)
                controller.previewCollapse()
                let removed = controller.model.phase == .collapsed

                controller.receiveAudioEvent(wired)
                controller.receiveAudioEvent(wireless)
                appState.prefs.notchShowAudioConnections = false
                hooks.syncNotchState()
                let cleared = controller.model.phase == .collapsed && controller.model.audioNotice == nil
                appState.prefs.notchShowAudioConnections = true
                hooks.syncNotchState()
                controller.previewCollapse()
                let stayedClear = controller.model.phase == .collapsed
                controller.playSettingsPreview(.airPodsConnect)
                let stoppingPreview = hooks.settingsPreviewController()
                appState.prefs.notchIslandEnabled = false
                hooks.syncNotchState()
                let stoppedExclusive = stoppingPreview?.isPanelVisibleForBench == false && !controller.isPanelAlive
                    && hooks.settingsPreviewController() == nil
                if [disabled, previewVerified, exclusiveVisibility, manualRestore, replayExclusive, naturalRestore,
                    holdsFirst, handedOff, readable, notificationShown, removed, cleared, stayedClear, stoppedExclusive].contains(false) {
                    recordAssertionFailure("audio_connection handoff or preview state checks failed")
                }
                return "disabled=\(disabled) previews=\(previewVerified) exclusive=\(exclusiveVisibility) " +
                    "manualRestore=\(manualRestore) replayExclusive=\(replayExclusive) naturalRestore=\(naturalRestore) " +
                    "stoppedExclusive=\(stoppedExclusive) held=\(holdsFirst) handoff=\(handedOff) readable=\(readable) " +
                    "notification=\(notificationShown) removed=\(removed) cleared=\(cleared) stayedClear=\(stayedClear)"
            }
            appState.prefs = savedPrefs
            hooks.syncNotchState()
        }

        if shouldRun(filter: filter, "notch_symmetry"), let hooks = featureHooks, appState.hasHardwareNotchScreen {
            let savedPrefs = appState.prefs
            appState.prefs.notchIslandEnabled = true
            appState.prefs.notchShowCalendar = false
            appState.prefs.notchShowFocusPrompts = false
            hooks.syncNotchState()
            await measure("10d_notch_symmetry") {
                guard let controller = hooks.notchController() else {
                    recordAssertionFailure("notch_symmetry missing notch controller")
                    return "missing_controller"
                }
                let verified = await verifyRestingNotch(controller)
                if !verified { recordAssertionFailure("notch_symmetry verification failed") }
                return "pixelSymmetry=\(verified)"
            }
            appState.prefs = savedPrefs
            hooks.syncNotchState()
        }

        // 11. Minimalist Notch Island: ring countdown, hover peek, Focus HUD, sub-notch schedule peek, expand/collapse & passthrough guard
        if shouldRun(filter: filter, "notch_island"), let hooks = featureHooks {
            let savedPrefs = appState.prefs
            var panelOpened = false
            var panelReleased = false
            var passthroughVerified = false

            await measure("11a_notch_island_motion_and_hud") {
                closeAction()
                appState.prefs.notchIslandEnabled = true
                appState.prefs.notchShowFocusPrompts = true
                appState.prefs.notchShowCalendar = true
                appState.prefs.notchShowSystemPulse = true
                hooks.syncNotchState()
                try? await Task.sleep(for: .milliseconds(250))

                panelOpened = hooks.isNotchPanelAlive()
                passthroughVerified = hooks.isNotchIgnoringMouseEvents()

                let now = Date()
                // Event 1: currently in-progress (elapsed 70%, 42 min left) to showcase circular end-countdown ring!
                // Event 2: upcoming next event (secondary compact row)
                let sampleEvents = [
                    CalendarEventSummary(
                        id: "bench-evt-inprogress",
                        title: "汇编语言与微机接口实验 (304519020)",
                        startDate: now.addingTimeInterval(-38 * 60),
                        endDate: now.addingTimeInterval(142 * 60),
                        isAllDay: false,
                        calendarTitle: "Courses",
                        colorRed: 0.24,
                        colorGreen: 0.58,
                        colorBlue: 0.98,
                        location: "微机实验室 204"
                    ),
                    CalendarEventSummary(
                        id: "bench-evt-upcoming",
                        title: "汇编语言与微机接口 (304518050)",
                        startDate: now.addingTimeInterval(185 * 60),
                        endDate: now.addingTimeInterval(340 * 60),
                        isAllDay: false,
                        calendarTitle: "Courses",
                        colorRed: 0.24,
                        colorGreen: 0.80,
                        colorBlue: 0.48,
                        location: "东中院 3-204"
                    )
                ]
                hooks.injectNotchSample(true, sampleEvents)
                // Allow up to 2 debounced settle passes (180ms each) for monotonic lock-once convergence
                try? await Task.sleep(for: .milliseconds(550))
                if let clearance = hooks.notchMenuBarClearanceProvider() {
                    let gap = max(
                        clearance.statusMinX - clearance.islandMaxX,
                        clearance.islandMinX - clearance.statusMaxX
                    )
                    log(String(
                        format: "NOTCH_MENUBAR_FIT islandMinX=%.0f islandMaxX=%.0f statusMinX=%.0f statusMaxX=%.0f gap=%.0f",
                        clearance.islandMinX, clearance.islandMaxX, clearance.statusMinX, clearance.statusMaxX, gap
                    ))
                    if gap < 0 {
                        recordAssertionFailure("notch_island collided with Saum status item (gap=\(gap))")
                    }
                }
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "04a_notch_collapsed_ring.png")
                }

                // Exercise milestone countdown chin (discrete 30m + continuous final 15s + user disable switch).
                if let controller = hooks.notchController() {
                    appState.prefs.notchShowCountdownHints = true
                    hooks.syncNotchState()
                    let milestoneEvt = sampleEvents[0]
                    controller.model.activeCountdownHint = NotchCountdownHint(
                        source: .schedule(
                            eventID: milestoneEvt.id,
                            title: milestoneEvt.title,
                            colorRed: milestoneEvt.colorRed,
                            colorGreen: milestoneEvt.colorGreen,
                            colorBlue: milestoneEvt.colorBlue
                        ),
                        milestoneKey: "bench@1800",
                        remainingSeconds: 1800,
                        isContinuous: false
                    )
                    try? await Task.sleep(for: .milliseconds(220))
                    if let notchView = hooks.notchPanelViewProvider() {
                        notchView.window?.layoutIfNeeded()
                        notchView.window?.displayIfNeeded()
                        captureViewSnapshot(notchView, filename: "04a2_notch_countdown_hint_milestone.png")
                    }
                    controller.model.activeCountdownHint = NotchCountdownHint(
                        source: .schedule(
                            eventID: milestoneEvt.id,
                            title: milestoneEvt.title,
                            colorRed: milestoneEvt.colorRed,
                            colorGreen: milestoneEvt.colorGreen,
                            colorBlue: milestoneEvt.colorBlue
                        ),
                        milestoneKey: "bench@final15",
                        remainingSeconds: 12,
                        isContinuous: true
                    )
                    try? await Task.sleep(for: .milliseconds(220))
                    if let notchView = hooks.notchPanelViewProvider() {
                        notchView.window?.layoutIfNeeded()
                        notchView.window?.displayIfNeeded()
                        captureViewSnapshot(notchView, filename: "04a3_notch_countdown_hint_final15.png")
                    }
                    // Verify turning the setting OFF immediately dismisses the chin.
                    appState.prefs.notchShowCountdownHints = false
                    hooks.syncNotchState()
                    try? await Task.sleep(for: .milliseconds(160))
                    if controller.model.hasActiveCountdownHint {
                        recordAssertionFailure("notchShowCountdownHints=false did not dismiss countdown chin")
                    }
                    appState.prefs.notchShowCountdownHints = true
                    hooks.syncNotchState()
                }

                // Hover peek (gentle enlargement waiting for intentional click)
                hooks.previewNotchHoverPeek()
                try? await Task.sleep(for: .milliseconds(420))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "04b_notch_hover_peek.png")
                }

                // Focus HUD transient banner
                hooks.previewNotchFocusHUD()
                try? await Task.sleep(for: .milliseconds(460))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "05a_notch_focus_hud.png")
                }

                // Sub-notch compact final-3m countdown strip (drops just below the notch with classroom/location, rolling m:ss & Join)
                let upcomingAlert = CalendarEventSummary(
                    id: "bench-evt-imminent",
                    title: "汇编语言与微机接口 (304518050)",
                    startDate: now.addingTimeInterval(165),
                    endDate: now.addingTimeInterval(110 * 60),
                    isAllDay: false,
                    calendarTitle: "Courses",
                    colorRed: 0.24,
                    colorGreen: 0.58,
                    colorBlue: 0.98,
                    location: "东中院 3-204",
                    meetingURL: "https://zoom.us/j/999000111",
                    alarmDates: [now]
                )
                hooks.injectNotchSample(false, [upcomingAlert])
                hooks.previewNotchSchedulePeek()
                try? await Task.sleep(for: .milliseconds(460))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "05b_notch_schedule_peek.png")
                }

                // Capture the same two distinct application icons before, during and after the older row expires.
                if captureDirectory != nil {
                    hooks.collapseNotch()
                    hooks.previewNotchNotificationStack(2)
                    let start = ContinuousClock.now
                    for (ms, name) in [(350, "pair"), (1690, "expiry"), (1740, "transition"), (2080, "remaining")] {
                        try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
                        if let view = hooks.notchPanelViewProvider() {
                            captureViewSnapshot(view, filename: "05_notch_notifications_\(name).png")
                        }
                    }
                }

                // Notification vertical stack burst exercise (3 visible rows + overflow + clean collapse)
                hooks.collapseNotch()
                try? await Task.sleep(for: .milliseconds(260))
                hooks.previewNotchNotificationStack(4)
                try? await Task.sleep(for: .milliseconds(420))
                hooks.collapseNotch()
                try? await Task.sleep(for: .milliseconds(240))

                // Verify live `presentSaumAlert` attaches Saum's real AppIcon (never nil placeholder) and deduplicates AX echo
                if let notchCtrl = hooks.notchController() {
                    let savedMode = appState.prefs.notchNotificationMode
                    appState.prefs.notchNotificationMode = .saumOnly
                    notchCtrl.dismissAllNotifications(userInitiated: false)
                    let portAnomaly = Anomaly(
                        id: "bench-port-8770", muteKey: "port:sharingd:8770", severity: .warning,
                        title: "sharingd 正在监听端口 8770", detail: "绑定 *:8770 (所有接口)",
                        advice: "", category: .network
                    )
                    appState.prefs.notchPrivateDuringCapture = true
                    appState.prefs.notchShowPrivacyIndicators = true
                    hooks.syncNotchState()
                    notchCtrl.handlePrivacySensorUpdate(snapshot: .init(screenRecordingActive: true), notices: [])
                    notchCtrl.presentSaumAlert(portAnomaly)
                    checkBenchmark(notchCtrl.model.notificationPrivacyMode && !notchCtrl.model.showLyrics
                        && !notchCtrl.model.showCollapsedLyrics, "recording must obscure incoming alerts and lyrics")
                    hooks.syncNotchState()
                    try? await Task.sleep(for: .milliseconds(450))
                    checkBenchmark(notchCtrl.model.notificationPrivacyMode && notchCtrl.model.visibleNotifications.count == 1
                        && notchCtrl.model.privacySensorSnapshot.screenRecordingActive, "recording privacy lost after status refresh")
                    if captureDirectory != nil, let view = hooks.notchPanelViewProvider() {
                        captureViewSnapshot(view, filename: "05c_notch_recording_privacy.png")
                    }
                    notchCtrl.handlePrivacySensorUpdate(snapshot: .init(), notices: [])
                    checkBenchmark(notchCtrl.model.notificationPrivacyMode == appState.prefs.notchNotificationPrivacyMode,
                                   "recording end should restore configured privacy")
                    appState.prefs.notchPrivateDuringCapture = false
                    let axDuplicate = NotchNotificationItem(
                        id: "bench-ax-dup", source: .accessibilityBanner, bundleIdentifier: nil,
                        appName: "Saum", title: portAnomaly.title, body: portAnomaly.detail
                    )
                    notchCtrl.handleIncomingNotification(axDuplicate, icon: nil, axBanner: nil, bypassMuteAndMode: true)
                    try? await Task.sleep(for: .milliseconds(240))
                    let rows = notchCtrl.model.visibleNotifications
                    if rows.count != 1 || rows.first?.icon == nil {
                        recordAssertionFailure("presentSaumAlert icon/dedupe failed count=\(rows.count) hasIcon=\(rows.first?.icon != nil)")
                    }
                    if captureDirectory != nil, let view = hooks.notchPanelViewProvider() {
                        captureViewSnapshot(view, filename: "05d_notch_saum_alert.png")
                    }
                    notchCtrl.dismissAllNotifications(userInitiated: false)
                    appState.prefs.notchNotificationMode = savedMode
                    try? await Task.sleep(for: .milliseconds(200))
                }

                // Restore in-progress event + expanded peninsula snapshot + custom icon consistency snapshot + 6 smooth expand/collapse cycles
                hooks.injectNotchSample(false, sampleEvents)
                hooks.expandNotch()
                try? await Task.sleep(for: .milliseconds(500))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "06_notch_expanded_ring.png")
                }

                // Verify expanded Notch Island respects custom MenuBarIconPreferences (e.g. labeled CPU/RAM + segmented battery)
                let savedIcons = appState.prefs.menuBarIcons
                appState.prefs.menuBarIcons[.cpu] = .cpuLabel
                appState.prefs.menuBarIcons[.memory] = .ramLabel
                appState.prefs.menuBarIcons[.battery] = .cells
                try? await Task.sleep(for: .milliseconds(160))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "06b_notch_expanded_custom_icons.png")
                }
                appState.prefs.menuBarIcons = savedIcons

                appState.startKeepAwakeIndefinitely()
                try? await Task.sleep(for: .milliseconds(180))
                if let notchView = hooks.notchPanelViewProvider() {
                    notchView.window?.layoutIfNeeded()
                    notchView.window?.displayIfNeeded()
                    captureViewSnapshot(notchView, filename: "06c_notch_expanded_keep_awake.png")
                }
                appState.stopKeepAwake(reason: .manual, silent: true)

                for _ in 0..<6 {
                    hooks.collapseNotch()
                    try? await Task.sleep(for: .milliseconds(320))
                    hooks.expandNotch()
                    try? await Task.sleep(for: .milliseconds(380))
                }
                hooks.collapseNotch()
                // Allow the calm collapse spring (~0.38s response) to fully settle before measuring steady-state idle CPU.
                try? await Task.sleep(for: .milliseconds(900))
                return "panelOpened=\(panelOpened) passthrough=\(passthroughVerified) cycles=6"
            }

            // Collapsed idle CPU verification (must stay near-zero with no timer churn)
            await measure("11b_notch_island_collapsed_idle") {
                try? await Task.sleep(for: .seconds(13))
                return "collapsed_idle_13s"
            }

            await measure("11c_notch_island_teardown") {
                appState.prefs = savedPrefs
                appState.prefs.notchIslandEnabled = false
                hooks.syncNotchState()
                try? await Task.sleep(for: .milliseconds(200))
                panelReleased = !hooks.isNotchPanelAlive()
                let hasNotchScreen = appState.hasHardwareNotchScreen
                log("NOTCH_TEARDOWN hasNotchScreen=\(hasNotchScreen) opened=\(panelOpened) passthrough=\(passthroughVerified) released=\(panelReleased)")
                let lifecycleOK = hasNotchScreen
                    ? (panelOpened && panelReleased && passthroughVerified)
                    : (!panelOpened && panelReleased)
                if !lifecycleOK {
                    recordAssertionFailure("notch_island lifecycle/passthrough failed (hasNotch=\(hasNotchScreen), "
                        + "opened=\(panelOpened), passthrough=\(passthroughVerified), released=\(panelReleased))")
                }
                return "lifecycleOK=\(lifecycleOK) released=\(panelReleased)"
            }
        }

        // 12. Remaining tabs deep interactive stress: Startup, Ports/Logs, Fans, Battery detailed stats & Process RAM sort
    }
}
