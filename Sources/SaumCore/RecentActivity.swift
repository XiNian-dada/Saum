import Foundation

/// Ephemeral timeline. No arguments, paths, clipboard contents or disk storage.
/// Samples use the existing probes, so thermal readings can legitimately be absent.
public struct RecentActivity: Sendable {
    public static let retentionSeconds: TimeInterval = 900
    public static let maximumPoints = 450
    public static let diskBurstThresholdBytesPerSecond: Double = 120 * 1_000_000
    public static let networkBurstThresholdBytesPerSecond: Double = 50 * 1_000_000

    public struct Leader: Sendable, Identifiable {
        public let id: Int32
        public let name: String
        public let processName: String
        public let cpu: Double
        public let bytes: UInt64
        public func matches(_ entry: ProcessEntry) -> Bool {
            entry.pid == id && entry.name == processName && (entry.appGroupName ?? entry.name) == name
        }
    }

    public struct Point: Sendable, Identifiable {
        public let id: Date
        public let cpu: Double
        public let memory: Double
        public let watts: Double?
        public let temperature: Double?
        public let pressure: MemoryPressureLevel
        public let leaders: [Leader]
        public let memoryLeader: Leader?
        public let processDate: Date?
        public let diskReadBytesPerSec: Double?
        public let diskWriteBytesPerSec: Double?
        public let netRxBytesPerSec: Double?
        public let netTxBytesPerSec: Double?
        public let diskBurst: Bool
        public let networkBurst: Bool
        public var elevated: Bool {
            cpu >= 85 || pressure == .warning || pressure == .critical || (temperature ?? 0) >= 90
                || diskBurst || networkBurst
        }
    }

    public struct Episode: Identifiable, Sendable {
        public var id: Date { start }
        public let start: Date
        public var end: Date
        public var recovered: Bool
        public var peak: Point
        public var maxPower: Double?
        public var maxTemp: Double?
        public var memoryPressure: Bool
        public var diskBurst: Bool
        public var networkBurst: Bool
        public var maxDiskReadBytesPerSec: Double?
        public var maxDiskWriteBytesPerSec: Double?
        public var maxNetRxBytesPerSec: Double?
        public var maxNetTxBytesPerSec: Double?
    }

    public struct SnapshotProcess: Sendable {
        public let name: String
        public let cpuPercent: Double

        public init(name: String, cpuPercent: Double) {
            self.name = name
            self.cpuPercent = cpuPercent
        }
    }

    public struct SnapshotInput: Sendable {
        public let timestamp: Date
        public let appVersion: String
        public let systemSummary: String
        public let anomalies: [String]
        public let topProcesses: [SnapshotProcess]
        public let startupIssueCount: Int
        public let listeningPortCount: Int
        public let largeLogCount: Int
        public let batterySummary: String?

        public init(
            timestamp: Date,
            appVersion: String,
            systemSummary: String,
            anomalies: [String],
            topProcesses: [SnapshotProcess],
            startupIssueCount: Int,
            listeningPortCount: Int,
            largeLogCount: Int,
            batterySummary: String?
        ) {
            self.timestamp = timestamp
            self.appVersion = appVersion
            self.systemSummary = systemSummary
            self.anomalies = anomalies
            self.topProcesses = topProcesses
            self.startupIssueCount = startupIssueCount
            self.listeningPortCount = listeningPortCount
            self.largeLogCount = largeLogCount
            self.batterySummary = batterySummary
        }
    }

    private var processes: (Date, [Leader], Leader?)?
    private var points: [Point] = []
    private var diskCandidateCount = 0
    private var networkCandidateCount = 0
    private var lastDiskCandidateAt: Date?
    private var lastNetworkCandidateAt: Date?
    public init() {}

    public mutating func recordProcesses(_ entries: [ProcessEntry], at now: Date) {
        var cpu: [ProcessEntry] = []
        var memory: ProcessEntry?
        for entry in entries {
            if entry.rssBytes > (memory?.rssBytes ?? 0) { memory = entry }
            guard entry.cpuPercent > 0, cpu.count < 3 || entry.cpuPercent > (cpu.last?.cpuPercent ?? 0) else { continue }
            cpu.insert(entry, at: cpu.firstIndex { $0.cpuPercent < entry.cpuPercent } ?? cpu.count)
            if cpu.count > 3 { cpu.removeLast() }
        }
        func summarize(_ entry: ProcessEntry) -> Leader {
            Leader(id: entry.pid, name: entry.appGroupName ?? entry.name, processName: entry.name,
                   cpu: entry.cpuPercent, bytes: entry.rssBytes)
        }
        processes = (now, cpu.map(summarize), memory.map(summarize))
    }

