import CoreFoundation
import Foundation
import IOKit

/// Explicit hardware capability state for internal Mac battery presence (prevents repeated probing on desktop Macs).
public enum BatteryPresence: Sendable, Equatable {
    case unknown
    case present
    case absent
}

/// Typed outcome of an AppleSmartBattery IORegistry read distinguishing definitive absence from transient IOKit failure.
public enum BatteryReadResult: Sendable, Equatable {
    case present(BatteryTelemetry)
    case absent
    case transientError
}

/// Stateful battery presence tracker preventing single transient IOKit errors from permanently disabling sampling.
public struct BatteryPresenceTracker: Sendable, Equatable {
    public private(set) var presence: BatteryPresence
    public private(set) var consecutiveAbsentReads: Int = 0
    public let unknownAbsentThreshold: Int
    public let presentAbsentThreshold: Int

    public init(
        initialPresence: BatteryPresence = .unknown,
        unknownAbsentThreshold: Int = 2,
        presentAbsentThreshold: Int = 3
    ) {
        self.presence = initialPresence
        self.unknownAbsentThreshold = max(1, unknownAbsentThreshold)
        self.presentAbsentThreshold = max(1, presentAbsentThreshold)
    }

    public mutating func record(
        _ result: BatteryReadResult,
        previousTelemetry: BatteryTelemetry?
    ) -> (telemetry: BatteryTelemetry?, shouldPublish: Bool, isFreshPresent: Bool) {
        switch result {
        case .present(let telemetry):
            presence = .present
            consecutiveAbsentReads = 0
            return (telemetry, true, true)

        case .transientError:
            // Preserve current presence & last valid telemetry so future ticks retry automatically.
            consecutiveAbsentReads = 0
            return (previousTelemetry, false, false)

        case .absent:
            consecutiveAbsentReads += 1
            if presence == .present {
                if consecutiveAbsentReads >= presentAbsentThreshold {
                    presence = .absent
                    return (nil, true, false)
                }
                return (previousTelemetry, false, false)
            } else {
                if consecutiveAbsentReads >= unknownAbsentThreshold {
                    presence = .absent
                }
                return (nil, true, false)
            }
        }
    }

    public mutating func resetForManualRefresh() {
        if presence == .absent {
            presence = .unknown
        }
        consecutiveAbsentReads = 0
    }
}

/// Active UI tab identifier mirrored for core hardware probe planning.
public enum HardwareConsumerTab: Sendable, Equatable {
    case overview
    case processes
    case battery
    case fans
    case startup
    case ports
}

/// Exact set of hardware probes required for the current tick.
public struct HardwareProbePlan: Sendable, Equatable {
    public let smcOptions: SMCSampleOptions
    public let readSmartBattery: Bool
    /// True only when the popover is closed and non-critical vitals (load averages, swap/disk cadence, network) may run in lightweight mode.
    public let useLightweightClosedVitals: Bool

    public init(
        smcOptions: SMCSampleOptions,
        readSmartBattery: Bool,
        useLightweightClosedVitals: Bool = false
    ) {
        self.smcOptions = smcOptions
        self.readSmartBattery = readSmartBattery
        self.useLightweightClosedVitals = useLightweightClosedVitals
    }

    public var requiresAnyHardwareProbe: Bool {
        !smcOptions.isEmpty || readSmartBattery
    }

    public func covers(_ requestedPlan: HardwareProbePlan) -> Bool {
        smcOptions.isSuperset(of: requestedPlan.smcOptions)
            && (!requestedPlan.readSmartBattery || readSmartBattery)
            && (!useLightweightClosedVitals || requestedPlan.useLightweightClosedVitals)
    }
}

