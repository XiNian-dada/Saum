import Darwin
import CoreFoundation
import Foundation
import XCTest
@testable import SaumCore

final class LaunchdAndRunnerHardeningTests: XCTestCase {
    func testCommandRunnerUsesMinimalEnvironmentAndAllowsExplicitAdditions() async {
        let sanitized = CommandRunner.sanitizedEnvironment(
            from: [
                "PATH": "/safe/bin",
                "LC_ALL": "C",
                "LANG": "en_US.UTF-8",
                "HOME": "/Users/test",
                "TMPDIR": "/tmp",
                "USER": "test",
                "SSH_AUTH_SOCK": "/private/socket",
            ],
            adding: ["SAUM_TEST_RUNNER_VALUE": "included"]
        )
        XCTAssertEqual(sanitized["PATH"], "/safe/bin")
        XCTAssertEqual(sanitized["LC_ALL"], "C")
        XCTAssertEqual(sanitized["LANG"], "en_US.UTF-8")
        XCTAssertEqual(sanitized["HOME"], "/Users/test")
        XCTAssertEqual(sanitized["TMPDIR"], "/tmp")
        XCTAssertEqual(sanitized["USER"], "test")
        XCTAssertEqual(sanitized["SAUM_TEST_RUNNER_VALUE"], "included")
        XCTAssertNil(sanitized["SSH_AUTH_SOCK"])

        let result = await CommandRunner.run(
            executable: "/usr/bin/env",
            captureStderr: false,
            environment: ["SAUM_TEST_RUNNER_VALUE": "included"]
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.stdout.contains("SAUM_TEST_RUNNER_VALUE=included"))
    }

    func testPlistReaderAcceptsRegularFileAndRejectsOversizedAndSpecialFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let valid = root.appendingPathComponent("valid.plist")
        let payload = Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Label</key><string>test</string></dict></plist>".utf8)
        try payload.write(to: valid)
        let loaded = try XCTUnwrap(LaunchdAuditor.readPlistData(path: valid.path))
        XCTAssertEqual(loaded, payload)
        if case .valid(let label, _, _, _, _, _) = LaunchdAuditor.parsePlistData(
            loaded, path: valid.path, scope: .userAgent, fileExists: { _ in true }
        ) {
            XCTAssertEqual(label, "test")
        } else {
            XCTFail("valid plist should parse")
        }

        let oversized = root.appendingPathComponent("large.plist")
        try Data(repeating: 65, count: 1024 * 1024 + 1).write(to: oversized)
        XCTAssertNil(LaunchdAuditor.readPlistData(path: oversized.path))

        let directory = root.appendingPathComponent("directory.plist")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertNil(LaunchdAuditor.readPlistData(path: directory.path))

        let link = root.appendingPathComponent("link.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: valid)
        XCTAssertNil(LaunchdAuditor.readPlistData(path: link.path))

        let fifo = root.appendingPathComponent("fifo.plist")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let start = CFAbsoluteTimeGetCurrent()
        XCTAssertNil(LaunchdAuditor.readPlistData(path: fifo.path))
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - start, 0.5)
    }

    func testReapsChildWithoutExitNotification() throws {
        var attributes: posix_spawnattr_t?
        XCTAssertEqual(posix_spawnattr_init(&attributes), 0)
        defer { posix_spawnattr_destroy(&attributes) }
        XCTAssertEqual(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED)), 0)
        let path = try XCTUnwrap(strdup("/usr/bin/false"))
        defer { free(path) }
        var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, nil, &attributes, &argv, nil)
        guard result == 0, pid > 0 else { return XCTFail("posix_spawn failed: \(result)") }

        // The initial WNOHANG probe must find a live child. Omit the exit source entirely.
        let queue = DispatchQueue(label: "test.child-reaper")
        let reaped = expectation(description: "Recovered missing exit notification")
        reaped.assertForOverFulfill = true
        queue.sync {
            ChildExitReaper.watch(pid, on: queue, exitSource: nil) { status in
                XCTAssertEqual(status, 1 << 8)
                reaped.fulfill()
            }
        }
        XCTAssertEqual(kill(pid, SIGCONT), 0)
        wait(for: [reaped], timeout: 2)
        var status: Int32 = 0
        let waited = waitpid(pid, &status, WNOHANG)
        let waitError = errno
        XCTAssertEqual(waited, -1)
        XCTAssertEqual(waitError, ECHILD)
    }

    func testClosedPipesDoNotCompleteBeforeChildExit() async {
        let result = await CommandRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "echo ready; exec 1>&- 2>&-; sleep 0.1; exit 37"],
            timeout: 2.5,
            captureStderr: false
        )
        XCTAssertEqual(result.stdout, "ready\n")
        XCTAssertEqual(result.exitCode, 37)
        XCTAssertFalse(result.timedOut)
    }

    func testTimeoutKillsDescendantsInProcessGroup() async {
        await assertTreeKilled(timeout: 0.35, cancel: false)
    }

    func testCancellationKillsDescendantsInProcessGroup() async {
        await assertTreeKilled(timeout: 5, cancel: true)
    }

    func testCancellationAndShortDeadlinesDoNotLeakSpawnedProcesses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for index in 0..<20 {
            let pidFile = root.appendingPathComponent("child-\(index).pid")
            let jitter = UInt64.random(in: 0...5)
            let task = Task {
                await CommandRunner.run(
                    executable: "/bin/sh",
                    arguments: ["-c", "echo $$ > '\(pidFile.path)'; exec sleep 30"],
                    timeout: Double.random(in: 0.001...0.006),
                    captureStderr: false
                )
            }
            try? await Task.sleep(for: .milliseconds(Int64(jitter)))
            task.cancel()
            let start = CFAbsoluteTimeGetCurrent()
            let result = await task.value
            XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - start, 1.5)
            XCTAssertTrue(result.cancelled || result.timedOut)

            if let pidText = try? String(contentsOf: pidFile, encoding: .utf8),
               let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try? await Task.sleep(for: .milliseconds(200))
                XCTAssertEqual(kill(pid, 0), -1, "child process should have exited")
            }
        }
    }

    func testCommandRunnerHardDiscardLimitDoesNotOverflowAtIntMax() async {
        XCTAssertEqual(CommandRunner.hardDiscardByteLimit(for: Int.max), Int.max)
        XCTAssertEqual(CommandRunner.hardDiscardByteLimit(for: Int.max / 2), Int.max)
        XCTAssertEqual(CommandRunner.hardDiscardByteLimit(for: 0), 16 * 1024 * 1024)
        let result = await CommandRunner.run(
            executable: "/bin/echo",
            arguments: ["ok"],
            timeout: 2.0,
            captureStderr: false,
            maxOutputBytes: Int.max
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "ok")
    }

    private func assertTreeKilled(timeout: TimeInterval, cancel: Bool) async {
        let script = "sleep 30 & echo $!; wait"
        let task = Task {
            await CommandRunner.run(executable: "/bin/sh", arguments: ["-c", script], timeout: timeout, captureStderr: false)
        }
        if cancel {
            try? await Task.sleep(for: .milliseconds(250))
            task.cancel()
        }
        let start = CFAbsoluteTimeGetCurrent()
        let result = await task.value
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - start, 1.5)
        XCTAssertTrue(cancel ? result.cancelled : result.timedOut)
        if let pid = Int32(result.stdout.split(whereSeparator: \.isNewline).first ?? "") {
            try? await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(kill(pid, 0), -1, "grandchild should have exited")
        } else {
            XCTFail("grandchild PID was not recorded")
        }
    }
}
