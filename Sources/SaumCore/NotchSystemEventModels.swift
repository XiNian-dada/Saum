import CoreGraphics
import Foundation

// MARK: - Battery Milestones (Low / Critical / Charge Limit / Fully Charged)

/// Semantic battery milestone surfaced gently in the Notch Island without extra polling or permissions.
public enum BatteryMilestoneKind: Equatable, Sendable {
    case low20
    case critical10
    case chargeLimitReached(limitPercent: Int)
    case fullyCharged
}

public struct BatteryMilestoneNotice: Equatable, Sendable {
    public let id: UUID
    public let kind: BatteryMilestoneKind
    public let chargePercent: Int

    public init(id: UUID = UUID(), kind: BatteryMilestoneKind, chargePercent: Int) {
        self.id = id
        self.kind = kind
        self.chargePercent = min(max(chargePercent, 0), 100)
    }
}

/// Pure hysteresis tracker for battery milestones.
/// Absorbs the startup baseline reading silently and guarantees each threshold fires at most once per cycle.
public struct BatteryMilestoneTracker: Sendable {
    private var hasBaseline = false
    private var notifiedLow20 = false
    private var notifiedCritical10 = false
    private var notifiedLimitReached = false
    private var notifiedFull = false
    private var sawBelowLimitOrCharging = false
    private var sawBelowFullOrCharging = false

    public init() {}

    public mutating func reset() {
        self = BatteryMilestoneTracker()
    }

    public mutating func update(
        telemetry: BatteryTelemetry,
        chargeLimitEnabled: Bool,
        chargeLimitPercent: Int
    ) -> BatteryMilestoneNotice? {
        let pct = telemetry.chargePercent
        let onBattery = !telemetry.isExternalConnected || telemetry.isAdapterInhibitedSMC

        if !hasBaseline {
            hasBaseline = true
            notifiedLow20 = onBattery && pct <= 20
            notifiedCritical10 = onBattery && pct <= 10
            notifiedFull = !onBattery && !telemetry.isCharging && pct >= 100
            let atLimit = chargeLimitEnabled && !onBattery && !telemetry.isCharging
                && (telemetry.isChargingInhibitedSMC || pct >= chargeLimitPercent)
                && pct >= chargeLimitPercent - 1
            notifiedLimitReached = atLimit
            sawBelowLimitOrCharging = telemetry.isCharging || pct < chargeLimitPercent - 2
            sawBelowFullOrCharging = telemetry.isCharging || pct < 99
            return nil
        }

        // Hysteresis resets so milestones can fire cleanly again on the next discharge / charge cycle.
        if !onBattery || pct >= 24 {
            notifiedLow20 = false
        }
        if !onBattery || pct >= 14 {
            notifiedCritical10 = false
        }
        if !chargeLimitEnabled || onBattery || pct <= chargeLimitPercent - 4 || telemetry.isCharging {
            notifiedLimitReached = false
            if telemetry.isCharging || pct <= chargeLimitPercent - 2 {
                sawBelowLimitOrCharging = true
            }
        }
        if onBattery || pct <= 96 || telemetry.isCharging {
            notifiedFull = false
            if telemetry.isCharging || pct <= 98 {
                sawBelowFullOrCharging = true
            }
        }

        // 1. Discharging alerts (critical 10% takes precedence over 20%).
        if onBattery {
            if pct <= 10 && !notifiedCritical10 {
                notifiedCritical10 = true
                notifiedLow20 = true
                return BatteryMilestoneNotice(kind: .critical10, chargePercent: pct)
            }
            if pct <= 20 && !notifiedLow20 {
                notifiedLow20 = true
                return BatteryMilestoneNotice(kind: .low20, chargePercent: pct)
            }
            return nil
        }

        // 2. Charge limit reached (Saum AlDente-style SMC limit protection).
        if chargeLimitEnabled,
           sawBelowLimitOrCharging,
           !notifiedLimitReached,
           !telemetry.isCharging,
           pct >= chargeLimitPercent - 1,
           (telemetry.isChargingInhibitedSMC || pct >= chargeLimitPercent),
           pct < 100 {
            notifiedLimitReached = true
            sawBelowLimitOrCharging = false
            return BatteryMilestoneNotice(
                kind: .chargeLimitReached(limitPercent: chargeLimitPercent),
                chargePercent: pct
            )
        }

        // 3. Fully charged to 100% on adapter.
        if sawBelowFullOrCharging, !notifiedFull, !telemetry.isCharging, pct >= 100 {
            notifiedFull = true
            sawBelowFullOrCharging = false
            return BatteryMilestoneNotice(kind: .fullyCharged, chargePercent: 100)
        }

        return nil
    }
}

// MARK: - CoreAudio Volume / Display Brightness / Keyboard Backlight Liquid HUD

/// Kind of hardware control surfaced in the Notch liquid HUD strip.
public enum NotchControlHUDKind: String, Equatable, Sendable {
    case volume
    case displayBrightness
    case keyboardBacklight
}

