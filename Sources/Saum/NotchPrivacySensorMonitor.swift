import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import CoreGraphics
import CoreMediaIO
import Foundation
import IOKit.hid
import Network
import OSLog
import SaumCore

// MARK: - CoreAudio + CoreMediaIO + Screen Recording Privacy Monitor

/// Event-driven observer for active camera (CoreMediaIO), microphone (CoreAudio), and screen recording/sharing usage.
/// Core camera/mic/native-capture paths require zero system permissions and zero heavy polling.
@MainActor
final class NotchPrivacySensorMonitor {
    var onSnapshotChanged: ((PrivacySensorSnapshot, [PrivacySensorNotice]) -> Void)?

    private struct HardwareSnapshot: Sendable {
        var cameraActive = false
        var cameraDeviceName: String?
        var microphoneActive = false
        var microphoneDeviceName: String?
    }

    private struct StatusBarFingerprint: Equatable, Sendable {
        struct WindowEntry: Equatable, Sendable {
            let ownerName: String, bundleID: String, windowTitle: String
            let minX: Int, minY: Int, width: Int, height: Int, isOnscreen: Bool
        }
        let windows: [WindowEntry]
        let cameraActive: Bool, microphoneActive: Bool, allowAudioVideoModuleFallback: Bool, checkAXExtras: Bool
    }
    private var isRunning = false
    private var generation = 0
    private var tracker = PrivacySensorTracker()
    private var debounceTask: Task<Void, Never>?
    private var screenRecordingTask: Task<Void, Never>?
    private var screenRecordingConfirmTask: Task<Void, Never>?
    private var fastProbeTask: Task<Void, Never>?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var isDisplaySleeping = false
    private var cachedPIDBundles: [pid_t: String] = [:]
    private var screenRecordingProbeCount: UInt64 = 0

    private var screenRecordingProbeInFlight = false
    private var hasSeededScreenRecording = false
    private var lastCamOrMicActiveAt: ContinuousClock.Instant?
    private var confirmedScreenRecordingActive = false
    private var confirmedScreenRecordingSourceName: String?
    private var pendingScreenRecordingActivation = false
    private var pendingScreenRecordingDeactivation = false
    private var lastNegativeStatusFingerprint: StatusBarFingerprint?

    private var audioDevicesBlock: AudioObjectPropertyListenerBlock?
    private var audioRunningBlock: AudioObjectPropertyListenerBlock?
    private var watchedAudioInputs: Set<AudioObjectID> = []

    private var cmioDevicesBlock: CMIOObjectPropertyListenerBlock?
    private var cmioRunningBlock: CMIOObjectPropertyListenerBlock?
    private var watchedCameras: Set<CMIODeviceID> = []

    private static let audioSystemObj = AudioObjectID(kAudioObjectSystemObject)
    private static let cmioSystemObj = CMIOObjectID(kCMIOObjectSystemObject)

