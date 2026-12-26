import XCTest
@testable import SaumSMC

final class SMCBatteryControlTests: XCTestCase {
    func testParsesSupportedControlFlags() throws {
        let state = try SMCClient.parseBatteryControlState(chargingBytes: [0, 0, 0, 1], dischargeBytes: [8])
        XCTAssertTrue(state.chargingInhibited)
        XCTAssertTrue(state.dischargeActive)
        XCTAssertTrue(state.supportsChargeControl)
        XCTAssertTrue(state.supportsDischargeControl)
    }

    func testMissingControlKeysMeanUnsupportedButMalformedValuesFail() throws {
        let unsupported = try SMCClient.parseBatteryControlState(chargingBytes: nil, dischargeBytes: nil)
        XCTAssertFalse(unsupported.chargingInhibited)
        XCTAssertFalse(unsupported.dischargeActive)
        XCTAssertFalse(unsupported.supportsChargeControl)
        XCTAssertFalse(unsupported.supportsDischargeControl)

        XCTAssertThrowsError(try SMCClient.parseBatteryControlState(chargingBytes: [], dischargeBytes: nil))
        XCTAssertThrowsError(try SMCClient.parseBatteryControlState(chargingBytes: nil, dischargeBytes: []))
    }

    func testChargingTransactionRollsBackWhenCH0CWriteFails() {
        let original = [
            ChargingControlTransaction.Register(key: "CH0B", bytes: [0x00]),
            ChargingControlTransaction.Register(key: "CH0C", bytes: [0x00])
        ]
        let desired = [
            ChargingControlTransaction.Register(key: "CH0B", bytes: [0x02]),
            ChargingControlTransaction.Register(key: "CH0C", bytes: [0x02])
        ]
        var registers = ["CH0B": [UInt8(0x00)], "CH0C": [UInt8(0x00)]]
        var writes: [String] = []
        XCTAssertThrowsError(
            try ChargingControlTransaction.apply(
                original: original,
                desired: desired,
                write: { key, bytes in
                    writes.append("\(key)=\(bytes[0])")
                    registers[key] = bytes
                    if key == "CH0C", bytes == [0x02] {
                        throw SMCError.unsupportedType("CH0C write")
                    }
                },
                read: { key in registers[key] ?? [] }
            )
        )
        XCTAssertEqual(registers["CH0B"], [0x00])
        XCTAssertEqual(registers["CH0C"], [0x00])
        XCTAssertEqual(writes, ["CH0B=2", "CH0C=2", "CH0B=0", "CH0C=0"])
    }

    func testChargingTransactionRollsBackOnCH0CReadbackMismatch() {
        let original = [
            ChargingControlTransaction.Register(key: "CH0B", bytes: [0x00]),
            ChargingControlTransaction.Register(key: "CH0C", bytes: [0x00])
        ]
        let desired = [
            ChargingControlTransaction.Register(key: "CH0B", bytes: [0x02]),
            ChargingControlTransaction.Register(key: "CH0C", bytes: [0x02])
        ]
        var registers = ["CH0B": [UInt8(0x00)], "CH0C": [UInt8(0x00)]]
        XCTAssertThrowsError(
            try ChargingControlTransaction.apply(
                original: original,
                desired: desired,
                write: { key, bytes in registers[key] = bytes },
                read: { key in
                    if key == "CH0C", registers[key] == [0x02] { return [0x00] }
                    return registers[key] ?? []
                }
            )
        )
        XCTAssertEqual(registers["CH0B"], [0x00])
        XCTAssertEqual(registers["CH0C"], [0x00])
    }

    func testChargingTransactionVerifiesCHTEReadback() {
        let original = [ChargingControlTransaction.Register(key: "CHTE", bytes: [0x00, 0x00, 0x00, 0x00])]
        let desired = [ChargingControlTransaction.Register(key: "CHTE", bytes: [0x01, 0x00, 0x00, 0x00])]
        var register = original[0].bytes
        XCTAssertThrowsError(
            try ChargingControlTransaction.apply(
                original: original,
                desired: desired,
                write: { _, bytes in register = bytes },
                read: { _ in register == desired[0].bytes ? [0x00, 0x00, 0x00, 0x01] : register }
            )
        )
        XCTAssertEqual(register, original[0].bytes)
    }
}
