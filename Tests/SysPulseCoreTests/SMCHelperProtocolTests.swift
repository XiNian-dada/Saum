import XCTest
@testable import SysPulseCore

final class SMCHelperProtocolTests: XCTestCase {
    func testProtocolSerializeAndParseRoundTrip() {
        let cases: [SMCHelperProtocol.Command] = [
            .ping,
            .auto(fanIndex: nil),
            .auto(fanIndex: 1),
            .set(fanIndex: nil, rpm: 2800),
            .set(fanIndex: 0, rpm: 3200),
            .batch([(fanIndex: 0, rpm: 2400), (fanIndex: 1, rpm: 3100)]),
            .charge(allowed: true),
            .charge(allowed: false),
            .discharge(enabled: true),
            .discharge(enabled: false)
        ]

        for cmd in cases {
            let line = SMCHelperProtocol.serialize(cmd)
            let parsed = SMCHelperProtocol.parse(line)
            XCTAssertEqual(parsed, cmd, "Round-trip failed for \(line)")
        }
    }

    func testProtocolRejectsMalformedAndInjectionPayloads() {
        let badInputs = [
            "",
            "   ",
            "SET all 2500; rm -rf /",
            "SET all 2500 && id",
            "SET 0 -100",
            "SET 0 99999",
            "SET 99 2500",
            "AUTO foo",
            "BATCH 0:abc",
            "CHARGE MAYBE",
            "DISCHARGE YES",
            "UNKNOWN 123"
        ]
        for payload in badInputs {
            XCTAssertNil(SMCHelperProtocol.parse(payload), "Should reject payload: \(payload)")
        }
    }

    func testGeneratedLaunchDaemonPlistIsValid() throws {
        let xml = SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 501)
        let data = Data(xml.utf8)
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let dict = try XCTUnwrap(raw as? [String: Any])

        XCTAssertEqual(dict["Label"] as? String, SMCHelperProtocol.helperLabel)
        XCTAssertEqual(
            dict["ProgramArguments"] as? [String],
            [SMCHelperProtocol.helperBinaryPath, "daemon", "--allowed-uid", "501"]
        )
        let sockets = try XCTUnwrap(dict["Sockets"] as? [String: Any])
        let listeners = try XCTUnwrap(sockets["Listeners"] as? [String: Any])
        XCTAssertEqual(listeners["SockPathName"] as? String, SMCHelperProtocol.helperSocketPath)
        XCTAssertEqual(listeners["SockPathMode"] as? Int, 438)
    }
}
