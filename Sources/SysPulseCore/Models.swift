import Foundation
@_exported import SysPulseSMC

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

/// Core hardware and OS resource vitals snapshot.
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

/// Process row with identity context, Energy Impact, and optional sustained runaway-CPU duration tracking.
public struct ProcessEntry: Sendable, Identifiable, Equatable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let cpuPercent: Double
    public let energyImpact: Double
    public let rssBytes: UInt64
    public let elapsedText: String
    public let name: String
    public let executablePath: String
    public let commandLine: String
    public let appGroupName: String?
    public let contextDetail: String?
    public let isOwnedByCurrentUser: Bool
    public let sustainedHighCPUSeconds: TimeInterval

    public init(
        pid: Int32,
        ppid: Int32,
        uid: UInt32,
        cpuPercent: Double,
        energyImpact: Double? = nil,
        rssBytes: UInt64,
        elapsedText: String,
        name: String,
        executablePath: String,
        commandLine: String = "",
        appGroupName: String? = nil,
        contextDetail: String? = nil,
        isOwnedByCurrentUser: Bool,
        sustainedHighCPUSeconds: TimeInterval
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.cpuPercent = cpuPercent
        self.energyImpact = energyImpact ?? cpuPercent
        self.rssBytes = rssBytes
        self.elapsedText = elapsedText
        self.name = name
        self.executablePath = executablePath
        self.commandLine = commandLine.isEmpty ? executablePath : commandLine
        self.appGroupName = appGroupName
        self.contextDetail = contextDetail
        self.isOwnedByCurrentUser = isOwnedByCurrentUser
        self.sustainedHighCPUSeconds = sustainedHighCPUSeconds
    }
}

/// Tree node representing a process, its child hierarchy, and aggregated resource usage.
public struct ProcessNode: Sendable, Identifiable, Equatable {
    public var id: Int32 { entry.pid }
    public let entry: ProcessEntry
    public let children: [ProcessNode]
    public let totalCPUPercent: Double
    public let totalEnergyImpact: Double
    public let totalRSSBytes: UInt64
    public let totalProcessCount: Int
    public let ancestorNames: [String]

    public init(
        entry: ProcessEntry,
        children: [ProcessNode],
        totalCPUPercent: Double,
        totalEnergyImpact: Double? = nil,
        totalRSSBytes: UInt64,
        totalProcessCount: Int,
        ancestorNames: [String]
    ) {
        self.entry = entry
        self.children = children
        self.totalCPUPercent = totalCPUPercent
        self.totalEnergyImpact = totalEnergyImpact ?? totalCPUPercent
        self.totalRSSBytes = totalRSSBytes
        self.totalProcessCount = totalProcessCount
        self.ancestorNames = ancestorNames
    }
}

/// App or process group that currently exceeds the significant energy impact threshold.
public struct HighEnergyAppItem: Sendable, Identifiable, Equatable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let displayName: String
    public let executablePath: String
    public let energyImpact: Double
    public let cpuPercent: Double
    public let processCount: Int
    public let isSystemService: Bool

    public init(
        pid: Int32,
        displayName: String,
        executablePath: String,
        energyImpact: Double,
        cpuPercent: Double,
        processCount: Int,
        isSystemService: Bool
    ) {
        self.pid = pid
        self.displayName = displayName
        self.executablePath = executablePath
        self.energyImpact = energyImpact
        self.cpuPercent = cpuPercent
        self.processCount = processCount
        self.isSystemService = isSystemService
    }
}

/// Launchd plist directory scope.
public enum StartupScope: String, Sendable, Equatable {
    case userAgent
    case globalAgent
    case globalDaemon

    public var domain: StartupDomain { self == .globalDaemon ? .system : .gui }

    public var displayName: String {
        localizedDisplayName(language: .system)
    }

    public func localizedDisplayName(language: AppLanguage = .system) -> String {
        switch self {
        case .userAgent: return L10n.string("startup.scope.user", language: language)
        case .globalAgent: return L10n.string("startup.scope.global_agent", language: language)
        case .globalDaemon: return L10n.string("startup.scope.daemon", language: language)
        }
    }
}

public enum StartupDomain: Hashable, Sendable {
    case gui
    case system

