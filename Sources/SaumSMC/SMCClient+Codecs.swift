import Foundation

extension SMCClient {
    public static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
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
        let value = Float(bitPattern: bits)
        return value.isFinite ? value : nil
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

    func readNumericKey(_ key: String, on connection: SMCConnection) throws -> (value: Float, dataType: String) {
        let (dataType, bytes) = try connection.readKey(key)
        let decoded: Float?
        switch dataType {
        case "flt ": decoded = Self.decodeFloat(bytes)
        case "fpe2": decoded = Self.decodeFPE2(bytes)
        case "sp78": decoded = Self.decodeSP78(bytes)
        case "ui8 ": decoded = bytes.first.map(Float.init)
        default: decoded = nil
        }
        guard let value = decoded else {
            throw SMCError.unsupportedType("\(dataType) for \(key)")
        }
        return (value, dataType)
    }
}
