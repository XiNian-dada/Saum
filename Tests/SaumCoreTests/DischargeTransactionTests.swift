import XCTest
import SaumCore
import SaumSMC

final class DischargeTransactionTests: XCTestCase {
    private struct TestError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private enum Verification {
        case passed
        case rejected
        case failed

        func result(_ name: String) throws -> Bool {
            if case .failed = self { throw TestError(message: name) }
            if case .rejected = self { return false }
            return true
        }
    }

    private final class Hardware {
        var events: [String] = []
        var original: [UInt8] = [0]
        var failPreflight = false
        var failReadOriginal = false
        var failInitialChargingWrite = false
        var failDischargeWrite = false
        var dischargeReadback: Verification = .passed
        var failDischargeRollbackWrite = false
        var dischargeRollbackReadback: Verification = .passed
        var failChargingRollbackWrite = false
        var chargingRollbackReadback: Verification = .passed
        private var chargingWrites = 0

        func enable() throws {
            try DischargeControlTransaction.enable(
                preflight: {
                    self.events.append("preflight")
                    if self.failPreflight { throw TestError(message: "preflight") }
                },
                readOriginalChargingState: {
                    self.events.append("read")
                    if self.failReadOriginal { throw TestError(message: "read") }
                    return self.original
                },
                disabledChargingState: [UInt8(1)],
                writeCharging: { state in
                    self.events.append("charge\(state[0])")
                    self.chargingWrites += 1
                    if self.chargingWrites == 1 && self.failInitialChargingWrite {
                        throw TestError(message: "initial charging write")
                    }
                    if self.chargingWrites > 1 && self.failChargingRollbackWrite {
                        throw TestError(message: "charging rollback write")
                    }
                },
                writeDischarge: {
                    self.events.append("discharge1")
                    if self.failDischargeWrite { throw TestError(message: "discharge write") }
                },
                readbackVerify: {
                    self.events.append("verifyDischargeEnabled")
                    return try self.dischargeReadback.result("enable readback")
                },
                disableDischarge: {
                    self.events.append("discharge0")
                    if self.failDischargeRollbackWrite { throw TestError(message: "discharge rollback write") }
                },
                verifyDischargeDisabled: {
                    self.events.append("verifyDischargeDisabled")
                    return try self.dischargeRollbackReadback.result("discharge rollback readback")
                },
                rollbackVerify: { state in
                    self.events.append("verifyCharge\(state[0])")
                    return try self.chargingRollbackReadback.result("charging rollback readback")
                }
            )
        }
    }

    private let cleanRollbackEvents = [
        "preflight", "read", "charge1", "discharge1", "verifyDischargeEnabled",
        "discharge0", "verifyDischargeDisabled", "charge0", "verifyCharge0"
    ]

    private func captureFailure(_ hardware: Hardware, file: StaticString = #filePath, line: UInt = #line) -> DischargeControlTransaction.Failure? {
        do {
            try hardware.enable()
            XCTFail("expected discharge enable failure", file: file, line: line)
        } catch let failure as DischargeControlTransaction.Failure {
            return failure
        } catch {
            XCTFail("wrong error: \(error)", file: file, line: line)
        }
        return nil
    }

    private func assertOperationFailure(_ hardware: Hardware, file: StaticString = #filePath, line: UInt = #line) {
        guard let failure = captureFailure(hardware, file: file, line: line) else { return }
        guard case .operation = failure else { return XCTFail("wrong failure: \(failure)", file: file, line: line) }
        XCTAssertTrue(failure.localizedDescription.contains(DischargeControlTransaction.enableFailedMarker), file: file, line: line)
        XCTAssertFalse(failure.localizedDescription.contains(DischargeControlTransaction.rollbackFailedMarker), file: file, line: line)
    }

    func testEnableSequenceAndSuccess() throws {
        let hardware = Hardware()
        try hardware.enable()
        XCTAssertEqual(hardware.events, ["preflight", "read", "charge1", "discharge1", "verifyDischargeEnabled"])
    }

    func testPreflightFailureDoesNotWrite() {
        let hardware = Hardware()
        hardware.failPreflight = true
        XCTAssertThrowsError(try hardware.enable())
        XCTAssertEqual(hardware.events, ["preflight"])
    }

    func testOriginalChargingReadFailureDoesNotWrite() {
        let hardware = Hardware()
        hardware.failReadOriginal = true
        XCTAssertThrowsError(try hardware.enable())
        XCTAssertEqual(hardware.events, ["preflight", "read"])
    }

    func testInitialChargingWriteFailureOnlyRestoresCharging() {
        let hardware = Hardware()
        hardware.failInitialChargingWrite = true
        assertOperationFailure(hardware)
        XCTAssertEqual(hardware.events, ["preflight", "read", "charge1", "charge0", "verifyCharge0"])
    }

    func testDischargeWriteFailureRollsBackAndVerifies() {
        let hardware = Hardware()
        hardware.failDischargeWrite = true
        assertOperationFailure(hardware)
        // Even a throwing write may already have changed CH0I/CHIE.
        XCTAssertEqual(hardware.events, cleanRollbackEvents.filter { $0 != "verifyDischargeEnabled" })
    }

