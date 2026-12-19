import Foundation

/// Each destination owns a separate ledger. A higher severity bypasses the
/// cooldown once, without repeatedly ringing when a reading oscillates.
public struct AlertDelivery: Sendable {
    private var sent: [String: (at: Date, level: HealthLevel)] = [:]
    public init() {}

    public mutating func due(_ anomalies: [Anomaly], now: Date, cooldown: TimeInterval = 600) -> [Anomaly] {
        sent = sent.filter { (0..<max(0, cooldown)).contains(now.timeIntervalSince($0.value.at)) }
        return anomalies.filter { anomaly in
            guard anomaly.severity > (sent[anomaly.id]?.level ?? .healthy) else { return false }
            sent[anomaly.id] = (now, anomaly.severity)
            return true
        }
    }
}

/// A large, flat swap allocation is normal. Require repeated growth within
/// one minute, across at least 12 seconds, and clear once the burst stops.
public struct SwapGrowth: Sendable {
    private var readings: [(at: Date, bytes: UInt64)] = []
    public private(set) var isRapid = false
    public init() {}

    public mutating func observe(_ bytes: UInt64, at now: Date) {
        if let last = readings.last, now < last.at || bytes < last.bytes || now.timeIntervalSince(last.at) > 30 {
            readings.removeAll(keepingCapacity: true)
        }
        readings.removeAll { now.timeIntervalSince($0.at) > 60 }
        if readings.last?.bytes != bytes {
            readings.append((now, bytes))
            if readings.count > 64 { readings.removeFirst() }
        }
        guard let first = readings.first, let last = readings.last else { return }
        isRapid = readings.count >= 3 && last.at.timeIntervalSince(first.at) >= 12
            && now.timeIntervalSince(last.at) <= 24 && bytes - first.bytes >= 512 * 1024 * 1024
    }
}
