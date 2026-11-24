import Darwin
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

    func testCommandRunnerEnforcesTimeoutAndDrainsGrandchildFD() async {
        let t0 = CFAbsoluteTimeGetCurrent()
        let timeoutRes = await CommandRunner.run(
            executable: "/bin/sleep",
            arguments: ["5"],
            timeout: 0.25,
            captureStderr: false
        )
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertTrue(timeoutRes.timedOut)
        XCTAssertLessThan(elapsed, 1.0)

        // Grandchild keeps stdout FD open for 2s after shell exits; grace drain must return promptly.
        let t1 = CFAbsoluteTimeGetCurrent()
        let inheritedRes = await CommandRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "/bin/sleep 2 & echo ready"],
            timeout: 3.0,
            captureStderr: false
        )
        let inheritedElapsed = CFAbsoluteTimeGetCurrent() - t1
        XCTAssertEqual(inheritedRes.exitCode, 0)
        XCTAssertFalse(inheritedRes.timedOut)
        XCTAssertTrue(inheritedRes.stdout.contains("ready"))
        XCTAssertLessThan(inheritedElapsed, 1.2)
    }

    func testCommandRunnerPropagatesTaskCancellation() async {
        let t0 = CFAbsoluteTimeGetCurrent()
        let task = Task {
            await CommandRunner.run(
                executable: "/bin/sleep",
                arguments: ["5"],
                timeout: 5.0,
                captureStderr: false
            )
        }
        try? await Task.sleep(for: .milliseconds(120))
        task.cancel()
        let res = await task.value
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertTrue(res.cancelled)
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testCommandRunnerEnforcesMaxOutputBytesCap() async {
        let res = await CommandRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "yes 0123456789 | head -n 4000"],
            timeout: 3.0,
            captureStderr: false,
            maxOutputBytes: 4096
        )
        XCTAssertTrue(res.truncated)
        XCTAssertLessThanOrEqual(res.stdout.utf8.count, 4096)
    }

    func testSocketReadLineDeadlineBoundsSlowPeer() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer {
            close(fds[0])
            close(fds[1])
        }

        // Write partial bytes without newline and keep peer open.
        let partial = Array("PI".utf8)
        _ = partial.withUnsafeBytes { buf in
            write(fds[1], buf.baseAddress!, buf.count)
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let result = SMCHelperClient.readLineWithDeadline(fd: fds[0], maxBytes: 512, timeoutSeconds: 0.2)
        let elapsed = CFAbsoluteTimeGetCurrent() - t0

        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(String(decoding: result.data, as: UTF8.self), "PI")
        XCTAssertGreaterThanOrEqual(elapsed, 0.15)
        XCTAssertLessThan(elapsed, 1.0)
    }
}
