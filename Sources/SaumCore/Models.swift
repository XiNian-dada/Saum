import Foundation
@_exported import SaumSMC

// MARK: - Core System Vitals & Health Severity Models
//
// Domain models in `SaumCore` are organized by bounded context rather than a monolithic grab-bag:
// - `Models.swift`: Cross-cutting `HealthLevel` severity, kernel `MemoryPressureLevel`, and `SystemVitals`.
// - `ProcessModels.swift`: Per-PID `ProcessEntry`, hierarchical `ProcessNode`, and `HighEnergyAppItem`.
// - `StartupModels.swift`: `launchd` scopes, runtime/enablement states, `StartupIssue`, and `StartupItem`.
// - `NetworkAndStorageAuditModels.swift`: `TCPListenerBindingScope`, `ListeningPort`, log/cache entries, and `AuditSnapshot`.
// - `BatteryAndAnomalyModels.swift`: Localized SMC presentation, `BatteryTelemetry`, and actionable `Anomaly` models.

/// Overall health level aggregated across system vitals and ops checks.
public enum HealthLevel: Int, Comparable, Sendable, CaseIterable {
    case healthy = 0
    case warning = 1
    case critical = 2

    public static func < (lhs: HealthLevel, rhs: HealthLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        localizedLabel(language: .system)
    }

    public func localizedLabel(language: AppLanguage = .system) -> String {
        switch self {
        case .healthy: return L10n.string("health.label.healthy", language: language)
        case .warning: return L10n.string("health.label.warning", language: language)
        case .critical: return L10n.string("health.label.critical", language: language)
        }
    }
}

/// Kernel virtual memory pressure level from `kern.memorystatus_vm_pressure_level`.
/// Raw values `1`, `2`, and `4` match XNU's `kVMPressureNormal`, `kVMPressureWarning`, and `kVMPressureCritical`.
public enum MemoryPressureLevel: Int, Sendable, Equatable {
    case unknown = 0
    case normal = 1
    case warning = 2
    case critical = 4

    public init(rawKernelValue: Int32) {
        switch rawKernelValue {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }

    public var label: String {
        localizedLabel(language: .system)
    }

    public func localizedLabel(language: AppLanguage = .system) -> String {
        switch self {
        case .normal: return L10n.string("pressure.normal", language: language)
        case .warning: return L10n.string("pressure.warning", language: language)
        case .critical: return L10n.string("pressure.critical", language: language)
        case .unknown: return L10n.string("pressure.unknown", language: language)
        }
    }
}

/// Core hardware and OS resource vitals snapshot sampled from Mach host statistics, `sysctl`, and IOKit.
public struct SystemVitals: Sendable, Equatable {
    public let timestamp: Date
    public let cpuTotalPercent: Double
    public let gpuUtilizationPercent: Double?
    public let cpuUserPercent: Double
    public let cpuSystemPercent: Double
    public let load1: Double
    public let load5: Double
    public let load15: Double
    public let logicalCores: Int

    public let memoryTotalBytes: UInt64
    public let memoryUsedBytes: UInt64
    public let memoryAppBytes: UInt64
    public let memoryWiredBytes: UInt64
    public let memoryCompressedBytes: UInt64
    public let memoryCachedBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let memoryPressure: MemoryPressureLevel

    public let diskTotalBytes: UInt64
    public let diskFreeBytes: UInt64
    public let diskImportantFreeBytes: UInt64
    public let diskMountPath: String
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let diskRatesByDriver: [UInt64: DiskRate]

    public let netRxBytesPerSec: Double
    public let netTxBytesPerSec: Double
    public let uptimeSeconds: TimeInterval
    public let socPeakTempC: Double?
    public let systemPowerW: Double?

    public init(
        timestamp: Date,
        cpuTotalPercent: Double,
        cpuUserPercent: Double,
        cpuSystemPercent: Double,
        load1: Double,
        load5: Double,
        load15: Double,
        logicalCores: Int,
        memoryTotalBytes: UInt64,
        memoryUsedBytes: UInt64,
        memoryAppBytes: UInt64,
        memoryWiredBytes: UInt64,
        memoryCompressedBytes: UInt64,
        memoryCachedBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        memoryPressure: MemoryPressureLevel,
        diskTotalBytes: UInt64,
        diskFreeBytes: UInt64,
        diskImportantFreeBytes: UInt64,
        diskMountPath: String,
        diskReadBytesPerSec: Double = 0,
        diskWriteBytesPerSec: Double = 0,
        diskRatesByDriver: [UInt64: DiskRate] = [:],
        netRxBytesPerSec: Double,
        netTxBytesPerSec: Double,
        uptimeSeconds: TimeInterval,
        socPeakTempC: Double? = nil,
        systemPowerW: Double? = nil,
        gpuUtilizationPercent: Double? = nil
    ) {
        self.timestamp = timestamp
        self.cpuTotalPercent = cpuTotalPercent
        self.gpuUtilizationPercent = gpuUtilizationPercent
        self.cpuUserPercent = cpuUserPercent
        self.cpuSystemPercent = cpuSystemPercent
        self.load1 = load1
        self.load5 = load5
        self.load15 = load15
        self.logicalCores = logicalCores
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryAppBytes = memoryAppBytes
        self.memoryWiredBytes = memoryWiredBytes
        self.memoryCompressedBytes = memoryCompressedBytes
        self.memoryCachedBytes = memoryCachedBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.memoryPressure = memoryPressure
        self.diskTotalBytes = diskTotalBytes
        self.diskFreeBytes = diskFreeBytes
        self.diskImportantFreeBytes = diskImportantFreeBytes
        self.diskMountPath = diskMountPath
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.diskRatesByDriver = diskRatesByDriver
        self.netRxBytesPerSec = netRxBytesPerSec
        self.netTxBytesPerSec = netTxBytesPerSec
        self.uptimeSeconds = uptimeSeconds
        self.socPeakTempC = socPeakTempC
        self.systemPowerW = systemPowerW
    }

    public var memoryUsedPercent: Double {
        guard memoryTotalBytes > 0 else { return 0 }
        return min(100, Double(memoryUsedBytes) / Double(memoryTotalBytes) * 100.0)
    }

    public var diskUsedBytes: UInt64 {
        diskTotalBytes > diskFreeBytes ? diskTotalBytes - diskFreeBytes : 0
    }

    public var diskUsedPercent: Double {
        guard diskTotalBytes > 0 else { return 0 }
        return min(100, Double(diskUsedBytes) / Double(diskTotalBytes) * 100.0)
    }
}