/// Pure demand planner computing the minimal SMC/SmartBattery probe set for the active UI, menu bar, and automations.
public enum HardwareProbePlanner {
    public static func plan(
        isPopoverOpen: Bool,
        showSettings: Bool,
        selectedTab: HardwareConsumerTab,
        prefs: UserPreferences,
        batteryPresence: BatteryPresence,
        isTopUpActive: Bool,
        isDischargeActive: Bool,
        hasManualFans: Bool,
        hasActiveBatteryOverride: Bool,
        isKeepAwakeActive: Bool = false,
        needsBackgroundBatteryHints: Bool = false
    ) -> HardwareProbePlan {
        var options: SMCSampleOptions = []
        var readBattery = false
        let mayHaveBattery = (batteryPresence != .absent)

        // 1. Visible popover tab consumers (only when popover is open and not obscured by Settings).
        if isPopoverOpen && !showSettings {
            switch selectedTab {
            case .overview:
                if prefs.showOverviewCPU {
                    options.insert(.socTemp)
                }
                if prefs.showOverviewNetFans {
                    options.insert(.fans)
                }
                if prefs.showOverviewBattery && mayHaveBattery {
                    readBattery = true
                    options.insert(.batteryTempAndPower)
                    options.insert(.batteryControl)
                }
            case .battery:
                if mayHaveBattery {
                    readBattery = true
                    options.insert(.batteryTempAndPower)
                    options.insert(.batteryControl)
                }
            case .fans:
                options.insert(.socTemp)
                options.insert(.fans)
                options.insert(.fanTargets)
            case .processes, .startup, .ports:
                break
            }
        }

        // 2. Menu bar consumers.
        if !prefs.menuBarDotOnly {
            if prefs.showMenuBarBattery && mayHaveBattery {
                readBattery = true
                options.insert(.batteryControl)
            }
            if prefs.showMenuBarPowerWatts {
                options.insert(.systemPower)
            }
            if prefs.showMenuBarTemp {
                options.insert(.socTemp)
            }
            if prefs.showMenuBarFanRPM {
                options.insert(.fans)
            }
        }

        // 3. Background safety & automation consumers.
        if mayHaveBattery && (prefs.chargeLimitEnabled || isTopUpActive || isDischargeActive || hasActiveBatteryOverride) {
            readBattery = true
            options.insert(.batteryControl)
        }
        if mayHaveBattery && (isKeepAwakeActive || needsBackgroundBatteryHints) {
            readBattery = true
        }
        if prefs.fanAutoCurveEnabled {
            options.insert(.socTemp)
            options.insert(.fans)
        }
        if hasManualFans {
            options.insert(.fans)
        }

        return HardwareProbePlan(
            smcOptions: options,
            readSmartBattery: readBattery,
            useLightweightClosedVitals: !isPopoverOpen
        )
    }
}

public enum BatteryTelemetryPublicationPolicy {
    public static func showsClosedStatus(prefs: UserPreferences, hasHardwareNotchScreen: Bool) -> Bool {
        let menuBar = prefs.showMenuBarBattery && !prefs.menuBarDotOnly
        let island = prefs.notchIslandEnabled && prefs.notchShowSystemPulse
            && (hasHardwareNotchScreen || prefs.notchExternalFeedback)
        return menuBar || island
    }

    public static func shouldPublishClosedStatus(
        from previous: BatteryTelemetry?,
        to next: BatteryTelemetry?,
        prefs: UserPreferences,
        hasHardwareNotchScreen: Bool
    ) -> Bool {
        guard showsClosedStatus(prefs: prefs, hasHardwareNotchScreen: hasHardwareNotchScreen) else { return false }
        guard let previous, let next else { return previous != next }
        return previous.chargePercent != next.chargePercent
            || previous.isCharging != next.isCharging
            || previous.isExternalConnected != next.isExternalConnected
            || previous.isChargingInhibitedSMC != next.isChargingInhibitedSMC
            || previous.isAdapterInhibitedSMC != next.isAdapterInhibitedSMC
    }
}

/// Reads AppleSmartBattery IORegistry telemetry merged with SMC power/charge keys.
public enum BatteryMonitor {
    public static func readTelemetry(
        smcClient: SMCClient = SMCClient(),
        preloadedThermalPower: SMCThermalPowerSnapshot? = nil,
        preloadedControlState: SMCBatteryControlState? = nil
    ) -> BatteryTelemetry? {
        switch readTelemetryResult(
            smcClient: smcClient,
            preloadedThermalPower: preloadedThermalPower,
            preloadedControlState: preloadedControlState
        ) {
        case .present(let telemetry):
            return telemetry
        case .absent, .transientError:
            return nil
        }
    }

