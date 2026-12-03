import Foundation

/// SMC fan control mode (`F{i}Md`).
public enum FanMode: Int, Sendable, Equatable {
    /// Automatic thermal fan control (raw `0` on Intel/SMC auto, or `3` for Apple Silicon `thermalmonitord` system mode).
    case auto = 0
    case manual = 1

    /// Stable, locale-independent wire/CLI token (`"auto"` or `"manual"`).
    public var rawLabel: String {
        switch self {
        case .auto: return "auto"
        case .manual: return "manual"
        }
    }
}

/// Hardware fan telemetry from AppleSMC.
public struct FanInfo: Sendable, Identifiable, Equatable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let actualRPM: Double
    public let minRPM: Double
    public let maxRPM: Double
    public let targetRPM: Double
    public let mode: FanMode
    public let rpmDataType: String

    public init(
        index: Int,
        name: String,
        actualRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        targetRPM: Double,
        mode: FanMode,
        rpmDataType: String
    ) {
        self.index = index
        self.name = name
        self.actualRPM = actualRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.mode = mode
        self.rpmDataType = rpmDataType
    }

    public var speedPercent: Double {
        guard maxRPM > minRPM else { return 0 }
        let clamped = min(max(actualRPM, minRPM), maxRPM)
        return (clamped - minRPM) / (maxRPM - minRPM) * 100.0
    }
}
