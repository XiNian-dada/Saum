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

        // 2. Charge limit reached (SysPulse AlDente-style SMC limit protection).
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

// MARK: - Camera & Microphone Privacy Sensor Indicators

public enum PrivacySensorKind: String, Equatable, Sendable {
    case camera
    case microphone
}

public struct PrivacySensorSnapshot: Equatable, Sendable {
    public let cameraActive: Bool
    public let cameraDeviceName: String?
    public let microphoneActive: Bool
    public let microphoneDeviceName: String?

    public init(
        cameraActive: Bool = false,
        cameraDeviceName: String? = nil,
        microphoneActive: Bool = false,
        microphoneDeviceName: String? = nil
    ) {
        self.cameraActive = cameraActive
        self.cameraDeviceName = cameraDeviceName
        self.microphoneActive = microphoneActive
        self.microphoneDeviceName = microphoneDeviceName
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

/// Pure transition tracker for camera and microphone active states.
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

    public init(
        id: UUID = UUID(),
        totalDuration: TimeInterval,
        startedAt: Date = Date(),
        pausedRemaining: TimeInterval? = nil
    ) {
        self.id = id
        self.totalDuration = max(1, totalDuration)
        self.startedAt = startedAt
        self.endDate = startedAt.addingTimeInterval(max(1, totalDuration))
        self.pausedRemaining = pausedRemaining.map { min(max($0, 0), max(1, totalDuration)) }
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
            pausedRemaining: remainingSeconds(at: now)
        )
    }

    public func resumed(at now: Date) -> NotchTimerState {
        guard let rem = pausedRemaining else { return self }
        let effectiveRem = max(1, rem)
        return NotchTimerState(
            id: id,
            totalDuration: totalDuration,
            startedAt: now.addingTimeInterval(-(totalDuration - effectiveRem)),
            pausedRemaining: nil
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