/// Read-only snapshot of output volume/mute or display/keyboard brightness for the Notch liquid HUD.
public struct NotchVolumeState: Equatable, Sendable {
    public let kind: NotchControlHUDKind
    public let level: Double // 0.0 ... 1.0
    public let isMuted: Bool
    public let deviceName: String?

    public init(
        kind: NotchControlHUDKind = .volume,
        level: Double,
        isMuted: Bool,
        deviceName: String? = nil
    ) {
        self.kind = kind
        self.level = min(max(level.isFinite ? level : 0, 0), 1)
        self.isMuted = (kind == .volume) ? isMuted : false
        self.deviceName = deviceName
    }

    public var percent: Int {
        isMuted ? 0 : Int((level * 100.0).rounded())
    }

    public var effectiveLevel: Double {
        isMuted ? 0 : level
    }

    public var symbolName: String {
        switch kind {
        case .volume:
            if isMuted || level <= 0.005 {
                return "speaker.slash.fill"
            }
            if level < 0.34 {
                return "speaker.wave.1.fill"
            }
            if level < 0.68 {
                return "speaker.wave.2.fill"
            }
            return "speaker.wave.3.fill"
        case .displayBrightness:
            if level <= 0.005 {
                return "sun.min"
            }
            if level < 0.50 {
                return "sun.min.fill"
            }
            return "sun.max.fill"
        case .keyboardBacklight:
            return level < 0.50 ? "light.min" : "light.max"
        }
    }

    public func hasMeaningfulChange(from previous: NotchVolumeState) -> Bool {
        if kind != previous.kind { return true }
        let threshold = (kind == .volume) ? 0.008 : 0.014
        return isMuted != previous.isMuted || abs(level - previous.level) >= threshold
    }
}

/// Pure time-windowed ambient-light-sensor drift filter for Display/Keyboard brightness callbacks.
/// - Slow macOS Auto-Brightness micro-steps (`0.002–0.006` spaced `> 0.45s` apart) advance the anchor silently
///   so ambient drift never flashes the HUD.
/// - Rapid smooth keyboard brightness ramps (`F1`/`F2` interpolating `1/16 = 0.0625` over ~150ms in 60Hz frames)
///   and Control Center slider drags accumulate against the anchor within `0.45s` and emit smoothly.
public struct BrightnessChangeFilter: Sendable {
    private var anchorLevel: Double?
    private var lastEventTime: TimeInterval?
    private var lastAcceptedTime: TimeInterval?
    private let minStep: Double
    private let activeStep: Double
    private let rampWindow: TimeInterval
    private let activeHoldWindow: TimeInterval

    public init(
        minStep: Double = 0.012,
        activeStep: Double = 0.004,
        rampWindow: TimeInterval = 0.45,
        activeHoldWindow: TimeInterval = 1.2
    ) {
        self.minStep = minStep
        self.activeStep = activeStep
        self.rampWindow = rampWindow
        self.activeHoldWindow = activeHoldWindow
    }

    public mutating func reset(baseline: Double? = nil, at now: TimeInterval? = nil) {
        anchorLevel = baseline.map { min(max($0.isFinite ? $0 : 0, 0), 1) }
        lastEventTime = (baseline != nil) ? now : nil
        lastAcceptedTime = nil
    }

    /// Evaluates a brightness sample at monotonic timestamp `now` (seconds).
    public mutating func accept(_ rawLevel: Double, at now: TimeInterval) -> Double? {
        guard rawLevel.isFinite else { return nil }
        let clamped = min(max(rawLevel, 0), 1)
        guard let anchor = anchorLevel else {
            anchorLevel = clamped
            lastEventTime = now
            return nil
        }

        let prevTime = lastEventTime ?? now
        let dt = max(0, now - prevTime)
        lastEventTime = now

        let isActiveSession = lastAcceptedTime.map { (now - $0) <= activeHoldWindow } ?? false
        let threshold = isActiveSession ? activeStep : minStep
        let delta = abs(clamped - anchor)

        if delta >= threshold {
            anchorLevel = clamped
            lastAcceptedTime = now
            return clamped
        }

        // Slow isolated ambient drift after a quiet gap resets the anchor so drift never accumulates into a false trigger.
        if dt > rampWindow && !isActiveSession {
            anchorLevel = clamped
        }
        return nil
    }

    /// Convenience overload for direct single-step evaluation.
    public mutating func accept(_ rawLevel: Double) -> Double? {
        let nextTime = (lastEventTime ?? 0) + rampWindow + 0.5
        return accept(rawLevel, at: nextTime)
    }
}

// MARK: - Camera, Microphone & Screen Recording Privacy Sensor Indicators

public enum PrivacySensorKind: String, Equatable, Sendable {
    case camera
    case microphone
    case screenRecording
}

