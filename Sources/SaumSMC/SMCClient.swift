import Darwin
import Foundation
import IOKit
import os

private struct SMCKeyData_vers_t {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCKeyData_pLimitData_t {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyData_keyInfo_t {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var pad1: UInt8 = 0
    var pad2: UInt8 = 0
    var pad3: UInt8 = 0
}

private typealias SMCBytes = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

private struct SMCKeyData_t {
    var key: UInt32 = 0
    var vers = SMCKeyData_vers_t()
    var pLimitData = SMCKeyData_pLimitData_t()
    var keyInfo = SMCKeyData_keyInfo_t()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes = (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
}

public enum SMCError: Error, LocalizedError, Sendable, Equatable {
    case serviceNotFound
    case openFailed(kern_return_t)
    case notPrivileged
    case smcFailure(key: String, kernReturn: kern_return_t, result: UInt8)
    case invalidFanIndex(Int)
    case unsupportedType(String)

    public var errorDescription: String? {
        switch self {
        case .serviceNotFound:
            return "AppleSMC IOKit service not found."
        case .openFailed(let kr):
            return "Failed to open AppleSMC connection (kern_return=\(kr))."
        case .notPrivileged:
            return "Root privileges are required for SMC write operations."
        case .smcFailure(let key, let kr, let result):
            return "AppleSMC call failed for key '\(key)' (kern_return=\(kr), result=\(result))."
        case .invalidFanIndex(let index):
            return "Invalid fan index: \(index)."
        case .unsupportedType(let type):
            return "Unsupported SMC data type: \(type)."
        }
    }
}

public struct SMCThermalPowerSnapshot: Sendable, Equatable {
    public let socPeakTempC: Double?
    public let batteryTempC: Double?
    public let systemPowerW: Double?
    public let adapterPowerW: Double?
    public let batteryPowerW: Double?

    public init(
        socPeakTempC: Double?,
        batteryTempC: Double?,
        systemPowerW: Double?,
        adapterPowerW: Double?,
        batteryPowerW: Double?
    ) {
        self.socPeakTempC = socPeakTempC
        self.batteryTempC = batteryTempC
        self.systemPowerW = systemPowerW
        self.adapterPowerW = adapterPowerW
        self.batteryPowerW = batteryPowerW
    }
}

public struct SMCBatteryControlState: Sendable, Equatable {
    public let chargingInhibited: Bool
    public let dischargeActive: Bool
    public let supportsChargeControl: Bool
    public let supportsDischargeControl: Bool

    public init(
        chargingInhibited: Bool,
        dischargeActive: Bool,
        supportsChargeControl: Bool,
        supportsDischargeControl: Bool
    ) {
        self.chargingInhibited = chargingInhibited
        self.dischargeActive = dischargeActive
        self.supportsChargeControl = supportsChargeControl
        self.supportsDischargeControl = supportsDischargeControl
    }
}

public struct SMCUnifiedSnapshot: Sendable, Equatable {
    public let thermalPower: SMCThermalPowerSnapshot
    public let batteryControl: SMCBatteryControlState
    public let fans: [FanInfo]?

    public init(
        thermalPower: SMCThermalPowerSnapshot,
        batteryControl: SMCBatteryControlState,
        fans: [FanInfo]?
    ) {
        self.thermalPower = thermalPower
        self.batteryControl = batteryControl
        self.fans = fans
    }
}

/// Bitmask selecting the exact AppleSMC sensor domains needed for the current sampling tick.
public struct SMCSampleOptions: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let socTemp = SMCSampleOptions(rawValue: 1 << 0)
    public static let systemPower = SMCSampleOptions(rawValue: 1 << 1)
    public static let batteryTempAndPower = SMCSampleOptions(rawValue: 1 << 2)
    public static let batteryControl = SMCSampleOptions(rawValue: 1 << 3)
    public static let fans = SMCSampleOptions(rawValue: 1 << 4)
    public static let fanTargets = SMCSampleOptions(rawValue: 1 << 5)

