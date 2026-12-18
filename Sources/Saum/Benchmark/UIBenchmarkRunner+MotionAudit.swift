import AppKit
import AVFoundation
import IOKit.pwr_mgt
import ScreenCaptureKit
import SwiftUI
import SaumCore

private let motionCaptureMatteColor = CGColor(red: 0.32, green: 0.40, blue: 0.48, alpha: 1)

// Only the motion runner attaches these bindings. SwiftUI does not expose every
// hosted button through an in-process NSAccessibilityProtocol traversal.
@MainActor
final class MotionBindings {
    var pausesAudits = false
    var report: Binding<Bool>?
    var expandedAnomaly: Binding<String?>?
    var settingsPreview: Binding<Bool>?
    var fanDraft: MotionFanDraft?
    var startup: (toggle: (String) -> Void, expanded: Binding<Set<String>>)?
}

@available(macOS 15.0, *)
private final class MotionRecording: NSObject, SCRecordingOutputDelegate, Sendable {
    let events = AsyncStream.makeStream(of: String.self)

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        events.continuation.yield("started")
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        events.continuation.yield("finished")
        events.continuation.finish()
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        let failure = error as NSError
        if failure.domain == "com.apple.ReplayKit.RPRecordingErrorDomain", failure.code == -5822 {
            events.continuation.yield("firstBufferFailed")
        } else {
            events.continuation.yield(String(describing: error))
        }
        events.continuation.finish()
    }
}

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    typealias MotionStep = (delay: Int, label: String, perform: @MainActor () -> Void)

    func runMotionAudit() async {
        guard let hooks = featureHooks, let captureDirectory else {
            recordAssertionFailure("motion_audit needs --ui-bench-capture=<empty directory>")
            return
        }
        do {
            try FileManager.default.createDirectory(at: captureDirectory, withIntermediateDirectories: true)
            guard try FileManager.default.contentsOfDirectory(atPath: captureDirectory.path).isEmpty else {
                recordAssertionFailure("motion_audit requires an empty destination")
                return
            }
        } catch {
            recordAssertionFailure("motion destination: \(error)")
            return
        }
        let prefs = appState.prefs
        let language = appState.language
        let appearance = NSApp.appearance
        var displayAssertion: IOPMAssertionID = 0
        let displayAcquired = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Saum motion_audit screen capture" as CFString,
            &displayAssertion
        )
        defer {
            if displayAcquired == kIOReturnSuccess { IOPMAssertionRelease(displayAssertion) }
            appState.prefs = prefs
            appState.language = language
            NSApp.appearance = appearance
            hooks.syncNotchState()
        }
        appState.language = .zhHans
        NSApp.appearance = NSAppearance(named: .darkAqua)
        log("MOTION_PLAN previews=\(NotchPreviewEffect.allCases.map(\.rawValue).joined(separator: ","))")
        await motionPower()
        await motionTabs()
        await motionDashboard()
        closeAction()
        await motionControls()
        var settings = appState.prefs
        settings.notchIslandEnabled = true
        settings.notchShowVolumeHUD = true
        settings.notchShowBrightnessHUD = true
        settings.notchShowNowPlaying = true
        settings.notchShowLyrics = true
        settings.notchShowCollapsedLyrics = true
        settings.notchShowDownloads = true
        settings.notchShowUSBConnections = true
        settings.notchShowAudioConnections = true
        settings.notchShowCalendar = true
        appState.prefs = settings
        hooks.syncNotchState()
        await motionPause(520)
        if let controller = hooks.notchController(), let window = controller.panelContentViewForBench?.window {
            await motionInterruptions(controller, window)
            await motionPointer(controller, window)
            await motionLyrics(controller, window)
            await motionQueue(controller, window)
            await motionShelf(controller, window)
            await motionTimer(controller, window)
        } else {
            recordAssertionFailure("motion_audit missing live island")
        }
        await motionSettings(hooks)
        await motionOnboardingPermissions()
        await motionTools()
        await motionClipboardDetails()
        await motionToolbar()
        await motionRecordingHUD()
        await motionFlyIn()
        await motionMobile()
        await motionAccessibility()
        await motionPreviews()
        log("MOTION_END failures=\(assertionFailureCount)")
    }

    func motionPause(_ ms: Int) async {
        try? await Task.sleep(for: .milliseconds(ms))
    }

    func recordMotion(_ name: String, _ window: NSWindow?, _ steps: [MotionStep]) async {
        log("MOTION_STEPS \(name) labels=\(steps.map { $0.label }.joined(separator: ","))")
        guard let captureDirectory, let capture = await windowCapture(for: window), !steps.isEmpty else {
            recordAssertionFailure("motion missing window or steps \(name)")
            return
        }
        let config = capture.configuration
        if ["countdown", "pin", "ocr", "overflow", "recording-hud", "toolbar"].contains(name) {
            await recordSparseWindow(name, capture.filter, config, steps, folder: captureDirectory)
            return
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 5
        config.backgroundColor = motionCaptureMatteColor
        let stream = SCStream(filter: capture.filter, configuration: config, delegate: nil)
        let output = SCRecordingOutputConfiguration()
        output.outputURL = captureDirectory.appendingPathComponent(name + ".mp4")
        output.outputFileType = .mp4
        output.videoCodecType = .h264
        let delegate = MotionRecording()
        var callbacks = delegate.events.stream.makeAsyncIterator()
        let recording = SCRecordingOutput(configuration: output, delegate: delegate)
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(90))
            if !Task.isCancelled { delegate.events.continuation.finish() }
        }
        defer { watchdog.cancel() }
        // The recording delegate's watchdog alone cannot unblock a stalled SCStream call.
        func captureOperation(_ phase: String, _ operation: (@escaping @Sendable ((any Error)?) -> Void) -> Void) async throws {
            let result = AsyncThrowingStream<Void, any Error>.makeStream()
            let deadline = Task {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                let info = [NSLocalizedDescriptionKey: "SCStream \(phase) timed out after 10s"]
                result.continuation.finish(throwing: NSError(domain: "SaumMotion", code: 1, userInfo: info))
            }
            defer { deadline.cancel() }
            operation { error in result.continuation.finish(throwing: error) }
            var iterator = result.stream.makeAsyncIterator()
            _ = try await iterator.next()
        }
        var recordingOutputAdded = false
        defer {
            if recordingOutputAdded {
                try? stream.removeRecordingOutput(recording)
            }
        }
        let failuresBeforeRecording = assertionFailureCount
        // Each preview group ends at the disabled notch and can be played again from that state.
        // Interactive recordings have side effects, so a failed capture there stays a failure.
        func retryPreview(_ result: String?) async throws -> Bool {
            guard name.hasPrefix("preview-"), result == "firstBufferFailed",
                  assertionFailureCount == failuresBeforeRecording else { return false }
            log("MOTION_RETRY \(name) reason=firstBufferFailed code=-5822 method=frameCapture")
            if FileManager.default.fileExists(atPath: output.outputURL.path) {
                try FileManager.default.removeItem(at: output.outputURL)
            }
            await recordSparseWindow(name, capture.filter, config, steps, folder: captureDirectory)
            return true
        }
        do {
            try stream.addRecordingOutput(recording)
            recordingOutputAdded = true
            try await captureOperation("start") { stream.startCapture(completionHandler: $0) }
            let startResult = await callbacks.next()
            guard startResult == "started" else {
                try? await captureOperation("stop") { stream.stopCapture(completionHandler: $0) }
                if try await retryPreview(startResult) { return }
                recordAssertionFailure("motion start \(name) result=\(startResult ?? "timeout")")
                return
            }
            var previewEvents: [String] = []
            let origin = CACurrentMediaTime()
            for step in steps {
                await motionPause(step.delay)
                let start = CACurrentMediaTime()
                step.perform()
                let event = "MOTION_EVENT \(name) \(step.label) t=\(start - origin) cost=\(CACurrentMediaTime() - start)"
                if name.hasPrefix("preview-") { previewEvents.append(event) } else { log(event) }
            }
            await motionPause(550)
            try await captureOperation("stop") { stream.stopCapture(completionHandler: $0) }
            let result = await callbacks.next()
            guard result == "finished", recording.recordedDuration.seconds > 0 else {
                if try await retryPreview(result) { return }
                recordAssertionFailure("motion incomplete \(name) result=\(result ?? "timeout") duration=\(recording.recordedDuration.seconds)")
                return
            }
            for event in previewEvents { log(event) }
            log("MOTION_SAVED \(name) duration=\(recording.recordedDuration.seconds)")
        } catch {
            if recordingOutputAdded {
                try? await captureOperation("stop") { stream.stopCapture(completionHandler: $0) }
            }
            recordAssertionFailure("motion \(name) \(error)")
        }
    }

    // SCRecordingOutput can fail to start on windows that redraw only a handful of times.
    private func recordSparseWindow(_ name: String, _ filter: SCContentFilter, _ config: SCStreamConfiguration, _ steps: [MotionStep], folder: URL) async {
        do {
            let writer = try AVAssetWriter(outputURL: folder.appendingPathComponent(name + ".mp4"), fileType: .mp4)
            let width = config.width
            let height = config.height
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
            ])
            input.expectsMediaDataInRealTime = true
            let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ])
            writer.add(input)
            guard writer.startWriting() else { throw CocoaError(.fileWriteUnknown) }
            defer { if writer.status == .writing { writer.cancelWriting() } }
            writer.startSession(atSourceTime: .zero)
            let start = CACurrentMediaTime()
            var hasFirstFrame = false
            func sample(until end: Double) async throws {
                while CACurrentMediaTime() < end {
                    let frame = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    let timestamp = hasFirstFrame ? CMTime(seconds: CACurrentMediaTime() - start, preferredTimescale: 600) : .zero
                    var pixel: CVPixelBuffer?
                    guard let pool = adapter.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
                          let pixel else { throw CocoaError(.fileWriteUnknown) }
                    do {
                        guard CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw CocoaError(.fileWriteUnknown) }
                        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
                        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        let rect = CGRect(x: 0, y: 0, width: width, height: height)
                        ctx.setFillColor(motionCaptureMatteColor)
                        ctx.fill(rect)
                        ctx.draw(frame, in: rect)
                    }
                    if input.isReadyForMoreMediaData {
                        guard adapter.append(pixel, withPresentationTime: timestamp) else { throw CocoaError(.fileWriteUnknown) }
                        hasFirstFrame = true
                    }
                    await motionPause(16)
                }
            }
            for step in steps {
                try await sample(until: CACurrentMediaTime() + Double(step.delay) / 1000)
                log("MOTION_EVENT \(name) \(step.label) t=\(CACurrentMediaTime() - start)")
                step.perform()
            }
            try await sample(until: CACurrentMediaTime() + 0.5)
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw CocoaError(.fileWriteUnknown) }
            log("MOTION_SAVED \(name) duration=\(CACurrentMediaTime() - start)")
        } catch {
            recordAssertionFailure("motion \(name) \(error)")
        }
    }

    func motionPanel<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 240, y: 240, width: width, height: height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: view)
        panel.orderFrontRegardless()
        return panel
    }

    private func motionPower() async {
        let c = NotchIslandController(appState: appState, isEmbeddedShowcase: true)
        c.isSurfaceActive = true
        c.model.hasHardwareNotch = true
        c.model.notchWidth = 184
        c.model.notchHeight = 32
        c.model.restingSideClearance = 160
        let panel = motionPanel(c.makeEmbeddedSurfaceView(), width: 544, height: 336)
        defer {
            c.teardownEmbeddedShowcase()
            panel.close()
        }
        func check(_ connected: Bool, width: CGFloat, height: CGFloat) {
            let expected: NotchHUDMotionKind = connected ? .powerConnected : .powerDisconnected
            if c.model.focusHUD?.motionKind != expected || c.model.currentWidth != width || c.model.currentHeight != height {
                self.recordAssertionFailure("Power layout mismatch for \(expected)")
            }
        }
        await motionPause(350)
        await recordMotion("power", panel, [
            (480, "connected", { c.presentPowerChangeHUD(connected: true, percent: 36) }),
            (740, "check-connected", { check(true, width: 328, height: 60) }),
            (360, "battery", { c.presentPowerChangeHUD(connected: false, percent: 36) }),
            (650, "reconnect", { c.presentPowerChangeHUD(connected: true, percent: 36) }),
            (115, "reverse", { c.presentPowerChangeHUD(connected: false, percent: 36) }),
            (420, "check-battery", { check(false, width: 328, height: 60) }),
            (340, "dismiss", { c.previewCollapse() }),
            (115, "interrupt", { c.presentPowerChangeHUD(connected: true, percent: 100) }),
            (740, "close", { c.previewCollapse() }),
            (520, "crowded", {
                c.model.restingSideClearance = 20
                c.presentPowerChangeHUD(connected: false, percent: 9)
            }),
            (640, "check-crowded", { check(false, width: 200, height: 82) }),
            (180, "more-room", {
                withAnimation(c.notchAnimation(SaumMotion.Notch.morph)) { c.model.restingSideClearance = 160 }
            }),
            (460, "check-room", { check(false, width: 328, height: 60) }),
            (200, "less-room", {
                withAnimation(c.notchAnimation(SaumMotion.Notch.morph)) { c.model.restingSideClearance = 20 }
            }),
            (380, "check-tight", { check(false, width: 200, height: 82) }),
            (300, "close-crowded", { c.previewCollapse() }),
            (520, "external", {
                c.model.hasHardwareNotch = false
                c.model.notchWidth = 136
                c.model.notchHeight = 28
                c.presentPowerChangeHUD(connected: true, percent: 78)
            }),
            (640, "check-external", { check(true, width: 220, height: 38) }),
            (300, "close-external", { c.previewCollapse() })
        ])
    }

    private func motionPreviews() async {
        let c = NotchIslandController(appState: appState, isEmbeddedShowcase: true)
        let view = c.makeEmbeddedSurfaceView().frame(width: 544, height: 460, alignment: .top)
        let panel = motionPanel(view, width: 544, height: 460)
        defer {
            c.teardownEmbeddedShowcase()
            panel.close()
        }
        await motionPause(360)
        let effects = NotchPreviewEffect.allCases
        for index in stride(from: 0, to: effects.count, by: 8) {
            var steps: [MotionStep] = []
            for effect in effects[index...].prefix(8) {
                let expected = effect.motionPhase
                if effect == .collapse {
                    steps.append((450, "prepare", { c.playEmbeddedShowcase(.expand) }))
                }
                steps.append((470, effect.rawValue, {
                    if effect == .collapse {
                        c.previewCollapse()
                    } else {
                        c.playEmbeddedShowcase(effect)
                    }
                }))
                steps.append((480, "check", {
                    if c.model.phase != expected {
                        self.recordAssertionFailure("\(effect) expected \(expected) got \(c.model.phase)")
                    }
                }))
                let remaining: Int = switch effect {
                case .airPodsConnect, .airPodsListeningMode: 2700
                case .volumeUp, .volumeMute, .brightnessDisplay, .notificationBurst, .notificationPair, .nowPlaying: 1600
                // Lid open (2.1 s), front alignment (up to 1.65 s) and wing settle (0.92 s).
                default: expected == .airPodsShowcase ? 4550 : 650
                }
                steps.append((remaining, "dismiss", {
                    if expected == .airPodsShowcase && c.model.phase != .audioConnection {
                        self.recordAssertionFailure("\(effect) missing wing handoff")
                    }
                    c.showEmbeddedDisabledNotch()
                }))
            }
            await recordMotion("preview-\(index / 8)", panel, steps)
        }
    }
}

