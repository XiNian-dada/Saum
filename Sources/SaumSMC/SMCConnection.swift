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

// AppleSMC expects 32 inline payload bytes, not a Swift Array's pointer/count/capacity.
// The tuple preserves the C layout: a 48-byte header followed by this fixed buffer, 80 bytes in total.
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

struct SMCConnection {
    static let structSize = MemoryLayout<SMCKeyData_t>.size
    static let structStride = MemoryLayout<SMCKeyData_t>.stride

    // User-client selector 2 exchanges the complete 80-byte struct in both directions.
    // The operation is carried separately in data8: 5 reads, 6 writes, and 9 fetches key metadata.
    private static let selectorCallMethod: UInt32 = 2
    private static let cmdReadKey: UInt8 = 5
    private static let cmdWriteKey: UInt8 = 6
    private static let cmdGetKeyInfo: UInt8 = 9

    private enum CachedKeyInfo: Sendable {
        case found(dataType: String, dataSize: UInt32)
        case missing(kernReturn: kern_return_t, result: UInt8)
    }

    // Metadata belongs to the hardware, not an individual open connection, so this cache lives for the process.
    // Confirmed absence is stable too. Transport errors and other firmware failures are never cached, so they can retry.
    private static let keyInfoCache = OSAllocatedUnfairLock(initialState: [UInt32: CachedKeyInfo]())

    private let handle: io_connect_t

    static func withConnection<Result>(_ operation: (SMCConnection) throws -> Result) throws -> Result {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }

        var handle: io_connect_t = 0
        let kernReturn = IOServiceOpen(service, mach_task_self_, 0, &handle)
        guard kernReturn == kIOReturnSuccess else { throw SMCError.openFailed(kernReturn) }
        defer { IOServiceClose(handle) }
        return try operation(SMCConnection(handle: handle))
    }

    func keyExists(_ key: String) -> Bool {
        (try? getKeyInfo(key)) != nil
    }

    func readOptionalKey(_ key: String) throws -> [UInt8]? {
        guard try optionalKeyInfo(key) != nil else { return nil }
        return try readKey(key).bytes
    }

    func optionalKeyInfo(_ key: String) throws -> (dataType: String, dataSize: UInt32)? {
        do {
            return try getKeyInfo(key)
        } catch let SMCError.smcFailure(_, kernReturn, result)
            where kernReturn == kIOReturnSuccess && result == 0x84 {
            // 0x84 is the firmware's key-not-found reply, not an IOKit transport failure.
            return nil
        }
    }

    func getKeyInfo(_ key: String) throws -> (dataType: String, dataSize: UInt32) {
        let code = SMCClient.fourCC(key)
        if let cached = Self.keyInfoCache.withLock({ $0[code] }) {
            switch cached {
            case .found(let dataType, let dataSize):
                return (dataType, dataSize)
            case .missing(let kernReturn, let result):
                throw SMCError.smcFailure(key: key, kernReturn: kernReturn, result: result)
            }
        }

        var input = SMCKeyData_t()
        input.key = code
        input.data8 = Self.cmdGetKeyInfo

        let output: SMCKeyData_t
        do {
            output = try callSMC(&input, key: key)
        } catch let SMCError.smcFailure(_, kernReturn, result)
            where kernReturn == kIOReturnSuccess && result == 0x84 {
            Self.keyInfoCache.withLock { $0[code] = .missing(kernReturn: kernReturn, result: result) }
            throw SMCError.smcFailure(key: key, kernReturn: kernReturn, result: result)
        }
        let info = (SMCClient.fromFourCC(output.keyInfo.dataType), output.keyInfo.dataSize)
        Self.keyInfoCache.withLock { $0[code] = .found(dataType: info.0, dataSize: info.1) }
        return info
    }

    func readKey(_ key: String) throws -> (dataType: String, bytes: [UInt8]) {
        let info = try getKeyInfo(key)
        var input = SMCKeyData_t()
        input.key = SMCClient.fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdReadKey

        let output = try callSMC(&input, key: key)
        let bytes = withUnsafeBytes(of: output.bytes) { raw -> [UInt8] in
            Array(raw.prefix(Int(min(info.dataSize, 32))))
        }
        return (info.dataType, bytes)
    }

    func writeKey(_ key: String, bytes: [UInt8]) throws {
        let info = try getKeyInfo(key)
        var input = SMCKeyData_t()
        input.key = SMCClient.fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.cmdWriteKey

        // The key's data type determines its byte order: flt is little-endian IEEE 754,
        // while sp78 (signed 8.8) and fpe2 (unsigned 14.2) are big-endian fixed point.
        // The transport copies those encoded bytes unchanged and leaves the remaining tuple bytes zeroed.
        withUnsafeMutableBytes(of: &input.bytes) { destination in
            let count = min(bytes.count, min(Int(info.dataSize), destination.count))
            for index in 0..<count {
                destination[index] = bytes[index]
            }
        }
        _ = try callSMC(&input, key: key)
    }

    private func callSMC(_ input: inout SMCKeyData_t, key: String) throws -> SMCKeyData_t {
        var output = SMCKeyData_t()
        var outputSize = Self.structStride
        let kernReturn = IOConnectCallStructMethod(
            handle,
            Self.selectorCallMethod,
            &input,
            Self.structStride,
            &output,
            &outputSize
        )
        // These are independent error channels: IOKit reports delivery via kern_return,
        // and the SMC reports command acceptance via output.result. A successful transport can still reject the command.
        // Never retry writes here: firmware may already have changed the hardware before an error is reported.
        guard kernReturn == kIOReturnSuccess && output.result == 0 else {
            throw SMCError.smcFailure(key: key, kernReturn: kernReturn, result: output.result)
        }
        return output
    }
}
