import Darwin
import Foundation

/// Duration or lifecycle trigger preset for snoozing an anomaly alert.
public enum AnomalySnoozePreset: String, CaseIterable, Identifiable, Sendable {
    case oneHour
    case restOfToday
    case untilReboot
    case untilPluggedIn

    public var id: String { rawValue }
}

/// Result of filtering anomalies against user mute and timed snooze rules.
public struct FilteredAnomalies: Sendable, Equatable {
    public let level: HealthLevel
    public let active: [Anomaly]
    public let suppressed: [Anomaly]
    public let criticalCount: Int
    public let warningCount: Int

    public init(
        level: HealthLevel,
        active: [Anomaly],
        suppressed: [Anomaly],
        criticalCount: Int,
        warningCount: Int
    ) {
        self.level = level
        self.active = active
        self.suppressed = suppressed
        self.criticalCount = criticalCount
        self.warningCount = warningCount
    }
}

/// Pure diagnostic rule evaluator producing overall health level and actionable anomalies.
public enum AnomalyEngine {
    public static func cpuMuteKey(processName: String) -> String { "cpu:\(processName)" }
    public static func startupMuteKey(label: String) -> String { "startup:\(label)" }
    public static func portMuteKey(command: String, port: Int) -> String { "port:\(command):\(port)" }
    /// Program-level allowlist key allowing an application/process to listen on any port without network warnings.
    public static func portAppMuteKey(command: String) -> String { "port-app:\(command)" }
    /// Derives the program-level port allowlist key from a specific `port:<command>:<port>` mute key.
    public static func portAppMuteKey(forPortMuteKey muteKey: String) -> String? {
        guard muteKey.hasPrefix("port:") else { return nil }
        let rest = muteKey.dropFirst("port:".count)
        guard let lastColon = rest.lastIndex(of: ":"), lastColon > rest.startIndex else { return nil }
        return portAppMuteKey(command: String(rest[..<lastColon]))
    }

    /// A listed port can be suppressed by its own rule, its application's rule, or both.
    public static func restoreAlerts(_ muteKeys: Set<String>, in preferences: inout UserPreferences) {
        var keys = muteKeys
        keys.formUnion(muteKeys.compactMap { portAppMuteKey(forPortMuteKey: $0) })
        preferences.mutedAnomalyKeys.removeAll(where: keys.contains)
        preferences.snoozedAnomalyUntilAC.removeAll(where: keys.contains)
        for key in keys {
            preferences.snoozedAnomalyUntil.removeValue(forKey: key)
            preferences.snoozedAnomalyUntilReboot.removeValue(forKey: key)
        }
    }

    public static func logMuteKey(path: String) -> String { "log:\(path)" }
    public static let memoryMuteKey = "mem-pressure"
    public static let diskSpaceMuteKey = "disk-low"
    public static let diskWriteMuteKey = "disk-write-burst"

