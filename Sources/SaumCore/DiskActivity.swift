import Foundation
import IOKit

public struct DiskRate: Equatable, Sendable {
    public let readPerSec: Double
    public let writePerSec: Double
}

struct DiskActivity: Sendable {
    var byDriver: [UInt64: DiskRate] = [:]
    var readPerSec = 0.0
    var writePerSec = 0.0
}

struct DiskCounter: Sendable {
    let read: UInt64
    let write: UInt64

    static func readAll() -> [UInt64: Self] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == kIOReturnSuccess else { return [:] }
        defer { IOObjectRelease(iterator) }
        var counters: [UInt64: Self] = [:]
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == kIOReturnSuccess,
                  let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
                  let read = stats["Bytes (Read)"] as? UInt64, let write = stats["Bytes (Write)"] as? UInt64 else { continue }
            counters[id] = Self(read: read, write: write)
        }
        return counters
    }
}

/// Difference counters before summing. A newly attached disk's lifetime writes must never trigger a burst alert.
struct DiskRateAccumulator {
    private var previous: [UInt64: DiskCounter] = [:]
    private var timestamp: Date?

    mutating func sample(_ counters: [UInt64: DiskCounter], at now: Date) -> DiskActivity {
        defer {
            previous = counters
            timestamp = now
        }
        var activity = DiskActivity()
        guard let timestamp else { return activity }
        let elapsed = now.timeIntervalSince(timestamp)
        guard elapsed > 0.05 else { return activity }
        for (id, current) in counters {
            guard let old = previous[id], current.read >= old.read, current.write >= old.write else { continue }
            let rate = DiskRate(readPerSec: Double(current.read - old.read) / elapsed, writePerSec: Double(current.write - old.write) / elapsed)
            activity.byDriver[id] = rate
            activity.readPerSec += rate.readPerSec
            activity.writePerSec += rate.writePerSec
        }
        return activity
    }
}
