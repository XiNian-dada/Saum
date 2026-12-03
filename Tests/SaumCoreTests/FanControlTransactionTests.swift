import XCTest
@testable import SaumSMC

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

    func testAutoChangesClearsTestKeyOnlyWhenOtherFansAreAutomaticIncludingMode3() throws {
        let withAuto0 = try FanControlTransaction.autoChanges(
            indices: [0],
            otherFanModes: [(fanIndex: 1, bytes: [0])],
            hasTestKey: true
        )
        XCTAssertEqual(withAuto0.map(\.key), ["F0Md", "Ftst"])
        XCTAssertEqual(withAuto0.map(\.bytes), [[0], [0]])

        let withAuto3 = try FanControlTransaction.autoChanges(
            indices: [0],
            otherFanModes: [(fanIndex: 1, bytes: [3])],
            hasTestKey: true
        )
        XCTAssertEqual(withAuto3.map(\.key), ["F0Md", "Ftst"])
        XCTAssertEqual(withAuto3.map(\.bytes), [[0], [0]])

        let withManualOther = try FanControlTransaction.autoChanges(
            indices: [0],
            otherFanModes: [(fanIndex: 1, bytes: [1])],
            hasTestKey: true
        )
        XCTAssertEqual(withManualOther.map(\.key), ["F0Md"])

        XCTAssertThrowsError(try FanControlTransaction.autoChanges(
            indices: [0],
            otherFanModes: [(fanIndex: 1, bytes: [])],
            hasTestKey: true
        ))
        XCTAssertThrowsError(try FanControlTransaction.autoChanges(
            indices: [0],
            otherFanModes: [(fanIndex: 1, bytes: [2])],
            hasTestKey: true
        ))
    }

    func testRollbackFromMode3FallsBackToMode0AndAllowsFirmwareTargetDrift() throws {
        let original: [String: [UInt8]] = ["F0Md": [3], "F0Tg": [0, 0]]
        var device = original
        let changes = try FanControlTransaction.manualChanges(
            targets: [(0, 3000)],
            fans: [fan(0, maximum: 4296)],
            hasTestKey: false
        )

        XCTAssertThrowsError(try FanControlTransaction.apply(changes, read: { try XCTUnwrap(device[$0]) }, write: { key, bytes in
            if key == "F0Md", bytes == [3] {
                throw IOFailure.rejected
            }
            if key == "F0Md", bytes == [0] {
                device["F0Md"] = [0]
                device["F0Tg"] = [1, 2]
                return
            }
            device[key] = bytes
            if key == "F0Tg", bytes == SMCClient.encodeFPE2(3000) {
                throw IOFailure.rejected
            }
        })) { error in
            XCTAssertTrue(error is IOFailure, "Expected original IOFailure, got \(error)")
        }
        XCTAssertEqual(device["F0Md"], [0])
    }

    func testRollbackFromMode0AcceptsFirmwareTransitionToMode3() throws {
        let original: [String: [UInt8]] = ["F0Md": [0], "F0Tg": [0, 0]]
        var device = original
        let changes = try FanControlTransaction.manualChanges(
            targets: [(0, 3000)],
            fans: [fan(0, maximum: 4296)],
            hasTestKey: false
        )

        XCTAssertThrowsError(try FanControlTransaction.apply(changes, read: { try XCTUnwrap(device[$0]) }, write: { key, bytes in
            if key == "F0Md", bytes == [0] {
                device["F0Md"] = [3]
                device["F0Tg"] = [2, 4]
                return
            }
            device[key] = bytes
            if key == "F0Tg", bytes == SMCClient.encodeFPE2(3000) {
                throw IOFailure.rejected
            }
        })) { error in
            XCTAssertTrue(error is IOFailure, "Expected original IOFailure, got \(error)")
        }
        XCTAssertEqual(device["F0Md"], [3])
    }

    func testRollbackFromMode3ThrowsUnverifiedRecoveryWhenBoth3And0Fail() throws {
        let original: [String: [UInt8]] = ["F0Md": [3], "F0Tg": [0, 0]]
        var device = original
        let changes = try FanControlTransaction.manualChanges(
            targets: [(0, 3000)],
            fans: [fan(0, maximum: 4296)],
            hasTestKey: false
        )

        XCTAssertThrowsError(try FanControlTransaction.apply(changes, read: { try XCTUnwrap(device[$0]) }, write: { key, bytes in
            if key == "F0Md", bytes == [3] || bytes == [0] {
                throw IOFailure.rejected
            }
            device[key] = bytes
            if key == "F0Tg", bytes == SMCClient.encodeFPE2(3000) {
                throw IOFailure.rejected
            }
        })) { error in
            XCTAssertEqual((error as? FanControlTransaction.UnverifiedRecovery)?.keys, ["F0Md"])
        }
        XCTAssertEqual(device["F0Md"], [1])
    }
}