    public func target(userID: UInt32) -> String {
        self == .system ? "system" : "gui/\(userID)"
    }
}

public enum StartupRuntimeState: Sendable, Equatable {
    case unknown
    case notLoaded
    case loaded
    case running

    public func localizedLabel(language: AppLanguage = .system) -> String {
        let key: String
        switch self {
        case .unknown: key = "startup.badge.runtime_unknown"
        case .notLoaded: key = "startup.badge.idle"
        case .loaded: key = "startup.badge.loaded"
        case .running: key = "startup.badge.running"
        }
        return L10n.string(key, language: language)
    }
}

public enum StartupEnablement: Sendable, Equatable {
    case unknown
    case enabled
    case disabled

    public func localizedLabel(language: AppLanguage = .system) -> String? {
        switch self {
        case .enabled: return nil
        case .disabled: return L10n.string("startup.badge.disabled", language: language)
        case .unknown: return L10n.string("startup.badge.enablement_unknown", language: language)
        }
    }
}

/// Diagnosed startup configuration or runtime issue.
public enum StartupIssue: Sendable, Equatable {
    case none
    case crashLoop(runs: Int, exitCode: Int)
    case brokenPlist(reason: String)
    case missingExecutable(path: String)
    case nonZeroExit(code: Int)

    public var hasProblem: Bool {
        switch self {
        case .none: return false
        case .nonZeroExit(let code): return code != -9
        case .crashLoop, .brokenPlist, .missingExecutable: return true
        }
    }

    public var severity: HealthLevel {
        switch self {
        case .none: return .healthy
        case .crashLoop: return .critical
        case .brokenPlist, .missingExecutable: return .warning
        case .nonZeroExit(let code): return code == -9 ? .healthy : .warning
        }
    }
}