public struct PrivacySensorSnapshot: Equatable, Sendable {
    public let cameraActive: Bool
    public let cameraDeviceName: String?
    public let microphoneActive: Bool
    public let microphoneDeviceName: String?
    public let screenRecordingActive: Bool
    public let screenRecordingSourceName: String?

    public var hasAnyActive: Bool {
        cameraActive || microphoneActive || screenRecordingActive
    }

    public init(
        cameraActive: Bool = false,
        cameraDeviceName: String? = nil,
        microphoneActive: Bool = false,
        microphoneDeviceName: String? = nil,
        screenRecordingActive: Bool = false,
        screenRecordingSourceName: String? = nil
    ) {
        self.cameraActive = cameraActive
        self.cameraDeviceName = cameraDeviceName
        self.microphoneActive = microphoneActive
        self.microphoneDeviceName = microphoneDeviceName
        self.screenRecordingActive = screenRecordingActive
        self.screenRecordingSourceName = screenRecordingSourceName
    }
}

public struct PrivacySensorNotice: Equatable, Sendable {
    public let id: UUID
    public let kind: PrivacySensorKind
    public let isActive: Bool
    public let deviceName: String?

    public init(
        id: UUID = UUID(),
        kind: PrivacySensorKind,
        isActive: Bool,
        deviceName: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.isActive = isActive
        self.deviceName = deviceName
    }
}

/// Pure transition tracker for camera, microphone, and screen recording active states.
/// Absorbs startup state silently (never spamming on launch) and emits deduplicated activation/deactivation notices.
public struct PrivacySensorTracker: Sendable {
    private var lastSnapshot: PrivacySensorSnapshot?

    public init() {}

    public mutating func reset() {
        lastSnapshot = nil
    }

    public mutating func update(_ snapshot: PrivacySensorSnapshot) -> [PrivacySensorNotice] {
        guard let previous = lastSnapshot else {
            lastSnapshot = snapshot
            return []
        }
        lastSnapshot = snapshot
        var notices: [PrivacySensorNotice] = []
        if snapshot.screenRecordingActive != previous.screenRecordingActive {
            notices.append(PrivacySensorNotice(
                kind: .screenRecording,
                isActive: snapshot.screenRecordingActive,
                deviceName: snapshot.screenRecordingActive ? snapshot.screenRecordingSourceName : previous.screenRecordingSourceName
            ))
        }
        if snapshot.cameraActive != previous.cameraActive {
            notices.append(PrivacySensorNotice(
                kind: .camera,
                isActive: snapshot.cameraActive,
                deviceName: snapshot.cameraActive ? snapshot.cameraDeviceName : previous.cameraDeviceName
            ))
        }
        if snapshot.microphoneActive != previous.microphoneActive {
            notices.append(PrivacySensorNotice(
                kind: .microphone,
                isActive: snapshot.microphoneActive,
                deviceName: snapshot.microphoneActive ? snapshot.microphoneDeviceName : previous.microphoneDeviceName
            ))
        }
        return notices
    }
}

public struct ScreenRecordingWindowSample: Equatable, Sendable {
    public let ownerName: String
    public let bundleID: String?
    public let windowTitle: String
    public let bounds: CGRect
    public let isOnscreen: Bool
    public let layer: Int

    public init(
        ownerName: String,
        bundleID: String? = nil,
        windowTitle: String = "",
        bounds: CGRect,
        isOnscreen: Bool,
        layer: Int = 25
    ) {
        self.ownerName = ownerName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.bounds = bounds
        self.isOnscreen = isOnscreen
        self.layer = layer
    }
}

public struct ScreenRecordingAXExtraSample: Equatable, Sendable {
    public let identifier: String
    public let description: String
    public let title: String

    public init(identifier: String = "", description: String = "", title: String = "") {
        self.identifier = identifier
        self.description = description
        self.title = title
    }
}

public struct ScreenRecordingDetectionResult: Equatable, Sendable {
    public let isActive: Bool
    public let sourceName: String?

    public init(isActive: Bool = false, sourceName: String? = nil) {
        self.isActive = isActive
        self.sourceName = sourceName
    }
}

/// Zero-permission-first detector combining native screen-recording/sharing processes & windows
/// with optional Accessibility / ScreenCaptureKit ControlCenter indicator enrichment.
public enum ScreenRecordingDetector: Sendable {
    private static let staticAXMenuExtraIDs: Set<String> = [
        "com.apple.menuextra.clock",
        "com.apple.menuextra.wifi",
        "com.apple.menuextra.controlcenter",
        "com.apple.menuextra.focusmode",
        "com.apple.menuextra.battery",
        "com.apple.menuextra.bluetooth",
        "com.apple.menuextra.sound",
        "com.apple.menuextra.spotlight",
        "com.apple.menuextra.siri",
        "com.apple.menuextra.display",
        "com.apple.menuextra.nowplaying",
        "com.apple.menuextra.screenmirroring",
        "com.apple.menuextra.airdrop",
        "com.apple.menuextra.timemachine",
        "com.apple.menuextra.vpn",
        "com.apple.menuextra.userswitcher",
        "com.apple.menuextra.weather",
        "com.apple.menuextra.hearing",
        "com.apple.menuextra.accessibilityshortcuts",
        "com.apple.menuextra.keyboardbrightness",
        "com.apple.menuextra.stagemanager"
    ]

