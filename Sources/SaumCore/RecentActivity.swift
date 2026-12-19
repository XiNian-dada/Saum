import Foundation

/// Ephemeral timeline. No arguments, paths, clipboard contents or disk storage.
/// Samples use the existing probes, so thermal readings can legitimately be absent.
public struct RecentActivity: Sendable {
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
        public var elevated: Bool {
            cpu >= 85 || pressure == .warning || pressure == .critical || (temperature ?? 0) >= 90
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
    }

    private var processes: (Date, [Leader], Leader?)?
    private var points: [Point] = []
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
                                watts: Double? = nil, temperature: Double? = nil) {
        if let last = points.last, last.id >= now { points.removeAll(keepingCapacity: true) }
        if let date = processes?.0, !(0...16).contains(now.timeIntervalSince(date)) { processes = nil }
        while let first = points.first, now.timeIntervalSince(first.id) > 900 || points.count >= 450 { points.removeFirst() }
        points.append(Point(id: now, cpu: cpu, memory: memory, watts: watts, temperature: temperature, pressure: pressure,
                            leaders: processes?.1 ?? [], memoryLeader: processes?.2, processDate: processes?.0))
    }

    public func point(at date: Date) -> Point? { points.last { $0.id == date } }

    public func episodes(at now: Date) -> [Episode] {
        var result: [Episode] = []
        for p in points where (0...900).contains(now.timeIntervalSince(p.id)) {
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
            } else if p.elevated {
                result.append(Episode(start: p.id, end: p.id, recovered: false, peak: p,
                                      maxPower: p.watts, maxTemp: p.temperature, memoryPressure: pressure))
            }
        }
        return result.reversed()
    }
}