/// Inspected LaunchAgent or LaunchDaemon item.
public struct StartupItem: Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let scope: StartupScope
    public let plistPath: String
    public let executablePath: String?
    public let runtimeState: StartupRuntimeState
    public let pid: Int32?
    public let enablement: StartupEnablement
    public let lastExitCode: Int?
    public let runs: Int?
    public let keepAlive: Bool
    public let runAtLoad: Bool
    public let issue: StartupIssue
    public let isThirdParty: Bool

    public var domain: StartupDomain { scope.domain }
    public var isLoaded: Bool { runtimeState == .loaded || runtimeState == .running }
    public var isRunning: Bool { runtimeState == .running }
    public var isDisabled: Bool { enablement == .disabled }

    public init(
        id: String,
        label: String,
        scope: StartupScope,
        plistPath: String,
        executablePath: String?,
        isLoaded: Bool,
        isRunning: Bool,
        pid: Int32?,
        isDisabled: Bool,
        lastExitCode: Int?,
        runs: Int?,
        keepAlive: Bool,
        runAtLoad: Bool,
        issue: StartupIssue,
        isThirdParty: Bool
    ) {
        self.init(
            id: id, label: label, scope: scope, plistPath: plistPath, executablePath: executablePath,
            runtimeState: isRunning ? .running : (isLoaded ? .loaded : .notLoaded), pid: pid,
            enablement: isDisabled ? .disabled : .enabled, lastExitCode: lastExitCode, runs: runs,
            keepAlive: keepAlive, runAtLoad: runAtLoad, issue: issue, isThirdParty: isThirdParty
        )
    }

    public init(
        id: String,
        label: String,
        scope: StartupScope,
        plistPath: String,
        executablePath: String?,
        runtimeState: StartupRuntimeState,
        pid: Int32?,
        enablement: StartupEnablement,
        lastExitCode: Int?,
        runs: Int?,
        keepAlive: Bool,
        runAtLoad: Bool,
        issue: StartupIssue,
        isThirdParty: Bool
    ) {
        self.id = id
        self.label = label
        self.scope = scope
        self.plistPath = plistPath
        self.executablePath = executablePath
        self.runtimeState = runtimeState
        self.pid = pid
        self.enablement = enablement
        self.lastExitCode = lastExitCode
        self.runs = runs
        self.keepAlive = keepAlive
        self.runAtLoad = runAtLoad
        self.issue = issue
        self.isThirdParty = isThirdParty
    }

    public var canToggleInUserDomain: Bool {
        domain == .gui && enablement != .unknown
    }

    public struct DisplayIdentity: Sendable, Equatable {
        public let title: String
        public let identifier: String?
        public let disambiguator: String?

        public init(title: String, identifier: String?, disambiguator: String?) {
            self.title = title
            self.identifier = identifier
            self.disambiguator = disambiguator
        }
    }

    /// Resolves the friendly app title (if inside an `.app` bundle) plus the underlying launchd label.
    public var baseDisplayIdentity: (title: String, identifier: String?) {
        if let exec = executablePath {
            let parts = exec.split(separator: "/")
            if let appPart = parts.first(where: { $0.hasSuffix(".app") }) {
                let appName = String(appPart.dropLast(4))
                if !appName.isEmpty && appName.caseInsensitiveCompare(label) != .orderedSame {
                    return (appName, label)
                }
            }
        }
        return (label, nil)
    }

    /// Resolves display identities for a list of startup items, adding a compact suffix from `label`
    /// ONLY when multiple items share the same display title with distinct launchd labels.
    public static func resolvedDisplayIdentities(for items: [StartupItem]) -> [String: DisplayIdentity] {
        var bases: [String: (title: String, identifier: String?)] = [:]
        bases.reserveCapacity(items.count)
        var groupsByTitle: [String: [StartupItem]] = [:]

        for item in items {
            let base = item.baseDisplayIdentity
            bases[item.id] = base
            groupsByTitle[base.title.lowercased(), default: []].append(item)
        }

        var result: [String: DisplayIdentity] = [:]
        result.reserveCapacity(items.count)

        for (_, group) in groupsByTitle {
            let uniqueLabels = Set(group.map { $0.label.lowercased() })
            guard group.count > 1, uniqueLabels.count > 1 else {
                for item in group {
                    let base = bases[item.id] ?? (item.label, nil)
                    result[item.id] = DisplayIdentity(title: base.title, identifier: base.identifier, disambiguator: nil)
                }
                continue
            }

            let tokenized: [(item: StartupItem, segments: [String])] = group.map { item in
                let stripped = item.label.hasSuffix(".plist") ? String(item.label.dropLast(6)) : item.label
                let segs = stripped.split(separator: ".").map(String.init)
                return (item, segs)
            }

            var commonPrefixCount = 0
            if let first = tokenized.first?.segments {
                let minLen = tokenized.map(\.segments.count).min() ?? 0
                while commonPrefixCount < minLen {
                    let candidate = first[commonPrefixCount].lowercased()
                    if tokenized.allSatisfy({ $0.segments[commonPrefixCount].lowercased() == candidate }) {
                        commonPrefixCount += 1
                    } else {
                        break
                    }
                }
            }

            let lastSegCounts: [String: Int] = tokenized.reduce(into: [:]) { acc, entry in
                if let last = entry.segments.last?.lowercased() {
                    acc[last, default: 0] += 1
                }
            }

            for (item, segs) in tokenized {
                let base = bases[item.id] ?? (item.label, nil)
                let suffix: String
                if commonPrefixCount > 0 {
                    let tail = segs.dropFirst(commonPrefixCount).joined(separator: ".")
                    if !tail.isEmpty {
                        suffix = tail
                    } else if let last = segs.last, !last.isEmpty {
                        suffix = last
                    } else {
                        suffix = item.label
                    }
                } else if let last = segs.last,
                          !last.isEmpty,
                          (lastSegCounts[last.lowercased()] ?? 0) == 1,
                          last.caseInsensitiveCompare(base.title) != .orderedSame {
                    suffix = last
                } else {
                    suffix = item.label
                }

                result[item.id] = DisplayIdentity(
                    title: base.title,
                    identifier: base.identifier,
                    disambiguator: suffix.isEmpty ? nil : suffix
                )
            }
        }

        return result
    }
}

/// The scope of the local socket binding. Network reachability also depends on routing and firewall rules.
public enum TCPListenerBindingScope: Sendable, Equatable {
    case loopback
    case wildcard
    case interface
    case unknown

