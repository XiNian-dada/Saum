import Darwin
import XCTest
@testable import SaumCore

final class ProcessExitAndKeepAwakeTests: XCTestCase {
    func testProcessExitWatcherNotifiesAndTearsDownKQueueOnExit() throws {
        let watcher = ProcessExitWatcher()
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/bin/sleep")
        fixture.arguments = ["10"]
        try fixture.run()
        let pid = fixture.processIdentifier
        defer {
            if fixture.isRunning {
                kill(pid, SIGKILL)
                fixture.waitUntilExit()
            }
        }

        let fired = expectation(description: "kqueue exit notification fired")
        let result = watcher.watch(pid: pid) { _ in
            fired.fulfill()
        }
        guard case .watching(let token, let identity) = result else {
            return XCTFail("Expected .watching registration, got \(result)")
        }
        XCTAssertEqual(identity.pid, pid)
        XCTAssertEqual(identity.uid, getuid())
        XCTAssertEqual(watcher.activeWatchedPIDCount, 1)

        fixture.terminate()
        fixture.waitUntilExit()

        wait(for: [fired], timeout: 2.0)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)

        // Cancelling an already-fired token is a safe no-op.
        watcher.cancel(token: token)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)
    }

    func testProcessExitWatcherSharedTokensAllowIndependentCancellation() throws {
        let watcher = ProcessExitWatcher()

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/bin/sleep")
        fixture.arguments = ["10"]
        try fixture.run()
        let pid = fixture.processIdentifier
        defer {
            if fixture.isRunning {
                kill(pid, SIGKILL)
                fixture.waitUntilExit()
            }
        }

        let firstCancelledHit = expectation(description: "cancelled consumer must not fire")
        firstCancelledHit.isInverted = true
        let secondConsumerFired = expectation(description: "remaining shared consumer must fire")

        guard case .watching(let token1, _) = watcher.watch(pid: pid, onExit: { _ in
            firstCancelledHit.fulfill()
        }) else {
            return XCTFail("Expected token1 to register")
        }

        guard case .watching(_, _) = watcher.watch(pid: pid, onExit: { _ in
            secondConsumerFired.fulfill()
        }) else {
            return XCTFail("Expected token2 to register")
        }

        XCTAssertEqual(watcher.activeWatchedPIDCount, 1)
        watcher.cancel(token: token1)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 1)

        fixture.terminate()
        fixture.waitUntilExit()

        wait(for: [secondConsumerFired, firstCancelledHit], timeout: 2.0)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)
    }

    func testProcessExitWatcherRejectsExitedPIDAndSelf() throws {
        let watcher = ProcessExitWatcher()
        XCTAssertEqual(watcher.watch(pid: getpid(), onExit: { _ in }), .permissionDenied)

        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try fixture.run()
        fixture.waitUntilExit()

        XCTAssertEqual(watcher.watch(pid: fixture.processIdentifier, onExit: { _ in }), .alreadyExited)
        XCTAssertEqual(watcher.activeWatchedPIDCount, 0)
    }
}