    public static let all: SMCSampleOptions = [
        .socTemp,
        .systemPower,
        .batteryTempAndPower,
        .batteryControl,
        .fans,
        .fanTargets
    ]
}

/// Result of a selective AppleSMC probe. Unrequested domains remain `nil`.
public struct SMCSelectiveSnapshot: Sendable, Equatable {
    public let thermalPower: SMCThermalPowerSnapshot
    public let batteryControl: SMCBatteryControlState?
    public let fans: [FanInfo]?

    public init(
        thermalPower: SMCThermalPowerSnapshot,
        batteryControl: SMCBatteryControlState?,
        fans: [FanInfo]?
    ) {
        self.thermalPower = thermalPower
        self.batteryControl = batteryControl
        self.fans = fans
    }
}

/// Root-free AppleSMC reader and privileged AppleSMC fan controller using the 80-byte Apple Silicon/Intel struct ABI.
public struct SMCClient: Sendable {
    public static let structSize = MemoryLayout<SMCKeyData_t>.size
    public static let structStride = MemoryLayout<SMCKeyData_t>.stride

    private static let selectorCallMethod: UInt32 = 2
    private static let cmdReadKey: UInt8 = 5
    private static let cmdWriteKey: UInt8 = 6
    private static let cmdGetKeyInfo: UInt8 = 9

    private enum CachedKeyInfo: Sendable {
        case found(dataType: String, dataSize: UInt32)
        case missing(kernReturn: kern_return_t, result: UInt8)
    }

    private struct CachedFanSpec: Sendable {
        let index: Int
        let name: String
        let minRPM: Double
        let maxRPM: Double
        let rpmDataType: String
        let hasModeKey: Bool
    }

    private static let keyInfoCache = OSAllocatedUnfairLock(initialState: [UInt32: CachedKeyInfo]())
    private static let fanSpecsCache = OSAllocatedUnfairLock(initialState: [CachedFanSpec]?.none)

    public init() {}

    // MARK: - Pure Codecs & Helpers

    public static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for b in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(b)
        }
        return result
    }