    /// Stable identifier for the current macOS boot session (`kern.bootsessionuuid`).
    public static let currentBootSessionID: String = {
        var size: Int = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 {
                let raw = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    return raw
                }
            }
        }
        return ProcessInfo.processInfo.globallyUniqueString
    }()

    /// Computes the deadline `Date` for time-bounded snooze presets (`nil` for event-bound presets).
    public static func snoozeDeadline(
        for preset: AnomalySnoozePreset,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        switch preset {
        case .oneHour:
            return now.addingTimeInterval(3600)
        case .restOfToday:
            return calendar.nextDate(
                after: now,
                matching: DateComponents(hour: 0, minute: 0, second: 0),
                matchingPolicy: .nextTime
            ) ?? now.addingTimeInterval(12 * 3600)
        case .untilReboot, .untilPluggedIn:
            return nil
        }
    }

    /// Evaluates high-frequency dynamic telemetry rules (runaway CPU, memory pressure/swap, disk capacity & write burst).
    public static func evaluateTelemetryAnomalies(
        vitals: SystemVitals?,
        processes: [ProcessEntry],
        rapidSwapGrowth: Bool = false,
        runawayThresholdSeconds: TimeInterval = 180,
        highDiskWriteAlertMBPerSec: Double = 120,
        language: AppLanguage = .system
    ) -> [Anomaly] {
        var anomalies: [Anomaly] = []

        // 1. Sustained runaway CPU processes
        for proc in processes where proc.sustainedHighCPUSeconds >= runawayThresholdSeconds {
            let severity: HealthLevel = proc.sustainedHighCPUSeconds >= 600 ? .critical : .warning
            let dur = SaumFormat.duration(proc.sustainedHighCPUSeconds, language: language)
            anomalies.append(
                Anomaly(
                    id: "cpu-\(proc.pid)",
                    muteKey: cpuMuteKey(processName: proc.name),
                    severity: severity,
                    title: L10n.format("anomaly.cpu.title_fmt", language: language, proc.appGroupName ?? proc.name, proc.pid),
                    detail: L10n.format("anomaly.cpu.detail_fmt", language: language, proc.cpuPercent, dur),
                    advice: L10n.string("anomaly.advice.cpu", language: language),
                    category: .cpu,
                    target: .process(pid: proc.pid, name: proc.name, canTerminate: proc.isOwnedByCurrentUser)
                )
            )
        }

        // 2. Memory pressure, Swap, Disk free space & write burst
        if let vitals {
            if vitals.memoryPressure == .critical {
                anomalies.append(
                    Anomaly(
                        id: "mem-pressure",
                        muteKey: memoryMuteKey,
                        severity: .critical,
                        title: L10n.string("anomaly.mem.crit.title", language: language),
                        detail: L10n.format("anomaly.mem.crit.detail_fmt", language: language, SaumFormat.bytes(vitals.swapUsedBytes)),
                        advice: L10n.string("anomaly.advice.mem_pressure", language: language),
                        category: .memory,
                        target: .memory
                    )
                )
            } else if vitals.memoryPressure == .warning || (vitals.memoryPressure == .normal && rapidSwapGrowth) {
                let adviceKey = vitals.memoryPressure == .normal
                    ? "anomaly.advice.mem_swap_normal"
                    : "anomaly.advice.mem_pressure"
                anomalies.append(
                    Anomaly(
                        id: "mem-pressure",
                        muteKey: memoryMuteKey,
                        severity: .warning,
                        title: L10n.string(vitals.memoryPressure == .normal ? "anomaly.swap.growing" : "anomaly.mem.warn.title", language: language),
                        detail: L10n.format(
                            "anomaly.mem.warn.detail_fmt",
                            language: language,
                            vitals.memoryPressure.localizedLabel(language: language),
                            SaumFormat.bytes(vitals.swapUsedBytes)
                        ),
                        advice: L10n.string(adviceKey, language: language),
                        category: .memory,
                        target: .memory
                    )
                )
            }

            let gb: UInt64 = 1024 * 1024 * 1024
            let freePct = vitals.diskTotalBytes > 0
                ? Double(vitals.diskFreeBytes) / Double(vitals.diskTotalBytes) * 100.0
                : 100.0

            if vitals.diskTotalBytes > 0 {
                if vitals.diskFreeBytes < 10 * gb || freePct < 5.0 {
                    anomalies.append(
                        Anomaly(
                            id: "disk-low",
                            muteKey: diskSpaceMuteKey,
                            severity: .critical,
                            title: L10n.string("anomaly.disk.crit.title", language: language),
                            detail: L10n.format("anomaly.disk.detail_fmt", language: language, SaumFormat.bytes(vitals.diskFreeBytes), freePct),
                            advice: L10n.string("anomaly.advice.disk_low", language: language),
                            category: .disk,
                            target: .diskSpace
                        )
                    )
                } else if vitals.diskFreeBytes < 25 * gb || freePct < 10.0 {
                    anomalies.append(
                        Anomaly(
                            id: "disk-low",
                            muteKey: diskSpaceMuteKey,
                            severity: .warning,
                            title: L10n.string("anomaly.disk.warn.title", language: language),
                            detail: L10n.format("anomaly.disk.detail_fmt", language: language, SaumFormat.bytes(vitals.diskFreeBytes), freePct),
                            advice: L10n.string("anomaly.advice.disk_low", language: language),
                            category: .disk,
                            target: .diskSpace
                        )
                    )
                }
            }

            let writeThreshold = highDiskWriteAlertMBPerSec * 1024 * 1024
            if writeThreshold > 0 && vitals.diskWriteBytesPerSec >= writeThreshold {
                anomalies.append(
                    Anomaly(
                        id: "disk-write-burst",
                        muteKey: diskWriteMuteKey,
                        severity: .warning,
                        title: L10n.string("anomaly.disk_write.title", language: language),
                        detail: L10n.format("anomaly.disk_write.detail_fmt", language: language, SaumFormat.rate(vitals.diskWriteBytesPerSec)),
                        advice: L10n.string("anomaly.advice.disk_write", language: language),
                        category: .disk,
                        target: .diskWrite
                    )
                )
            }
        }

        return anomalies
    }

    /// Evaluates low-frequency audit rules (launchd issues, exposed TCP ports, oversized logs) so high-frequency vitals ticks skip reformatting static audits.
    public static func evaluateAuditAnomalies(
        startupItems: [StartupItem],
        listeningPorts: [ListeningPort],
        largeLogs: [LargeLogEntry],
        language: AppLanguage = .system
    ) -> [Anomaly] {
        var anomalies: [Anomaly] = []

        for item in startupItems {
            let target = AnomalyTarget.startupItem(
                id: item.id,
                label: item.label,
                plistPath: item.plistPath,
                canToggle: item.canToggleInUserDomain && !item.isDisabled
            )
            let muteKey = startupMuteKey(label: item.label)
            let name = item.isSMCHelper ? L10n.string("startup.smc_helper", language: language) : item.label
            switch item.issue {
            case .none:
                break
            case .crashLoop(let runs, let exitCode):
                anomalies.append(
                    Anomaly(
                        id: "startup-loop-\(item.id)",
                        muteKey: muteKey,
                        severity: .critical,
                        title: L10n.format("anomaly.startup.loop.title_fmt", language: language, name),
                        detail: L10n.format("anomaly.startup.loop.detail_fmt", language: language, runs, StartupIssue.exitDescription(exitCode, language: language)),
                        advice: L10n.string("anomaly.advice.startup_loop", language: language),
                        category: .startup,
                        target: target
                    )
                )
            case .brokenPlist(let reason):
                anomalies.append(
                    Anomaly(
                        id: "startup-broken-\(item.id)",
                        muteKey: muteKey,
                        severity: .warning,
                        title: L10n.format("anomaly.startup.broken.title_fmt", language: language, name),
                        detail: reason,
                        advice: L10n.string("anomaly.advice.startup_broken", language: language),
                        category: .startup,
                        target: target
                    )
                )
            case .missingExecutable(let path):
                anomalies.append(
                    Anomaly(
                        id: "startup-missing-\(item.id)",
                        muteKey: muteKey,
                        severity: .warning,
                        title: L10n.format("anomaly.startup.missing.title_fmt", language: language, name),
                        detail: path,
                        advice: L10n.string("anomaly.advice.startup_missing", language: language),
                        category: .startup,
                        target: target
                    )
                )
            case .nonZeroExit(let code):
                if item.issue.hasProblem {
                    let advice = item.isSMCHelper ? "anomaly.advice.smc_helper_exit" : "anomaly.advice.startup_exit"
                    anomalies.append(
                        Anomaly(
                            id: "startup-exit-\(item.id)",
                            muteKey: muteKey,
                            severity: .warning,
                            title: L10n.format("anomaly.startup.exit.title_fmt", language: language, name),
                            detail: StartupIssue.exitDescription(code, language: language),
                            advice: L10n.string(advice, language: language),
                            category: .startup,
                            target: target
                        )
                    )
                }
            }
        }

        for port in listeningPorts where port.needsNetworkWarning {
            let displayName = port.displayName(language: language)
            let endpoint = SaumFormat.endpoint(address: port.address, port: port.port)
            let binding = port.bindingScope.localizedLabel(language: language)
            anomalies.append(
                Anomaly(
                    id: "port-\(port.id)",
                    muteKey: portMuteKey(command: port.muteIdentifier, port: port.port),
                    severity: .warning,
                    title: L10n.format("anomaly.port.title_fmt", language: language, displayName, port.port),
                    detail: L10n.format("anomaly.port.detail_fmt", language: language, endpoint, binding),
                    advice: L10n.string("anomaly.advice.port", language: language),
                    category: .network,
                    target: .listeningPort(
                        id: port.id,
                        command: displayName,
                        pid: port.pid,
                        port: port.port,
                        address: port.address,
                        user: port.user
                    )
                )
            )
        }

        let mib: UInt64 = 1024 * 1024
        for log in largeLogs where log.sizeBytes >= 100 * mib {
            let severity: HealthLevel = log.sizeBytes >= 500 * mib ? .critical : .warning
            anomalies.append(
                Anomaly(
                    id: "log-\(log.path)",
                    muteKey: logMuteKey(path: log.path),
                    severity: severity,
                    title: L10n.format("anomaly.log.title_fmt", language: language, log.name),
                    detail: L10n.format("anomaly.log.detail_fmt", language: language, SaumFormat.bytes(log.sizeBytes), log.path),
                    advice: L10n.string("anomaly.advice.log", language: language),
                    category: .logs,
                    target: .largeLog(path: log.path, name: log.name)
                )
            )
        }

        return anomalies
    }

    /// Merges pre-evaluated telemetry and audit anomaly lists into a sorted diagnostic summary.
    public static func merge(telemetry: [Anomaly], audit: [Anomaly]) -> (level: HealthLevel, anomalies: [Anomaly]) {
        if telemetry.isEmpty && audit.isEmpty {
            return (.healthy, [])
        }
        var combined: [Anomaly] = []
        combined.reserveCapacity(telemetry.count + audit.count)
        combined.append(contentsOf: telemetry)
        combined.append(contentsOf: audit)
        combined.sort { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity > rhs.severity
            }
            return lhs.title < rhs.title
        }
        let maxSeverity = combined.first?.severity ?? .healthy
        return (maxSeverity, combined)
    }

    /// Splits evaluated anomalies into active vs user-suppressed (muted or snoozed) buckets with exact per-severity counts.
    public static func filter(
        anomalies: [Anomaly],
        mutedKeys: Set<String>,
        snoozedUntil: [String: Date],
        snoozedUntilReboot: [String: String] = [:],
        currentBootSessionID: String = AnomalyEngine.currentBootSessionID,
        snoozedUntilAC: Set<String> = [],
        isExternalPowerConnected: Bool = false,
        now: Date = Date()
    ) -> FilteredAnomalies {
        guard !anomalies.isEmpty else {
            return FilteredAnomalies(level: .healthy, active: [], suppressed: [], criticalCount: 0, warningCount: 0)
        }

        var active: [Anomaly] = []
        var suppressed: [Anomaly] = []
        active.reserveCapacity(anomalies.count)

        var criticalCount = 0
        var warningCount = 0

        for anomaly in anomalies {
            let appPortKey = portAppMuteKey(forPortMuteKey: anomaly.muteKey)
            let isMuted = mutedKeys.contains(anomaly.muteKey)
                || (appPortKey.map { mutedKeys.contains($0) } ?? false)
            let isTimedSnoozed = (snoozedUntil[anomaly.muteKey].map { $0 > now } ?? false)
                || (appPortKey.flatMap { snoozedUntil[$0] }.map { $0 > now } ?? false)
            let isRebootSnoozed = !currentBootSessionID.isEmpty && (
                snoozedUntilReboot[anomaly.muteKey] == currentBootSessionID
                || (appPortKey.flatMap { snoozedUntilReboot[$0] } == currentBootSessionID)
            )
            let isACSnoozed = !isExternalPowerConnected && (
                snoozedUntilAC.contains(anomaly.muteKey)
                || (appPortKey.map { snoozedUntilAC.contains($0) } ?? false)
            )
            if isMuted || isTimedSnoozed || isRebootSnoozed || isACSnoozed {
                suppressed.append(anomaly)
            } else {
                active.append(anomaly)
                switch anomaly.severity {
                case .critical: criticalCount += 1
                case .warning: warningCount += 1
                case .healthy: break
                }
            }
        }

        let level: HealthLevel = criticalCount > 0 ? .critical : (warningCount > 0 ? .warning : .healthy)
        return FilteredAnomalies(
            level: level,
            active: active,
            suppressed: suppressed,
            criticalCount: criticalCount,
            warningCount: warningCount
        )
    }

    public static func evaluate(
        vitals: SystemVitals?,
        rapidSwapGrowth: Bool = false,
        processes: [ProcessEntry],
        startupItems: [StartupItem],
        listeningPorts: [ListeningPort],
        largeLogs: [LargeLogEntry],
        runawayThresholdSeconds: TimeInterval = 180,
        highDiskWriteAlertMBPerSec: Double = 120,
        language: AppLanguage = .system
    ) -> (level: HealthLevel, anomalies: [Anomaly]) {
        let telemetry = evaluateTelemetryAnomalies(
            vitals: vitals,
            processes: processes,
            rapidSwapGrowth: rapidSwapGrowth,
            runawayThresholdSeconds: runawayThresholdSeconds,
            highDiskWriteAlertMBPerSec: highDiskWriteAlertMBPerSec,
            language: language
        )
        let audit = evaluateAuditAnomalies(
            startupItems: startupItems,
            listeningPorts: listeningPorts,
            largeLogs: largeLogs,
            language: language
        )
        return merge(telemetry: telemetry, audit: audit)
    }
}
