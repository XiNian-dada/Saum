import Foundation

/// Pure diagnostic rule evaluator producing overall health level and actionable anomalies.
public enum AnomalyEngine {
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

        // 2. Startup / launchd issues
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

        // 3. Memory pressure & Swap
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

            // 4. Real free disk space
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

            // 4b. High disk write burst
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

        // 5. Non-system TCP ports exposed to 0.0.0.0 / * / [::]
        let exposedNonSystem = listeningPorts.filter { $0.isExposedToNetwork && !$0.isExpectedSystemService }
        for port in exposedNonSystem {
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

        // 6. Bloated log files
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

        let sorted = anomalies.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity > rhs.severity
            }
            return lhs.title < rhs.title
        }
        let maxSeverity = sorted.map(\.severity).max() ?? .healthy
        return (maxSeverity, sorted)
    }
}
