import Foundation
import IOKit

/// Explicit hardware capability state for internal Mac battery presence (prevents repeated probing on desktop Macs).
public enum BatteryPresence: Sendable, Equatable {
    case unknown
    case present
    case absent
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

    public init(smcOptions: SMCSampleOptions, readSmartBattery: Bool) {
        self.smcOptions = smcOptions
        self.readSmartBattery = readSmartBattery
    }

    public var requiresAnyHardwareProbe: Bool {
        !smcOptions.isEmpty || readSmartBattery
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
        hasActiveBatteryOverride: Bool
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
        if prefs.fanAutoCurveEnabled {
            options.insert(.socTemp)
            options.insert(.fans)
        }
        if hasManualFans {
            options.insert(.fans)
        }

        return HardwareProbePlan(smcOptions: options, readSmartBattery: readBattery)
    }
}

/// Reads AppleSmartBattery IORegistry telemetry merged with SMC power/charge keys.
public enum BatteryMonitor {
    public static func readTelemetry(
        smcClient: SMCClient = SMCClient(),
        preloadedThermalPower: SMCThermalPowerSnapshot? = nil,
        preloadedControlState: SMCBatteryControlState? = nil
    ) -> BatteryTelemetry? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let installed = (dict["BatteryInstalled"] as? Bool) ?? ((dict["BatteryInstalled"] as? Int ?? 0) != 0)
        guard installed else { return nil }

        let chargePercent = dict["CurrentCapacity"] as? Int ?? 0
        let externalConnected = (dict["ExternalConnected"] as? Bool) ?? ((dict["ExternalConnected"] as? Int ?? 0) != 0)
        let isCharging = (dict["IsCharging"] as? Bool) ?? ((dict["IsCharging"] as? Int ?? 0) != 0)
        let fullyCharged = (dict["FullyCharged"] as? Bool) ?? ((dict["FullyCharged"] as? Int ?? 0) != 0)

        let rawTime = dict["TimeRemaining"] as? Int ?? 65535
        let timeRemainingMinutes: Int? = (rawTime > 0 && rawTime < 65535) ? rawTime : nil

        let designMah = dict["DesignCapacity"] as? Int ?? 0
        let rawMaxMah = dict["AppleRawMaxCapacity"] as? Int ?? (dict["MaxCapacity"] as? Int ?? 0)
        let nominalMah = dict["NominalChargeCapacity"] as? Int ?? rawMaxMah
        let rawCurrentMah = dict["AppleRawCurrentCapacity"] as? Int ?? 0
        let cycleCount = dict["CycleCount"] as? Int ?? 0

        let rawTemp = dict["Temperature"] as? Int
        let fallbackTempC = rawTemp.map { Double($0) / 100.0 }

        let amperageMa = (dict["InstantAmperage"] as? NSNumber)?.intValue
            ?? (dict["Amperage"] as? NSNumber)?.intValue
            ?? 0
        let voltageMv = dict["Voltage"] as? Int ?? 0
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

        return BatteryTelemetry(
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
        )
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

        // 3. Standard charge limit with hysteresis (only active when user enabled SysPulse charge limit).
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
