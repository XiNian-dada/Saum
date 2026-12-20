import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func runPopoverAndSettingsScenarios(filter: String?, pid: pid_t) async {
        await runPopoverInteractionScenarios(filter: filter, pid: pid)

        if shouldRun(filter: filter, "disk_details") {
            await recordScenario("disk_details") { await verifyDiskNavigation() }
        }

        // 9. Alerts & Settings UI (alert mute/snooze/restore + language hot-switch + settings cards)
        if shouldRun(filter: filter, "alerts_settings") {
            let savedPrefs = appState.prefs
            let savedLang = appState.language
            appState.selectedTab = .overview
            appState.showSettings = false
            openAction()
            try? await Task.sleep(for: .milliseconds(350))
            await capturePopoverSnapshot(filename: "01_overview_alerts.png")
            if captureDirectory != nil { await captureRecentActivity() }

            await measure("9_alerts_and_settings_ui") {
                // Exercise alert mute -> snooze -> restore round-trip without persisting to UserDefaults
                var alertOps = 0
                if let sampleAlert = appState.anomalies.first {
                    let countBefore = appState.anomalies.count
                    appState.muteAnomaly(sampleAlert)
                    try? await Task.sleep(for: .milliseconds(60))
                    if appState.anomalies.count < countBefore { alertOps += 1 }
                    appState.unmuteAnomalyKey(sampleAlert.muteKey)
                    try? await Task.sleep(for: .milliseconds(60))
                    appState.snoozeAnomaly(sampleAlert, duration: 3600)
                    try? await Task.sleep(for: .milliseconds(60))
                    if appState.anomalies.count < countBefore { alertOps += 1 }
                    appState.restoreAllSuppressedAnomalies()
                    try? await Task.sleep(for: .milliseconds(60))
                }

                appState.showSettings = true
                try? await Task.sleep(for: .milliseconds(320))
                appState.prefs.notchIslandEnabled = true
                appState.prefs.menuBarShelfMode = .bartenderBar
                appState.prefs.menuBarUseHideBarrier = true
                featureHooks?.syncNotchState()
                try? await Task.sleep(for: .milliseconds(250))

                let settingsWindow = featureHooks?.settingsWindowProvider()
                let settingsVerified = settingsWindow?.isVisible == true && appState.showSettings
                if !settingsVerified { recordAssertionFailure("settings window did not open") }
                if let settingsWindow {
                    await captureWindowSnapshot(settingsWindow, filename: "02_settings_shelf_notch.png")
                }

                let savedSection = appState.selectedSettingsSection
                appState.selectedSettingsSection = .notch
                if captureDirectory != nil, let settingsWindow {
                    appState.scenePreferencesExpanded = true
                    try? await Task.sleep(for: .milliseconds(450))
                    await captureWindowSnapshot(settingsWindow, filename: "02_settings_scenes.png")
                    appState.scenePreferencesExpanded = false
                }
                if appState.hasHardwareNotchScreen, let hooks = featureHooks {
                    appState.prefs.notchShowLyrics = true
                    for effect in NotchPreviewEffect.allCases {
                        appState.onPreviewNotchEffect?(effect)
                        let expected: NotchIslandPhase = switch effect {
                        case .hover: .hoverPeek
                        case .expand: .expanded
                        case .collapse: .collapsed
                        case .schedule, .countdown: .schedulePeek
                        case .usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval, .displayConnect, .displayDisconnect: .usbConnection
                        case .headphonesConnect, .airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect: .audioConnection
                        case .airPodsCaseOpen, .airPodsPro3CaseOpen, .airPodsPro1CaseOpen, .airPodsGen4CaseOpen, .airPodsGen3CaseOpen,
                             .airPodsGen1_2CaseOpen, .airPodsMaxShowcase, .powerbeatsPro2CaseOpen, .beatsEarbudsCaseOpen,
                             .beatsSoloBudsCaseOpen, .beatsStudioBudsPlusCaseOpen, .beatsHeadphonesShowcase,
                             .beatsSolo4Showcase, .beatsFlexShowcase, .beatsPillShowcase: .airPodsShowcase
                        case .weatherSunny, .weatherRainCold: .weatherGreeting
                        case .volumeUp, .volumeMute, .brightnessDisplay: .volumeHUD
                        case .batteryLimitReached, .batteryLow, .bluetoothKeyboard, .bluetoothMouse, .networkHotspot, .networkOffline,
                             .privacyCamera, .privacyMic, .privacyScreenRecording, .timerComplete, .processExited, .keepAwakeLowBattery, .airPodsListeningMode: .systemEvent
                        case .dropShelf: .dropShelf
                        case .nowPlaying: .nowPlaying
                        case .downloadProgress, .downloadComplete: .downloadProgress
                        case .notification, .notificationPair, .notificationBurst, .alert: .notificationStack
                        default: .focusHUD
                        }
                        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                        while hooks.settingsPreviewPhase() != expected, ContinuousClock.now < deadline {
                            try? await Task.sleep(for: .milliseconds(12))
                        }
                        if hooks.settingsPreviewPhase() != expected || !appState.showSettings || hooks.settingsWindowProvider()?.isVisible != true {
                            recordAssertionFailure(
                                "preview=\(effect) phase=\(String(describing: hooks.settingsPreviewPhase())) " +
                                    "settings=\(appState.showSettings) " +
                                    "settingsWinVisible=\(hooks.settingsWindowProvider()?.isVisible == true)"
                            )
                        }
                        if [.weatherSunny, .weatherRainCold].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.weatherWingWidth == nil {
                                recordAssertionFailure("preview=\(effect) collapsed into crowded below-notch layout")
                            }
                            try? await Task.sleep(for: .milliseconds(360))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_weather_\(effect.rawValue).png")
                            }
                        }
                        if [.volumeUp, .volumeMute, .brightnessDisplay].contains(effect), let preview = hooks.settingsPreviewController() {
                            try? await Task.sleep(for: .milliseconds(680))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_vol_\(effect.rawValue).png")
                            }
                        }
                        if [
                            .batteryLimitReached, .batteryLow, .keepAwakeLowBattery, .bluetoothKeyboard, .bluetoothMouse,
                            .networkHotspot, .networkOffline, .privacyCamera, .privacyMic, .privacyScreenRecording,
                            .timerComplete, .processExited, .airPodsListeningMode
                        ].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.systemEventWingWidth == nil {
                                recordAssertionFailure("preview=\(effect) collapsed into crowded below-notch layout")
                            }
                            try? await Task.sleep(for: .milliseconds(380))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_sys_\(effect.rawValue).png")
                            }
                            if effect == .privacyScreenRecording {
                                preview.collapse()
                                try? await Task.sleep(for: .milliseconds(220))
                                if !preview.model.showsPrivacyDotOnRightEar || !preview.model.privacySensorSnapshot.screenRecordingActive {
                                    recordAssertionFailure("privacyScreenRecording collapsed resting red dot inactive")
                                }
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_privacy_red_dot.png")
                                }
                                preview.previewExpand()
                                try? await Task.sleep(for: .milliseconds(280))
                                if preview.model.phase != .expanded || !preview.model.privacySensorSnapshot.screenRecordingActive {
                                    recordAssertionFailure("privacyScreenRecording expanded pill state invalid")
                                }
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_privacy_expanded_recording.png")
                                }
                                preview.previewCollapse()
                                try? await Task.sleep(for: .milliseconds(180))
                                preview.model.privacySensorSnapshot = PrivacySensorSnapshot()
                            }
                        }
                        if effect == .dropShelf, let preview = hooks.settingsPreviewController() {
                            // Verify isolated clipboard image paste (Cmd+V pipeline) without touching NSPasteboard.general.
                            let pb = NSPasteboard(name: NSPasteboard.Name("com.leeinx.saum.bench.paste.\(UUID().uuidString)"))
                            pb.clearContents()
                            let rep = NSBitmapImageRep(
                                bitmapDataPlanes: nil,
                                pixelsWide: 64,
                                pixelsHigh: 64,
                                bitsPerSample: 8,
                                samplesPerPixel: 4,
                                hasAlpha: true,
                                isPlanar: false,
                                colorSpaceName: .deviceRGB,
                                bytesPerRow: 0,
                                bitsPerPixel: 0
                            )
                            if let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                                NSGraphicsContext.saveGraphicsState()
                                NSGraphicsContext.current = ctx
                                NSColor(srgbRed: 0.20, green: 0.56, blue: 0.98, alpha: 1.0).setFill()
                                NSRect(x: 0, y: 0, width: 64, height: 64).fill()
                                NSColor.white.withAlphaComponent(0.92).setFill()
                                NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
                                NSGraphicsContext.restoreGraphicsState()
                                if let pngData = rep.representation(using: .png, properties: [:]) {
                                    pb.setData(pngData, forType: .png)
                                }
                            }
                            let beforeCount = preview.model.dropShelfItems.count
                            let pasted = preview.pasteFromClipboardToDropShelf(from: pb)
                            let pastedItem = preview.model.dropShelfItems.first
                            let pastedTwice = preview.pasteFromClipboardToDropShelf(from: pb)
                            let dedupOK = pasted && pastedTwice && preview.model.dropShelfItems.count == beforeCount + 1
                            let stagedExists = pastedItem.map { FileManager.default.fileExists(atPath: $0.url.path) } ?? false
                            let hasThumb = pastedItem.map { preview.model.dropShelfThumbnailIDs.contains($0.id) } ?? false
                            if !dedupOK || !stagedExists || !hasThumb {
                                recordAssertionFailure("dropShelf clipboard paste failed (dedupOK=\(dedupOK) stagedExists=\(stagedExists) hasThumb=\(hasThumb))")
                            }
                            try? await Task.sleep(for: .milliseconds(360))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_drop_\(effect.rawValue).png")
                            }
                            if let pastedItem {
                                await verifyDropShelfRemoval(preview, item: pastedItem)
                            }
                            pb.releaseGlobally()
                        }
                        if effect == .nowPlaying, let preview = hooks.settingsPreviewController() {
                            await verifyMusicPreview(preview)
                        }
                        if effect == .downloadProgress, let preview = hooks.settingsPreviewController() {
                            await verifyDownloadSelection(preview)
                        }
                        if [
                            .usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval,
                            .displayConnect, .displayDisconnect
                        ].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.usbLayout?.usesWings != true {
                                recordAssertionFailure("preview=\(effect) collapsed into crowded below-notch layout")
                            }
                            if effect == .usbDrive {
                                guard preview.model.usbNotice?.kind == .storageConnected else {
                                    recordAssertionFailure("USB storage preview notice kind mismatch")
                                    continue
                                }
                                let readyDeadline = ContinuousClock.now.advanced(by: .seconds(2))
                                while preview.model.usbNotice?.isVolume != true, ContinuousClock.now < readyDeadline {
                                    try? await Task.sleep(for: .milliseconds(25))
                                }
                            }
                            guard preview.model.usbNotice?.isVolume == (effect == .usbDrive) else {
                                recordAssertionFailure("USB preview volume state mismatch")
                                continue
                            }
                            if effect == .displayConnect, let view = preview.panelContentViewForBench {
                                let t0 = ContinuousClock.now
                                for ms in [40, 130, 220, 340] {
                                    try? await Task.sleep(until: t0.advanced(by: .milliseconds(ms)), clock: .continuous)
                                    captureViewSnapshot(view, filename: "02_usb_displayConnect_\(ms).png")
                                }
                            } else {
                                try? await Task.sleep(for: .milliseconds(480))
                            }
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_usb_\(effect.rawValue).png")
                            }
                            if effect == .usbIPhone {
                                for tag in ["notch", "se", "classic"] {
                                    appState.onPreviewNotchEffect?(.usbIPhone)
                                    try? await Task.sleep(for: .milliseconds(480))
                                    if let view = hooks.settingsPreviewController()?.panelContentViewForBench {
                                        captureViewSnapshot(view, filename: "02_usb_iPhone_\(tag).png")
                                    }
                                }
                            } else if effect == .usbIPad {
                                for tag in ["mini", "home"] {
                                    appState.onPreviewNotchEffect?(.usbIPad)
                                    try? await Task.sleep(for: .milliseconds(480))
                                    if let view = hooks.settingsPreviewController()?.panelContentViewForBench {
                                        captureViewSnapshot(view, filename: "02_usb_iPad_\(tag).png")
                                    }
                                }
                            }
                        }
                        if effect == .airPodsCaseOpen, let preview = hooks.settingsPreviewController() {
                            if let dir = captureDirectory {
                                for m in AirPodsModel.allCases {
                                    AirPodsSceneKitBuilder.renderMultiAngleVerificationSheet(
                                        for: m,
                                        to: dir.appendingPathComponent("02_audio_3D_\(m.rawValue)_angles.png")
                                    )
                                }
                            }
                            try? await Task.sleep(for: .milliseconds(520))
                            if let window = preview.panelContentViewForBench?.window {
                                await captureWindowSnapshot(window, filename: "02_audio_airPodsCaseOpen.png")
                            } else if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_airPodsCaseOpen.png")
                            }
                            // Wait for the built-in showcase -> slow turn-to-front -> shrink-to-wing handoff to complete cleanly.
                            let handoffDeadline = ContinuousClock.now.advanced(by: .seconds(4.8))
                            while preview.model.phase != .audioConnection, ContinuousClock.now < handoffDeadline {
                                try? await Task.sleep(for: .milliseconds(40))
                            }
                            if preview.model.phase != .audioConnection {
                                recordAssertionFailure("airPodsCaseOpen failed to hand off to audioConnection (phase=\(preview.model.phase))")
                            } else {
                                try? await Task.sleep(for: .milliseconds(260))
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_audio_airPodsCaseOpen_handoff.png")
                                }
                            }
                        } else if [.airPodsMaxShowcase, .beatsEarbudsCaseOpen].contains(effect), let preview = hooks.settingsPreviewController() {
                            try? await Task.sleep(for: .milliseconds(520))
                            if let window = preview.panelContentViewForBench?.window {
                                await captureWindowSnapshot(window, filename: "02_audio_\(effect.rawValue).png")
                            } else if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue).png")
                            }
                            let handoffDeadline = ContinuousClock.now.advanced(by: .seconds(4.8))
                            while preview.model.phase != .audioConnection, ContinuousClock.now < handoffDeadline {
                                try? await Task.sleep(for: .milliseconds(40))
                            }
                            if preview.model.phase != .audioConnection {
                                recordAssertionFailure("\(effect.rawValue) failed to hand off to audioConnection (phase=\(preview.model.phase))")
                            } else {
                                try? await Task.sleep(for: .milliseconds(260))
                                if let view = preview.panelContentViewForBench {
                                    captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue)_handoff.png")
                                }
                            }
                        } else if [
                            .airPodsPro3CaseOpen, .airPodsPro1CaseOpen, .airPodsGen4CaseOpen, .airPodsGen3CaseOpen,
                            .airPodsGen1_2CaseOpen, .powerbeatsPro2CaseOpen, .beatsSoloBudsCaseOpen,
                            .beatsStudioBudsPlusCaseOpen, .beatsHeadphonesShowcase, .beatsSolo4Showcase,
                            .beatsFlexShowcase, .beatsPillShowcase
                        ].contains(effect), let preview = hooks.settingsPreviewController() {
                            try? await Task.sleep(for: .milliseconds(480))
                            if let window = preview.panelContentViewForBench?.window {
                                await captureWindowSnapshot(window, filename: "02_audio_\(effect.rawValue).png")
                            } else if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue).png")
                            }
                        }
                        if [.airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect].contains(effect), let preview = hooks.settingsPreviewController() {
                            if preview.model.audioWingWidth == nil {
                                recordAssertionFailure("preview=\(effect) collapsed into crowded below-notch layout")
                            }
                            try? await Task.sleep(for: .milliseconds(640))
                            if let view = preview.panelContentViewForBench {
                                captureViewSnapshot(view, filename: "02_audio_\(effect.rawValue).png")
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    appState.prefs.notchShowWeatherGreeting = true
                    appState.prefs.weatherManualCity = SavedWeatherCity(
                        name: appState.t("notch.weather.sample_city"), admin1: appState.t("notch.weather.sample_city"),
                        country: "China", latitude: 31.2304, longitude: 121.4737
                    )
                    try? await Task.sleep(for: .milliseconds(120))
                    if let settingsWindow = hooks.settingsWindowProvider() {
                        await captureWindowSnapshot(settingsWindow, filename: "02b_settings_animation_previews.png")
                    }
                    let dismissDeadline = ContinuousClock.now.advanced(by: .seconds(6))
                    let autoDismissPhases: [NotchIslandPhase] = [
                        .usbConnection, .audioConnection, .airPodsShowcase, .weatherGreeting, .volumeHUD, .systemEvent, .dropShelf, .nowPlaying, .downloadProgress
                    ]
                    while let phase = hooks.settingsPreviewPhase(), autoDismissPhases.contains(phase),
                          ContinuousClock.now < dismissDeadline { try? await Task.sleep(for: .milliseconds(80)) }
                    let usbDismissed = hooks.settingsPreviewPhase() == nil || hooks.settingsPreviewPhase() == .collapsed
                    let settingsOpen = appState.showSettings && hooks.settingsWindowProvider()?.isVisible == true
                    log("USB_PREVIEW dismissed=\(usbDismissed) settingsOpen=\(settingsOpen)")
                    if !usbDismissed || !settingsOpen { recordAssertionFailure("USB preview failed to dismiss or closed settings") }
                }
                appState.selectedSettingsSection = savedSection
                appState.onPreviewOverflowBar?()
                appState.onToggleYieldSpace?()
                try? await Task.sleep(for: .milliseconds(200))
                if featureHooks?.settingsWindowProvider()?.isVisible != true || !appState.showSettings || !appState.isYieldingMenuBarSpace {
                    recordAssertionFailure("menu bar previews closed settings or failed to yield")
                }
                appState.onToggleYieldSpace?()
                // Rapidly flip shelf modes & live language switching (zh-Hans <-> en)
                for mode in [MenuBarShelfMode.off, .yieldSpace, .bartenderBar, .yieldSpace] {
                    appState.prefs.menuBarShelfMode = mode
                    try? await Task.sleep(for: .milliseconds(80))
                }
                appState.language = .en
                try? await Task.sleep(for: .milliseconds(100))
                appState.language = .zhHans
                try? await Task.sleep(for: .milliseconds(100))
                appState.language = savedLang

                appState.showSettings = false
                appState.prefs = savedPrefs
                featureHooks?.syncNotchState()
                try? await Task.sleep(for: .milliseconds(200))
                let settingsClosed = !(featureHooks?.isSettingsWindowAlive() ?? false)
                if !settingsClosed { recordAssertionFailure("UIBenchmarkRunner+PopoverScenarios check failed at checkpoint 720") }
                return "alertOps=\(alertOps) langSwitch=ok settingsVerified=\(settingsVerified) settingsClosed=\(settingsClosed)"
            }
        }

    }



}