    public mutating func record(at now: Date, cpu: Double, memory: Double, pressure: MemoryPressureLevel,
                                watts: Double? = nil, temperature: Double? = nil,
                                diskReadBytesPerSec: Double? = nil, diskWriteBytesPerSec: Double? = nil,
                                netRxBytesPerSec: Double? = nil, netTxBytesPerSec: Double? = nil) {
        if let last = points.last, last.id >= now { points.removeAll(keepingCapacity: true) }
        if let date = processes?.0, !(0...16).contains(now.timeIntervalSince(date)) { processes = nil }
        if points.isEmpty || points.last?.id ?? .distantPast >= now { resetBurstCandidates() }
        while let first = points.first, now.timeIntervalSince(first.id) > Self.retentionSeconds
                || points.count >= Self.maximumPoints { points.removeFirst() }

        let rates = normalizedRates(
            diskReadBytesPerSec: diskReadBytesPerSec,
            diskWriteBytesPerSec: diskWriteBytesPerSec,
            netRxBytesPerSec: netRxBytesPerSec,
            netTxBytesPerSec: netTxBytesPerSec
        )
        let diskBurst = Self.sustained(
            rates.diskTotal >= Self.diskBurstThresholdBytesPerSecond,
            at: now,
            count: &diskCandidateCount,
            lastAt: &lastDiskCandidateAt
        )
        let networkBurst = Self.sustained(
            rates.networkTotal >= Self.networkBurstThresholdBytesPerSecond,
            at: now,
            count: &networkCandidateCount,
            lastAt: &lastNetworkCandidateAt
        )
        points.append(Point(id: now, cpu: cpu, memory: memory, watts: watts, temperature: temperature, pressure: pressure,
                            leaders: processes?.1 ?? [], memoryLeader: processes?.2, processDate: processes?.0,
                            diskReadBytesPerSec: rates.read, diskWriteBytesPerSec: rates.write,
                            netRxBytesPerSec: rates.rx, netTxBytesPerSec: rates.tx,
                            diskBurst: diskBurst, networkBurst: networkBurst))
    }

    public func point(at date: Date) -> Point? { points.last { $0.id == date } }

    public func episodes(at now: Date) -> [Episode] {
        var result: [Episode] = []
        for p in points where (0...Self.retentionSeconds).contains(now.timeIntervalSince(p.id)) {
            let pressure = p.pressure == .warning || p.pressure == .critical
            let continuing = result.last.map { !$0.recovered && p.id.timeIntervalSince($0.end) <= 15 } ?? false
            if continuing {
                let i = result.count - 1
                result[i].end = p.id
                if !p.elevated {
                    result[i].recovered = true
                    continue
                }
                if p.cpu > result[i].peak.cpu { result[i].peak = p }
                if let w = p.watts { result[i].maxPower = max(result[i].maxPower ?? w, w) }
                if let t = p.temperature { result[i].maxTemp = max(result[i].maxTemp ?? t, t) }
                result[i].memoryPressure = result[i].memoryPressure || pressure
                result[i].diskBurst = result[i].diskBurst || p.diskBurst
                result[i].networkBurst = result[i].networkBurst || p.networkBurst
                result[i].maxDiskReadBytesPerSec = maxOptional(result[i].maxDiskReadBytesPerSec, p.diskReadBytesPerSec)
                result[i].maxDiskWriteBytesPerSec = maxOptional(result[i].maxDiskWriteBytesPerSec, p.diskWriteBytesPerSec)
                result[i].maxNetRxBytesPerSec = maxOptional(result[i].maxNetRxBytesPerSec, p.netRxBytesPerSec)
                result[i].maxNetTxBytesPerSec = maxOptional(result[i].maxNetTxBytesPerSec, p.netTxBytesPerSec)
            } else if p.elevated {
                result.append(Episode(start: p.id, end: p.id, recovered: false, peak: p,
                                      maxPower: p.watts, maxTemp: p.temperature, memoryPressure: pressure,
                                      diskBurst: p.diskBurst, networkBurst: p.networkBurst,
                                      maxDiskReadBytesPerSec: p.diskReadBytesPerSec,
                                      maxDiskWriteBytesPerSec: p.diskWriteBytesPerSec,
                                      maxNetRxBytesPerSec: p.netRxBytesPerSec,
                                      maxNetTxBytesPerSec: p.netTxBytesPerSec))
            }
        }
        return result.reversed()
    }

