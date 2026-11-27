import XCTest
@testable import SysPulseSMC

final class FanControlTransactionTests: XCTestCase {
    private enum IOFailure: Error { case rejected }

    private func fan(_ index: Int, maximum: Double, type: String = "fpe2") -> FanInfo {
        FanInfo(index: index, name: "test", actualRPM: 1800, minRPM: 1499, maxRPM: maximum,
                targetRPM: 2000, mode: .auto, rpmDataType: type)
    }

    func testRejectsInvalidBatchBeforeFirstWrite() throws {
        let fans = [fan(0, maximum: 4296), fan(1, maximum: 4744, type: "unknown")]
        XCTAssertThrowsError(try FanControlTransaction.manualChanges(targets: [(0, 3000), (1, 3000)], fans: fans, hasTestKey: true))
        XCTAssertThrowsError(try FanControlTransaction.manualChanges(targets: [(0, .nan)], fans: fans, hasTestKey: false))
        XCTAssertThrowsError(try FanControlTransaction.manualChanges(targets: [(2, 3000)], fans: fans, hasTestKey: false))
        let changes = try FanControlTransaction.manualChanges(targets: [(0, 3000)], fans: fans, hasTestKey: true)
        var writes = 0
        XCTAssertThrowsError(try FanControlTransaction.apply(changes, read: { key in
            if key == "F0Tg" { throw IOFailure.rejected }
            return [0]
        }, write: { _, _ in writes += 1 }))
        XCTAssertEqual(writes, 0)
    }

    func testEveryWriteBoundaryRestoresPreviousMixedModesAndRawTargets() throws {
        let original: [String: [UInt8]] = ["Ftst": [0], "F0Md": [0], "F0Tg": [0, 0], "F1Md": [1], "F1Tg": [2, 17]]
        let fans = [fan(0, maximum: 4296), fan(1, maximum: 4744)]
        let changes = try FanControlTransaction.manualChanges(targets: [(0, 3200), (1, 3300)], fans: fans, hasTestKey: true)
        for failed in changes.indices {
            var device = original
            var calls = 0
            XCTAssertThrowsError(try FanControlTransaction.apply(changes, read: { try XCTUnwrap(device[$0]) }, write: { key, bytes in
                calls += 1
                device[key] = bytes
                if calls == failed + 1 { throw IOFailure.rejected }
            })) { XCTAssertTrue($0 is IOFailure) }
            XCTAssertEqual(device, original)
        }

        var device = original
        try FanControlTransaction.apply(changes, read: { try XCTUnwrap(device[$0]) }, write: { device[$0] = $1 })
        XCTAssertEqual(device["F0Tg"], SMCClient.encodeFPE2(3200))
        XCTAssertEqual(device["F1Tg"], SMCClient.encodeFPE2(3300))
        XCTAssertEqual(device["F0Md"], [1])
    }

    func testFailedCompensationNamesUnverifiedKeyAndContinuesRestoring() throws {
        let original: [String: [UInt8]] = ["F0Md": [0], "F0Tg": [0, 0], "F1Md": [1], "F1Tg": [2, 17]]
        var device = original
        let changes = try FanControlTransaction.manualChanges(
            targets: [(0, 3000), (1, 3000)], fans: [fan(0, maximum: 4296), fan(1, maximum: 4744)], hasTestKey: false
        )
        XCTAssertThrowsError(try FanControlTransaction.apply(changes, read: { try XCTUnwrap(device[$0]) }, write: { key, bytes in
            if key == "F1Tg" && bytes == original[key] { throw IOFailure.rejected }
            device[key] = bytes
            if key == "F1Tg" { throw IOFailure.rejected }
        })) { error in
            XCTAssertEqual((error as? FanControlTransaction.UnverifiedRecovery)?.keys, ["F1Tg"])
        }
        XCTAssertEqual(device["F0Md"], [0])
        XCTAssertEqual(device["F0Tg"], original["F0Tg"])
    }
}
