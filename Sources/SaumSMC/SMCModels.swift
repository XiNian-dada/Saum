import Foundation
import IOKit

/// Architecture: contains Foundation and IOKit value types shared by selective AppleSMC sampling and control.
/// Invariants: unsupported readings remain optional, and option bits select only requested sensor domains.
/// Troubleshooting: distinguish missing service, permission failures, and unsupported key types using typed errors.
public enum SMCError: Error, LocalizedError, Sendable, Equatable {
    case serviceNotFound
    case openFailed(kern_return_t)
    case notPrivileged
    case smcFailure(key: String, kernReturn: kern_return_t, result: UInt8)
    case invalidFanIndex(Int)
    case unsupportedType(String)

    public var errorDescription: String? {
        switch self {
        case .serviceNotFound:
            return "AppleSMC IOKit service not found."
        case .openFailed(let kernReturn):
            return "Failed to open AppleSMC connection (kern_return=\(kernReturn))."
        case .notPrivileged:
            return "Root privileges are required for SMC write operations."
        case .smcFailure(let key, let kernReturn, let result):
            return "AppleSMC call failed for key '\(key)' (kern_return=\(kernReturn), result=\(result))."
        case .invalidFanIndex(let index):
            return "Invalid fan index: \(index)."
        case .unsupportedType(let type):
            return "Unsupported SMC data type: \(type)."
        }
    }
}

public struct SMCThermalPowerSnapshot: Sendable, Equatable {
    public let socPeakTempC: Double?
    public let batteryTempC: Double?
    public let systemPowerW: Double?
    public let adapterPowerW: Double?
    public let batteryPowerW: Double?

    public static let empty = SMCThermalPowerSnapshot(
        socPeakTempC: nil,
        batteryTempC: nil,
        systemPowerW: nil,
        adapterPowerW: nil,
        batteryPowerW: nil
    )

    public init(
        socPeakTempC: Double?,
        batteryTempC: Double?,
        systemPowerW: Double?,
        adapterPowerW: Double?,
        batteryPowerW: Double?
    ) {
        self.socPeakTempC = socPeakTempC
        self.batteryTempC = batteryTempC
        self.systemPowerW = systemPowerW
        self.adapterPowerW = adapterPowerW
        self.batteryPowerW = batteryPowerW
    }
}

public struct SMCBatteryControlState: Sendable, Equatable {
    public let chargingInhibited: Bool
    public let dischargeActive: Bool
    public let supportsChargeControl: Bool
    public let supportsDischargeControl: Bool

    public static let unsupported = SMCBatteryControlState(
        chargingInhibited: false,
        dischargeActive: false,
        supportsChargeControl: false,
        supportsDischargeControl: false
    )

    public init(
        chargingInhibited: Bool,
        dischargeActive: Bool,
        supportsChargeControl: Bool,
        supportsDischargeControl: Bool
    ) {
        self.chargingInhibited = chargingInhibited
        self.dischargeActive = dischargeActive
        self.supportsChargeControl = supportsChargeControl
        self.supportsDischargeControl = supportsDischargeControl
    }
}

public struct SMCUnifiedSnapshot: Sendable, Equatable {
    public let thermalPower: SMCThermalPowerSnapshot
    public let batteryControl: SMCBatteryControlState
    public let fans: [FanInfo]?

    public init(
        thermalPower: SMCThermalPowerSnapshot,
        batteryControl: SMCBatteryControlState,
        fans: [FanInfo]?
    ) {
        self.thermalPower = thermalPower
        self.batteryControl = batteryControl
        self.fans = fans
    }
}

/// Bitmask selecting the exact AppleSMC sensor domains needed for the current sampling tick.
public struct SMCSampleOptions: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let socTemp = SMCSampleOptions(rawValue: 1 << 0)
    public static let systemPower = SMCSampleOptions(rawValue: 1 << 1)
    public static let batteryTempAndPower = SMCSampleOptions(rawValue: 1 << 2)
    public static let batteryControl = SMCSampleOptions(rawValue: 1 << 3)
    public static let fans = SMCSampleOptions(rawValue: 1 << 4)
    public static let fanTargets = SMCSampleOptions(rawValue: 1 << 5)

    public static let all: SMCSampleOptions = [
        .socTemp,
        .systemPower,
        .batteryTempAndPower,
        .batteryControl,
        .fans,
        .fanTargets
    ]
}

/// Result of a selective AppleSMC probe. Unrequested domains remain `nil`.
public struct SMCSelectiveSnapshot: Sendable, Equatable {
    public let thermalPower: SMCThermalPowerSnapshot
    public let batteryControl: SMCBatteryControlState?
    public let fans: [FanInfo]?

    public static let empty = SMCSelectiveSnapshot(thermalPower: .empty, batteryControl: nil, fans: nil)

    public init(
        thermalPower: SMCThermalPowerSnapshot,
        batteryControl: SMCBatteryControlState?,
        fans: [FanInfo]?
    ) {
        self.thermalPower = thermalPower
        self.batteryControl = batteryControl
        self.fans = fans
    }
}

struct SMCFanSpec: Sendable {
    let index: Int
    let name: String
    let minRPM: Double
    let maxRPM: Double
    let rpmDataType: String
    let hasModeKey: Bool
}