    private static let dedicatedCaptureIDTokens: [String] = [
        "screencapture",
        "screenrecording",
        "screensharing",
        "displaycapture"
    ]

    private static let axRecordingPhrases: [String] = [
        "screen recording",
        "recording your screen",
        "recording screen",
        "screen sharing",
        "sharing your screen",
        "sharing screen",
        "observing your screen",
        "capturing your screen",
        "screen capture",
        "screen and system audio",
        "录制屏幕",
        "正在录制",
        "屏幕录制",
        "屏幕共享",
        "共享屏幕",
        "正在共享",
        "观察您的屏幕",
        "观察你的屏幕",
        "捕获屏幕",
        "錄製螢幕",
        "螢幕錄製",
        "螢幕共享"
    ]

    public static func isVideoScreenCaptureCommand(_ commandLine: String) -> Bool {
        let tokens = commandLine.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return false }
        let argTokens = tokens[0].hasPrefix("-") ? tokens : Array(tokens.dropFirst())
        for token in argTokens {
            if token == "--" { break }
            if token == "--video" { return true }
            if token.hasPrefix("--") { continue }
            if token.hasPrefix("-"), token.count >= 2 {
                if token.dropFirst().contains(where: { $0 == "v" || $0 == "V" }) {
                    return true
                }
            }
        }
        return false
    }

    public static func detect(
        statusWindows: [ScreenRecordingWindowSample],
        displayTopMinY: Double,
        displayMinX: Double,
        controlCenterAXExtras: [ScreenRecordingAXExtraSample],
        screencaptureCommandLines: [String],
        cameraActive: Bool,
        microphoneActive: Bool,
        allowAudioVideoModuleFallback: Bool
    ) -> ScreenRecordingDetectionResult {
        let topMinY = displayTopMinY - 6.0
        let topMaxY = displayTopMinY + 12.0
        let stripWindows = statusWindows.filter { win in
            win.isOnscreen
                && win.layer == 25
                && win.bounds.height >= 14.0 && win.bounds.height <= 48.0
                && win.bounds.width >= 12.0 && win.bounds.width <= 220.0
                && Double(win.bounds.minY) >= topMinY
                && Double(win.bounds.minY) <= topMaxY
        }

        // 1. Zero-permission native macOS screen recording / Screen Sharing menu bar items.
        for win in stripWindows {
            let owner = win.ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let bid = win.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if bid == "com.apple.screencaptureui" || owner == "screencaptureui" {
                return ScreenRecordingDetectionResult(isActive: true, sourceName: nil)
            }
            if bid == "com.apple.screensharing.menuextra"
                || bid == "com.apple.screensharingagent"
                || owner == "ssmenuagent"
                || owner == "screensharingagent"
                || owner == "screen sharing" {
                return ScreenRecordingDetectionResult(isActive: true, sourceName: nil)
            }
        }

        // 2. Zero-permission `/usr/sbin/screencapture -v/-V` video recording CLI.
        if screencaptureCommandLines.contains(where: isVideoScreenCaptureCommand) {
            return ScreenRecordingDetectionResult(isActive: true, sourceName: nil)
        }

        // 3. Accessibility-enriched ControlCenter menu extras (distinguishes Screen Recording even alongside cam/mic).
        for extra in controlCenterAXExtras {
            let axID = extra.identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if staticAXMenuExtraIDs.contains(axID) { continue }
            if !axID.contains("screenmirroring"),
               dedicatedCaptureIDTokens.contains(where: { axID.contains($0) }) {
                return ScreenRecordingDetectionResult(isActive: true, sourceName: nil)
            }
            let isPrivacyOrDynamicExtra = axID.isEmpty
                || axID.contains("audiovideo")
                || axID.contains("privacy")
                || axID.contains("statusindicator")
                || axID.contains("capture")
            if isPrivacyOrDynamicExtra {
                let text = (extra.description + " " + extra.title)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if !text.isEmpty, axRecordingPhrases.contains(where: { text.contains($0) }) {
                    return ScreenRecordingDetectionResult(isActive: true, sourceName: nil)
                }
            }
        }

        // 4. ControlCenter top-bar window titles (available automatically when Screen Recording access is granted).
        for win in stripWindows where Double(win.bounds.minX) >= displayMinX - 4.0 {
            let owner = win.ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let bid = win.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isControlCenter = bid == "com.apple.controlcenter"
                || owner.contains("controlcenter")
                || owner.contains("control center")
                || owner.contains("控制中心")
            guard isControlCenter else { continue }

            let title = win.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !title.isEmpty, !title.contains("screenmirroring") else { continue }

            if dedicatedCaptureIDTokens.contains(where: { prefix in
                title == prefix || title.hasPrefix("\(prefix)-") || title.hasPrefix("\(prefix).")
            }) {
                return ScreenRecordingDetectionResult(isActive: true, sourceName: nil)
            }

            if allowAudioVideoModuleFallback, !cameraActive, !microphoneActive,
               title == "audiovideomodule" || title.hasPrefix("audiovideomodule-") || title.hasPrefix("audiovideomodule.") {
                return ScreenRecordingDetectionResult(isActive: true, sourceName: nil)
            }
        }

        return ScreenRecordingDetectionResult(isActive: false, sourceName: nil)
    }
}

