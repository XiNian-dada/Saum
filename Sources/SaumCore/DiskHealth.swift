import Foundation
import IOKit
import SaumSMART

public enum DiskHealth: Sendable, Equatable {
    case unsupported
    case unavailable
    case ata(thresholdExceeded: Bool)
    case nvme(NVMeHealth)

    public var hasWarning: Bool? {
        switch self {
        case .unsupported, .unavailable: nil
        case .ata(let exceeded): exceeded
        case .nvme(let log): log.criticalWarning != 0
        }
    }
}

public struct NVMeHealth: Sendable, Equatable {
    public let criticalWarning: UInt8
    public let temperatureC: Int?
    public let sparePercent: Int?
    public let percentageUsed: Int
    public let bytesRead: UInt64?
    public let bytesWritten: UInt64?
    public let powerCycles: UInt64?
    public let powerOnHours: UInt64?
    public let unsafeShutdowns: UInt64?
    public let mediaErrors: UInt64?

    /// NVMe SMART / Health Information log (02h). Counters are 128-bit little-endian.
    init?(log: [UInt8]) {
        guard log.count == 512, log.contains(where: { $0 != 0 }), log[0] != 0xff else { return nil }
        func counter(_ offset: Int, unit: UInt64 = 1) -> UInt64? {
            guard log[(offset + 8)..<(offset + 16)].allSatisfy({ $0 == 0 }) else { return nil }
            let raw = log.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
            let (result, overflow) = raw.multipliedReportingOverflow(by: unit)
            return overflow ? nil : result
        }
        criticalWarning = log[0]
        let kelvin = Int(log[1]) | (Int(log[2]) << 8)
        temperatureC = (1..<65535).contains(kelvin) ? kelvin - 273 : nil
        sparePercent = log[3] <= 100 ? Int(log[3]) : nil
        percentageUsed = Int(log[5])
        // The standard counts thousands of 512-byte data units, independent of the LBA size.
        bytesRead = counter(32, unit: 512_000)
        bytesWritten = counter(48, unit: 512_000)
        powerCycles = counter(112)
        powerOnHours = counter(128)
        unsafeShutdowns = counter(144)
        mediaErrors = counter(160)
    }
}

enum SMARTProvider: Sendable, Equatable {
    case nvme(UInt64)
    case ata(UInt64)

    func read() -> DiskHealth {
        let id: UInt64
        switch self {
        case .nvme(let service), .ata(let service): id = service
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard service != 0 else { return .unavailable }
        defer { IOObjectRelease(service) }
        switch self {
        case .nvme:
            var bytes = [UInt8](repeating: 0, count: 512)
            guard SaumReadNVMeLog(service, &bytes, 512), let log = NVMeHealth(log: bytes) else { return .unavailable }
            return .nvme(log)
        case .ata:
            var exceeded = false
            guard SaumReadATAStatus(service, &exceeded) else { return .unavailable }
            return .ata(thresholdExceeded: exceeded)
        }
    }
}