    public static func redactedDiagnosticSummary(_ input: SnapshotInput) -> String {
        let formatter = ISO8601DateFormatter()
        var lines = [
            "# Saum Redacted Diagnostic Snapshot",
            "- Collected: \(formatter.string(from: input.timestamp))",
            "- App version: \(sanitize(input.appVersion, limit: 80))",
            "- System: \(sanitize(input.systemSummary, limit: 180))",
            "",
            "## Recent 15-minute anomalies"
        ]
        let anomalies = input.anomalies.prefix(12).map { sanitize($0, limit: 180) }.filter { !$0.isEmpty }
        lines.append(contentsOf: anomalies.isEmpty ? ["- None recorded"] : anomalies.map { "- \($0)" })

        lines.append("\n## Top processes by CPU")
        let processes = input.topProcesses.prefix(8).map { process in
            let name = sanitize(process.name, limit: 64)
            let percent = process.cpuPercent.isFinite ? min(100, max(0, process.cpuPercent)) : 0
            return "- \(name.isEmpty ? "Unknown process" : name): \(String(format: "%.1f", percent))%"
        }
        lines.append(contentsOf: processes.isEmpty ? ["- None sampled"] : processes)

        lines.append("\n## Audit counts")
        lines.append("- Startup items with issues: \(max(0, input.startupIssueCount))")
        lines.append("- Listening ports: \(max(0, input.listeningPortCount))")
        lines.append("- Large log entries: \(max(0, input.largeLogCount))")
        lines.append("\n## Battery health")
        lines.append("- \(sanitize(input.batterySummary ?? "Unavailable", limit: 160))")
        return lines.joined(separator: "\n")
    }

    private func normalizedRates(
        diskReadBytesPerSec: Double?, diskWriteBytesPerSec: Double?,
        netRxBytesPerSec: Double?, netTxBytesPerSec: Double?
    ) -> (read: Double?, write: Double?, rx: Double?, tx: Double?, diskTotal: Double, networkTotal: Double) {
        let read = validRate(diskReadBytesPerSec)
        let write = validRate(diskWriteBytesPerSec)
        let rx = validRate(netRxBytesPerSec)
        let tx = validRate(netTxBytesPerSec)
        return (read, write, rx, tx, (read ?? 0) + (write ?? 0), (rx ?? 0) + (tx ?? 0))
    }

    private static func sustained(_ high: Bool, at now: Date, count: inout Int, lastAt: inout Date?) -> Bool {
        guard high else {
            count = 0
            lastAt = nil
            return false
        }
        if let lastAt, now.timeIntervalSince(lastAt) > 15 { count = 0 }
        count += 1
        lastAt = now
        return count >= 3
    }

    private mutating func resetBurstCandidates() {
        diskCandidateCount = 0
        networkCandidateCount = 0
        lastDiskCandidateAt = nil
        lastNetworkCandidateAt = nil
    }

    private func validRate(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    private func maxOptional(_ lhs: Double?, _ rhs: Double?) -> Double? {
        switch (lhs, rhs) {
        case let (left?, right?): max(left, right)
        case (nil, let value?), (let value?, nil): value
        default: nil
        }
    }

    private static func sanitize(_ raw: String, limit: Int) -> String {
        var value = raw
        let patterns = [
            #"(?is)-----BEGIN [^-\r\n]{1,80}-----.*?-----END [^-\r\n]{1,80}-----"#,
            #"(?is)\bAuthorization\s*:\s*Bearer\s+\S+"#,
            #"(?is)\bCookie\s*:\s*[^\r\n]+"#,
            #"(?im)^[ \t]*(?:KEY|[A-Z0-9_]*(?:TOKEN|SECRET|COOKIE|AUTH|PASS|PRIVATE|SERIAL)[A-Z0-9_]*)\s*=\s*[^\r\n]*"#,
            #"(?i)(?:^|[\s;])(?:KEY|[A-Z0-9_]*(?:TOKEN|SECRET|COOKIE|AUTH|PASS|PRIVATE|SERIAL)[A-Z0-9_]*)\s*=\s*[^\s;]+"#,
            #"(?i)\b(?:https?|ftp)://[^\s]+"#,
            #"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])"#,
            #"\[[0-9A-Fa-f:]+(?:%[^\]]+)?\]"#,
            #"(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{1,4}:){2,}[0-9A-Fa-f:.%]+(?![0-9A-Fa-f:])"#,
            #"(?i)\b(?:[A-Za-z0-9-]+\.)+(?:[A-Za-z]{2,}|local)\b"#,
            #"(?i)\b(?:token|secret|api[-_]?key|authorization|credential)\s*[:=]\s*[^\s]+"#,
            #"\{\{[^}]+\}\}"#,
            #"(?i)\b(?:user|username)\s*[:=]\s*[^\s]+"#,
            #"(?:^|\s)~/?[^\s]+"#,
            #"(?:^|\s)/(?:[^\s]+)"#,
            #"(?:^|\s)[^\s/]+/[^\s]+"#,
            #"(?:^|\s)[A-Za-z]:\\[^\s]+"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            value = regex.stringByReplacingMatches(in: value, range: range, withTemplate: "[redacted]")
        }
        value = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return String(value.prefix(max(0, limit)))
    }
}
