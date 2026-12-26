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

    private struct StatusBarFingerprint: Equatable, Sendable {
        struct WindowEntry: Equatable, Sendable {
            let ownerName: String, bundleID: String, windowTitle: String
            let minX: Int, minY: Int, width: Int, height: Int, isOnscreen: Bool
        }
        let windows: [WindowEntry]
        let cameraActive: Bool, microphoneActive: Bool, allowAudioVideoModuleFallback: Bool, checkAXExtras: Bool
    }

    private var hardware = PrivacyHardwareCache()
    private var observingAudioDevices = false
    private var observingCameraDevices = false
    private var isRunning = false
    private var generation = 0
    private var tracker = PrivacySensorTracker()
    private var debounceTask: Task<Void, Never>?
    private var screenRecordingTask: Task<Void, Never>?
    private var screenRecordingConfirmTask: Task<Void, Never>?
    private var fastProbeTask: Task<Void, Never>?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var isDisplaySleeping = false
    private var sleepGeneration = 0
    private var needsFastProbe = false
    private var cachedPIDBundles: [pid_t: String] = [:]
    private var screenRecordingProbeCount: UInt64 = 0

    private var screenRecordingProbeInFlight = false
    private var hasSeededScreenRecording = false
    private var confirmedScreenRecordingActive = false
    private var hasScreenRecordingWindowCandidate = false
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
        hardware = PrivacyHardwareCache()
        confirmedScreenRecordingActive = false
        hasScreenRecordingWindowCandidate = false
        confirmedScreenRecordingSourceName = nil
        pendingScreenRecordingActivation = false
        pendingScreenRecordingDeactivation = false
        lastNegativeStatusFingerprint = nil
        isDisplaySleeping = CGDisplayIsAsleep(CGMainDisplayID()) != 0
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
                self.scheduleEvaluation()
            }
        }
        audioRunningBlock = audioDevicesBlock
        cmioDevicesBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                self.scheduleEvaluation()
            }
        }
        cmioRunningBlock = cmioDevicesBlock

        if let block = audioDevicesBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            observingAudioDevices = AudioObjectAddPropertyListenerBlock(Self.audioSystemObj, &addr, DispatchQueue.main, block) == noErr
        }
        if let block = cmioDevicesBlock {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            observingCameraDevices = CMIOObjectAddPropertyListenerBlock(Self.cmioSystemObj, &addr, DispatchQueue.main, block) == noErr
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
        let sleepEvents = [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification]
        for name in sleepEvents + [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isRunning, self.generation == gen else { return }
                    // System wake can be dark. A screen wake is itself the display transition.
                    let darkWake = name == NSWorkspace.didWakeNotification && CGDisplayIsAsleep(CGMainDisplayID()) != 0
                    let asleep = sleepEvents.contains(name) || darkWake
                    guard self.isDisplaySleeping != asleep else { return }
                    self.isDisplaySleeping = asleep
                    if asleep {
                        self.sleepGeneration &+= 1
                        self.needsFastProbe = false
                        self.fastProbeTask?.cancel()
                        self.screenRecordingConfirmTask?.cancel()
                    } else {
                        self.lastNegativeStatusFingerprint = nil
                        self.requestFastScreenRecordingCheck()
                    }
                }
            })
        }

        // Seed active indicators silently, then reuse the snapshot in the initial screen probe.
        refreshHardware()
        let baseline = hardware.sample
        _ = tracker.update(baseline)
        onSnapshotChanged?(baseline, [])

        screenRecordingTask = Task { [weak self] in
            guard let self, self.isRunning, self.generation == gen else { return }
            await self.performScreenRecordingProbe(generation: gen)
            while !Task.isCancelled {
                let hasCaptureApp = self.cachedPIDBundles.values.contains {
                    Self.isScreenCaptureRelatedApp(bundleID: $0.lowercased(), name: "")
                }
                let idle = !self.confirmedScreenRecordingActive && !self.pendingScreenRecordingActivation
                    && !self.hasScreenRecordingWindowCandidate && !hasCaptureApp
                try? await Task.sleep(for: .milliseconds(idle ? 5000 : 2500))
                guard !Task.isCancelled, self.isRunning, self.generation == gen else { return }
                await self.performScreenRecordingProbe(generation: gen)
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
        needsFastProbe = false
        screenRecordingProbeInFlight = false
        hasSeededScreenRecording = false
        pendingScreenRecordingActivation = false
        confirmedScreenRecordingActive = false
        hasScreenRecordingWindowCandidate = false
        confirmedScreenRecordingSourceName = nil
        hardware = PrivacyHardwareCache()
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
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(Self.audioSystemObj, &addr, DispatchQueue.main, block)
        }
        if let block = audioRunningBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            for id in watchedAudioInputs {
                AudioObjectRemovePropertyListenerBlock(id, &addr, DispatchQueue.main, block)
            }
        }
        watchedAudioInputs.removeAll()
        audioDevicesBlock = nil
        audioRunningBlock = nil

        if let block = cmioDevicesBlock {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            CMIOObjectRemovePropertyListenerBlock(Self.cmioSystemObj, &addr, DispatchQueue.main, block)
        }
        if let block = cmioRunningBlock {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
            )
            for id in watchedCameras {
                CMIOObjectRemovePropertyListenerBlock(id, &addr, DispatchQueue.main, block)
            }
        }
        watchedCameras.removeAll()
        cmioDevicesBlock = nil
        cmioRunningBlock = nil
        tracker.reset()
    }

    private func scheduleEvaluation() {
        hardware.deviceChanged()
        let gen = generation
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            // Debounce brief camera/mic probe blips on app launch.
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self, self.isRunning, self.generation == gen else { return }
            let previous = self.hardware.sample
            self.refreshHardware()
            guard previous != self.hardware.sample else { return }
            let snap = self.currentSnapshot()
            let notices = self.tracker.update(snap)
            self.onSnapshotChanged?(snap, notices)
        }
    }

    private func requestFastScreenRecordingCheck() {
        guard !isDisplaySleeping else { return }
        needsFastProbe = true
        guard !screenRecordingProbeInFlight else { return }
        let gen = generation
        fastProbeTask?.cancel()
        fastProbeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.needsFastProbe else { return }
            await self.performScreenRecordingProbe(generation: gen)
        }
    }

    private func scheduleScreenRecordingConfirmation(generation gen: Int) {
        screenRecordingConfirmTask?.cancel()
        screenRecordingConfirmTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, self.generation == gen, !self.isDisplaySleeping else { return }
            self.needsFastProbe = true
            await self.performScreenRecordingProbe(generation: gen)
        }
    }

    private func performScreenRecordingProbe(generation gen: Int) async {
        guard isRunning, self.generation == gen, !isDisplaySleeping, !screenRecordingProbeInFlight else { return }
        let startingSleepGeneration = sleepGeneration
        let forceProcessCommandScan = needsFastProbe
        needsFastProbe = false
        screenRecordingProbeInFlight = true
        defer {
            if self.generation == gen {
                screenRecordingProbeInFlight = false
                if needsFastProbe { requestFastScreenRecordingCheck() }
            }
        }

        if hardware.needsReconciliation() { refreshHardware() }
        let hw = hardware.sample
        let revision = hardware.revision
        let allowFallback = hardware.allowsAudioVideoFallback()
        let isInitialBaseline = !hasSeededScreenRecording
        let origin = Self.targetDisplayOrigin()
        screenRecordingProbeCount &+= 1
        let isSafetyReconcile = screenRecordingProbeCount.isMultiple(of: 24)
        if confirmedScreenRecordingActive || pendingScreenRecordingActivation { lastNegativeStatusFingerprint = nil }
        let canShortCircuit = !isInitialBaseline && !forceProcessCommandScan
            && !confirmedScreenRecordingActive && !pendingScreenRecordingActivation && !isSafetyReconcile
        let cachedNegative = canShortCircuit ? lastNegativeStatusFingerprint : nil
        let shouldScanProcessCommands = isInitialBaseline || forceProcessCommandScan
            || confirmedScreenRecordingActive || isSafetyReconcile || screenRecordingProbeCount.isMultiple(of: 4)
        let pidBundles = cachedPIDBundles
        let axTrusted = AXIsProcessTrusted()

        let (result, fingerprint, hasWindowCandidate) = await Task.detached(priority: .utility) {
            Self.probeScreenRecordingOffMainThread(
                displayTopMinY: origin.y, displayMinX: origin.x, bundleIDsByPID: pidBundles,
                checkAXExtras: axTrusted, cameraActive: hw.cameraActive, microphoneActive: hw.microphoneActive,
                allowAudioVideoModuleFallback: allowFallback, scanProcessCommands: shouldScanProcessCommands,
                cachedNegativeFingerprint: cachedNegative
            )
        }.value

        guard isRunning, self.generation == gen, !isDisplaySleeping, sleepGeneration == startingSleepGeneration else { return }

        guard revision == hardware.revision else {
            // The detached probe may have attributed a camera or mic indicator to recording.
            lastNegativeStatusFingerprint = nil
            requestFastScreenRecordingCheck()
            return
        }
        hasScreenRecordingWindowCandidate = hasWindowCandidate
        if isInitialBaseline {
            hasSeededScreenRecording = true
            confirmedScreenRecordingActive = result.isActive
            confirmedScreenRecordingSourceName = result.sourceName
            pendingScreenRecordingActivation = false
            pendingScreenRecordingDeactivation = false
            lastNegativeStatusFingerprint = result.isActive ? nil : fingerprint
            let snap = currentSnapshot()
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
                    scheduleScreenRecordingConfirmation(generation: gen)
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
            scheduleScreenRecordingConfirmation(generation: gen)
        }
        let clearNegative = result.isActive || confirmedScreenRecordingActive || pendingScreenRecordingActivation
        lastNegativeStatusFingerprint = clearNegative ? nil : fingerprint

        let snap = currentSnapshot()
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

    private func currentSnapshot() -> PrivacySensorSnapshot {
        let hw = hardware.sample
        return PrivacySensorSnapshot(
            cameraActive: hw.cameraActive,
            cameraDeviceName: hw.cameraDeviceName,
            microphoneActive: hw.microphoneActive,
            microphoneDeviceName: hw.microphoneDeviceName,
            screenRecordingActive: confirmedScreenRecordingActive,
            screenRecordingSourceName: confirmedScreenRecordingSourceName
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
    ) -> (ScreenRecordingDetectionResult, StatusBarFingerprint, Bool) {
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
            return (ScreenRecordingDetectionResult(isActive: false, sourceName: nil), currentFingerprint, hasWindowCandidate)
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
        return (detection, currentFingerprint, hasWindowCandidate)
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

    private func rebindAudioInputListeners(_ desired: Set<AudioObjectID>) {
        guard let block = audioRunningBlock else { return }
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

    private func rebindCameraListeners(_ desired: Set<CMIODeviceID>) {
        guard let block = cmioRunningBlock else { return }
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

    private func refreshHardware() {
        let inputs = Self.audioInputDeviceIDs()
        let cameras = Self.cameraDeviceIDs()
        rebindAudioInputListeners(Set(inputs))
        rebindCameraListeners(Set(cameras))
        let complete = observingAudioDevices && observingCameraDevices
            && watchedAudioInputs.count == inputs.count && watchedCameras.count == cameras.count
        let sample = Self.readHardwareSnapshot(inputs: inputs, cameras: cameras)
        hardware.record(sample, listenersComplete: complete)
    }

    private static func readHardwareSnapshot(inputs: [AudioObjectID], cameras: [CMIODeviceID]) -> PrivacySensorSnapshot {
        var activeMicName: String?
        var micRunning = false
        for id in inputs {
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
        for id in cameras {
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

        return PrivacySensorSnapshot(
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
