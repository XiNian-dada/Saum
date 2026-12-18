import Foundation
import SaumSMC

// MARK: - Localized SMC Presentation, Battery Telemetry & Actionable Anomaly Models

extension FanMode {
    public var label: String {
        localizedLabel(language: .system)
    }

    public func localizedLabel(language: AppLanguage = .system) -> String {
        switch self {
        case .auto: return L10n.string("fans.mode.auto", language: language)
        case .manual: return L10n.string("fans.mode.manual", language: language)
        }
    }
}

extension FanInfo {
    public func localizedName(totalFans: Int, language: AppLanguage = .system) -> String {
        if totalFans == 2 {
            return index == 0
                ? L10n.string("fans.name.left", language: language)
                : L10n.string("fans.name.right", language: language)
        }
        return L10n.format("fans.name.numbered_fmt", language: language, index)
    }
}

extension SMCError {
    public func localizedMessage(language: AppLanguage = .system) -> String {
        switch self {
        case .serviceNotFound:
            return L10n.string("error.smc.no_service", language: language)
        case .openFailed(let kr):
            return L10n.format("error.smc.open_failed_fmt", language: language, kr)
        case .notPrivileged:
            return L10n.string("error.smc.not_privileged", language: language)
        case .smcFailure(let key, let kr, let result):
            return L10n.format("error.smc.call_failed_fmt", language: language, key, kr, result)
        case .invalidFanIndex(let index):
            return L10n.format("error.smc.invalid_fan_fmt", language: language, index)
        case .unsupportedType(let type):
            return L10n.format("error.smc.unsupported_type_fmt", language: language, type)
        }
    }
}

/// Fan control command requested from UI or CLI.
public enum FanControlRequest: Sendable, Equatable {
    case restoreAuto(fanIndex: Int?)
    case setTargetRPM(fanIndex: Int?, rpm: Double)
}

/// Battery & adapter telemetry merged from `AppleSmartBattery` and `AppleSMC`.
public struct BatteryTelemetry: Sendable, Equatable {
    public let isPresent: Bool
    public let chargePercent: Int
    public let isExternalConnected: Bool
    public let isCharging: Bool
    public let isFullyCharged: Bool
    public let timeRemainingMinutes: Int?

    public let designCapacityMah: Int
    public let rawMaxCapacityMah: Int
    public let nominalMaxCapacityMah: Int
    public let rawCurrentCapacityMah: Int
    public let cycleCount: Int

    public let batteryTempC: Double?
    public let batteryAmperageMa: Int
    public let batteryVoltageMv: Int
    public let batteryPowerW: Double?
    public let systemPowerW: Double?
    public let adapterPowerW: Double?

    public let adapterWatts: Int?
    public let adapterVoltageMv: Int?
    public let adapterAmperageMa: Int?
    public let adapterName: String?
    public let adapterManufacturer: String?
    public let adapterSerial: String?
    public let batterySerial: String?

    public let isLowPowerModeEnabled: Bool
    public let isChargingInhibitedSMC: Bool
    public let isAdapterInhibitedSMC: Bool
    public let supportsChargeControl: Bool
    public let supportsDischargeControl: Bool

    public init(
        isPresent: Bool,
        chargePercent: Int,
        isExternalConnected: Bool,
        isCharging: Bool,
        isFullyCharged: Bool,
        timeRemainingMinutes: Int?,
        designCapacityMah: Int,
        rawMaxCapacityMah: Int,
        nominalMaxCapacityMah: Int,
        rawCurrentCapacityMah: Int,
        cycleCount: Int,
        batteryTempC: Double?,
        batteryAmperageMa: Int,
        batteryVoltageMv: Int,
        batteryPowerW: Double?,
        systemPowerW: Double?,
        adapterPowerW: Double?,
        adapterWatts: Int?,
        adapterVoltageMv: Int?,
        adapterAmperageMa: Int?,
        adapterName: String?,
        adapterManufacturer: String?,
        adapterSerial: String?,
        batterySerial: String?,
        isLowPowerModeEnabled: Bool,
        isChargingInhibitedSMC: Bool,
        isAdapterInhibitedSMC: Bool,
        supportsChargeControl: Bool,
        supportsDischargeControl: Bool
    ) {
        self.isPresent = isPresent
        self.chargePercent = chargePercent
        self.isExternalConnected = isExternalConnected
        self.isCharging = isCharging
        self.isFullyCharged = isFullyCharged
        self.timeRemainingMinutes = timeRemainingMinutes
        self.designCapacityMah = designCapacityMah
        self.rawMaxCapacityMah = rawMaxCapacityMah
        self.nominalMaxCapacityMah = nominalMaxCapacityMah
        self.rawCurrentCapacityMah = rawCurrentCapacityMah
        self.cycleCount = cycleCount
        self.batteryTempC = batteryTempC
        self.batteryAmperageMa = batteryAmperageMa
        self.batteryVoltageMv = batteryVoltageMv
        self.batteryPowerW = batteryPowerW
        self.systemPowerW = systemPowerW
        self.adapterPowerW = adapterPowerW
        self.adapterWatts = adapterWatts
        self.adapterVoltageMv = adapterVoltageMv
        self.adapterAmperageMa = adapterAmperageMa
        self.adapterName = adapterName
        self.adapterManufacturer = adapterManufacturer
        self.adapterSerial = adapterSerial
        self.batterySerial = batterySerial
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.isChargingInhibitedSMC = isChargingInhibitedSMC
        self.isAdapterInhibitedSMC = isAdapterInhibitedSMC
        self.supportsChargeControl = supportsChargeControl
        self.supportsDischargeControl = supportsDischargeControl
    }

    public var rawHealthPercent: Double {
        guard designCapacityMah > 0 else { return 0 }
        return min(100, Double(rawMaxCapacityMah) / Double(designCapacityMah) * 100.0)
    }

    public var nominalHealthPercent: Double {
        guard designCapacityMah > 0 else { return 0 }
        return min(100, Double(nominalMaxCapacityMah) / Double(designCapacityMah) * 100.0)
    }
}

/// Category used to route an anomaly click to the relevant UI tab.
public enum AnomalyCategory: String, Sendable, Equatable {
    case cpu
    case memory
    case disk
    case startup
    case network
    case logs
    case fans
    case battery
}

/// Structured target reference enabling direct in-alert actions and exact tab routing.
public enum AnomalyTarget: Sendable, Equatable {
    case process(pid: Int32, name: String, canTerminate: Bool)
    case memory
    case diskSpace
    case diskWrite
    case startupItem(id: String, label: String, plistPath: String, canToggle: Bool)
    case listeningPort(id: String, command: String, pid: Int32, port: Int, address: String, user: String)
    case largeLog(path: String, name: String)
    case none
}

/// Actionable diagnostic alert produced by `AnomalyEngine`.
public struct Anomaly: Sendable, Identifiable, Equatable {
    public let id: String
    public let muteKey: String
    public let severity: HealthLevel
    public let title: String
    public let detail: String
    public let advice: String
    public let category: AnomalyCategory
    public let target: AnomalyTarget

    public init(
        id: String,
        muteKey: String? = nil,
        severity: HealthLevel,
        title: String,
        detail: String,
        advice: String = "",
        category: AnomalyCategory,
        target: AnomalyTarget = .none
    ) {
        self.id = id
        self.muteKey = muteKey ?? id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.advice = advice
        self.category = category
        self.target = target
    }
}