    public var includesNonLoopback: Bool { self == .wildcard || self == .interface }

    public func localizedLabel(language: AppLanguage = .system) -> String {
        let key: String
        switch self {
        case .loopback: key = "ports.badge.local"
        case .wildcard: key = "ports.badge.wildcard"
        case .interface: key = "ports.badge.interface"
        case .unknown: key = "ports.badge.unknown"
        }
        return L10n.string(key, language: language)
    }
}

/// Active TCP listening socket reported by `lsof`, enriched with Darwin process display name resolution.
public struct ListeningPort: Sendable, Identifiable, Equatable {
    public let id: String
    public let command: String
    public let rawCommand: String
    public let hasReliableName: Bool
    public let pid: Int32
    public let user: String
    public let protocolVersion: String
    public let address: String
    public let port: Int
    public let bindingScope: TCPListenerBindingScope
    public let isExpectedSystemService: Bool

    public var isExposedToNetwork: Bool { bindingScope.includesNonLoopback }
    public var needsNetworkWarning: Bool { isExposedToNetwork && !isExpectedSystemService }

    public init(
        id: String,
        command: String,
        rawCommand: String? = nil,
        hasReliableName: Bool = true,
        pid: Int32,
        user: String,
        protocolVersion: String,
        address: String,
        port: Int,
        isExpectedSystemService: Bool
    ) {
        self.id = id
        self.command = command
        self.rawCommand = rawCommand ?? command
        self.hasReliableName = hasReliableName
        self.pid = pid
        self.user = user
        self.protocolVersion = protocolVersion
        self.address = address
        self.port = port
        self.bindingScope = NetworkLogAuditor.bindingScope(for: address)
        self.isExpectedSystemService = isExpectedSystemService
    }

    @available(*, deprecated, message: "TCP binding scope is derived from the listener address.")
    public init(
        id: String,
        command: String,
        rawCommand: String? = nil,
        hasReliableName: Bool = true,
        pid: Int32,
        user: String,
        protocolVersion: String,
        address: String,
        port: Int,
        isExposedToNetwork _: Bool,
        isExpectedSystemService: Bool
    ) {
        self.init(
            id: id, command: command, rawCommand: rawCommand, hasReliableName: hasReliableName,
            pid: pid, user: user, protocolVersion: protocolVersion, address: address, port: port,
            isExpectedSystemService: isExpectedSystemService
        )
    }

    /// Human-readable display name aligned with the Processes tab; falls back cleanly to `"进程 <PID>"` / `"Process <PID>"`
    /// when `lsof` emitted truncated/garbled bytes and Darwin process resolution was unavailable.
    public func displayName(language: AppLanguage = .system) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasReliableName && !trimmed.isEmpty {
            return trimmed
        }
        return L10n.format("ports.unknown_process_fmt", language: language, pid)
    }

    /// Stable identifier token for mute/trust rules (never persists raw garbled escape bytes).
    public var muteIdentifier: String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasReliableName && !trimmed.isEmpty {
            return trimmed
        }
        return "pid-\(pid)"
    }
}

/// Large log file discovered in `~/Library/Logs`.
public struct LargeLogEntry: Sendable, Identifiable, Equatable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let sizeBytes: UInt64
    public let modifiedAt: Date?

    public init(path: String, name: String, sizeBytes: UInt64, modifiedAt: Date?) {
        self.path = path
        self.name = name
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }
}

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

/// Developer cache directory entry discovered during on-demand scans.
public struct CacheEntry: Sendable, Identifiable, Equatable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let sizeBytes: UInt64

    public init(name: String, path: String, sizeBytes: UInt64) {
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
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

/// Fan control command requested from UI or CLI.
public enum FanControlRequest: Sendable, Equatable {
    case restoreAuto(fanIndex: Int?)
    case setTargetRPM(fanIndex: Int?, rpm: Double)
}

/// Audit results can contain useful entries even when a source was unavailable.
public struct AuditSnapshot<Entry: Sendable>: Sendable {
    public let entries: [Entry]
    public let isComplete: Bool

    public init(entries: [Entry], isComplete: Bool) {
        self.entries = entries
        self.isComplete = isComplete
    }
}