    public static func readTelemetryResult(
        smcClient: SMCClient = SMCClient(),
        preloadedThermalPower: SMCThermalPowerSnapshot? = nil,
        preloadedControlState: SMCBatteryControlState? = nil
    ) -> BatteryReadResult {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return .absent }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
            return .transientError
        }

        return parseTelemetryResult(
            from: dict,
            smcClient: smcClient,
            preloadedThermalPower: preloadedThermalPower,
            preloadedControlState: preloadedControlState
        )
    }

    public static func mergeSelectiveThermalPower(
        sampled: SMCThermalPowerSnapshot,
        options: SMCSampleOptions,
        previousVitals: SystemVitals?,
        previousBattery: BatteryTelemetry?
    ) -> SMCThermalPowerSnapshot {
        SMCThermalPowerSnapshot(
            socPeakTempC: options.contains(.socTemp) ? sampled.socPeakTempC : previousVitals?.socPeakTempC,
            batteryTempC: options.contains(.batteryTempAndPower) ? sampled.batteryTempC : previousBattery?.batteryTempC,
            systemPowerW: (options.contains(.systemPower) || options.contains(.batteryTempAndPower))
                ? sampled.systemPowerW
                : (previousVitals?.systemPowerW ?? previousBattery?.systemPowerW),
            adapterPowerW: options.contains(.batteryTempAndPower) ? sampled.adapterPowerW : previousBattery?.adapterPowerW,
            batteryPowerW: options.contains(.batteryTempAndPower) ? sampled.batteryPowerW : previousBattery?.batteryPowerW
        )
    }

    public static func parseTelemetryResult(
        from dict: [String: Any],
        smcClient: SMCClient = SMCClient(),
        preloadedThermalPower: SMCThermalPowerSnapshot? = nil,
        preloadedControlState: SMCBatteryControlState? = nil
    ) -> BatteryReadResult {
        func integerValue(_ key: String, fallback: Int = 0) -> Int {
            dict[key] as? Int ?? fallback
        }

        func booleanValue(_ key: String) -> Bool {
            (dict[key] as? Bool) ?? ((dict[key] as? Int ?? 0) != 0)
        }

        let installed: Bool
        if let boolVal = dict["BatteryInstalled"] as? Bool {
            installed = boolVal
        } else if let intVal = dict["BatteryInstalled"] as? Int {
            installed = intVal != 0
        } else {
            return .transientError
        }
        guard installed else { return .absent }

        // AppleSmartBattery reports CurrentCapacity as percent, with raw mAh in AppleRawCurrentCapacity.
        // NSNumber booleans and integral floating-point values can bridge to Int, so reject their CF types first.
        guard let rawCapacity = dict["CurrentCapacity"], let number = rawCapacity as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number),
              let chargePercent = rawCapacity as? Int, (0...100).contains(chargePercent) else { return .transientError }
        let externalConnected = booleanValue("ExternalConnected")
        let isCharging = booleanValue("IsCharging")
        let fullyCharged = booleanValue("FullyCharged")

        let rawTime = integerValue("TimeRemaining", fallback: 65535)
        let timeRemainingMinutes: Int? = (rawTime > 0 && rawTime < 65535) ? rawTime : nil

        let designMah = integerValue("DesignCapacity")
        let rawMaxMah = integerValue("AppleRawMaxCapacity", fallback: integerValue("MaxCapacity"))
        let nominalMah = integerValue("NominalChargeCapacity", fallback: rawMaxMah)
        let rawCurrentMah = integerValue("AppleRawCurrentCapacity")
        let cycleCount = integerValue("CycleCount")

        let rawTemp = dict["Temperature"] as? Int
        let fallbackTempC = rawTemp.map { Double($0) / 100.0 }

        let amperageMa = (dict["InstantAmperage"] as? NSNumber)?.intValue
            ?? (dict["Amperage"] as? NSNumber)?.intValue
            ?? 0
        let voltageMv = integerValue("Voltage")
        let batterySerial = dict["Serial"] as? String

        let adapter = dict["AdapterDetails"] as? [String: Any]
        let adapterWatts = adapter?["Watts"] as? Int
        let adapterVoltageMv = adapter?["AdapterVoltage"] as? Int
        let adapterAmperageMa = adapter?["Current"] as? Int
        let adapterName = adapter?["Name"] as? String
        let adapterManufacturer = adapter?["Manufacturer"] as? String
        let adapterSerial = adapter?["SerialString"] as? String

        let thermalPower = preloadedThermalPower ?? smcClient.readThermalAndPower()
        let controlState = preloadedControlState ?? smcClient.readBatteryControlState()
        let resolvedBatteryPowerW = Self.resolveBatteryPowerW(
            amperageMa: amperageMa,
            voltageMv: voltageMv,
            isExternalConnected: externalConnected,
            isCharging: isCharging,
            isChargingInhibitedSMC: controlState.chargingInhibited,
            adapterPowerW: thermalPower.adapterPowerW,
            systemPowerW: thermalPower.systemPowerW,
            smcBatteryPowerW: thermalPower.batteryPowerW
        )

        return .present(BatteryTelemetry(
            isPresent: true,
            chargePercent: chargePercent,
            isExternalConnected: externalConnected,
            isCharging: isCharging,
            isFullyCharged: fullyCharged,
            timeRemainingMinutes: timeRemainingMinutes,
            designCapacityMah: designMah,
            rawMaxCapacityMah: rawMaxMah,
            nominalMaxCapacityMah: nominalMah,
            rawCurrentCapacityMah: rawCurrentMah,
            cycleCount: cycleCount,
            batteryTempC: thermalPower.batteryTempC ?? fallbackTempC,
            batteryAmperageMa: amperageMa,
            batteryVoltageMv: voltageMv,
            batteryPowerW: resolvedBatteryPowerW,
            systemPowerW: thermalPower.systemPowerW,
            adapterPowerW: thermalPower.adapterPowerW,
            adapterWatts: adapterWatts,
            adapterVoltageMv: adapterVoltageMv,
            adapterAmperageMa: adapterAmperageMa,
            adapterName: adapterName,
            adapterManufacturer: adapterManufacturer,
            adapterSerial: adapterSerial,
            batterySerial: batterySerial,
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            isChargingInhibitedSMC: controlState.chargingInhibited,
            isAdapterInhibitedSMC: controlState.dischargeActive,
            supportsChargeControl: controlState.supportsChargeControl,
            supportsDischargeControl: controlState.supportsDischargeControl
        ))
    }

    public static func resolveBatteryPowerW(
        amperageMa: Int,
        voltageMv: Int,
        isExternalConnected: Bool = true,
        isCharging: Bool,
        isChargingInhibitedSMC: Bool = false,
        adapterPowerW: Double?,
        systemPowerW: Double?,
        smcBatteryPowerW: Double?
    ) -> Double? {
        if voltageMv > 0 && amperageMa != 0 {
            let iv = (Double(amperageMa) * Double(voltageMv)) / 1_000_000.0
            if abs(iv) >= 0.05 {
                return iv
            }
        }
        if isExternalConnected, let adpW = adapterPowerW, let sysW = systemPowerW {
            let excess = adpW - sysW
            if isCharging && excess > 0.3 {
                return excess
            }
            if !isChargingInhibitedSMC && excess >= 4.0 {
                return excess
            }
            if excess >= 8.0 {
                return excess
            }
        }
        return smcBatteryPowerW
    }
}