// MARK: - Network / Personal Hotspot Transitions

public enum NetworkInterfaceKind: String, Equatable, Sendable {
    case wifi
    case wiredEthernet
    case cellularHotspot
    case other
}

public struct NetworkPathSnapshot: Equatable, Sendable {
    public let isSatisfied: Bool
    public let isExpensive: Bool
    public let interface: NetworkInterfaceKind

    public init(isSatisfied: Bool, isExpensive: Bool, interface: NetworkInterfaceKind) {
        self.isSatisfied = isSatisfied
        self.isExpensive = isExpensive
        self.interface = interface
    }

    public var isPersonalHotspot: Bool {
        isSatisfied && (interface == .cellularHotspot || (isExpensive && interface == .wifi))
    }
}

public enum NetworkTransitionKind: Equatable, Sendable {
    case connectedHotspot
    case wentOffline
    case restoredOnline(interface: NetworkInterfaceKind)
}

public struct NetworkTransitionNotice: Equatable, Sendable {
    public let id: UUID
    public let kind: NetworkTransitionKind

    public init(id: UUID = UUID(), kind: NetworkTransitionKind) {
        self.id = id
        self.kind = kind
    }
}

/// Pure network path transition filter. Absorbs the initial baseline silently and ignores no-op path churn.
public struct NetworkTransitionTracker: Sendable {
    private enum EffectiveState: Equatable {
        case offline
        case hotspot
        case online(NetworkInterfaceKind)
    }

    private var lastState: EffectiveState?

    public init() {}

    public mutating func update(_ snapshot: NetworkPathSnapshot) -> NetworkTransitionNotice? {
        let next: EffectiveState
        if !snapshot.isSatisfied {
            next = .offline
        } else if snapshot.isPersonalHotspot {
            next = .hotspot
        } else {
            next = .online(snapshot.interface)
        }

        guard let previous = lastState else {
            lastState = next
            return nil
        }
        guard previous != next else {
            return nil
        }
        lastState = next

        switch next {
        case .hotspot:
            return NetworkTransitionNotice(kind: .connectedHotspot)
        case .offline:
            return NetworkTransitionNotice(kind: .wentOffline)
        case .online(let iface):
            if previous == .offline {
                return NetworkTransitionNotice(kind: .restoredOnline(interface: iface))
            }
            return nil
        }
    }
}

// MARK: - Bluetooth HID Peripherals (Keyboard / Mouse / Trackpad / Gamepad)

public enum BluetoothPeripheralKind: String, Equatable, Sendable {
    case keyboard
    case mouse
    case trackpad
    case gamepad

    public static func classify(usagePage: Int, usage: Int, productName: String) -> BluetoothPeripheralKind? {
        let lower = productName.lowercased()
        if lower.contains("trackpad") || (usagePage == 0x0D && (usage == 0x05 || usage == 0x04)) {
            return .trackpad
        }
        if usagePage == 0x01 {
            switch usage {
            case 0x06, 0x07:
                return .keyboard
            case 0x02:
                return lower.contains("trackpad") ? .trackpad : .mouse
            case 0x04, 0x05:
                return .gamepad
            default:
                break
            }
        }
        if lower.contains("keyboard") { return .keyboard }
        if lower.contains("mouse") { return .mouse }
        if lower.contains("controller") || lower.contains("dualsense") || lower.contains("xbox") || lower.contains("gamepad") {
            return .gamepad
        }
        return nil
    }
}

public struct BluetoothPeripheralDevice: Equatable, Sendable {
    public let id: String
    public let name: String
    public let kind: BluetoothPeripheralKind
    public let batteryPercent: Int?

    public init(id: String, name: String, kind: BluetoothPeripheralKind, batteryPercent: Int? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.batteryPercent = batteryPercent.map { min(max($0, 0), 100) }
    }
}

public enum BluetoothPeripheralEventKind: Equatable, Sendable {
    case connected
    case disconnected
    case lowBattery
}

public struct BluetoothPeripheralNotice: Equatable, Sendable {
    public let id: String
    public let name: String
    public let kind: BluetoothPeripheralKind
    public let event: BluetoothPeripheralEventKind
    public let batteryPercent: Int?

