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

// MARK: - CoreAudio Zero-Polling Volume & Mute Monitor

/// Event-driven default-output volume & mute observer using CoreAudio property listeners.
/// Requires zero system permissions and zero background polling.
@MainActor
final class NotchVolumeMonitor {
    var onVolumeChanged: ((NotchVolumeState) -> Void)?

    private struct WatchedProperty: Hashable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let element: AudioObjectPropertyElement

        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        }
    }

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)
    private static let defaultOutputProperty = WatchedProperty(
        object: systemObject,
        selector: kAudioHardwarePropertyDefaultOutputDevice,
        scope: kAudioObjectPropertyScopeGlobal,
        element: kAudioObjectPropertyElementMain
    )

    private var isRunning = false
    private var generation = 0
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var watched: Set<WatchedProperty> = []
    private var activeDeviceID: AudioObjectID = kAudioObjectUnknown
    private var lastState: NotchVolumeState?
    private var suppressUntil: ContinuousClock.Instant?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        generation &+= 1
        let gen = generation
        listenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                self.handleAudioPropertyChange()
            }
        }
        rebindToCurrentDefaultOutput(isBaseline: true)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        generation &+= 1
        updateRegistrations(to: [])
        listenerBlock = nil
        activeDeviceID = kAudioObjectUnknown
        lastState = nil
        suppressUntil = nil
    }

    private func handleAudioPropertyChange() {
        let currentDefault = Self.readDefaultOutputDeviceID()
        if currentDefault != activeDeviceID {
            // Suppress transient volume jump when switching output routes (e.g. AirPods connect).
            suppressUntil = ContinuousClock.now.advanced(by: .milliseconds(450))
            rebindToCurrentDefaultOutput(isBaseline: true)
            return
        }
        guard let next = readCurrentVolumeState(for: activeDeviceID) else { return }
        guard let previous = lastState else {
            lastState = next
            return
        }
        guard next.hasMeaningfulChange(from: previous) else { return }
        lastState = next
        if let suppressUntil, ContinuousClock.now < suppressUntil {
            return
        }
        onVolumeChanged?(next)
    }

    private func rebindToCurrentDefaultOutput(isBaseline: Bool) {
        let deviceID = Self.readDefaultOutputDeviceID()
        activeDeviceID = deviceID

        var desired: Set<WatchedProperty> = [Self.defaultOutputProperty]
        if deviceID != kAudioObjectUnknown {
            let outputScope = kAudioDevicePropertyScopeOutput
            let candidates: [WatchedProperty] = [
                WatchedProperty(object: deviceID, selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: outputScope, element: kAudioObjectPropertyElementMain),
                WatchedProperty(object: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: outputScope, element: kAudioObjectPropertyElementMain),
                WatchedProperty(object: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: outputScope, element: 1),
                WatchedProperty(object: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: outputScope, element: 2),
                WatchedProperty(object: deviceID, selector: kAudioDevicePropertyMute, scope: outputScope, element: kAudioObjectPropertyElementMain),
                WatchedProperty(object: deviceID, selector: kAudioDevicePropertyMute, scope: outputScope, element: 1)
            ]
            for prop in candidates {
                var addr = prop.address
                if AudioObjectHasProperty(prop.object, &addr) {
                    desired.insert(prop)
                }
            }
        }
        updateRegistrations(to: desired)
        if isBaseline, deviceID != kAudioObjectUnknown {
            lastState = readCurrentVolumeState(for: deviceID)
        }
    }

    private func updateRegistrations(to desired: Set<WatchedProperty>) {
        guard let block = listenerBlock else {
            watched.removeAll()
            return
        }
        for old in watched.subtracting(desired) {
            var addr = old.address
            AudioObjectRemovePropertyListenerBlock(old.object, &addr, DispatchQueue.main, block)
        }
        var active = watched.intersection(desired)
        for added in desired.subtracting(watched) {
            var addr = added.address
            if AudioObjectAddPropertyListenerBlock(added.object, &addr, DispatchQueue.main, block) == noErr {
                active.insert(added)
            }
        }
        watched = active
    }

    private static func readDefaultOutputDeviceID() -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = defaultOutputProperty.address
        let status = AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : AudioObjectID(kAudioObjectUnknown)
    }

    private func readCurrentVolumeState(for deviceID: AudioObjectID) -> NotchVolumeState? {
        guard deviceID != kAudioObjectUnknown else { return nil }
        let level = Self.readVolumeScalar(deviceID: deviceID)
        let muted = Self.readMuteState(deviceID: deviceID)
        guard level != nil || muted != nil else { return nil }
        return NotchVolumeState(
            level: level ?? (lastState?.level ?? 0),
            isMuted: muted ?? false,
            deviceName: Self.readDeviceName(deviceID: deviceID)
        )
    }

    private static func readVolumeScalar(deviceID: AudioObjectID) -> Double? {
        let outputScope = kAudioDevicePropertyScopeOutput
        let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain)
        ]
        for (selector, element) in selectors {
            if let value = readFloat32(deviceID: deviceID, selector: selector, scope: outputScope, element: element) {
                return Double(value)
            }
        }
        let ch1 = readFloat32(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: outputScope, element: 1)
        let ch2 = readFloat32(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: outputScope, element: 2)
        switch (ch1, ch2) {
        case let (a?, b?): return Double((a + b) * 0.5)
        case let (a?, nil): return Double(a)
        case let (nil, b?): return Double(b)
        case (nil, nil): return nil
        }
    }

    private static func readFloat32(
        deviceID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Float32? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func readMuteState(deviceID: AudioObjectID) -> Bool? {
        let outputScope = kAudioDevicePropertyScopeOutput
        for element in [kAudioObjectPropertyElementMain, AudioObjectPropertyElement(1)] {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: outputScope, mElement: element)
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted) == noErr {
                return muted != 0
            }
        }
        return nil
    }

    private static func readDeviceName(deviceID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &name) == noErr,
              let cfName = name?.takeRetainedValue() else {
            return nil
        }
        return cfName as String
    }
}

