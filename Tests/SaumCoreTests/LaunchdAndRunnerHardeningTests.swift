import Darwin
import CoreFoundation
import Foundation
import XCTest
@testable import SaumCore

final class LaunchdAndRunnerHardeningTests: XCTestCase {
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