    public init(
        id: String,
        name: String,
        kind: BluetoothPeripheralKind,
        event: BluetoothPeripheralEventKind,
        batteryPercent: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.event = event
        self.batteryPercent = batteryPercent.map { min(max($0, 0), 100) }
    }
}

/// Pure connection & low-battery tracker for Bluetooth HID input peripherals.
/// Absorbs startup-connected peripherals silently and deduplicates low-battery alerts with hysteresis.
public struct BluetoothPeripheralTracker: Sendable {
    private var knownDevices: [String: BluetoothPeripheralDevice] = [:]
    private var lowBatteryNotifiedIDs: Set<String> = []
    private var hasSeededBaseline = false

    public init() {}

    public mutating func seedBaseline(_ devices: [BluetoothPeripheralDevice]) {
        hasSeededBaseline = true
        knownDevices = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        lowBatteryNotifiedIDs = Set(devices.compactMap { dev in
            guard let pct = dev.batteryPercent, pct <= 15 else { return nil }
            return dev.id
        })
    }

    public mutating func deviceConnected(_ device: BluetoothPeripheralDevice) -> BluetoothPeripheralNotice? {
        if !hasSeededBaseline {
            knownDevices[device.id] = device
            if let pct = device.batteryPercent, pct <= 15 {
                lowBatteryNotifiedIDs.insert(device.id)
            }
            return nil
        }
        let alreadyKnown = knownDevices[device.id] != nil
        knownDevices[device.id] = device
        if let pct = device.batteryPercent, pct >= 22 {
            lowBatteryNotifiedIDs.remove(device.id)
        }
        guard !alreadyKnown else { return nil }
        return BluetoothPeripheralNotice(
            id: device.id,
            name: device.name,
            kind: device.kind,
            event: .connected,
            batteryPercent: device.batteryPercent
        )
    }

    public mutating func deviceBatteryUpdated(id: String, batteryPercent: Int) -> BluetoothPeripheralNotice? {
        let clamped = min(max(batteryPercent, 0), 100)
        guard let existing = knownDevices[id] else { return nil }
        let updated = BluetoothPeripheralDevice(id: existing.id, name: existing.name, kind: existing.kind, batteryPercent: clamped)
        knownDevices[id] = updated

        if clamped >= 22 {
            lowBatteryNotifiedIDs.remove(id)
            return nil
        }
        if hasSeededBaseline && clamped <= 15 && !lowBatteryNotifiedIDs.contains(id) {
            lowBatteryNotifiedIDs.insert(id)
            return BluetoothPeripheralNotice(
                id: updated.id,
                name: updated.name,
                kind: updated.kind,
                event: .lowBattery,
                batteryPercent: clamped
            )
        }
        return nil
    }

    public mutating func deviceDisconnected(id: String) -> BluetoothPeripheralNotice? {
        guard let removed = knownDevices.removeValue(forKey: id) else { return nil }
        lowBatteryNotifiedIDs.remove(id)
        guard hasSeededBaseline else { return nil }
        return BluetoothPeripheralNotice(
            id: removed.id,
            name: removed.name,
            kind: removed.kind,
            event: .disconnected,
            batteryPercent: removed.batteryPercent
        )
    }
}

// MARK: - Minimalist Notch Focus Timer

/// Lightweight local countdown timer designed to share the Notch Island left-wing progress ring.
public struct NotchTimerState: Equatable, Sendable {
    public let id: UUID
    public let totalDuration: TimeInterval
    public let startedAt: Date
    public let endDate: Date
    public let pausedRemaining: TimeInterval?
    public let isBreak: Bool

    public init(
        id: UUID = UUID(),
        totalDuration: TimeInterval,
        startedAt: Date = Date(),
        pausedRemaining: TimeInterval? = nil,
        isBreak: Bool = false
    ) {
        self.id = id
        self.totalDuration = max(1, totalDuration)
        self.startedAt = startedAt
        self.endDate = startedAt.addingTimeInterval(max(1, totalDuration))
        self.pausedRemaining = pausedRemaining.map { min(max($0, 0), max(1, totalDuration)) }
        self.isBreak = isBreak
    }

    public var isPaused: Bool { pausedRemaining != nil }

    public func remainingSeconds(at now: Date) -> TimeInterval {
        if let pausedRemaining { return pausedRemaining }
        return max(0, endDate.timeIntervalSince(now))
    }

    public func isFinished(at now: Date) -> Bool {
        !isPaused && remainingSeconds(at: now) <= 0.2
    }

    public func remainingFraction(at now: Date) -> Double {
        min(max(remainingSeconds(at: now) / totalDuration, 0), 1)
    }

    public func paused(at now: Date) -> NotchTimerState {
        guard !isPaused else { return self }
        return NotchTimerState(
            id: id,
            totalDuration: totalDuration,
            startedAt: startedAt,
            pausedRemaining: remainingSeconds(at: now),
            isBreak: isBreak
        )
    }

