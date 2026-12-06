import XCTest
import SaumSMC

final class DischargeTransactionTests: XCTestCase {
    private enum TestError: Error {
        case failed
    }

    func testEnableSequenceAndSuccess() throws {
        var events: [String] = []
        try DischargeControlTransaction.enable(
            preflight: { events.append("preflight") },
            readOriginalChargingState: {
                events.append("read")
                return [UInt8(0)]
            },
            disabledChargingState: [UInt8(1)],
            writeCharging: { events.append("charge\($0[0])") },
            writeDischarge: { events.append("discharge") },
            readbackVerify: {
                events.append("verify")
                return true
            },
            rollbackVerify: { _ in true }
        )
        XCTAssertEqual(events, ["preflight", "read", "charge1", "discharge", "verify"])
    }

    func testPreflightFailureDoesNotWrite() {
        var writes = 0
        XCTAssertThrowsError(
            try DischargeControlTransaction.enable(
                preflight: { throw TestError.failed },
                readOriginalChargingState: { [UInt8(0)] },
                disabledChargingState: [UInt8(1)],
                writeCharging: { _ in writes += 1 },
                writeDischarge: { writes += 1 },
                readbackVerify: { true },
                rollbackVerify: { _ in true }
            )
        )
        XCTAssertEqual(writes, 0)
    }

    func testDischargeWriteFailureRollsBackAndVerifies() {
        var writes: [[UInt8]] = []
        var verifiedRollback: [UInt8]?
        do {
            try DischargeControlTransaction.enable(
                preflight: {},
                readOriginalChargingState: { [UInt8(0)] },
                disabledChargingState: [UInt8(1)],
                writeCharging: { writes.append($0) },
                writeDischarge: { throw TestError.failed },
                readbackVerify: { true },
                rollbackVerify: {
                    verifiedRollback = $0
                    return true
                }
            )
            XCTFail("expected discharge enable failure")
        } catch let error as DischargeControlTransaction.Failure {
            guard case .operation = error else {
                return XCTFail("wrong failure: \(error)")
            }
            XCTAssertTrue(
                error.localizedDescription.contains(DischargeControlTransaction.enableFailedMarker)
            )
        } catch {
            XCTFail("wrong error: \(error)")
        }
        XCTAssertEqual(writes, [[1], [0]])
        XCTAssertEqual(verifiedRollback, [0])
    }

    func testRollbackFailureIsDistinct() {
        do {
            try DischargeControlTransaction.enable(
                preflight: {},
                readOriginalChargingState: { [UInt8(0)] },
                disabledChargingState: [UInt8(1)],
                writeCharging: { _ in },
                writeDischarge: { throw TestError.failed },
                readbackVerify: { true },
                rollbackVerify: { _ in false }
            )
            XCTFail("expected rollback failure")
        } catch let error as DischargeControlTransaction.Failure {
            guard case .rollback = error else {
                return XCTFail("wrong failure: \(error)")
            }
            XCTAssertTrue(
                error.localizedDescription.contains(DischargeControlTransaction.rollbackFailedMarker)
            )
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testAlreadyPausedStateIsRestored() {
        var restored: [UInt8]?
        XCTAssertThrowsError(
            try DischargeControlTransaction.enable(
                preflight: {},
                readOriginalChargingState: { [UInt8(2)] },
                disabledChargingState: [UInt8(1)],
                writeCharging: { _ in },
                writeDischarge: { throw TestError.failed },
                readbackVerify: { true },
                rollbackVerify: {
                    restored = $0
                    return true
                }
            )
        )
        XCTAssertEqual(restored, [2])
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
            try DischargeControlTransaction.disable(
                writeDischarge: {},
                readbackVerify: { false }
            )
        )
    }
}