/// Pure charge limit, hysteresis, top-up, and discharge safety state machine.
public enum BatteryChargeController {
    public enum Action: Sendable, Equatable {
        case none
        case allowCharging
        case pauseCharging
        case enableDischarge
        case disableDischarge(allowCharging: Bool)
        case completeTopUp
        case completeDischarge(allowCharging: Bool)
    }

    public static func decide(
        telemetry: BatteryTelemetry,
        limitEnabled: Bool,
        limitPercent: Int,
        hysteresis: Int,
        isTopUpActive: Bool,
        isDischargeActive: Bool
    ) -> Action {
        let safeLimit = min(100, max(20, limitPercent))
        let safeHysteresis = max(1, hysteresis)

        // 1. Discharge mode safety guard: auto-stop if unplugged, <= 15% floor, or target limit reached.
        if isDischargeActive {
            if !telemetry.isExternalConnected
                || telemetry.chargePercent <= 15
                || telemetry.chargePercent <= safeLimit {
                let allow = !limitEnabled || telemetry.chargePercent < safeLimit
                return .completeDischarge(allowCharging: allow)
            }
            if !telemetry.isAdapterInhibitedSMC {
                return .enableDischarge
            }
            return .none
        }

        // If SMC discharge flag remained set externally after user turned discharge off, clear it cleanly.
        if telemetry.isAdapterInhibitedSMC && !isDischargeActive {
            let allow = !limitEnabled || telemetry.chargePercent < safeLimit
            return .disableDischarge(allowCharging: allow)
        }

        // 2. Top-up mode: charge to 100%, then restore normal limit state.
        if isTopUpActive {
            if telemetry.chargePercent >= 100 || telemetry.isFullyCharged {
                return .completeTopUp
            }
            if telemetry.isChargingInhibitedSMC {
                return .allowCharging
            }
            return .none
        }

        // 3. Standard charge limit with hysteresis (only active when user enabled Saum charge limit).
        guard limitEnabled, telemetry.isExternalConnected else {
            return .none
        }

        if telemetry.chargePercent >= safeLimit && !telemetry.isChargingInhibitedSMC {
            return .pauseCharging
        }

        let resumeThreshold = max(20, safeLimit - safeHysteresis)
        if telemetry.chargePercent <= resumeThreshold && telemetry.isChargingInhibitedSMC {
            return .allowCharging
        }

        return .none
    }
}