// MARK: - Network.framework Zero-Polling Path & Personal Hotspot Monitor

/// Debounced event-driven network & iPhone Personal Hotspot monitor using Apple's `NWPathMonitor`.
@MainActor
final class NotchNetworkMonitor {
    var onTransition: ((NetworkTransitionNotice) -> Void)?

    private var monitor: NWPathMonitor?
    private var tracker = NetworkTransitionTracker()
    private var hasReceivedBaseline = false
    private var debounceTask: Task<Void, Never>?
    private var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        hasReceivedBaseline = false
        tracker = NetworkTransitionTracker()

        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let iface: NetworkInterfaceKind = if path.usesInterfaceType(.wiredEthernet) {
                .wiredEthernet
            } else if path.usesInterfaceType(.cellular) {
                .cellularHotspot
            } else if path.usesInterfaceType(.wifi) {
                .wifi
            } else {
                .other
            }
            let snapshot = NetworkPathSnapshot(
                isSatisfied: path.status == .satisfied,
                isExpensive: path.isExpensive,
                interface: iface
            )
            Task { @MainActor [weak self] in
                self?.handleSnapshot(snapshot)
            }
        }
        let queue = DispatchQueue(label: "com.leeinx.saum.networkMonitor", qos: .utility)
        pathMonitor.start(queue: queue)
        self.monitor = pathMonitor
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        debounceTask?.cancel()
        debounceTask = nil
        monitor?.cancel()
        monitor = nil
        hasReceivedBaseline = false
        tracker = NetworkTransitionTracker()
    }

    private func handleSnapshot(_ snapshot: NetworkPathSnapshot) {
        guard isRunning else { return }
        if !hasReceivedBaseline {
            hasReceivedBaseline = true
            _ = tracker.update(snapshot)
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            // Debounce brief wake/roaming transitions so transient dropouts never spam the Notch Island.
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            if let notice = self.tracker.update(snapshot) {
                self.onTransition?(notice)
            }
        }
    }
}