    public func resumed(at now: Date) -> NotchTimerState {
        guard let rem = pausedRemaining else { return self }
        let effectiveRem = max(1, rem)
        return NotchTimerState(
            id: id,
            totalDuration: totalDuration,
            startedAt: now.addingTimeInterval(-(totalDuration - effectiveRem)),
            pausedRemaining: nil,
            isBreak: isBreak
        )
    }

    /// Adjusts remaining time in place while preserving `id` and `isBreak`.
    /// Negative deltas clamp at 60s and no-op when remaining time is already <= 60s.
    public func extended(
        by delta: TimeInterval,
        at now: Date,
        maxTotalDuration: TimeInterval = 4 * 3600
    ) -> NotchTimerState {
        let currentRem = remainingSeconds(at: now)
        let nextRem: TimeInterval
        if delta >= 0 {
            nextRem = min(maxTotalDuration, currentRem + delta)
        } else {
            guard currentRem > 60 else { return self }
            nextRem = max(60, currentRem + delta)
        }
        let appliedDelta = nextRem - currentRem
        guard abs(appliedDelta) >= 0.001 else { return self }

        let nextTotal = min(maxTotalDuration, max(nextRem, totalDuration + appliedDelta))
        if isPaused {
            return NotchTimerState(
                id: id,
                totalDuration: nextTotal,
                startedAt: startedAt,
                pausedRemaining: nextRem,
                isBreak: isBreak
            )
        }
        let nextStartedAt = now.addingTimeInterval(-(nextTotal - nextRem))
        return NotchTimerState(
            id: id,
            totalDuration: nextTotal,
            startedAt: nextStartedAt,
            pausedRemaining: nil,
            isBreak: isBreak
        )
    }

    public func formattedClock(at now: Date) -> String {
        let secs = max(0, Int(ceil(remainingSeconds(at: now))))
        let m = secs / 60
        let s = secs % 60
        return String(format: "%d:%02d", m, s)
    }

    /// Compact ring readout matching `CalendarEventSummary.ringInsideRemainingComponents`.
    public func compactRingComponents(at now: Date, language: AppLanguage) -> (value: String, unit: String) {
        let isZh = AppLanguage.resolveCode(for: language) == "zh-Hans"
        let secs = max(0, Int(ceil(remainingSeconds(at: now))))
        if secs < 60 {
            return ("\(secs)", isZh ? "秒" : "s")
        }
        let mins = Int(ceil(Double(secs) / 60.0))
        return ("\(mins)", isZh ? "分" : "m")
    }
}

// MARK: - Subtle Collapsed Countdown Milestone Chin

/// Lightweight sub-notch time hint displayed beneath the collapsed peninsula on key countdown milestones
/// (quarter-hour / half-hour / whole-hour boundaries, final 1 minute, and continuous final 15 seconds).
public struct NotchCountdownHint: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case schedule(eventID: String, title: String, colorRed: Double, colorGreen: Double, colorBlue: Double)
        case timer(timerID: UUID)

        public var sourceKey: String {
            switch self {
            case .schedule(let eventID, _, _, _, _): return "schedule:\(eventID)"
            case .timer(let timerID): return "timer:\(timerID.uuidString)"
            }
        }
    }

    public let source: Source
    public let milestoneKey: String
    public let remainingSeconds: Int
    public let isContinuous: Bool

    public init(
        source: Source,
        milestoneKey: String,
        remainingSeconds: Int,
        isContinuous: Bool
    ) {
        self.source = source
        self.milestoneKey = milestoneKey
        self.remainingSeconds = max(1, remainingSeconds)
        self.isContinuous = isContinuous
    }

    /// Formats the milestone duration cleanly in Chinese or English (whole hours, half/quarter hours,
    /// final minute, or live final-15-second countdown).
    public func formattedRemaining(language: AppLanguage) -> String {
        let secs = max(1, remainingSeconds)
        if secs < 60 {
            return L10n.format("notch.countdown_hint.seconds_left_fmt", language: language, secs)
        }
        let totalMinutes = (secs + 30) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            if minutes == 0 {
                return L10n.format("notch.countdown_hint.hours_left_fmt", language: language, hours)
            }
            return L10n.format("notch.countdown_hint.hours_minutes_left_fmt", language: language, hours, minutes)
        }
        return L10n.format("notch.countdown_hint.minutes_left_fmt", language: language, max(1, totalMinutes))
    }
}

/// Zero-polling pure scheduler for sub-notch countdown milestone reminders.
/// Fires discrete brief hints at every 15-minute boundary (`15m`, `30m`, `45m`, `1h`, `1h15m`, `1h30m`, ...)
/// and at `1m`, plus a continuous 1 Hz countdown across the final `15s` (`15...1`).
public enum NotchCountdownHintPlanner {
    public static let continuousFinalSeconds: TimeInterval = 15.0
    public static let finalMinuteSeconds: Int = 60
    public static let quarterHourSeconds: Int = 900
    public static let discreteHoldDuration: TimeInterval = 5.0
    /// Minimum elapsed seconds since start before a discrete milestone can fire (suppresses t=0 self-trigger).
    public static let minimumElapsedForDiscrete: TimeInterval = 3.0

