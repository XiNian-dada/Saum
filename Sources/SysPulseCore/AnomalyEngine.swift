import Foundation

/// Pure diagnostic rule evaluator producing overall health level and actionable anomalies.
public enum AnomalyEngine {
    /// Evaluates high-frequency dynamic telemetry rules (runaway CPU, memory pressure/swap, disk capacity & write burst).
    public static func evaluateTelemetryAnomalies(
        vitals: SystemVitals?,
        processes: [ProcessEntry],
        runawayThresholdSeconds: TimeInterval = 180,
        highDiskWriteAlertMBPerSec: Double = 120,
        language: AppLanguage = .system
    ) -> [Anomaly] {
        var anomalies: [Anomaly] = []

        // 1. Sustained runaway CPU processes
        for proc in processes where proc.sustainedHighCPUSeconds >= runawayThresholdSeconds {
            let severity: HealthLevel = proc.sustainedHighCPUSeconds >= 600 ? .critical : .warning
            let dur = SysPulseFormat.duration(proc.sustainedHighCPUSeconds, language: language)
            anomalies.append(
                Anomaly(
                    id: "cpu-\(proc.pid)",
                    severity: severity,
                    title: L10n.format("anomaly.cpu.title_fmt", language: language, proc.name, proc.pid),
                    detail: L10n.format("anomaly.cpu.detail_fmt", language: language, proc.cpuPercent, dur),
                    category: .cpu
                )
            )
        }

        // 2. Memory pressure, Swap, Disk free space & write burst
        if let vitals {
            if vitals.memoryPressure == .critical {
                anomalies.append(
                    Anomaly(
                        id: "mem-pressure",
                        severity: .critical,
                        title: L10n.string("anomaly.mem.crit.title", language: language),
                        detail: L10n.format("anomaly.mem.crit.detail_fmt", language: language, SysPulseFormat.bytes(vitals.swapUsedBytes)),
                        category: .memory
                    )
                )
            } else if vitals.memoryPressure == .warning || vitals.swapUsedBytes >= 4 * 1024 * 1024 * 1024 {
                anomalies.append(
                    Anomaly(
                        id: "mem-pressure",
                        severity: .warning,
                        title: L10n.string("anomaly.mem.warn.title", language: language),
                        detail: L10n.format(
                            "anomaly.mem.warn.detail_fmt",
                            language: language,
                            vitals.memoryPressure.localizedLabel(language: language),
                            SysPulseFormat.bytes(vitals.swapUsedBytes)
                        ),
                        category: .memory
                    )
                )
            }

            let gb: UInt64 = 1024 * 1024 * 1024
            let freePct = vitals.diskTotalBytes > 0
                ? Double(vitals.diskFreeBytes) / Double(vitals.diskTotalBytes) * 100.0
                : 100.0

            if vitals.diskFreeBytes > 0 {
                if vitals.diskFreeBytes < 10 * gb || freePct < 5.0 {
                    anomalies.append(
                        Anomaly(
                            id: "disk-low",
                            severity: .critical,
                            title: L10n.string("anomaly.disk.crit.title", language: language),
                            detail: L10n.format("anomaly.disk.detail_fmt", language: language, SysPulseFormat.bytes(vitals.diskFreeBytes), freePct),
                            category: .disk
                        )
                    )
                } else if vitals.diskFreeBytes < 25 * gb || freePct < 10.0 {
                    anomalies.append(
                        Anomaly(
                            id: "disk-low",
                            severity: .warning,
                            title: L10n.string("anomaly.disk.warn.title", language: language),
                            detail: L10n.format("anomaly.disk.detail_fmt", language: language, SysPulseFormat.bytes(vitals.diskFreeBytes), freePct),
                            category: .disk
                        )
                    )
                }
            }

            let writeThreshold = highDiskWriteAlertMBPerSec * 1024 * 1024
            if writeThreshold > 0 && vitals.diskWriteBytesPerSec >= writeThreshold {
                anomalies.append(
                    Anomaly(
                        id: "disk-write-burst",
                        severity: .warning,
                        title: L10n.string("anomaly.disk_write.title", language: language),
                        detail: L10n.format("anomaly.disk_write.detail_fmt", language: language, SysPulseFormat.rate(vitals.diskWriteBytesPerSec)),
                        category: .disk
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
            switch item.issue {
            case .none:
                break
            case .crashLoop(let runs, let exitCode):
                anomalies.append(
                    Anomaly(
                        id: "startup-loop-\(item.id)",
                        severity: .critical,
                        title: L10n.format("anomaly.startup.loop.title_fmt", language: language, item.label),
                        detail: L10n.format("anomaly.startup.loop.detail_fmt", language: language, runs, exitCode),
                        category: .startup
                    )
                )
            case .brokenPlist(let reason):
                anomalies.append(
                    Anomaly(
                        id: "startup-broken-\(item.id)",
                        severity: .warning,
                        title: L10n.format("anomaly.startup.broken.title_fmt", language: language, item.label),
                        detail: reason,
                        category: .startup
                    )
                )
            case .missingExecutable(let path):
                anomalies.append(
                    Anomaly(
                        id: "startup-missing-\(item.id)",
                        severity: .warning,
                        title: L10n.format("anomaly.startup.missing.title_fmt", language: language, item.label),
                        detail: path,
                        category: .startup
                    )
                )
            case .nonZeroExit(let code):
                if code != -9 {
                    anomalies.append(
                        Anomaly(
                            id: "startup-exit-\(item.id)",
                            severity: .warning,
                            title: L10n.format("anomaly.startup.exit.title_fmt", language: language, item.label),
                            detail: L10n.format("anomaly.startup.exit.detail_fmt", language: language, code),
                            category: .startup
                        )
                    )
                }
            }
        }

        for port in listeningPorts where port.isExposedToNetwork && !port.isExpectedSystemService {
            anomalies.append(
                Anomaly(
                    id: "port-\(port.id)",
                    severity: .warning,
                    title: L10n.format("anomaly.port.title_fmt", language: language, port.command, port.port),
                    detail: L10n.format("anomaly.port.detail_fmt", language: language, port.address, port.port),
                    category: .network
                )
            )
        }

        let mib: UInt64 = 1024 * 1024
        for log in largeLogs where log.sizeBytes >= 100 * mib {
            let severity: HealthLevel = log.sizeBytes >= 500 * mib ? .critical : .warning
            anomalies.append(
                Anomaly(
                    id: "log-\(log.path)",
                    severity: severity,
                    title: L10n.format("anomaly.log.title_fmt", language: language, log.name),
                    detail: L10n.format("anomaly.log.detail_fmt", language: language, SysPulseFormat.bytes(log.sizeBytes), log.path),
                    category: .logs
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

    public static func evaluate(
        vitals: SystemVitals?,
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