    func testEnableReadbackFalseDisablesAndVerifiesDischargeBeforeRestoringCharging() {
        let hardware = Hardware()
        hardware.dischargeReadback = .rejected
        assertOperationFailure(hardware)
        XCTAssertEqual(hardware.events, cleanRollbackEvents)
    }

    func testEnableReadbackThrowDisablesAndVerifiesDischargeBeforeRestoringCharging() {
        let hardware = Hardware()
        hardware.dischargeReadback = .failed
        assertOperationFailure(hardware)
        XCTAssertEqual(hardware.events, cleanRollbackEvents)
    }

    func testDischargeRollbackWriteFailureKeepsChargingInhibited() {
        let hardware = Hardware()
        hardware.dischargeReadback = .rejected
        hardware.failDischargeRollbackWrite = true
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .failed(let error), .inhibited) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertEqual(error.localizedDescription, "discharge rollback write")
        XCTAssertTrue(failure.localizedDescription.contains(DischargeControlTransaction.rollbackFailedMarker))
        XCTAssertTrue(failure.localizedDescription.contains("Discharge rollback failed"))
        XCTAssertTrue(failure.localizedDescription.contains("Original charging restore was skipped"))
        XCTAssertEqual(hardware.events, [
            "preflight", "read", "charge1", "discharge1", "verifyDischargeEnabled", "discharge0", "charge1", "verifyCharge1"
        ])
    }

    func testDischargeRollbackReadbackFalseKeepsChargingInhibited() {
        let hardware = Hardware()
        hardware.dischargeReadback = .rejected
        hardware.dischargeRollbackReadback = .rejected
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .failed, .inhibited) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertTrue(failure.localizedDescription.contains(DischargeControlTransaction.rollbackFailedMarker))
        XCTAssertTrue(failure.localizedDescription.contains("discharge rollback verification"))
        XCTAssertEqual(hardware.events, Array(cleanRollbackEvents.dropLast(2)) + ["charge1", "verifyCharge1"])
    }

    func testDischargeRollbackReadbackThrowKeepsChargingInhibited() {
        let hardware = Hardware()
        hardware.dischargeReadback = .failed
        hardware.dischargeRollbackReadback = .failed
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .failed(let error), .inhibited) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertEqual(error.localizedDescription, "discharge rollback readback")
        XCTAssertEqual(hardware.events, Array(cleanRollbackEvents.dropLast(2)) + ["charge1", "verifyCharge1"])
    }

    func testChargingRollbackWriteFailureAfterVerifiedDischargeRollback() {
        let hardware = Hardware()
        hardware.dischargeReadback = .rejected
        hardware.failChargingRollbackWrite = true
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .verified, .failed(let error)) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertEqual(error.localizedDescription, "charging rollback write")
        XCTAssertTrue(failure.localizedDescription.contains(DischargeControlTransaction.rollbackFailedMarker))
        XCTAssertTrue(failure.localizedDescription.contains("Discharge rollback was verified"))
        XCTAssertTrue(failure.localizedDescription.contains("Charging rollback failed"))
        XCTAssertEqual(hardware.events, Array(cleanRollbackEvents.dropLast()))
    }

    func testChargingRollbackReadbackFalseAfterVerifiedDischargeRollback() {
        let hardware = Hardware()
        hardware.dischargeReadback = .rejected
        hardware.chargingRollbackReadback = .rejected
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .verified, .failed) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertTrue(failure.localizedDescription.contains("charging rollback verification"))
        XCTAssertEqual(hardware.events, cleanRollbackEvents)
    }

    func testChargingRollbackReadbackThrowAfterVerifiedDischargeRollback() {
        let hardware = Hardware()
        hardware.dischargeReadback = .failed
        hardware.chargingRollbackReadback = .failed
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .verified, .failed(let error)) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertEqual(error.localizedDescription, "charging rollback readback")
        XCTAssertEqual(hardware.events, cleanRollbackEvents)
    }

    func testBothDischargeRollbackAndChargingSafetyWriteFail() {
        let hardware = Hardware()
        hardware.dischargeReadback = .rejected
        hardware.failDischargeRollbackWrite = true
        hardware.failChargingRollbackWrite = true
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .failed(let discharge), .failed(let charging)) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertEqual(discharge.localizedDescription, "discharge rollback write")
        XCTAssertEqual(charging.localizedDescription, "charging rollback write")
        XCTAssertTrue(failure.localizedDescription.contains(DischargeControlTransaction.rollbackFailedMarker))
        XCTAssertTrue(failure.localizedDescription.contains("Discharge rollback failed"))
        XCTAssertTrue(failure.localizedDescription.contains("Charging rollback failed"))
        XCTAssertTrue(failure.localizedDescription.contains("Original charging restore was skipped"))
        XCTAssertFalse(hardware.events.contains("charge0"))
        XCTAssertEqual(hardware.events.last, "charge1")
    }

    func testBothDischargeRollbackAndChargingSafetyVerificationFail() {
        let hardware = Hardware()
        hardware.dischargeReadback = .failed
        hardware.dischargeRollbackReadback = .rejected
        hardware.chargingRollbackReadback = .rejected
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .failed, .failed) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertTrue(failure.localizedDescription.contains("discharge rollback verification"))
        XCTAssertTrue(failure.localizedDescription.contains("charging inhibition verification"))
        XCTAssertEqual(hardware.events, Array(cleanRollbackEvents.dropLast(2)) + ["charge1", "verifyCharge1"])
    }

    func testChargingRollbackFailureBeforeDischargeWriteReportsNotNeeded() {
        let hardware = Hardware()
        hardware.failInitialChargingWrite = true
        hardware.chargingRollbackReadback = .rejected
        guard let failure = captureFailure(hardware) else { return }
        guard case .rollback(_, .notNeeded, .failed) = failure else { return XCTFail("wrong failure: \(failure)") }
        XCTAssertTrue(failure.localizedDescription.contains("Discharge write was not attempted"))
        XCTAssertEqual(hardware.events, ["preflight", "read", "charge1", "charge0", "verifyCharge0"])
    }

    func testAlreadyPausedStateIsRestored() {
        let hardware = Hardware()
        hardware.original = [2]
        hardware.dischargeReadback = .rejected
        assertOperationFailure(hardware)
        XCTAssertEqual(hardware.events, Array(cleanRollbackEvents.dropLast(2)) + ["charge2", "verifyCharge2"])
    }

    func testDisableWritesAndVerifies() throws {
        var events: [String] = []
        try DischargeControlTransaction.disable(
            writeDischarge: { events.append("write") },
            readbackVerify: {
                events.append("readback")
                return true
            }
        )
        XCTAssertEqual(events, ["write", "readback"])
    }

    func testDisableReadbackFailureThrows() {
        XCTAssertThrowsError(
            try DischargeControlTransaction.disable(writeDischarge: {}, readbackVerify: { false })
        )
    }

    func testTransientRestoreResultRetainsFailedOperationDetails() {
        let result = SystemActions.TransientHardwareRestoreResult(
            fan: .success,
            discharge: .failure("CH0I readback mismatch"),
            charging: .failure("Skipped because discharge disable failed")
        )
        XCTAssertFalse(result.allRequestedSucceeded)
        XCTAssertFalse(result.discharge.succeeded)
        XCTAssertEqual(result.discharge.errorDescription, "CH0I readback mismatch")
        XCTAssertTrue(result.fan.succeeded)
    }

    func testTransientRestoreResultMarksUnrequestedChargingAsSuccessful() {
        let result = SystemActions.TransientHardwareRestoreResult(
            fan: .notRequested,
            discharge: .success,
            charging: .notRequested
        )
        XCTAssertTrue(result.allRequestedSucceeded)
        XCTAssertFalse(result.charging.attempted)
    }

    func testTransientRestoreDisablesDischargeBeforeRestoringCharging() {
        var commands: [SMCHelperProtocol.Command] = []
        let result = SystemActions.performTransientHardwareRestore(
            disableDischarge: true,
            restoreFansAuto: false,
            restoreChargingAllowed: true
        ) { command in
            commands.append(command)
            return .success
        }
        XCTAssertEqual(commands, [.discharge(enabled: false), .charge(allowed: true)])
        XCTAssertTrue(result.discharge.succeeded)
        XCTAssertTrue(result.charging.succeeded)
    }

    func testTransientRestoreSkipsChargingWhenDischargeDisableFails() {
        var commands: [SMCHelperProtocol.Command] = []
        let result = SystemActions.performTransientHardwareRestore(
            disableDischarge: true,
            restoreFansAuto: true,
            restoreChargingAllowed: true
        ) { command in
            commands.append(command)
            return command == .discharge(enabled: false) ? .failure("CH0I readback mismatch") : .success
        }
        XCTAssertEqual(commands, [.discharge(enabled: false), .auto(fanIndex: nil)])
        XCTAssertFalse(result.discharge.succeeded)
        XCTAssertFalse(result.charging.succeeded)
        XCTAssertTrue(result.charging.errorDescription?.contains("CH0I readback mismatch") == true)
        XCTAssertTrue(result.fan.succeeded)
    }

    func testChargingRestorePolicyUsesLimitAndTopUpState() {
        XCTAssertTrue(SystemActions.chargingAllowedAfterDischarge(
            chargePercent: 79, limitEnabled: true, limitPercent: 80, topUp: false
        ))
        XCTAssertFalse(SystemActions.chargingAllowedAfterDischarge(
            chargePercent: 80, limitEnabled: true, limitPercent: 80, topUp: false
        ))
        XCTAssertTrue(SystemActions.chargingAllowedAfterDischarge(
            chargePercent: 100, limitEnabled: true, limitPercent: 80, topUp: true
        ))
    }
}