private extension NotchPreviewEffect {
    var motionPhase: NotchIslandPhase {
        switch self {
        case .expand: .expanded
        case .hover: .hoverPeek
        case .collapse: .collapsed
        case .focusWork, .focusDND, .focusOff, .powerConnected, .powerDisconnected, .capsOn, .capsOff: .focusHUD
        case .notification, .notificationPair, .notificationBurst, .alert: .notificationStack
        case .schedule, .countdown: .schedulePeek
        case .usbDrive, .usbIPhone, .usbIPad, .usbDevice, .usbEject, .usbDisconnect, .usbUnsafeRemoval, .displayConnect, .displayDisconnect: .usbConnection
        case .headphonesConnect, .airPodsConnect, .airPodsGen4Connect, .airPodsMaxConnect, .beatsConnect: .audioConnection
        case .airPodsCaseOpen, .airPodsPro3CaseOpen, .airPodsPro1CaseOpen, .airPodsGen4CaseOpen, .airPodsGen3CaseOpen,
             .airPodsGen1_2CaseOpen, .airPodsMaxShowcase, .powerbeatsPro2CaseOpen, .beatsEarbudsCaseOpen,
             .beatsSoloBudsCaseOpen, .beatsStudioBudsPlusCaseOpen, .beatsHeadphonesShowcase, .beatsSolo4Showcase,
             .beatsFlexShowcase, .beatsPillShowcase: .airPodsShowcase
        case .volumeUp, .volumeMute, .brightnessDisplay: .volumeHUD
        case .weatherSunny, .weatherRainCold: .weatherGreeting
        case .privacyCamera, .privacyMic, .privacyScreenRecording, .networkHotspot, .networkOffline,
             .timerComplete, .processExited, .bluetoothKeyboard, .bluetoothMouse, .batteryLimitReached, .batteryLow, .keepAwakeLowBattery, .airPodsListeningMode: .systemEvent
        case .dropShelf: .dropShelf
        case .nowPlaying: .nowPlaying
        case .downloadProgress, .downloadComplete: .downloadProgress
        }
    }
}

extension UIBenchmarkRunner {
    func windowCapture(for window: NSWindow?) async -> (filter: SCContentFilter, configuration: SCStreamConfiguration)? {
        guard let window, window.isVisible,
              let windowID = CGWindowID(exactly: window.windowNumber), windowID != kCGNullWindowID else { return nil }
        let content: SCShareableContent?
        if #available(macOS 14.4, *) {
            content = try? await SCShareableContent.currentProcess
        } else {
            guard CGPreflightScreenCaptureAccess() else { return nil }
            content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        }
        // Countdown and HUD panels can be closed or replaced during enumeration.
        guard window.isVisible, window.windowNumber == Int(windowID),
              let target = content?.windows.first(where: { $0.windowID == windowID }) else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((target.frame.width * window.backingScaleFactor).rounded()))
        configuration.height = max(1, Int((target.frame.height * window.backingScaleFactor).rounded()))
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return (SCContentFilter(desktopIndependentWindow: target), configuration)
    }
}