    public struct Evaluation: Equatable, Sendable {
        public let hint: NotchCountdownHint?
        /// Seconds until the next required wake (either next milestone boundary or next 1s tick in final 15s).
        public let nextMilestoneWakeDelay: TimeInterval?

        public init(hint: NotchCountdownHint?, nextMilestoneWakeDelay: TimeInterval?) {
            self.hint = hint
            self.nextMilestoneWakeDelay = nextMilestoneWakeDelay
        }
    }

    public static func evaluate(
        source: NotchCountdownHint.Source,
        totalDuration: TimeInterval,
        remainingSeconds: TimeInterval,
        alreadyTriggeredKeys: Set<String>
    ) -> Evaluation {
        guard remainingSeconds > 0.2 else {
            return Evaluation(hint: nil, nextMilestoneWakeDelay: nil)
        }

        let sourceKey = source.sourceKey

        // 1. Continuous final 15 seconds (15s -> 1s live countdown beneath the notch).
        if remainingSeconds <= continuousFinalSeconds + 0.2 {
            let displaySecs = max(1, min(Int(continuousFinalSeconds), Int(ceil(remainingSeconds))))
            let frac = remainingSeconds - floor(remainingSeconds)
            let nextTick = max(0.12, min(1.0, frac > 0.05 ? frac : 1.0))
            let hint = NotchCountdownHint(
                source: source,
                milestoneKey: "\(sourceKey)@final15",
                remainingSeconds: displaySecs,
                isContinuous: true
            )
            return Evaluation(hint: hint, nextMilestoneWakeDelay: nextTick)
        }

        let elapsed = max(0, totalDuration - remainingSeconds)
        var dueHint: NotchCountdownHint?

        // 2. Discrete milestones: last 1 minute (60s) and every 15-minute quarter mark (900 * k).
        if elapsed >= minimumElapsedForDiscrete {
            if remainingSeconds <= Double(finalMinuteSeconds) + 0.4
                && remainingSeconds >= Double(finalMinuteSeconds) - 3.0 {
                let key = "\(sourceKey)@\(finalMinuteSeconds)"
                if !alreadyTriggeredKeys.contains(key) {
                    dueHint = NotchCountdownHint(
                        source: source,
                        milestoneKey: key,
                        remainingSeconds: finalMinuteSeconds,
                        isContinuous: false
                    )
                }
            } else if remainingSeconds >= Double(quarterHourSeconds) - 3.0 {
                let nearestQuarter = Int((remainingSeconds / Double(quarterHourSeconds)).rounded()) * quarterHourSeconds
                if nearestQuarter >= quarterHourSeconds {
                    let delta = remainingSeconds - Double(nearestQuarter)
                    if delta <= 0.4 && delta >= -3.0 {
                        let key = "\(sourceKey)@\(nearestQuarter)"
                        if !alreadyTriggeredKeys.contains(key) {
                            dueHint = NotchCountdownHint(
                                source: source,
                                milestoneKey: key,
                                remainingSeconds: nearestQuarter,
                                isContinuous: false
                            )
                        }
                    }
                }
            }
        }

        // 3. Exact next milestone wake strictly below current remainingSeconds.
        let nextTarget: TimeInterval
        if remainingSeconds > Double(quarterHourSeconds) + 0.5 {
            let nextQuarter = floor((remainingSeconds - 0.5) / Double(quarterHourSeconds)) * Double(quarterHourSeconds)
            nextTarget = max(Double(quarterHourSeconds), nextQuarter)
        } else if remainingSeconds > Double(finalMinuteSeconds) + 0.5 {
            nextTarget = Double(finalMinuteSeconds)
        } else {
            nextTarget = continuousFinalSeconds
        }
        let wakeDelay = max(0.15, remainingSeconds - nextTarget + 0.05)
        return Evaluation(hint: dueHint, nextMilestoneWakeDelay: wakeDelay)
    }

    /// Combines milestone wake delay with a low-frequency 60s ring-arc refresh so the thick left-ear
    /// progress ring advances smoothly with near-zero CPU when collapsed.
    public static func nextCombinedWakeDelay(
        remainingSeconds: TimeInterval,
        hintsEnabled: Bool,
        nextMilestoneWakeDelay: TimeInterval?
    ) -> TimeInterval? {
        guard remainingSeconds > 0.2 else { return nil }
        let currentMinuteBucket = ceil(remainingSeconds / 60.0)
        let nextMinuteBoundary = max(0.0, (currentMinuteBucket - 1.0) * 60.0)
        let ringDelay = max(0.25, remainingSeconds - nextMinuteBoundary + 0.08)
        if hintsEnabled, let milestoneDelay = nextMilestoneWakeDelay {
            return min(ringDelay, milestoneDelay)
        }
        return ringDelay
    }
}
