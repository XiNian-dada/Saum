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
            "- App version: \(sanitize(input.appVersion, limit: 80, scanIPAddresses: false))",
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

    private static func sanitize(_ raw: String, limit: Int, scanIPAddresses: Bool = true) -> String {
        DiagnosticRedactor(raw).redacted(scanIPAddresses: scanIPAddresses)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .prefix(max(0, limit)).description
    }
}

private struct RedactionSpan {
    let range: Range<Int>
}

private struct DiagnosticRedactor {
    private static let sensitiveKeys: Set<String> = [
        "token", "secret", "password", "private_key", "authorization", "cookie", "credential", "api_key",
        "api-key", "user", "username", "key"
    ]
    private static let versionKeys: Set<String> = ["version", "build", "release"]
    private static let pathPrefixes = ["/Users/", "/Volumes/", "/private/", "~/"]
    private let bytes: [UInt8]

    init(_ text: String) { bytes = Array(text.utf8) }

    func redacted(scanIPAddresses: Bool) -> String {
        var spans: [RedactionSpan] = []
        var authorityEnd = 0
        var urlEnd = 0
        var protectedValueEnd = 0
        for index in bytes.indices {
            guard index >= protectedValueEnd else { continue }
            if index >= urlEnd, let authority = urlAuthority(at: index) {
                authorityEnd = authority.upperBound
                urlEnd = authorityEnd
                while let byte = byte(at: urlEnd), !isSpace(byte), !isQuote(byte), ![60, 62, 124].contains(byte) { urlEnd += 1 }
                if let at = bytes[authority].lastIndex(of: 64), at > authority.lowerBound {
                    spans.append(RedactionSpan(range: authority.lowerBound..<at))
                }
            }
            if index >= authorityEnd, let value = sensitiveValue(at: index), !value.isEmpty {
                spans.append(RedactionSpan(range: value))
                protectedValueEnd = value.upperBound
            } else if let privateBlock = pem(at: index) {
                spans.append(RedactionSpan(range: privateBlock))
                protectedValueEnd = privateBlock.upperBound
            }
            if index >= urlEnd, let path = path(at: index) { spans.append(RedactionSpan(range: path)) }
            if index >= urlEnd, let host = hostname(at: index) { spans.append(RedactionSpan(range: host)) }
            if let placeholder = placeholder(at: index) { spans.append(RedactionSpan(range: placeholder)) }
            if scanIPAddresses, let ip = ipAddress(at: index) { spans.append(RedactionSpan(range: ip)) }
        }
        var output: [UInt8] = []
        var end = 0
        var merged: Range<Int>?
        for span in spans.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            if let range = merged, range.upperBound >= span.range.lowerBound {
                merged = range.lowerBound..<max(range.upperBound, span.range.upperBound)
            } else {
                if let range = merged { replace(range, in: &output, after: &end) }
                merged = span.range
            }
        }
        if let merged { replace(merged, in: &output, after: &end) }
        output.append(contentsOf: bytes[end...])
        return String(decoding: output, as: UTF8.self)
    }

    private func replace(_ range: Range<Int>, in output: inout [UInt8], after end: inout Int) {
        output.append(contentsOf: bytes[end..<range.lowerBound])
        output.append(contentsOf: "[redacted]".utf8)
        end = range.upperBound
    }

    private func byte(at index: Int) -> UInt8? { bytes.indices.contains(index) ? bytes[index] : nil }
    private func has(_ prefix: String, at index: Int) -> Bool { bytes[index...].starts(with: prefix.utf8) }
    private func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
    private func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
    private func isLineBreak(_ byte: UInt8) -> Bool { byte == 10 || byte == 13 }
    private func isQuote(_ byte: UInt8) -> Bool { byte == 34 || byte == 39 }
    private func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
    private func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
    private func isHex(_ byte: UInt8) -> Bool { isDigit(byte) || (65...70).contains(byte) || (97...102).contains(byte) }
    private func isWord(_ byte: UInt8) -> Bool { isLetter(byte) || isDigit(byte) || byte == 95 || byte >= 128 }
    private func isKeyByte(_ byte: UInt8) -> Bool { isWord(byte) || byte == 45 }

    private func scan(from start: Int, while predicate: (UInt8) -> Bool) -> Int {
        var end = start
        while let byte = byte(at: end), predicate(byte) { end += 1 }
        return end
    }

    private func urlAuthority(at start: Int) -> Range<Int>? {
        let previous = byte(at: start - 1) ?? 0
        guard let first = byte(at: start), isLetter(first), !isKeyByte(previous), previous != 46 else { return nil }
        let delimiter = scan(from: start + 1) { isLetter($0) || isDigit($0) || [43, 45, 46].contains($0) }
        guard has("://", at: delimiter) else { return nil }
        let authority = delimiter + 3
        let end = scan(from: authority) { !isSpace($0) && !isQuote($0) && ![35, 47, 60, 62, 63, 124].contains($0) }
        return authority..<end
    }

    private func assignment(at start: Int) -> (key: String, separator: Int)? {
        guard let first = byte(at: start), isLetter(first), !isKeyByte(byte(at: start - 1) ?? 0) else { return nil }
        let keyEnd = scan(from: start, while: isKeyByte)
        let previous = byte(at: start - 1) ?? 0
        let afterKey = isQuote(previous) && byte(at: keyEnd) == previous ? keyEnd + 1 : keyEnd
        let separator = scan(from: afterKey, while: isSpace)
        guard let byte = byte(at: separator), byte == 58 || byte == 61 else { return nil }
        return (text(start..<keyEnd).lowercased(), separator)
    }

    private func sensitiveValue(at index: Int) -> Range<Int>? {
        guard let (key, separator) = assignment(at: index),
              Self.sensitiveKeys.contains(key) || key.split(separator: "_").dropFirst().contains(where: {
                  $0 == "token" || $0 == "secret" || $0 == "credential" || $0 == "password"
              }) else { return nil }
        let start = scan(from: separator + 1, while: isSpace)
        guard let first = byte(at: start) else { return nil }
        if isQuote(first) { return start + 1..<quotedEnd(from: start + 1, quote: first) }
        if key == "cookie", byte(at: separator) == 58 {
            return start..<scan(from: start) { !isLineBreak($0) }
        }
        let valueEnd = unquotedValueEnd(from: start)
        let scheme = key == "authorization" ? text(start..<valueEnd).lowercased() : ""
        if ["bearer", "basic", "digest"].contains(scheme) {
            let body = scan(from: valueEnd) { isSpace($0) && !isLineBreak($0) }
            let end: Int
            if scheme == "digest" { end = scan(from: body) { !isLineBreak($0) } }
            else if let quote = byte(at: body), isQuote(quote) { end = min(bytes.count, quotedEnd(from: body + 1, quote: quote) + 1) }
            else { end = unquotedValueEnd(from: body) }
            return start..<end
        }
        return start..<valueEnd
    }

    private func unquotedValueEnd(from start: Int) -> Int {
        scan(from: start) { !isSpace($0) && !isQuote($0) && ![38, 41, 44, 59, 93, 125].contains($0) }
    }

    private func quotedEnd(from start: Int, quote: UInt8) -> Int {
        var end = start
        while let current = byte(at: end), current != quote {
            end += current == 92 && end + 1 < bytes.count ? 2 : 1
        }
        return end
    }

    private func path(at start: Int) -> Range<Int>? {
        guard let first = byte(at: start), first == 47 || first == 126 else { return nil }
        let previous = byte(at: start - 1) ?? 0
        guard !isWord(previous), ![46, 47, 126].contains(previous), hasPathPrefix(at: start) else { return nil }
        if isQuote(previous) { return start..<quotedEnd(from: start, quote: previous) }
        var end = start
        while let current = byte(at: end), !isLineBreak(current), !isQuote(current), ![41, 44, 59, 93, 124, 125].contains(current) {
            if current == 92, let escaped = byte(at: end + 1), isSpace(escaped), !isLineBreak(escaped) {
                end += 2
                continue
            }
            if isSpace(current) {
                let next = scan(from: end) { isSpace($0) && !isLineBreak($0) }
                guard let nextByte = byte(at: next), !isLineBreak(nextByte), !hasPathPrefix(at: next), !has("--", at: next),
                      assignment(at: next) == nil, urlAuthority(at: next) == nil, ipAddress(at: next) == nil,
                      !startsVersion(at: next), !Self.versionKeys.contains(word(at: next)) else { break }
            }
            end += 1
        }
        return start..<end
    }

    private func hasPathPrefix(at index: Int) -> Bool { Self.pathPrefixes.contains { has($0, at: index) } }
    private func word(at index: Int) -> String { text(index..<scan(from: index, while: isKeyByte)).lowercased() }
    private func startsVersion(at index: Int) -> Bool {
        guard let v = byte(at: index), v == 86 || v == 118, let first = byte(at: index + 1), isDigit(first) else { return false }
        return ipv4(bytes[(index + 1)..<scan(from: index + 1) { isDigit($0) || $0 == 46 }])
    }

    private func placeholder(at start: Int) -> Range<Int>? {
        guard byte(at: start) == 123, has("{{", at: start) else { return nil }
        let end = scan(from: start + 2) { $0 != 125 }
        return has("}}", at: end) ? start..<(end + 2) : nil
    }

    private func pem(at start: Int) -> Range<Int>? {
        guard byte(at: start) == 45, has("-----BEGIN", at: start) else { return nil }
        let label = scan(from: start + 10, while: isSpace)
        let labelEnd = scan(from: label) { $0 != 45 && !isLineBreak($0) }
        guard label > start + 10, labelEnd > label, has("-----", at: labelEnd) else { return nil }
        let footer = "-----END " + text(label..<labelEnd) + "-----"
        for index in (labelEnd + 5)..<bytes.count where byte(at: index) == 45 && has(footer, at: index) {
            return start..<(index + footer.utf8.count)
        }
        return start..<bytes.count
    }

    private func ipAddress(at start: Int) -> Range<Int>? {
        if byte(at: start) == 91 {
            let end = scan(from: start + 1) { $0 != 93 && !isSpace($0) }
            guard byte(at: end) == 93, ipv6(bytes[(start + 1)..<end]) else { return nil }
            return start..<(end + 1)
        }
        guard let first = byte(at: start), isHex(first) || first == 58 else { return nil }
        let previous = byte(at: start - 1) ?? 0
        guard !isWord(previous), previous != 46, previous != 58 else { return nil }
        var end = scan(from: start) { isHex($0) || $0 == 58 || $0 == 46 }
        if byte(at: end) == 37 { end = scan(from: end + 1) { isKeyByte($0) || $0 == 46 } }
        let atWordBoundary = !isWord(byte(at: end) ?? 0)
        while end > start, byte(at: end - 1) == 46 { end -= 1 }
        let address = bytes[start..<end]
        if atWordBoundary, ipv6(address) { return start..<end }
        let ipv4End = address.firstIndex(of: 58) ?? end
        guard (ipv4End < end || atWordBoundary), !address.contains(37),
              ipv4(bytes[start..<ipv4End]), !hasVersionContext(before: start) else { return nil }
        return start..<ipv4End
    }

    private func hasVersionContext(before start: Int) -> Bool {
        var end = start
        while let previous = byte(at: end - 1), isSpace(previous) || isQuote(previous) || [58, 61].contains(previous) { end -= 1 }
        var beginning = end
        while let previous = byte(at: beginning - 1), isKeyByte(previous) { beginning -= 1 }
        return Self.versionKeys.contains(text(beginning..<end).lowercased())
    }

    private func ipv4(_ address: ArraySlice<UInt8>) -> Bool {
        let parts = address.split(separator: 46, omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            guard (1...3).contains(part.count), part.allSatisfy(isDigit) else { return false }
            return part.reduce(0) { $0 * 10 + Int($1 - 48) } <= 255
        }
    }

    private func ipv6(_ address: ArraySlice<UInt8>) -> Bool {
        let zone = address.firstIndex(of: 37) ?? address.endIndex
        if zone < address.endIndex {
            let zoneID = address[(zone + 1)...]
            guard !zoneID.isEmpty, zoneID.allSatisfy({ isKeyByte($0) || $0 == 46 }) else { return false }
        }
        let core = address[..<zone]
        guard core.contains(58) else { return false }
        let halves = text(core.startIndex..<core.endIndex).components(separatedBy: "::")
        guard halves.count <= 2 else { return false }
        var groups = 0
        for (halfIndex, half) in halves.enumerated() where !half.isEmpty {
            let parts = half.utf8.split(separator: 58, omittingEmptySubsequences: false)
            for (index, part) in parts.enumerated() {
                if (1...4).contains(part.count), part.allSatisfy(isHex) { groups += 1 }
                else if halfIndex == halves.count - 1, index == parts.count - 1, ipv4(Array(part)[...]) { groups += 2 }
                else { return false }
            }
        }
        return halves.count == 2 ? groups < 8 : groups == 8
    }

    private func hostname(at start: Int) -> Range<Int>? {
        guard let first = byte(at: start), isLetter(first) || isDigit(first) else { return nil }
        let previous = byte(at: start - 1) ?? 0
        guard !isKeyByte(previous), previous != 46 else { return nil }
        var end = scan(from: start) { isKeyByte($0) || $0 == 46 }
        while end > start, byte(at: end - 1) == 46 { end -= 1 }
        let host = bytes[start..<end]
        guard let dot = host.lastIndex(of: 46), dot > start, host[(dot + 1)...].count >= 2,
              host[(dot + 1)...].allSatisfy(isLetter) else { return nil }
        return start..<end
    }
}