// MARK: - IOKit HID Zero-Polling Bluetooth Peripheral Monitor (Keyboard / Mouse / Trackpad / Gamepad)

/// Pure event-driven IOHIDManager monitor for wireless Bluetooth keyboards, mice, trackpads, and controllers.
@MainActor
final class NotchBluetoothHIDMonitor {
    static let log = Logger(subsystem: "com.leeinx.saum", category: "NotchBluetoothHID")

    var onNotice: ((BluetoothPeripheralNotice) -> Void)?

    private var manager: IOHIDManager?
    private var tracker = BluetoothPeripheralTracker()
    private var deviceIDByObject: [ObjectIdentifier: String] = [:]
    private var delayedTasks: [String: Task<Void, Never>] = [:]
    private var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        tracker = BluetoothPeripheralTracker()
        deviceIDByObject.removeAll()

        let hidManager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let criteria: [[String: Any]] = [
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_GamePad],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Joystick],
            [kIOHIDDeviceUsagePageKey: kHIDPage_Digitizer, kIOHIDDeviceUsageKey: kHIDUsage_Dig_TouchPad]
        ]
        IOHIDManagerSetDeviceMatchingMultiple(hidManager, criteria as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(hidManager, { ctx, _, _, device in
            guard let ctx else { return }
            let monitor = Unmanaged<NotchBluetoothHIDMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.handleDeviceMatched(device)
            }
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(hidManager, { ctx, _, _, device in
            guard let ctx else { return }
            let monitor = Unmanaged<NotchBluetoothHIDMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.handleDeviceRemoved(device)
            }
        }, context)

        IOHIDManagerScheduleWithRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let openResult = IOHIDManagerOpen(hidManager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            Self.log.notice("IOHIDManagerOpen returned \(openResult)")
        }

        // Seed currently attached wireless HID devices silently before emitting live transitions.
        var initialDevices: [BluetoothPeripheralDevice] = []
        if let cfSet = IOHIDManagerCopyDevices(hidManager) as? Set<IOHIDDevice> {
            for device in cfSet {
                if let parsed = Self.parseBluetoothHIDDevice(device) {
                    deviceIDByObject[ObjectIdentifier(device)] = parsed.id
                    initialDevices.append(parsed)
                }
            }
        }
        tracker.seedBaseline(initialDevices)
        self.manager = hidManager
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for task in delayedTasks.values { task.cancel() }
        delayedTasks.removeAll()
        if let hidManager = manager {
            IOHIDManagerRegisterDeviceMatchingCallback(hidManager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(hidManager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(hidManager, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        deviceIDByObject.removeAll()
        tracker = BluetoothPeripheralTracker()
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        guard isRunning, let parsed = Self.parseBluetoothHIDDevice(device) else { return }
        deviceIDByObject[ObjectIdentifier(device)] = parsed.id
        delayedTasks.removeValue(forKey: parsed.id)?.cancel()

        // Wait briefly if battery metadata isn't populated on the initial HID attach frame.
        if parsed.batteryPercent != nil {
            if let notice = tracker.deviceConnected(parsed) {
                onNotice?(notice)
            }
            return
        }
        let deviceID = parsed.id
        delayedTasks[deviceID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.delayedTasks.removeValue(forKey: deviceID)
            let refreshed = Self.parseBluetoothHIDDevice(device) ?? parsed
            if let notice = self.tracker.deviceConnected(refreshed) {
                self.onNotice?(notice)
            }
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        guard isRunning else { return }
        let objID = ObjectIdentifier(device)
        let id = deviceIDByObject.removeValue(forKey: objID) ?? Self.parseBluetoothHIDDevice(device)?.id
        guard let id else { return }
        delayedTasks.removeValue(forKey: id)?.cancel()
        if let notice = tracker.deviceDisconnected(id: id) {
            onNotice?(notice)
        }
    }

    private static func parseBluetoothHIDDevice(_ device: IOHIDDevice) -> BluetoothPeripheralDevice? {
        let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? "").lowercased()
        guard transport.contains("bluetooth") else { return nil }

        let product = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
        let usage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue ?? 0

        guard let kind = BluetoothPeripheralKind.classify(usagePage: usagePage, usage: usage, productName: product) else {
            return nil
        }

        let serial = (IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let uniqueID = (serial?.isEmpty == false) ? serial! : "\(kind.rawValue):\(product.lowercased())"
        let battery = readBatteryPercent(for: device)
        return BluetoothPeripheralDevice(id: uniqueID, name: product, kind: kind, batteryPercent: battery)
    }

    private static func readBatteryPercent(for device: IOHIDDevice) -> Int? {
        let service = IOHIDDeviceGetService(device)
        guard service != 0 else { return nil }
        if let prop = IORegistryEntrySearchCFProperty(
            service,
            kIOServicePlane,
            "BatteryPercent" as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        ) as? NSNumber {
            let value = prop.intValue
            if (0...100).contains(value) { return value }
        }
        return nil
    }
}

// MARK: - DisplayServices Zero-Polling Display Brightness Monitor

/// Event-driven display brightness observer using macOS `DisplayServices` change callbacks.
/// Requires zero system permissions and zero background polling; filters ambient auto-brightness drift.
@MainActor
final class NotchBrightnessMonitor {
    var onBrightnessChanged: ((NotchVolumeState) -> Void)?

    private enum DisplayServicesAPI {
        typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        typealias CallbackFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
        typealias RegisterFn = @convention(c) (CGDirectDisplayID, UnsafeMutableRawPointer?, CallbackFn) -> Int32
        typealias UnregisterFn = @convention(c) (CGDirectDisplayID, UnsafeMutableRawPointer?) -> Int32

        private nonisolated(unsafe) static let handle: UnsafeMutableRawPointer? = dlopen(
            "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
            RTLD_LAZY
        )

        nonisolated static let getBrightness: GetBrightnessFn? = {
            guard let h = handle, let sym = dlsym(h, "DisplayServicesGetBrightness") else { return nil }
            return unsafeBitCast(sym, to: GetBrightnessFn.self)
        }()

        nonisolated static let registerNotifications: RegisterFn? = {
            guard let h = handle, let sym = dlsym(h, "DisplayServicesRegisterForBrightnessChangeNotifications") else { return nil }
            return unsafeBitCast(sym, to: RegisterFn.self)
        }()

        nonisolated static let unregisterNotifications: UnregisterFn? = {
            guard let h = handle, let sym = dlsym(h, "DisplayServicesUnregisterForBrightnessChangeNotifications") else { return nil }
            return unsafeBitCast(sym, to: UnregisterFn.self)
        }()

        nonisolated static func read(displayID: CGDirectDisplayID) -> Double? {
            guard let fn = getBrightness else { return nil }
            var value: Float = -1
            guard fn(displayID, &value) == 0, value.isFinite, value >= 0 else { return nil }
            return Double(min(max(value, 0), 1))
        }
    }

    private var isRunning = false
    private var watchedDisplayID: CGDirectDisplayID?
    private var filter = BrightnessChangeFilter()
    private var screenObserver: NSObjectProtocol?

    func start() {
        guard !isRunning else { return }
        guard DisplayServicesAPI.registerNotifications != nil, DisplayServicesAPI.getBrightness != nil else { return }
        isRunning = true
        rebindToBuiltInOrMainDisplay()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rebindToBuiltInOrMainDisplay()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        unregisterCurrentDisplay()
        filter.reset()
    }

    private func targetDisplayID() -> CGDirectDisplayID {
        if let builtIn = NSScreen.screens.first(where: { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(CGDirectDisplayID(num.uint32Value)) != 0
        }), let num = builtIn.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDirectDisplayID(num.uint32Value)
        }
        return CGMainDisplayID()
    }

    private func rebindToBuiltInOrMainDisplay() {
        guard isRunning else { return }
        let nextID = targetDisplayID()
        if watchedDisplayID == nextID { return }
        unregisterCurrentDisplay()
        filter.reset(
            baseline: DisplayServicesAPI.read(displayID: nextID),
            at: ProcessInfo.processInfo.systemUptime
        )
        let observer = Unmanaged.passUnretained(self).toOpaque()
        if DisplayServicesAPI.registerNotifications?(nextID, observer, Self.brightnessCallback) == 0 {
            watchedDisplayID = nextID
        }
    }

    private func unregisterCurrentDisplay() {
        guard let id = watchedDisplayID else { return }
        watchedDisplayID = nil
        let observer = Unmanaged.passUnretained(self).toOpaque()
        _ = DisplayServicesAPI.unregisterNotifications?(id, observer)
    }

    // DisplayServices invokes `(notificationInfo, observer)` with the registered `observer` pointer in parameter 2.
    private static let brightnessCallback: DisplayServicesAPI.CallbackFn = { _, observer in
        guard let observer else { return }
        let monitor = Unmanaged<NotchBrightnessMonitor>.fromOpaque(observer).takeUnretainedValue()
        DispatchQueue.main.async { [weak monitor] in
            monitor?.handleBrightnessEvent()
        }
    }

    private func handleBrightnessEvent() {
        guard isRunning, let displayID = watchedDisplayID else { return }
        guard let rawLevel = DisplayServicesAPI.read(displayID: displayID) else { return }
        guard let accepted = filter.accept(rawLevel, at: ProcessInfo.processInfo.systemUptime) else { return }
        onBrightnessChanged?(NotchVolumeState(kind: .displayBrightness, level: accepted, isMuted: false))
    }
}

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

    private var isRunning = false
    private var generation = 0
    private var tracker = PrivacySensorTracker()
    private var debounceTask: Task<Void, Never>?
    private var screenRecordingTask: Task<Void, Never>?
    private var screenRecordingConfirmTask: Task<Void, Never>?
    private var fastProbeTask: Task<Void, Never>?

    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?

    private var screenRecordingProbeInFlight = false
    private var hasSeededScreenRecording = false
    private var lastCamOrMicActiveAt: ContinuousClock.Instant?
    private var confirmedScreenRecordingActive = false
    private var confirmedScreenRecordingSourceName: String?
    private var pendingScreenRecordingActivation = false
    private var pendingScreenRecordingDeactivation = false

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
            let bid = app?.bundleIdentifier?.lowercased() ?? ""
            let name = app?.localizedName?.lowercased() ?? ""
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.generation == gen else { return }
                if Self.isScreenCaptureRelatedApp(bundleID: bid, name: name) {
                    self.requestFastScreenRecordingCheck()
                }
            }
        }
        launchObserver = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main,
            using: handleWorkspaceEvent
        )
        terminateObserver = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main,
            using: handleWorkspaceEvent
        )

        rebindAudioInputListeners()
        rebindCameraListeners()

        // Seed initial state silently (still informs resting dot if a sensor is already active on start).
        let hw = Self.readHardwareSnapshot()
        if hw.cameraActive || hw.microphoneActive {
            lastCamOrMicActiveAt = .now
        }
        let baseline = Self.composeSnapshot(hw: hw, screenActive: false, screenSource: nil)
        _ = tracker.update(baseline)
        onSnapshotChanged?(baseline, [])

        screenRecordingTask = Task { [weak self] in
            guard let self, self.isRunning, self.generation == gen else { return }
            await self.performScreenRecordingProbe(isInitialBaseline: true, generation: gen)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled, self.isRunning, self.generation == gen else { return }
                await self.performScreenRecordingProbe(isInitialBaseline: false, generation: gen)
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

        let wsCenter = NSWorkspace.shared.notificationCenter
        if let obs = launchObserver {
            wsCenter.removeObserver(obs)
            launchObserver = nil
        }
        if let obs = terminateObserver {
            wsCenter.removeObserver(obs)
            terminateObserver = nil
        }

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
        let gen = generation
        fastProbeTask?.cancel()
        fastProbeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.isRunning, self.generation == gen else { return }
            await self.performScreenRecordingProbe(isInitialBaseline: !self.hasSeededScreenRecording, generation: gen)
        }
    }

    private func performScreenRecordingProbe(isInitialBaseline: Bool, generation gen: Int) async {
        guard isRunning, self.generation == gen, !screenRecordingProbeInFlight else { return }
        screenRecordingProbeInFlight = true
        defer { screenRecordingProbeInFlight = false }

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
        let pidBundles: [pid_t: String] = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.processIdentifier > 0, let bid = app.bundleIdentifier, !bid.isEmpty else { return nil }
                return (app.processIdentifier, bid)
            }
        )
        let axTrusted = AXIsProcessTrusted()

        let result = await Task.detached(priority: .utility) {
            Self.probeScreenRecordingOffMainThread(
                displayTopMinY: origin.y,
                displayMinX: origin.x,
                bundleIDsByPID: pidBundles,
                checkAXExtras: axTrusted,
                cameraActive: hw.cameraActive,
                microphoneActive: hw.microphoneActive,
                allowAudioVideoModuleFallback: allowFallback
            )
        }.value

        guard isRunning, self.generation == gen else { return }

        let currentHW = Self.readHardwareSnapshot()
        if currentHW.cameraActive || currentHW.microphoneActive {
            lastCamOrMicActiveAt = .now
        }

        if isInitialBaseline && !hasSeededScreenRecording {
            hasSeededScreenRecording = true
            confirmedScreenRecordingActive = result.isActive
            confirmedScreenRecordingSourceName = result.sourceName
            pendingScreenRecordingActivation = false
            pendingScreenRecordingDeactivation = false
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
                        await self.performScreenRecordingProbe(isInitialBaseline: false, generation: gen)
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
                await self.performScreenRecordingProbe(isInitialBaseline: false, generation: gen)
            }
        }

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

    private static func isScreenCaptureRelatedApp(bundleID: String, name: String) -> Bool {
        bundleID == "com.apple.screencaptureui"
            || bundleID == "com.apple.screensharing.menuextra"
            || bundleID == "com.apple.screensharingagent"
            || name == "screencaptureui"
            || name == "ssmenuagent"
            || name == "screensharingagent"
            || name == "screen sharing"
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

    nonisolated private static func probeScreenRecordingOffMainThread(
        displayTopMinY: Double,
        displayMinX: Double,
        bundleIDsByPID: [pid_t: String],
        checkAXExtras: Bool,
        cameraActive: Bool,
        microphoneActive: Bool,
        allowAudioVideoModuleFallback: Bool
    ) -> ScreenRecordingDetectionResult {
        var statusWindows: [ScreenRecordingWindowSample] = []
        if let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            statusWindows.reserveCapacity(24)
            for dict in rawList {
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
                statusWindows.append(
                    ScreenRecordingWindowSample(
                        ownerName: ownerName,
                        bundleID: bundleIDsByPID[ownerPID],
                        windowTitle: windowTitle,
                        bounds: bounds,
                        isOnscreen: isOnscreen,
                        layer: layer
                    )
                )
            }
        }

        let axExtras = checkAXExtras ? readControlCenterAXExtras(bundleIDsByPID: bundleIDsByPID) : []
        let cliCommands = ProcessMonitor.commandLines(matchingProcessNames: ["screencapture"])

        return ScreenRecordingDetector.detect(
            statusWindows: statusWindows,
            displayTopMinY: displayTopMinY,
            displayMinX: displayMinX,
            controlCenterAXExtras: axExtras,
            screencaptureCommandLines: cliCommands,
            cameraActive: cameraActive,
            microphoneActive: microphoneActive,
            allowAudioVideoModuleFallback: allowAudioVideoModuleFallback
        )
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

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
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
            if attrString(child, kAXRoleAttribute as String) == kAXPopoverRole as String { continue }
            samples.append(
                ScreenRecordingAXExtraSample(
                    identifier: attrString(child, kAXIdentifierAttribute as String),
                    description: attrString(child, kAXDescriptionAttribute as String),
                    title: attrString(child, kAXTitleAttribute as String)
                )
            )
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
