import Darwin
import os
import SysPulseSMC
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

        let t0 = DispatchTime.now().uptimeNanoseconds
        let result = SMCHelperClient.readLineWithDeadline(fd: fds[0], maxBytes: 512, timeoutSeconds: 0.2)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000_000.0

        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(String(decoding: result.data, as: UTF8.self), "PI")
        XCTAssertGreaterThanOrEqual(elapsed, 0.15)
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testMonotonicDeadlineAndExpiredSocketBudgetDoNotGrantExtraGrace() throws {
        // 1. Expired MonotonicDeadline reports zero remaining and immediate expiry.
        let past = MonotonicDeadline(uptimeNanoseconds: 1)
        XCTAssertTrue(past.isExpired())
        XCTAssertEqual(past.remainingNanoseconds(), 0)
        XCTAssertEqual(past.remainingSeconds(), 0)

        // 2. readLineWithDeadline with an already-expired deadline must return immediately (no 50ms floor).
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer {
            close(fds[0])
            close(fds[1])
        }

        let t0 = DispatchTime.now().uptimeNanoseconds
        let immediate = SMCHelperClient.readLineWithDeadline(fd: fds[0], maxBytes: 512, deadline: past)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        XCTAssertTrue(immediate.timedOut)
        XCTAssertTrue(immediate.data.isEmpty)
        XCTAssertLessThan(elapsedMs, 30.0)

        // 3. send(...) with already-expired deadline fails immediately with timeout before connect.
        let t1 = DispatchTime.now().uptimeNanoseconds
        let res = SMCHelperClient.send(.ping, socketPath: "/tmp/nonexistent-syspulse-test.sock", deadline: past)
        let sendElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000.0
        if case .failure = res {
            // Expected timeout failure
        } else {
            XCTFail("Expected expired SMCHelperClient.send to fail")
        }
        XCTAssertLessThan(sendElapsedMs, 30.0)
    }

    func testSMCHelperSendAsyncDeadlineCoversQueueWait() async throws {
        // Spin up a local AF_UNIX server that accepts connections and stalls without replying.
        let sockPath = "/tmp/sp-ipc-\(getpid())-\(Int.random(in: 1000...9999)).sock"
        unlink(sockPath)
        defer { unlink(sockPath) }

        let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        defer { close(listenFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(sockPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            for (idx, b) in pathBytes.enumerated() { dest[idx] = UInt8(bitPattern: b) }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(listen(listenFD, 4), 0)

        let acceptedLock = OSAllocatedUnfairLock(initialState: [Int32]())
        let serverTask = Task.detached {
            while !Task.isCancelled {
                var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                if poll(&pfd, 1, 50) > 0 {
                    let clientFD = accept(listenFD, nil, nil)
                    if clientFD >= 0 {
                        acceptedLock.withLock { $0.append(clientFD) }
                    }
                }
            }
        }
        defer {
            serverTask.cancel()
            for fd in acceptedLock.withLock({ $0 }) { close(fd) }
        }

        // Request 1 blocks ipcQueue for ~0.30s. Request 2 has a 0.12s total timeout submitted immediately after;
        // once Request 1 finishes, Request 2's submission-time deadline is already expired and must NOT wait another 0.12s!
        let t0 = DispatchTime.now().uptimeNanoseconds
        async let req1 = SMCHelperClient.sendAsync(.ping, socketPath: sockPath, timeoutSeconds: 0.30)
        try? await Task.sleep(for: .milliseconds(20))
        async let req2 = SMCHelperClient.sendAsync(.ping, socketPath: sockPath, timeoutSeconds: 0.12)

        let (r1, r2) = await (req1, req2)
        let totalElapsed = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000_000.0
        if case .success = r1 { XCTFail("req1 should time out") }
        if case .success = r2 { XCTFail("req2 should time out") }

        // If req2 had started its 0.12s timer only after dequeueing, totalElapsed would be >= 0.42s.
        // With submission-time deadline, req2 expires immediately upon dequeue (~0.30s total) and only 1 client socket was accepted!
        XCTAssertLessThan(totalElapsed, 0.40)
        XCTAssertEqual(acceptedLock.withLock({ $0.count }), 1, "Queued request expired during wait should not even connect")
    }

    func testSysPulseSMCFanModeRawLabelIsLocaleIndependent() {
        XCTAssertEqual(FanMode.auto.rawLabel, "auto")
        XCTAssertEqual(FanMode.manual.rawLabel, "manual")
    }

    func testHelperUpgradeDetectionFlagsLegacyV2AndUnreachableHelpers() {
        XCTAssertEqual(SMCHelperProtocol.currentProtocolVersion, "PONG v3")
        XCTAssertTrue(SMCHelperProtocol.needsUpgrade(installedVersion: nil))
        XCTAssertTrue(SMCHelperProtocol.needsUpgrade(installedVersion: "PONG"))
        XCTAssertTrue(SMCHelperProtocol.needsUpgrade(installedVersion: "PONG v2"))
        XCTAssertFalse(SMCHelperProtocol.needsUpgrade(installedVersion: "PONG v3"))
    }

    func testSendFanBatchFallsBackToSequentialSetForLegacyV2Helper() async throws {
        let sockPath = "/tmp/sp-v2-\(getpid())-\(Int.random(in: 1000...9999)).sock"
        unlink(sockPath)
        defer { unlink(sockPath) }

        let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        defer { close(listenFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(sockPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            for (idx, b) in pathBytes.enumerated() { dest[idx] = UInt8(bitPattern: b) }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(listen(listenFD, 8), 0)

        let receivedCommands = OSAllocatedUnfairLock(initialState: [String]())
        let serverTask = Task.detached {
            // Simulate a legacy v2 helper that rejects `BATCH` with `ERR invalid command` and accepts `SET`.
            for _ in 0..<3 {
                var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                guard poll(&pfd, 1, 2_000) > 0 else { break }
                let clientFD = accept(listenFD, nil, nil)
                guard clientFD >= 0 else { continue }
                defer { close(clientFD) }
                let (data, _) = SMCSocketIO.readLineWithDeadline(fd: clientFD, maxBytes: 512, timeoutSeconds: 1.0)
                let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                receivedCommands.withLock { $0.append(line) }
                let reply = line.hasPrefix("BATCH ") ? "ERR invalid command\n" : "OK\n"
                let bytes = Array(reply.utf8)
                _ = bytes.withUnsafeBytes { write(clientFD, $0.baseAddress!, $0.count) }
            }
        }
        defer { serverTask.cancel() }

        let res = await SystemActions.sendFanBatchToHelper(
            [(fanIndex: 0, rpm: 2400), (fanIndex: 1, rpm: 3100)],
            socketPath: sockPath,
            timeoutSeconds: 2.0
        )
        await serverTask.value

        switch res {
        case .success:
            break
        case .failure(let err):
            XCTFail("Expected v2 fallback to succeed, got \(err)")
        }
        XCTAssertEqual(
            receivedCommands.withLock { $0 },
            ["BATCH 0:2400 1:3100", "SET 0 2400", "SET 1 3100"]
        )
    }
}
