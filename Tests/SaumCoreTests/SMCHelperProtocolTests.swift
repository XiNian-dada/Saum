import Darwin
import os
import SaumSMC
import XCTest
@testable import SaumCore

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
        let publisher = String(repeating: "b", count: 64)
        let xml = try XCTUnwrap(SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 501, publisherDigest: publisher))
        let data = Data(xml.utf8)
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let dict = try XCTUnwrap(raw as? [String: Any])

        XCTAssertEqual(dict["Label"] as? String, SMCHelperProtocol.helperLabel)
        XCTAssertEqual(
            dict["ProgramArguments"] as? [String],
            [SMCHelperProtocol.helperBinaryPath, "daemon", "--allowed-uid", "501", "--publisher-sha256", publisher]
        )
        let sockets = try XCTUnwrap(dict["Sockets"] as? [String: Any])
        let listeners = try XCTUnwrap(sockets["Listeners"] as? [String: Any])
        XCTAssertEqual(listeners["SockPathName"] as? String, SMCHelperProtocol.helperSocketPath)
        XCTAssertEqual(listeners["SockPathMode"] as? Int, 438)

        let hash = String(repeating: "a", count: 40)
        let hashXML = try XCTUnwrap(SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 501, codeHash: hash))
        let hashDict = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(hashXML.utf8), options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(
            hashDict["ProgramArguments"] as? [String],
            [SMCHelperProtocol.helperBinaryPath, "daemon", "--allowed-uid", "501", "--app-cdhash", hash]
        )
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

    func testSocketReplySurvivesPeerClosingBeforeSetup() {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return XCTFail("socketpair failed") }
        defer { close(pair[0]) }
        XCTAssertNil(SMCSocketIO.sendLine("PING", fd: pair[1], deadline: .after(seconds: 1)))
        close(pair[1])

        let request = SMCSocketIO.readLineWithDeadline(fd: pair[0], timeoutSeconds: 1)
        XCTAssertEqual(String(decoding: request.data, as: UTF8.self), "PING\n")
        // The request can still be buffered even though the peer has already gone away.
        XCTAssertEqual(SMCSocketIO.sendLine("OK PONG", fd: pair[0], deadline: .after(seconds: 1)), EPIPE)
    }

    func testSocketSendRespectsDeadlineAndBackpressure() {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return XCTFail("socketpair failed") }
        defer { for fd in pair { close(fd) } }
        XCTAssertEqual(SMCSocketIO.sendLine("expired", fd: pair[0], deadline: .after(seconds: 0)), ETIMEDOUT)
        XCTAssertNil(SMCSocketIO.sendLine("OK PONG", fd: pair[0], deadline: .after(seconds: 1)))
        let reply = SMCSocketIO.readLineWithDeadline(fd: pair[1], timeoutSeconds: 1)
        XCTAssertEqual(String(decoding: reply.data, as: UTF8.self), "OK PONG\n")

        // Bound the test independently of the deadline in the code under test.
        var fallback = timeval(tv_sec: 2, tv_usec: 0)
        XCTAssertEqual(setsockopt(pair[0], SOL_SOCKET, SO_SNDTIMEO, &fallback, socklen_t(MemoryLayout<timeval>.size)), 0)
        var bufferSize: Int32 = 4096
        XCTAssertEqual(setsockopt(pair[0], SOL_SOCKET, SO_SNDBUF, &bufferSize, socklen_t(MemoryLayout<Int32>.size)), 0)
        let payload = String(repeating: "x", count: 256 * 1024)
        let start = ContinuousClock.now
        XCTAssertEqual(SMCSocketIO.sendLine(payload, fd: pair[0], deadline: .after(seconds: 0.1)), ETIMEDOUT)
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
        XCTAssertEqual(fcntl(pair[0], F_GETFL) & O_NONBLOCK, 0)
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

    func testSocketReadLineHandlesMultiChunkTruncationAndEOFWithoutNewline() throws {
        // 1. Multi-chunk newline assembly stops cleanly at first newline.
        var pair1: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair1), 0)
        defer {
            close(pair1[0])
            close(pair1[1])
        }
        let writeFD = pair1[1]
        let writer1 = DispatchQueue(label: "test.socket.multichunk")
        writer1.async {
            for part in ["OK ", "PONG", " v5\nEXTRA"] {
                let bytes = Array(part.utf8)
                _ = bytes.withUnsafeBytes { write(writeFD, $0.baseAddress!, $0.count) }
                usleep(10_000)
            }
        }
        let assembled = SMCHelperClient.readLineWithDeadline(fd: pair1[0], maxBytes: 64, timeoutSeconds: 1.0)
        XCTAssertFalse(assembled.timedOut)
        XCTAssertEqual(String(decoding: assembled.data, as: UTF8.self), "OK PONG v5\n")

        // 2. maxBytes truncation bounds returned payload strictly.
        var pair2: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair2), 0)
        defer {
            close(pair2[0])
            close(pair2[1])
        }
        let oversized = Array("0123456789ABCDEF\n".utf8)
        _ = oversized.withUnsafeBytes { write(pair2[1], $0.baseAddress!, $0.count) }
        let truncated = SMCHelperClient.readLineWithDeadline(fd: pair2[0], maxBytes: 8, timeoutSeconds: 1.0)
        XCTAssertFalse(truncated.timedOut)
        XCTAssertEqual(truncated.data.count, 8)
        XCTAssertEqual(String(decoding: truncated.data, as: UTF8.self), "01234567")

        // 3. Peer EOF without trailing newline returns accumulated data without timing out.
        var pair3: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair3), 0)
        defer { close(pair3[0]) }
        let noNewline = Array("OK DONE".utf8)
        _ = noNewline.withUnsafeBytes { write(pair3[1], $0.baseAddress!, $0.count) }
        close(pair3[1])
        let eofResult = SMCHelperClient.readLineWithDeadline(fd: pair3[0], maxBytes: 64, timeoutSeconds: 1.0)
        XCTAssertFalse(eofResult.timedOut)
        XCTAssertEqual(String(decoding: eofResult.data, as: UTF8.self), "OK DONE")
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
        let res = SMCHelperClient.send(.ping, socketPath: "/tmp/nonexistent-saum-test.sock", deadline: past)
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

    func testSaumSMCFanModeRawLabelIsLocaleIndependent() {
        XCTAssertEqual(FanMode.auto.rawLabel, "auto")
        XCTAssertEqual(FanMode.manual.rawLabel, "manual")
    }

    func testHelperUpgradeDetectionRejectsAllLegacyVersions() async {
        let currentVersion = SMCHelperProtocol.currentProtocolVersion
        XCTAssertEqual(currentVersion, "PONG v5")
        XCTAssertTrue(SMCHelperProtocol.needsUpgrade(installedVersion: nil))
        for legacy in ["PONG", "PONG v2", "PONG v3", "PONG v4"] {
            XCTAssertTrue(SMCHelperProtocol.needsUpgrade(installedVersion: legacy))
            let result = await SMCHelperInstallation.verifyVersion(ping: { .success(legacy) }, language: .en)
            if case .success = result { XCTFail("Accepted legacy health reply \(legacy)") }
        }
        XCTAssertFalse(SMCHelperProtocol.needsUpgrade(installedVersion: currentVersion))
        let result = await SMCHelperInstallation.verifyVersion(ping: { .success(currentVersion) }, language: .en)
        if case .failure(let error) = result { XCTFail("Rejected current health reply: \(error)") }
    }

    func testLaunchConfigRejectsInvalidIdentityFields() {
        let hash = String(repeating: "a", count: 40)
        let publisher = String(repeating: "b", count: 64)
        XCTAssertNil(SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 0, codeHash: hash))
        XCTAssertNil(SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 501, codeHash: hash + "\n"))
        XCTAssertNil(SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 0, publisherDigest: publisher))
        XCTAssertNil(SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 501, publisherDigest: publisher + "\n"))
        XCTAssertNil(SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: 501, publisherDigest: hash))
        XCTAssertNil(SMCHelperIdentity(allowedUID: 501, codeHash: "invalid"))
        XCTAssertNotNil(SMCHelperIdentity(allowedUID: 501, codeHash: hash))
        XCTAssertNil(SMCHelperIdentity(allowedUID: 501, publisherDigest: "invalid"))
        XCTAssertNotNil(SMCHelperIdentity(allowedUID: 501, publisherDigest: publisher))
    }

    func testPeerWithoutAuthorizedCodeFailsClosed() throws {
        var sockets: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)
        defer { for socket in sockets { close(socket) } }

        let hash = String(repeating: "a", count: 40)
        let publisher = String(repeating: "b", count: 64)
        let sameUID = try XCTUnwrap(SMCHelperIdentity(allowedUID: getuid(), codeHash: hash))
        let sameUIDPublisher = try XCTUnwrap(SMCHelperIdentity(allowedUID: getuid(), publisherDigest: publisher))
        let otherUID = try XCTUnwrap(SMCHelperIdentity(allowedUID: getuid() == 501 ? 502 : 501, publisherDigest: publisher))
        XCTAssertFalse(sameUID.allowsConnection(sockets[0]))
        XCTAssertFalse(sameUIDPublisher.allowsConnection(sockets[0]))
        XCTAssertFalse(otherUID.allowsConnection(sockets[0]))
        XCTAssertFalse(sameUIDPublisher.allowsConnection(-1))
    }

    func testEntitlementAllowlistAcceptsShippedPrivacyKeysAndRejectsUnsafeKeys() throws {
        XCTAssertTrue(SMCHelperIdentity.hasAllowedEntitlements([:]))
        XCTAssertTrue(SMCHelperIdentity.hasAllowedEntitlements([
            "com.apple.security.personal-information.calendars": true,
            "com.apple.security.personal-information.location": true,
            "com.apple.security.automation.apple-events": true,
            "com.apple.security.device.bluetooth": true,
            "com.apple.security.device.camera": true
        ]))

        // Guard against drift between Packaging/Saum.entitlements and SMCHelperIdentity.allowedEntitlementKeys.
        let entitlementsURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Packaging/Saum.entitlements")
        let plistData = try Data(contentsOf: entitlementsURL)
        let shipped = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        XCTAssertTrue(
            SMCHelperIdentity.hasAllowedEntitlements(shipped),
            "Every entitlement shipped in Packaging/Saum.entitlements must be synced in SMCHelperIdentity.allowedEntitlementKeys"
        )
        XCTAssertEqual(Set(shipped.keys), SMCHelperIdentity.allowedEntitlementKeys)

        XCTAssertFalse(SMCHelperIdentity.hasAllowedEntitlements([
            "com.apple.security.get-task-allow": true
        ]))
        XCTAssertFalse(SMCHelperIdentity.hasAllowedEntitlements([
            "com.apple.security.personal-information.calendars": true,
            "com.apple.security.cs.disable-library-validation": true
        ]))
        XCTAssertFalse(SMCHelperIdentity.hasAllowedEntitlements([
            "com.apple.security.cs.allow-dyld-environment-variables": true
        ]))
        XCTAssertFalse(SMCHelperIdentity.hasAllowedEntitlements([
            "com.apple.security.personal-information.calendars": false
        ]))
        XCTAssertFalse(SMCHelperIdentity.hasAllowedEntitlements([
            "com.apple.security.personal-information.calendars": 1
        ]))
    }

    func testGeneratedRootShellParsesWithoutRunningAnyCommands() async {
        for part in [SMCHelperInstallation.install, SMCHelperInstallation.uninstall, SMCHelperInstallation.invoke] {
            let shell = SMCHelperInstallation.shellCommand(part, arguments: ["/Test's Bundle.app", String(repeating: "a", count: 40), "501"])
            for script in [shell, part, SMCHelperInstallation.protectedPaths] {
                let result = await CommandRunner.run(executable: "/bin/sh", arguments: ["-n", "-c", script], timeout: 1)
                XCTAssertEqual(result.exitCode, 0, result.stderr)
            }
        }
    }

    func testFailedStageOrFileReplacementCannotBootstrap() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stagePath = directory.path
        let stagedHelper = directory.appendingPathComponent("helper")
        let script = SMCHelperInstallation.install
        let tail = String(try XCTUnwrap(script.components(separatedBy: SMCHelperInstallation.prepareVerifiedHelper).last))
        let prepareStub = """
        fail() { printf '%s\\n' "$1" >&2; exit 1; }
        is_protected() { return 0; }
        stage="$1"
        app_hash="$2"
        publisher='\(String(repeating: "b", count: 64))'
        """
        let safeTail = tail
            .replacingOccurrences(of: SMCHelperProtocol.helperPlistPath, with: stagePath + "/installed.plist")
            .replacingOccurrences(of: SMCHelperProtocol.helperBinaryPath, with: stagePath + "/installed-helper")
            .replacingOccurrences(of: "'\(SMCHelperProtocol.helperSocketPath)'", with: "'\(stagePath)/socket'")
            .replacingOccurrences(of: SMCHelperProtocol.legacySocketPath, with: stagePath + "/old-socket")
            .replacingOccurrences(of: SMCHelperInstallation.publisherPath, with: stagePath + "/migrated-publisher")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperPlistPath, with: stagePath + "/legacy.plist")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperBinaryPath, with: stagePath + "/legacy-helper")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperSocketPath, with: stagePath + "/legacy.sock")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperLockPath, with: stagePath + "/legacy.lock")
            .replacingOccurrences(of: "/bin/launchctl", with: "fake_launchctl")
            .replacingOccurrences(of: "/bin/mv", with: "fake_mv")
        let fakeCommands = """
        fake_launchctl() {
            case "$1" in
                print) return 113 ;;
                bootstrap) printf 'activated\\n' ;;
                *) return 1 ;;
            esac
        }
        fake_mv() {
            if [ "$FAIL_REPLACE" = "$3" ]; then return 1; fi
            /bin/mv "$@"
        }
        """
        let arguments = ["test", stagePath, String(repeating: "a", count: 40), "501"]
        for failurePath in ["", stagePath + "/installed-helper", stagePath + "/installed.plist", "none"] {
            if !failurePath.isEmpty {
                try Data("fixture".utf8).write(to: stagedHelper)
            }
            let command = ["set -eu", prepareStub, fakeCommands, "FAIL_REPLACE='\(failurePath)'", safeTail]
                .joined(separator: "\n")
            let result = await CommandRunner.run(executable: "/bin/sh", arguments: ["-c", command] + arguments, timeout: 2)
            if failurePath == "none" {
                XCTAssertEqual(result.exitCode, 0, result.stderr)
                XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "activated")
            } else {
                XCTAssertNotEqual(result.exitCode, 0)
                XCTAssertTrue(result.stderr.contains(failurePath.isEmpty ? "SAUM_HELPER_STAGE" : "SAUM_HELPER_INSTALL"), result.stderr)
                XCTAssertFalse(result.stdout.contains("activated"))
            }
        }
    }

    func testInstallMigratesLegacyPublisherAndCleansUpLegacyService() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stagePath = directory.path
        try Data("helper-bin".utf8).write(to: directory.appendingPathComponent("helper"))
        for legacyFile in ["legacy.plist", "legacy-helper", "legacy.sock", "legacy.lock"] {
            try Data("legacy".utf8).write(to: directory.appendingPathComponent(legacyFile))
        }
        let publisherDigest = String(repeating: "c", count: 64)
        let tail = String(try XCTUnwrap(SMCHelperInstallation.install.components(separatedBy: SMCHelperInstallation.prepareVerifiedHelper).last))
        let prepareStub = """
        fail() { printf '%s\\n' "$1" >&2; exit 1; }
        is_protected() { return 0; }
        stage="$1"
        app_hash="$2"
        publisher='\(publisherDigest)'
        migrated_publisher=1
        """
        let safeTail = tail
            .replacingOccurrences(of: SMCHelperProtocol.helperPlistPath, with: stagePath + "/installed.plist")
            .replacingOccurrences(of: SMCHelperProtocol.helperBinaryPath, with: stagePath + "/installed-helper")
            .replacingOccurrences(of: "'\(SMCHelperProtocol.helperSocketPath)'", with: "'\(stagePath)/socket'")
            .replacingOccurrences(of: SMCHelperProtocol.legacySocketPath, with: stagePath + "/old-socket")
            .replacingOccurrences(of: SMCHelperInstallation.publisherPath, with: stagePath + "/migrated-publisher")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperPlistPath, with: stagePath + "/legacy.plist")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperBinaryPath, with: stagePath + "/legacy-helper")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperSocketPath, with: stagePath + "/legacy.sock")
            .replacingOccurrences(of: SMCHelperInstallation.legacyHelperLockPath, with: stagePath + "/legacy.lock")
            .replacingOccurrences(of: "/bin/launchctl", with: "fake_launchctl")
        let fakeLaunchctl = """
        fake_launchctl() {
            case "$1" in
                print)
                    if [ "$2" = "system/\(SMCHelperInstallation.legacyHelperLabel)" ]; then return 0; fi
                    return 113
                    ;;
                bootout) printf 'bootout:%s\\n' "$2" ;;
                bootstrap) printf 'activated\\n' ;;
                *) return 1 ;;
            esac
        }
        """
        let command = ["set -eu", prepareStub, fakeLaunchctl, safeTail].joined(separator: "\n")
        let result = await CommandRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", command, "test", stagePath, String(repeating: "a", count: 40), "501"],
            timeout: 2
        )
        XCTAssertEqual(result.exitCode, 0, result.stderr)
        XCTAssertTrue(result.stdout.contains("bootout:system/\(SMCHelperInstallation.legacyHelperLabel)"))
        XCTAssertTrue(result.stdout.contains("activated"))
        let migrated = try String(contentsOf: directory.appendingPathComponent("migrated-publisher"), encoding: .utf8)
        XCTAssertEqual(migrated, publisherDigest + "\n")
        for legacyFile in ["legacy.plist", "legacy-helper", "legacy.sock", "legacy.lock"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(legacyFile).path))
        }
    }
}