    public static func fromFourCC(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xff),
            UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff),
            UInt8(code & 0xff)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    /// Decodes Apple Silicon 4-byte little-endian IEEE 754 `flt ` values.
    public static func decodeFloat(_ bytes: [UInt8]) -> Float? {
        guard bytes.count >= 4 else { return nil }
        let bits = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let val = Float(bitPattern: bits)
        return val.isFinite ? val : nil
    }

    /// Encodes a `Float` into 4-byte little-endian `flt ` bytes.
    public static func encodeFloat(_ value: Float) -> [UInt8] {
        let bits = value.bitPattern
        return [
            UInt8(bits & 0xff),
            UInt8((bits >> 8) & 0xff),
            UInt8((bits >> 16) & 0xff),
            UInt8((bits >> 24) & 0xff)
        ]
    }

    /// Decodes Intel 2-byte big-endian `fpe2` unsigned fixed-point values (14.2 format).
    public static func decodeFPE2(_ bytes: [UInt8]) -> Float? {
        guard bytes.count >= 2 else { return nil }
        let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        return Float(raw) / 4.0
    }

    /// Encodes a `Float` into 2-byte big-endian `fpe2` bytes.
    public static func encodeFPE2(_ value: Float) -> [UInt8] {
        let clamped = max(0, min(16383.75, value))
        let scaled = UInt16((clamped * 4.0).rounded())
        return [UInt8((scaled >> 8) & 0xff), UInt8(scaled & 0xff)]
    }

    /// Decodes Intel 2-byte big-endian `sp78` signed fixed-point values (8.8 format, commonly used for temps).
    public static func decodeSP78(_ bytes: [UInt8]) -> Float? {
        guard bytes.count >= 2 else { return nil }
        let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        return Float(raw) / 256.0
    }

    /// Strictly clamps fan target RPM within hardware limits (never allows 0 RPM).
    public static func clampRPM(_ requested: Double, min minRPM: Double, max maxRPM: Double) -> Double {
        let lower = Swift.max(1.0, minRPM)
        let upper = Swift.max(lower, maxRPM)
        return Swift.min(Swift.max(requested, lower), upper)
    }

    // MARK: - Live AppleSMC Operations

    /// Reads all fans without requiring root privileges.
    public func readFans() throws -> [FanInfo] {
        let conn = try openConnection()
        defer { IOServiceClose(conn) }
        return try readFans(on: conn)
    }

    /// Restores automatic thermal fan control (`F{i}Md = 0`). Requires `geteuid() == 0`.
    public func setFanAuto(fanIndex: Int?) throws {
        guard geteuid() == 0 else { throw SMCError.notPrivileged }
        let conn = try openConnection()
        defer { IOServiceClose(conn) }

        let fans = try readFans(on: conn)
        let indices = try resolveIndices(fanIndex: fanIndex, fanCount: fans.count)

        guard !indices.isEmpty else { return }
        let hasTestKey = keyExists("Ftst", on: conn)
        // Consult the raw mode of unaffected fans before clearing the shared test flag.
        let otherFanModes: [(fanIndex: Int, bytes: [UInt8])]
        if hasTestKey {
            let selected = Set(indices)
            otherFanModes = try fans
                .filter { !selected.contains($0.index) }
                .map { fan in (fanIndex: fan.index, bytes: try readKey("F\(fan.index)Md", on: conn).bytes) }
        } else {
            otherFanModes = []
        }
        let changes = try FanControlTransaction.autoChanges(
            indices: indices,
            otherFanModes: otherFanModes,
            hasTestKey: hasTestKey
        )
        try applyFanChanges(changes, on: conn)
    }

    /// Sets manual fan mode (`F{i}Md = 1`) and writes hardware-clamped target RPM (`F{i}Tg`). Requires `geteuid() == 0`.
    @discardableResult
    public func setFanTargetRPM(fanIndex: Int?, rpm: Double, readBack: Bool = true) throws -> [FanInfo] {
        guard geteuid() == 0 else { throw SMCError.notPrivileged }
        let conn = try openConnection()
        defer { IOServiceClose(conn) }

        let fans = try readFans(on: conn)
        let indices = try resolveIndices(fanIndex: fanIndex, fanCount: fans.count)
        let targets = indices.map { (fanIndex: $0, rpm: rpm) }
        try writeFanTargets(targets, fans: fans, on: conn)
        return readBack ? (try readFans(on: conn)) : []
    }

    /// Sets manual target RPMs for multiple fans over a single AppleSMC connection and single metadata read. Requires `geteuid() == 0`.
    @discardableResult
    public func setFanTargetsBatch(_ targets: [(fanIndex: Int, rpm: Double)], readBack: Bool = true) throws -> [FanInfo] {
        guard geteuid() == 0 else { throw SMCError.notPrivileged }
        guard !targets.isEmpty else { return [] }
        let conn = try openConnection()
        defer { IOServiceClose(conn) }

        let fans = try readFans(on: conn)
        try writeFanTargets(targets, fans: fans, on: conn)
        return readBack ? (try readFans(on: conn)) : []
    }

    private func writeFanTargets(_ targets: [(fanIndex: Int, rpm: Double)], fans: [FanInfo], on conn: io_connect_t) throws {
        let changes = try FanControlTransaction.manualChanges(
            targets: targets, fans: fans, hasTestKey: keyExists("Ftst", on: conn)
        )
        try applyFanChanges(changes, on: conn)
    }

    private func applyFanChanges(_ changes: [FanControlTransaction.Change], on conn: io_connect_t) throws {
        try FanControlTransaction.apply(changes, read: { key in
            try readKey(key, on: conn).bytes
        }, write: { key, bytes in
            try writeKey(key, bytes: bytes, on: conn)
        })
    }

    /// Reads only the requested AppleSMC domains over a single IOKit connection (zero calls when `options.isEmpty`).
    public func readSelectiveSnapshot(options: SMCSampleOptions) -> SMCSelectiveSnapshot {
        let emptyThermal = SMCThermalPowerSnapshot(
            socPeakTempC: nil,
            batteryTempC: nil,
            systemPowerW: nil,
            adapterPowerW: nil,
            batteryPowerW: nil
        )
        guard !options.isEmpty else {
            return SMCSelectiveSnapshot(thermalPower: emptyThermal, batteryControl: nil, fans: nil)
        }
        guard let conn = try? openConnection() else {
            return SMCSelectiveSnapshot(thermalPower: emptyThermal, batteryControl: nil, fans: nil)
        }
        defer { IOServiceClose(conn) }

        let thermal: SMCThermalPowerSnapshot
        if options.contains(.socTemp) || options.contains(.systemPower) || options.contains(.batteryTempAndPower) {
            thermal = readThermalAndPower(
                on: conn,
                includeSOCTemp: options.contains(.socTemp),
                includeSystemPower: options.contains(.systemPower) || options.contains(.batteryTempAndPower),
                includeBatteryPowerAndTemp: options.contains(.batteryTempAndPower)
            )
        } else {
            thermal = emptyThermal
        }

        let control = options.contains(.batteryControl) ? readBatteryControlState(on: conn) : nil
        let fans: [FanInfo]?
        if options.contains(.fans) || options.contains(.fanTargets) {
            fans = try? readFans(on: conn, includeTargetRPM: options.contains(.fanTargets))
        } else {
            fans = nil
        }

        return SMCSelectiveSnapshot(thermalPower: thermal, batteryControl: control, fans: fans)
    }

    /// Reads thermal/power, battery control state, and fans over a single AppleSMC IOKit connection.
    public func readUnifiedSnapshot() -> SMCUnifiedSnapshot {
        let selective = readSelectiveSnapshot(options: .all)
        return SMCUnifiedSnapshot(
            thermalPower: selective.thermalPower,
            batteryControl: selective.batteryControl ?? SMCBatteryControlState(
                chargingInhibited: false,
                dischargeActive: false,
                supportsChargeControl: false,
                supportsDischargeControl: false
            ),
            fans: selective.fans
        )
    }

    /// Reads SoC peak temperature and system/adapter/battery power without root privileges.
    public func readThermalAndPower() -> SMCThermalPowerSnapshot {
        guard let conn = try? openConnection() else {
            return SMCThermalPowerSnapshot(socPeakTempC: nil, batteryTempC: nil, systemPowerW: nil, adapterPowerW: nil, batteryPowerW: nil)
        }
        defer { IOServiceClose(conn) }
        return readThermalAndPower(
            on: conn,
            includeSOCTemp: true,
            includeSystemPower: true,
            includeBatteryPowerAndTemp: true
        )
    }

    private func readThermalAndPower(
        on conn: io_connect_t,
        includeSOCTemp: Bool,
        includeSystemPower: Bool,
        includeBatteryPowerAndTemp: Bool
    ) -> SMCThermalPowerSnapshot {
        var maxCPUTemp: Double?
        if includeSOCTemp {
            let cpuTempKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0T", "Tp0b", "Tc0a", "TC0P"]
            for key in cpuTempKeys {
                if let val = try? readNumericKey(key, on: conn).value {
                    let d = Double(val)
                    if d >= 10.0 && d <= 130.0 {
                        maxCPUTemp = max(maxCPUTemp ?? d, d)
                    }
                }
            }
        }

        let batTemp: Double? = includeBatteryPowerAndTemp ? {
            guard let raw = try? readNumericKey("TB0T", on: conn).value else { return nil }
            let d = Double(raw)
            return (d >= 5.0 && d <= 90.0) ? d : nil
        }() : nil

        let sysW: Double? = includeSystemPower
            ? (try? readNumericKey("PSTR", on: conn).value).map(Double.init).flatMap { ($0 >= 0 && $0 <= 300) ? $0 : nil }
            : nil
        let adpW: Double? = includeBatteryPowerAndTemp
            ? (try? readNumericKey("PDTR", on: conn).value).map(Double.init).flatMap { ($0 >= 0 && $0 <= 300) ? $0 : nil }
            : nil
        let batW: Double? = includeBatteryPowerAndTemp
            ? (try? readNumericKey("PPBR", on: conn).value).map(Double.init).flatMap { ($0 >= -150 && $0 <= 150) ? $0 : nil }
            : nil

        return SMCThermalPowerSnapshot(
            socPeakTempC: maxCPUTemp,
            batteryTempC: batTemp,
            systemPowerW: sysW,
            adapterPowerW: adpW,
            batteryPowerW: batW
        )
    }

    /// Reads battery-control flags and propagates unavailable or malformed SMC data.
    public func readBatteryControlStateStrict() throws -> SMCBatteryControlState {
        let conn = try openConnection()
        defer { IOServiceClose(conn) }

        let chargingBytes = try readOptionalKey("CHTE", on: conn) ?? readOptionalKey("CH0B", on: conn)
        let dischargeBytes = try readOptionalKey("CHIE", on: conn) ?? readOptionalKey("CH0I", on: conn)

        return try Self.parseBatteryControlState(chargingBytes: chargingBytes, dischargeBytes: dischargeBytes)
    }

    /// Reads hardware charge inhibit (`CHTE`/`CH0B`) and adapter discharge (`CHIE`/`CH0I`) flags without root.
    public func readBatteryControlState() -> SMCBatteryControlState {
        guard let conn = try? openConnection() else {
            return SMCBatteryControlState(chargingInhibited: false, dischargeActive: false, supportsChargeControl: false, supportsDischargeControl: false)
        }
        defer { IOServiceClose(conn) }
        return readBatteryControlState(on: conn)
    }

    private func readBatteryControlState(on conn: io_connect_t) -> SMCBatteryControlState {
        let (supportsCharge, chargingInhibited): (Bool, Bool) = {
            if keyExists("CHTE", on: conn), let raw = try? readKey("CHTE", on: conn) {
                return (true, raw.bytes.contains(where: { $0 != 0 }))
            }
            if keyExists("CH0B", on: conn), let raw = try? readKey("CH0B", on: conn) {
                return (true, (raw.bytes.first ?? 0) != 0)
            }
            return (false, false)
        }()

        let (supportsDischarge, dischargeActive): (Bool, Bool) = {
            if keyExists("CHIE", on: conn), let raw = try? readKey("CHIE", on: conn) {
                return (true, (raw.bytes.first ?? 0) != 0)
            }
            if keyExists("CH0I", on: conn), let raw = try? readKey("CH0I", on: conn) {
                return (true, (raw.bytes.first ?? 0) != 0)
            }
            return (false, false)
        }()

        return SMCBatteryControlState(
            chargingInhibited: chargingInhibited,
            dischargeActive: dischargeActive,
            supportsChargeControl: supportsCharge,
            supportsDischargeControl: supportsDischarge
        )
    }

    /// Enables or pauses battery charging (`CHTE` on modern Apple Silicon, fallback `CH0B`/`CH0C`). Requires root.
    public func setChargingAllowed(_ allowed: Bool) throws {
        guard geteuid() == 0 else { throw SMCError.notPrivileged }
        let conn = try openConnection()
        defer { IOServiceClose(conn) }
        try writeChargingAllowed(allowed, on: conn)
    }

    /// Enables or disables forced battery discharge while plugged in (`CHIE` or `CH0I`). Requires root.
    public func setDischargeMode(_ enabled: Bool) throws {
        guard geteuid() == 0 else { throw SMCError.notPrivileged }
        let conn = try openConnection()
        defer { IOServiceClose(conn) }
        let dischargeKey = keyExists("CHIE", on: conn) ? "CHIE" : (keyExists("CH0I", on: conn) ? "CH0I" : nil)
        guard let dischargeKey else { throw SMCError.unsupportedType("CHIE/CH0I") }
        let dischargeValue: [UInt8] = dischargeKey == "CHIE" ? [enabled ? 0x08 : 0x00] : [enabled ? 0x01 : 0x00]
        if enabled {
            let chargingKey = keyExists("CHTE", on: conn) ? "CHTE" : (keyExists("CH0B", on: conn) ? "CH0B" : nil)
            guard let chargingKey else { throw SMCError.unsupportedType("CHTE/CH0B") }
            let companionKey = chargingKey == "CH0B" && keyExists("CH0C", on: conn) ? "CH0C" : nil
            try DischargeControlTransaction.enable(
                preflight: {
                    guard self.keyExists(dischargeKey, on: conn), self.keyExists(chargingKey, on: conn) else {
                        throw SMCError.unsupportedType("discharge/charging control keys")
                    }
                },
                readOriginalChargingState: {
                    (primary: try self.readKey(chargingKey, on: conn).bytes,
                     companion: try companionKey.map { try self.readKey($0, on: conn).bytes })
                },
                disabledChargingState: (primary: chargingKey == "CHTE" ? [0x01, 0x00, 0x00, 0x00] : [0x02], companion: companionKey == nil ? nil : [0x02]),
                writeCharging: { state in
                    try self.writeKey(chargingKey, bytes: state.primary, on: conn)
                    if let companionKey, let bytes = state.companion { try self.writeKey(companionKey, bytes: bytes, on: conn) }
                },
                writeDischarge: { try self.writeKey(dischargeKey, bytes: dischargeValue, on: conn) },
                readbackVerify: { try self.readKey(dischargeKey, on: conn).bytes == dischargeValue },
                disableDischarge: { try self.writeKey(dischargeKey, bytes: [0x00], on: conn) },
                verifyDischargeDisabled: { try self.readKey(dischargeKey, on: conn).bytes == [0x00] },
                rollbackVerify: { state in
                    guard try self.readKey(chargingKey, on: conn).bytes == state.primary else { return false }
                    if let companionKey, let bytes = state.companion { return try self.readKey(companionKey, on: conn).bytes == bytes }
                    return true
                }
            )
        } else {
            try DischargeControlTransaction.disable(
                writeDischarge: { try self.writeKey(dischargeKey, bytes: dischargeValue, on: conn) },
                readbackVerify: { try self.readKey(dischargeKey, on: conn).bytes == dischargeValue }
            )
        }
    }
    private func writeChargingAllowed(_ allowed: Bool, on conn: io_connect_t) throws {
        if keyExists("CHTE", on: conn) {
            try writeKey("CHTE", bytes: allowed ? [0x00, 0x00, 0x00, 0x00] : [0x01, 0x00, 0x00, 0x00], on: conn)
        } else if keyExists("CH0B", on: conn) {
            try writeKey("CH0B", bytes: allowed ? [0x00] : [0x02], on: conn)
            if keyExists("CH0C", on: conn) {
                try? writeKey("CH0C", bytes: allowed ? [0x00] : [0x02], on: conn)
            }
        } else {
            throw SMCError.unsupportedType("CHTE/CH0B")
        }
    }

    private func resolveIndices(fanIndex: Int?, fanCount: Int) throws -> [Int] {
        guard fanCount > 0 else { return [] }
        if let fanIndex {
            guard fanIndex >= 0 && fanIndex < fanCount else {
                throw SMCError.invalidFanIndex(fanIndex)
            }
            return [fanIndex]
        }
        return Array(0..<fanCount)
    }

    private func resolveFanSpecs(on conn: io_connect_t) throws -> [CachedFanSpec] {
        if let cached = Self.fanSpecsCache.withLock({ $0 }) {
            return cached
        }
        guard try optionalKeyInfo("FNum", on: conn) != nil else {
            Self.fanSpecsCache.withLock { $0 = [] }
            return []
        }
        let fNum = try readKey("FNum", on: conn)
        guard let rawFanCount = fNum.bytes.first else {
            throw SMCError.unsupportedType("empty FNum")
        }
        let fanCount = Int(rawFanCount)
        guard fanCount > 0 else {
            Self.fanSpecsCache.withLock { $0 = [] }
            return []
        }

        var specs: [CachedFanSpec] = []
        specs.reserveCapacity(fanCount)
        for i in 0..<fanCount {
            let minVal = try readNumericKey("F\(i)Mn", on: conn)
            let maxVal = try readNumericKey("F\(i)Mx", on: conn)
            let targetInfo = try getKeyInfo("F\(i)Tg", on: conn)
            let hasMode = try optionalKeyInfo("F\(i)Md", on: conn) != nil
            let displayName = (fanCount == 2) ? (i == 0 ? "Left Fan" : "Right Fan") : "Fan #\(i)"
            specs.append(
                CachedFanSpec(
                    index: i,
                    name: displayName,
                    minRPM: Double(minVal.value),
                    maxRPM: Double(maxVal.value),
                    rpmDataType: targetInfo.dataType,
                    hasModeKey: hasMode
                )
            )
        }
        let immutableSpecs = specs
        Self.fanSpecsCache.withLock { $0 = immutableSpecs }
        return immutableSpecs
    }

    private func readFans(on conn: io_connect_t, includeTargetRPM: Bool = true) throws -> [FanInfo] {
        let specs = try resolveFanSpecs(on: conn)
        guard !specs.isEmpty else { return [] }

        var fans: [FanInfo] = []
        fans.reserveCapacity(specs.count)

        for spec in specs {
            let actual = try readNumericKey("F\(spec.index)Ac", on: conn)
            let mode: FanMode
            if spec.hasModeKey {
                mode = try Self.parseFanMode(readKey("F\(spec.index)Md", on: conn).bytes, fanIndex: spec.index)
            } else {
                mode = .auto
            }
            let targetRPM: Double
            if includeTargetRPM || mode == .manual {
                targetRPM = Double((try? readNumericKey("F\(spec.index)Tg", on: conn).value) ?? actual.value)
            } else {
                targetRPM = Double(actual.value)
            }

            fans.append(
                FanInfo(
                    index: spec.index,
                    name: spec.name,
                    actualRPM: Double(actual.value),
                    minRPM: spec.minRPM,
                    maxRPM: spec.maxRPM,
                    targetRPM: targetRPM,
                    mode: mode,
                    rpmDataType: spec.rpmDataType
                )
            )
        }

        return fans
    }

    private func openConnection() throws -> io_connect_t {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == kIOReturnSuccess else {
            throw SMCError.openFailed(kr)
        }
        return conn
    }

    private func keyExists(_ key: String, on conn: io_connect_t) -> Bool {
        (try? getKeyInfo(key, on: conn)) != nil
    }

    private func readOptionalKey(_ key: String, on conn: io_connect_t) throws -> [UInt8]? {
        guard try optionalKeyInfo(key, on: conn) != nil else { return nil }
        return try readKey(key, on: conn).bytes
    }

    private func optionalKeyInfo(_ key: String, on conn: io_connect_t) throws -> (dataType: String, dataSize: UInt32)? {
        do {
            return try getKeyInfo(key, on: conn)
        } catch let SMCError.smcFailure(_, kernReturn, result)
            where kernReturn == kIOReturnSuccess && result == 0x84 {
            return nil
        }
    }

    package static func isAutomaticFanModeBytes(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 1, let rawValue = bytes.first else { return false }
        return rawValue == 0 || rawValue == 3
    }

    package static func parseFanMode(_ bytes: [UInt8], fanIndex: Int) throws -> FanMode {
        guard bytes.count == 1, let rawValue = bytes.first else {
            throw SMCError.unsupportedType("invalid F\(fanIndex)Md value")
        }
        switch rawValue {
        // 0 = SMC automatic, 3 = Apple Silicon system / thermalmonitord automatic mode.
        case 0, 3:
            return .auto
        case 1:
            return .manual
        default:
            throw SMCError.unsupportedType("invalid F\(fanIndex)Md value (\(rawValue))")
        }
    }

    package static func parseBatteryControlState(
        chargingBytes: [UInt8]?,
        dischargeBytes: [UInt8]?
    ) throws -> SMCBatteryControlState {
        if let chargingBytes, chargingBytes.isEmpty {
            throw SMCError.unsupportedType("empty charging control key")
        }
        let dischargeFlag: UInt8?
        if let dischargeBytes {
            guard let first = dischargeBytes.first else {
                throw SMCError.unsupportedType("empty discharge control key")
            }
            dischargeFlag = first
        } else {
            dischargeFlag = nil
        }
        return SMCBatteryControlState(
            chargingInhibited: chargingBytes?.contains(where: { $0 != 0 }) ?? false,
            dischargeActive: dischargeFlag.map { $0 != 0 } ?? false,
            supportsChargeControl: chargingBytes != nil,
            supportsDischargeControl: dischargeBytes != nil
        )
    }

    private func callSMC(_ input: inout SMCKeyData_t, on conn: io_connect_t) -> (kernReturn: kern_return_t, output: SMCKeyData_t) {
        var output = SMCKeyData_t()
        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        let kr = IOConnectCallStructMethod(
            conn,
            Self.selectorCallMethod,
            &input,
            MemoryLayout<SMCKeyData_t>.stride,
            &output,
            &outputSize
        )
        return (kr, output)
    }

    private func getKeyInfo(_ key: String, on conn: io_connect_t) throws -> (dataType: String, dataSize: UInt32) {
        let code = Self.fourCC(key)
        if let cached = Self.keyInfoCache.withLock({ $0[code] }) {
            switch cached {
            case .found(let dataType, let dataSize):
                return (dataType, dataSize)
            case .missing(let kr, let result):
                throw SMCError.smcFailure(key: key, kernReturn: kr, result: result)
            }
        }

        var input = SMCKeyData_t()
        input.key = code
        input.data8 = Self.cmdGetKeyInfo

        let (kr, output) = callSMC(&input, on: conn)
        guard kr == kIOReturnSuccess && output.result == 0 else {
            let smcResult = output.result
            // Cache static "key not found" (SMC result 0x84) so absent Intel/Silicon keys never hit the kernel again.
            if kr == kIOReturnSuccess && smcResult == 0x84 {
                Self.keyInfoCache.withLock { $0[code] = .missing(kernReturn: kr, result: smcResult) }
            }
            throw SMCError.smcFailure(key: key, kernReturn: kr, result: smcResult)
        }
        let info = (Self.fromFourCC(output.keyInfo.dataType), output.keyInfo.dataSize)
        Self.keyInfoCache.withLock { $0[code] = .found(dataType: info.0, dataSize: info.1) }
        return info
    }

    private func readKey(_ key: String, on conn: io_connect_t) throws -> (dataType: String, bytes: [UInt8]) {
        let info = try getKeyInfo(key, on: conn)
        var input = SMCKeyData_t()
        input.key = Self.fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdReadKey

        let (kr, output) = callSMC(&input, on: conn)
        guard kr == kIOReturnSuccess && output.result == 0 else {
            throw SMCError.smcFailure(key: key, kernReturn: kr, result: output.result)
        }

        let arr = withUnsafeBytes(of: output.bytes) { raw -> [UInt8] in
            Array(raw.prefix(Int(min(info.dataSize, 32))))
        }
        return (info.dataType, arr)
    }

    private func readNumericKey(_ key: String, on conn: io_connect_t) throws -> (value: Float, dataType: String) {
        let (dataType, raw) = try readKey(key, on: conn)
        let count = raw.count
        let decoded: Float?
        switch dataType {
        case "flt ":
            if count >= 4 {
                let bits = UInt32(raw[0])
                    | (UInt32(raw[1]) << 8)
                    | (UInt32(raw[2]) << 16)
                    | (UInt32(raw[3]) << 24)
                let v = Float(bitPattern: bits)
                decoded = v.isFinite ? v : nil
            } else {
                decoded = nil
            }
        case "fpe2":
            decoded = count >= 2 ? Float((UInt16(raw[0]) << 8) | UInt16(raw[1])) / 4.0 : nil
        case "sp78":
            decoded = count >= 2 ? Float(Int16(bitPattern: (UInt16(raw[0]) << 8) | UInt16(raw[1]))) / 256.0 : nil
        case "ui8 ":
            decoded = count >= 1 ? Float(raw[0]) : nil
        default:
            decoded = nil
        }

        guard let value = decoded else {
            throw SMCError.unsupportedType("\(dataType) for \(key)")
        }
        return (value, dataType)
    }

    private func writeKey(_ key: String, bytes: [UInt8], on conn: io_connect_t) throws {
        let info = try getKeyInfo(key, on: conn)
        var input = SMCKeyData_t()
        input.key = Self.fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdWriteKey

        withUnsafeMutableBytes(of: &input.bytes) { dest in
            let count = min(bytes.count, min(Int(info.dataSize), dest.count))
            for idx in 0..<count {
                dest[idx] = bytes[idx]
            }
        }

        let (kr, output) = callSMC(&input, on: conn)
        guard kr == kIOReturnSuccess && output.result == 0 else {
            throw SMCError.smcFailure(key: key, kernReturn: kr, result: output.result)
        }
    }
}