    func start() {
        guard !isRunning else { return }
        isRunning = true
        generation &+= 1
        let gen = generation
        tracker.reset()
        hasSeededScreenRecording = false
        screenRecordingProbeInFlight = false
        lastCamOrMicActiveAt = nil
        confirmedScreenRecordingActive = false
        confirmedScreenRecordingSourceName = nil
        pendingScreenRecordingActivation = false
        pendingScreenRecordingDeactivation = false
        lastNegativeStatusFingerprint = nil
        isDisplaySleeping = false
        screenRecordingProbeCount = 0
        cachedPIDBundles = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.processIdentifier > 0, let bid = app.bundleIdentifier, !bid.isEmpty else { return nil }
                return (app.processIdentifier, bid)
            }
        )

        audioDevicesBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                self.rebindAudioInputListeners()
                self.scheduleEvaluation()
            }
        }
        audioRunningBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                self.scheduleEvaluation()
            }
        }
        cmioDevicesBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                self.rebindCameraListeners()
                self.scheduleEvaluation()
            }
        }
        cmioRunningBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                self.scheduleEvaluation()
            }
        }

        if let block = audioDevicesBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(Self.audioSystemObj, &addr, DispatchQueue.main, block)
        }
        if let block = cmioDevicesBlock {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            CMIOObjectAddPropertyListenerBlock(Self.cmioSystemObj, &addr, DispatchQueue.main, block)
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let handleWorkspaceEvent: @Sendable (Notification) -> Void = { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let isLaunch = note.name == NSWorkspace.didLaunchApplicationNotification
            let isTerminate = note.name == NSWorkspace.didTerminateApplicationNotification
            let bid = app?.bundleIdentifier?.lowercased() ?? ""
            let name = app?.localizedName?.lowercased() ?? ""
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                if let app {
                    if isLaunch,
                       app.processIdentifier > 0, let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
                        self.cachedPIDBundles[app.processIdentifier] = bundleID
                    } else if isTerminate {
                        self.cachedPIDBundles.removeValue(forKey: app.processIdentifier)
                    }
                }
                if Self.isScreenCaptureRelatedApp(bundleID: bid, name: name) {
                    self.requestFastScreenRecordingCheck()
                }
            }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main, using: handleWorkspaceEvent))
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self, self.isRunning, self.generation == gen { self.isDisplaySleeping = true }
                }
            })
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isRunning, self.generation == gen, self.isDisplaySleeping else { return }
                    self.isDisplaySleeping = false
                    self.lastNegativeStatusFingerprint = nil
                    self.requestFastScreenRecordingCheck()
                }
            })
        }

        rebindAudioInputListeners()
        rebindCameraListeners()

        // Seed initial state silently (still informs resting dot if a sensor is already active on start).
        let hw = Self.readHardwareSnapshot()
        if hw.cameraActive || hw.microphoneActive { lastCamOrMicActiveAt = .now }
        let baseline = Self.composeSnapshot(hw: hw, screenActive: false, screenSource: nil)
        _ = tracker.update(baseline)
        onSnapshotChanged?(baseline, [])

        screenRecordingTask = Task { [weak self] in
            guard let self, self.isRunning, self.generation == gen else { return }
            if !self.isDisplaySleeping { await self.performScreenRecordingProbe(isInitialBaseline: true, generation: gen) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled, self.isRunning, self.generation == gen else { return }
                if !self.isDisplaySleeping { await self.performScreenRecordingProbe(isInitialBaseline: false, generation: gen) }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        generation &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        screenRecordingTask?.cancel()
        screenRecordingTask = nil
        screenRecordingConfirmTask?.cancel()
        screenRecordingConfirmTask = nil
        fastProbeTask?.cancel()
        fastProbeTask = nil
        screenRecordingProbeInFlight = false
        hasSeededScreenRecording = false
        pendingScreenRecordingActivation = false
        confirmedScreenRecordingActive = false
        confirmedScreenRecordingSourceName = nil
        lastCamOrMicActiveAt = nil
        pendingScreenRecordingDeactivation = false
        lastNegativeStatusFingerprint = nil
        isDisplaySleeping = false
        cachedPIDBundles.removeAll(keepingCapacity: false)

        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        if let block = audioDevicesBlock {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(Self.audioSystemObj, &addr, DispatchQueue.main, block)
        }
        if let block = audioRunningBlock {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            for id in watchedAudioInputs { AudioObjectRemovePropertyListenerBlock(id, &addr, DispatchQueue.main, block) }
        }
        watchedAudioInputs.removeAll()
        audioDevicesBlock = nil
        audioRunningBlock = nil

        if let block = cmioDevicesBlock {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            CMIOObjectRemovePropertyListenerBlock(Self.cmioSystemObj, &addr, DispatchQueue.main, block)
        }
        if let block = cmioRunningBlock {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            for id in watchedCameras { CMIOObjectRemovePropertyListenerBlock(id, &addr, DispatchQueue.main, block) }
        }
        watchedCameras.removeAll()
        cmioDevicesBlock = nil
        cmioRunningBlock = nil
        tracker.reset()
    }

    private func scheduleEvaluation() {
        let gen = generation
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            // Debounce brief camera/mic probe blips on app launch.
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self, self.isRunning, self.generation == gen else { return }
            let hw = Self.readHardwareSnapshot()
            if hw.cameraActive || hw.microphoneActive {
                self.lastCamOrMicActiveAt = .now
            }
            let snap = Self.composeSnapshot(
                hw: hw,
                screenActive: self.confirmedScreenRecordingActive,
                screenSource: self.confirmedScreenRecordingSourceName
            )
            let notices = self.tracker.update(snap)
            self.onSnapshotChanged?(snap, notices)
        }
    }

    private func requestFastScreenRecordingCheck() {
        guard !isDisplaySleeping else { return }
        let gen = generation
        fastProbeTask?.cancel()
        fastProbeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.isRunning, self.generation == gen else { return }
            await self.performScreenRecordingProbe(
                isInitialBaseline: !self.hasSeededScreenRecording, generation: gen, forceProcessCommandScan: true
            )
        }
    }

    private func performScreenRecordingProbe(
        isInitialBaseline: Bool, generation gen: Int, forceProcessCommandScan: Bool = false
    ) async {
        guard isRunning, self.generation == gen, !screenRecordingProbeInFlight else { return }
        screenRecordingProbeInFlight = true
        defer { if self.generation == gen { screenRecordingProbeInFlight = false } }

        let hw = Self.readHardwareSnapshot()
        if hw.cameraActive || hw.microphoneActive {
            lastCamOrMicActiveAt = .now
        }

        let allowFallback: Bool
        if hw.cameraActive || hw.microphoneActive {
            allowFallback = false
        } else if let lastCamOrMicActiveAt {
            allowFallback = lastCamOrMicActiveAt.duration(to: .now) >= .seconds(3)
        } else {
            allowFallback = true
        }

        let origin = Self.targetDisplayOrigin()
        screenRecordingProbeCount &+= 1
        let isSafetyReconcile = screenRecordingProbeCount.isMultiple(of: 24)
        if confirmedScreenRecordingActive || pendingScreenRecordingActivation { lastNegativeStatusFingerprint = nil }
        let canShortCircuit = !isInitialBaseline && !forceProcessCommandScan
            && !confirmedScreenRecordingActive && !pendingScreenRecordingActivation && !isSafetyReconcile
        let cachedNegative = canShortCircuit ? lastNegativeStatusFingerprint : nil
        let shouldScanProcessCommands = isInitialBaseline || forceProcessCommandScan
            || confirmedScreenRecordingActive || isSafetyReconcile || screenRecordingProbeCount.isMultiple(of: 5)
        let pidBundles = cachedPIDBundles
        let axTrusted = AXIsProcessTrusted()

        let (result, fingerprint) = await Task.detached(priority: .utility) {
            Self.probeScreenRecordingOffMainThread(
                displayTopMinY: origin.y, displayMinX: origin.x, bundleIDsByPID: pidBundles,
                checkAXExtras: axTrusted, cameraActive: hw.cameraActive, microphoneActive: hw.microphoneActive,
                allowAudioVideoModuleFallback: allowFallback, scanProcessCommands: shouldScanProcessCommands,
                cachedNegativeFingerprint: cachedNegative
            )
        }.value

        guard isRunning, self.generation == gen else { return }

        let currentHW = Self.readHardwareSnapshot()
        if currentHW.cameraActive || currentHW.microphoneActive {
            lastCamOrMicActiveAt = .now
        }
        if currentHW.cameraActive != hw.cameraActive || currentHW.microphoneActive != hw.microphoneActive {
            lastNegativeStatusFingerprint = nil
            requestFastScreenRecordingCheck()
            return
        }

        if isInitialBaseline && !hasSeededScreenRecording {
            hasSeededScreenRecording = true
            confirmedScreenRecordingActive = result.isActive
            confirmedScreenRecordingSourceName = result.sourceName
            pendingScreenRecordingActivation = false
            pendingScreenRecordingDeactivation = false
            lastNegativeStatusFingerprint = result.isActive ? nil : fingerprint
            let snap = Self.composeSnapshot(
                hw: currentHW,
                screenActive: confirmedScreenRecordingActive,
                screenSource: confirmedScreenRecordingSourceName
            )
            let notices = tracker.update(snap).filter { $0.kind != .screenRecording }
            if confirmedScreenRecordingActive || !notices.isEmpty {
                onSnapshotChanged?(snap, notices)
            }
            return
        }

        let prevActive = confirmedScreenRecordingActive
        let prevSource = confirmedScreenRecordingSourceName

        if !confirmedScreenRecordingActive {
            pendingScreenRecordingDeactivation = false
            if result.isActive {
                if pendingScreenRecordingActivation {
                    pendingScreenRecordingActivation = false
                    confirmedScreenRecordingActive = true
                    confirmedScreenRecordingSourceName = result.sourceName
                } else {
                    pendingScreenRecordingActivation = true
                    screenRecordingConfirmTask?.cancel()
                    screenRecordingConfirmTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(700))
                        guard !Task.isCancelled, let self, self.isRunning, self.generation == gen else { return }
                        await self.performScreenRecordingProbe(
                            isInitialBaseline: false, generation: gen, forceProcessCommandScan: true
                        )
                    }
                }
            } else {
                pendingScreenRecordingActivation = false
                screenRecordingConfirmTask?.cancel()
                screenRecordingConfirmTask = nil
            }
        } else if result.isActive {
            pendingScreenRecordingDeactivation = false
            screenRecordingConfirmTask?.cancel()
            screenRecordingConfirmTask = nil
            confirmedScreenRecordingSourceName = result.sourceName
        } else if pendingScreenRecordingDeactivation {
            confirmedScreenRecordingActive = false
            confirmedScreenRecordingSourceName = nil
            pendingScreenRecordingActivation = false
            pendingScreenRecordingDeactivation = false
            screenRecordingConfirmTask = nil
        } else {
            pendingScreenRecordingDeactivation = true
            screenRecordingConfirmTask?.cancel()
            screenRecordingConfirmTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, let self, self.isRunning, self.generation == gen else { return }
                await self.performScreenRecordingProbe(
                    isInitialBaseline: false, generation: gen, forceProcessCommandScan: true
                )
            }
        }
        let clearNegative = result.isActive || confirmedScreenRecordingActive || pendingScreenRecordingActivation
        lastNegativeStatusFingerprint = clearNegative ? nil : fingerprint

        let snap = Self.composeSnapshot(
            hw: currentHW,
            screenActive: confirmedScreenRecordingActive,
            screenSource: confirmedScreenRecordingSourceName
        )
        let notices = tracker.update(snap)
        if !notices.isEmpty || prevActive != confirmedScreenRecordingActive || prevSource != confirmedScreenRecordingSourceName {
            onSnapshotChanged?(snap, notices)
        }
    }

    nonisolated private static func isScreenCaptureRelatedApp(bundleID: String, name: String) -> Bool {
        bundleID == "com.apple.screencaptureui" || bundleID == "com.apple.screensharing.menuextra"
            || bundleID == "com.apple.screensharingagent" || name == "screencaptureui" || name == "screencapture"
            || name == "ssmenuagent" || name == "screensharingagent" || name == "screen sharing"
    }

    private static func targetDisplayOrigin() -> CGPoint {
        let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if let num = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            let bounds = CGDisplayBounds(CGDirectDisplayID(num.uint32Value))
            return bounds.origin
        }
        return CGDisplayBounds(CGMainDisplayID()).origin
    }

    private static func composeSnapshot(
        hw: HardwareSnapshot,
        screenActive: Bool,
        screenSource: String?
    ) -> PrivacySensorSnapshot {
        PrivacySensorSnapshot(
            cameraActive: hw.cameraActive,
            cameraDeviceName: hw.cameraDeviceName,
            microphoneActive: hw.microphoneActive,
            microphoneDeviceName: hw.microphoneDeviceName,
            screenRecordingActive: screenActive,
            screenRecordingSourceName: screenSource
        )
    }

    nonisolated private static func roundedCoord(_ value: CGFloat) -> Int {
        value.isFinite && abs(value) < 1_000_000 ? Int(value.rounded()) : 0
    }

    nonisolated private static func probeScreenRecordingOffMainThread(
        displayTopMinY: Double, displayMinX: Double, bundleIDsByPID: [pid_t: String],
        checkAXExtras: Bool, cameraActive: Bool, microphoneActive: Bool,
        allowAudioVideoModuleFallback: Bool, scanProcessCommands: Bool,
        cachedNegativeFingerprint: StatusBarFingerprint?
    ) -> (ScreenRecordingDetectionResult, StatusBarFingerprint) {
        var statusWindows: [ScreenRecordingWindowSample] = []
        if let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) {
            statusWindows.reserveCapacity(24)
            // Filter by layer before bridging fields from unrelated windows into Swift.
            for case let dict as NSDictionary in rawList as NSArray {
                guard let layer = dict[kCGWindowLayer as String] as? Int,
                      layer == MenuBarOverflowPlanner.statusWindowLayer,
                      let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                    continue
                }
                let ownerPID = (dict[kCGWindowOwnerPID as String] as? Int32) ?? 0
                let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
                let windowTitle = (dict[kCGWindowName as String] as? String) ?? ""
                let isOnscreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false
                statusWindows.append(ScreenRecordingWindowSample(
                    ownerName: ownerName, bundleID: bundleIDsByPID[ownerPID], windowTitle: windowTitle,
                    bounds: bounds, isOnscreen: isOnscreen, layer: layer
                ))
            }
        }

        let currentFingerprint = StatusBarFingerprint(
            windows: statusWindows.map { win in
                StatusBarFingerprint.WindowEntry(
                    ownerName: win.ownerName, bundleID: win.bundleID ?? "", windowTitle: win.windowTitle,
                    minX: roundedCoord(win.bounds.minX), minY: roundedCoord(win.bounds.minY),
                    width: roundedCoord(win.bounds.width), height: roundedCoord(win.bounds.height),
                    isOnscreen: win.isOnscreen
                )
            }.sorted { a, b in
                let lhs = (a.minX, a.minY, a.width, a.height, a.ownerName, a.bundleID)
                let rhs = (b.minX, b.minY, b.width, b.height, b.ownerName, b.bundleID)
                return lhs != rhs ? lhs < rhs : (a.windowTitle, a.isOnscreen ? 1 : 0) < (b.windowTitle, b.isOnscreen ? 1 : 0)
            },
            cameraActive: cameraActive, microphoneActive: microphoneActive,
            allowAudioVideoModuleFallback: allowAudioVideoModuleFallback, checkAXExtras: checkAXExtras
        )

        let hasWindowCandidate = statusWindows.contains { window in
            guard window.isOnscreen, window.layer == MenuBarOverflowPlanner.statusWindowLayer,
                  window.bounds.height >= 14.0, window.bounds.height <= 48.0,
                  window.bounds.width >= 12.0, window.bounds.width <= 220.0,
                  Double(window.bounds.minY) >= displayTopMinY - 6.0,
                  Double(window.bounds.minY) <= displayTopMinY + 12.0 else { return false }
            let owner = window.ownerName.lowercased()
            let bundleID = window.bundleID?.lowercased() ?? ""
            if isScreenCaptureRelatedApp(bundleID: bundleID, name: owner) { return true }
            let isControlCenter = bundleID == "com.apple.controlcenter" || owner.contains("controlcenter")
                || owner.contains("control center") || owner.contains("控制中心")
            guard isControlCenter else { return false }
            let title = window.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !title.isEmpty, !title.contains("screenmirroring") else { return false }
            if allowAudioVideoModuleFallback, !cameraActive, !microphoneActive,
               title == "audiovideomodule" || title.hasPrefix("audiovideomodule-") || title.hasPrefix("audiovideomodule.") {
                return true
            }
            return ["screen", "capture", "record", "录制", "屏幕"].contains { title.contains($0) }
        }
        let fingerprintUnchanged = !hasWindowCandidate && cachedNegativeFingerprint == currentFingerprint
        if fingerprintUnchanged && !scanProcessCommands {
            return (ScreenRecordingDetectionResult(isActive: false, sourceName: nil), currentFingerprint)
        }
        let axExtras = (!fingerprintUnchanged && checkAXExtras)
            ? readControlCenterAXExtras(bundleIDsByPID: bundleIDsByPID)
            : []
        let cliCommands = (scanProcessCommands || hasWindowCandidate)
            ? ProcessMonitor.commandLines(matchingProcessNames: ["screencapture"])
            : []

        let detection = ScreenRecordingDetector.detect(
            statusWindows: statusWindows, displayTopMinY: displayTopMinY, displayMinX: displayMinX,
            controlCenterAXExtras: axExtras, screencaptureCommandLines: cliCommands, cameraActive: cameraActive,
            microphoneActive: microphoneActive, allowAudioVideoModuleFallback: allowAudioVideoModuleFallback
        )
        return (detection, currentFingerprint)
    }

    nonisolated private static func readControlCenterAXExtras(bundleIDsByPID: [pid_t: String]) -> [ScreenRecordingAXExtraSample] {
        guard let ccPID = bundleIDsByPID.first(where: { $0.value.lowercased() == "com.apple.controlcenter" })?.key else {
            return []
        }
        let appEl = AXUIElementCreateApplication(ccPID)
        AXUIElementSetMessagingTimeout(appEl, 0.03)

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXExtrasMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = menuBarRef else {
            return []
        }
        let menuBarEl = menuBar as! AXUIElement
        AXUIElementSetMessagingTimeout(menuBarEl, 0.03)

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBarEl, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return []
        }

        func attrString(_ el: AXUIElement, _ attr: String) -> String {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
                  let s = ref as? String else { return "" }
            return s
        }

        var samples: [ScreenRecordingAXExtraSample] = []
        samples.reserveCapacity(children.count)
        for child in children {
            AXUIElementSetMessagingTimeout(child, 0.03)
            if attrString(child, kAXRoleAttribute as String) == kAXPopoverRole as String { continue }
            samples.append(ScreenRecordingAXExtraSample(
                identifier: attrString(child, kAXIdentifierAttribute as String),
                description: attrString(child, kAXDescriptionAttribute as String),
                title: attrString(child, kAXTitleAttribute as String)
            ))
        }
        return samples
    }

    private func rebindAudioInputListeners() {
        guard let block = audioRunningBlock else { return }
        let desired = Set(Self.audioInputDeviceIDs())
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for old in watchedAudioInputs.subtracting(desired) {
            AudioObjectRemovePropertyListenerBlock(old, &addr, DispatchQueue.main, block)
        }
        var active = watchedAudioInputs.intersection(desired)
        for added in desired.subtracting(watchedAudioInputs) {
            if AudioObjectHasProperty(added, &addr),
               AudioObjectAddPropertyListenerBlock(added, &addr, DispatchQueue.main, block) == noErr {
                active.insert(added)
            }
        }
        watchedAudioInputs = active
    }

    private func rebindCameraListeners() {
        guard let block = cmioRunningBlock else { return }
        let desired = Set(Self.cameraDeviceIDs())
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
        )
        for old in watchedCameras.subtracting(desired) {
            CMIOObjectRemovePropertyListenerBlock(old, &addr, DispatchQueue.main, block)
        }
        var active = watchedCameras.intersection(desired)
        for added in desired.subtracting(watchedCameras) {
            if CMIOObjectHasProperty(added, &addr),
               CMIOObjectAddPropertyListenerBlock(added, &addr, DispatchQueue.main, block) == noErr {
                active.insert(added)
            }
        }
        watchedCameras = active
    }

    private static func readHardwareSnapshot() -> HardwareSnapshot {
        var activeMicName: String?
        var micRunning = false
        for id in audioInputDeviceIDs() {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &running) == noErr, running != 0 {
                micRunning = true
                activeMicName = audioDeviceName(id)
                break
            }
        }

        var activeCamName: String?
        var camRunning = false
        for id in cameraDeviceIDs() {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
            )
            var running: UInt32 = 0
            var used: UInt32 = 0
            let size = UInt32(MemoryLayout<UInt32>.size)
            if CMIOObjectGetPropertyData(id, &addr, 0, nil, size, &used, &running) == noErr, running != 0 {
                camRunning = true
                activeCamName = cameraDeviceName(id)
                break
            }
        }

        return HardwareSnapshot(
            cameraActive: camRunning,
            cameraDeviceName: activeCamName,
            microphoneActive: micRunning,
            microphoneDeviceName: activeMicName
        )
    }

    private static func audioInputDeviceIDs() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(audioSystemObj, &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var devices = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(audioSystemObj, &addr, 0, nil, &size, &devices) == noErr else {
            return []
        }
        return devices.filter { id in
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &streamAddr, 0, nil, &streamSize) == noErr && streamSize > 0
        }
    }

    private static func audioDeviceName(_ id: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr,
              let cf = name?.takeRetainedValue() else { return nil }
        return (cf as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cameraDeviceIDs() -> [CMIODeviceID] {
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(cmioSystemObj, &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<CMIODeviceID>.size
        var devices = [CMIODeviceID](repeating: 0, count: count)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(cmioSystemObj, &addr, 0, nil, size, &used, &devices) == noErr else {
            return []
        }
        return devices
    }

    private static func cameraDeviceName(_ id: CMIODeviceID) -> String? {
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOObjectPropertyName),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var name: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(id, &addr, 0, nil, size, &used, &name) == noErr,
              let cf = name?.takeRetainedValue() else { return nil }
        return (cf as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
