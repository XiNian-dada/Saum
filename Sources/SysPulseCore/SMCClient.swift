import Darwin
import Foundation
import IOKit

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
            return L10n.string("error.smc.no_service")
        case .openFailed(let kr):
            return L10n.format("error.smc.open_failed_fmt", kr)
        case .notPrivileged:
            return L10n.string("error.smc.not_privileged")
        case .smcFailure(let key, let kr, let result):
            return L10n.format("error.smc.call_failed_fmt", key, kr, result)
        case .invalidFanIndex(let index):
            return L10n.format("error.smc.invalid_fan_fmt", index)
        case .unsupportedType(let type):
            return L10n.format("error.smc.unsupported_type_fmt", type)
        }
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

        for idx in indices {
            try writeKey("F\(idx)Md", bytes: [0], on: conn)
        }

        // Only clear Ftst (if present on Intel Macs) when no fan remains in manual mode.
        if keyExists("Ftst", on: conn) {
            let updated = try readFans(on: conn)
            if !updated.contains(where: { $0.mode == .manual }) {
                try? writeKey("Ftst", bytes: [0], on: conn)
            }
        }
    }

    /// Sets manual fan mode (`F{i}Md = 1`) and writes hardware-clamped target RPM (`F{i}Tg`). Requires `geteuid() == 0`.
    @discardableResult
    public func setFanTargetRPM(fanIndex: Int?, rpm: Double) throws -> [FanInfo] {
        guard geteuid() == 0 else { throw SMCError.notPrivileged }
        let conn = try openConnection()
        defer { IOServiceClose(conn) }

        let fans = try readFans(on: conn)
        let indices = try resolveIndices(fanIndex: fanIndex, fanCount: fans.count)

        if keyExists("Ftst", on: conn) {
            try? writeKey("Ftst", bytes: [1], on: conn)
        }

        for idx in indices {
            let fan = fans[idx]
            let clamped = Self.clampRPM(rpm, min: fan.minRPM, max: fan.maxRPM)
            let encoded: [UInt8]
            switch fan.rpmDataType {
            case "flt ":
                encoded = Self.encodeFloat(Float(clamped))
            case "fpe2":
                encoded = Self.encodeFPE2(Float(clamped))
            default:
                throw SMCError.unsupportedType(fan.rpmDataType)
            }
            try writeKey("F\(idx)Md", bytes: [1], on: conn)
            try writeKey("F\(idx)Tg", bytes: encoded, on: conn)
        }

        return try readFans(on: conn)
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

    private func readFans(on conn: io_connect_t) throws -> [FanInfo] {
        guard keyExists("FNum", on: conn) else { return [] }
        let fNum = try readKey("FNum", on: conn)
        let fanCount = Int(fNum.bytes.first ?? 0)
        guard fanCount > 0 else { return [] }

        var fans: [FanInfo] = []
        fans.reserveCapacity(fanCount)

        for i in 0..<fanCount {
            let actual = try readNumericKey("F\(i)Ac", on: conn)
            let minVal = try readNumericKey("F\(i)Mn", on: conn)
            let maxVal = try readNumericKey("F\(i)Mx", on: conn)
            let target = try readNumericKey("F\(i)Tg", on: conn)

            let modeByte: UInt8
            if keyExists("F\(i)Md", on: conn) {
                modeByte = (try? readKey("F\(i)Md", on: conn).bytes.first) ?? 0
            } else {
                modeByte = 0
            }

            let displayName: String
            if fanCount == 2 {
                displayName = i == 0 ? "Left Fan" : "Right Fan"
            } else {
                displayName = "Fan #\(i)"
            }

            fans.append(
                FanInfo(
                    index: i,
                    name: displayName,
                    actualRPM: Double(actual.value),
                    minRPM: Double(minVal.value),
                    maxRPM: Double(maxVal.value),
                    targetRPM: Double(target.value),
                    mode: modeByte == 1 ? .manual : .auto,
                    rpmDataType: target.dataType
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

    private func getKeyInfo(_ key: String, on conn: io_connect_t) throws -> (dataType: String, dataSize: UInt32) {
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = Self.fourCC(key)
        input.data8 = Self.cmdGetKeyInfo

        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        let kr = IOConnectCallStructMethod(
            conn,
            Self.selectorCallMethod,
            &input,
            MemoryLayout<SMCKeyData_t>.stride,
            &output,
            &outputSize
        )
        guard kr == kIOReturnSuccess && output.result == 0 else {
            throw SMCError.smcFailure(key: key, kernReturn: kr, result: output.result)
        }
        return (Self.fromFourCC(output.keyInfo.dataType), output.keyInfo.dataSize)
    }

    private func readKey(_ key: String, on conn: io_connect_t) throws -> (dataType: String, bytes: [UInt8]) {
        let info = try getKeyInfo(key, on: conn)
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = Self.fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdReadKey

        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        let kr = IOConnectCallStructMethod(
            conn,
            Self.selectorCallMethod,
            &input,
            MemoryLayout<SMCKeyData_t>.stride,
            &output,
            &outputSize
        )
        guard kr == kIOReturnSuccess && output.result == 0 else {
            throw SMCError.smcFailure(key: key, kernReturn: kr, result: output.result)
        }

        let arr = withUnsafeBytes(of: output.bytes) { raw -> [UInt8] in
            Array(raw.prefix(Int(min(info.dataSize, 32))))
        }
        return (info.dataType, arr)
    }

    private func readNumericKey(_ key: String, on conn: io_connect_t) throws -> (value: Float, dataType: String) {
        let raw = try readKey(key, on: conn)
        switch raw.dataType {
        case "flt ":
            guard let v = Self.decodeFloat(raw.bytes) else {
                throw SMCError.unsupportedType("invalid flt bytes for \(key)")
            }
            return (v, raw.dataType)
        case "fpe2":
            guard let v = Self.decodeFPE2(raw.bytes) else {
                throw SMCError.unsupportedType("invalid fpe2 bytes for \(key)")
            }
            return (v, raw.dataType)
        case "ui8 ":
            guard let first = raw.bytes.first else {
                throw SMCError.unsupportedType("empty ui8 bytes for \(key)")
            }
            return (Float(first), raw.dataType)
        default:
            throw SMCError.unsupportedType(raw.dataType)
        }
    }

    private func writeKey(_ key: String, bytes: [UInt8], on conn: io_connect_t) throws {
        let info = try getKeyInfo(key, on: conn)
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = Self.fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdWriteKey

        withUnsafeMutableBytes(of: &input.bytes) { dest in
            let count = min(bytes.count, min(Int(info.dataSize), dest.count))
            for idx in 0..<count {
                dest[idx] = bytes[idx]
            }
        }

        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        let kr = IOConnectCallStructMethod(
            conn,
            Self.selectorCallMethod,
            &input,
            MemoryLayout<SMCKeyData_t>.stride,
            &output,
            &outputSize
        )
        guard kr == kIOReturnSuccess && output.result == 0 else {
            throw SMCError.smcFailure(key: key, kernReturn: kr, result: output.result)
        }
    }
}
