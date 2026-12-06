import Darwin
import Foundation
import XCTest
@testable import SaumCore

final class ProcessExecAndNetRateTests: XCTestCase {
    func testPathChangeInvalidatesIdentityAndSamePathKeepsIdentity() {
        let old = identity(path: "/usr/bin/old-image", name: "old-image", args: "/usr/bin/old-image --old")
        XCTAssertFalse(
            ProcessMonitor.isSameProcessInstance(
                old,
                uid: old.uid,
                startAbstime: old.startAbstime,
                startTimeSec: old.startTimeSec,
                startTimeUsec: old.startTimeUsec,
                knownPath: "/usr/bin/new-image"
            )
        )
        XCTAssertTrue(
            ProcessMonitor.isSameProcessInstance(
                old,
                uid: old.uid,
                startAbstime: old.startAbstime,
                startTimeSec: old.startTimeSec,
                startTimeUsec: old.startTimeUsec,
                knownPath: "/usr/bin/old-image"
            )
        )
        XCTAssertTrue(
            ProcessMonitor.isSameProcessInstance(
                old,
                uid: old.uid,
                startAbstime: old.startAbstime,
                startTimeSec: old.startTimeSec,
                startTimeUsec: old.startTimeUsec,
                knownPath: nil
            ),
            "Unreadable path must preserve graceful cache fallback"
        )
        let refreshed = ProcessMonitor.extractIdentity(fromCommandLine: "/Applications/New.app/Contents/MacOS/New --type=renderer", knownExecutablePath: "/Applications/New.app/Contents/MacOS/New")
        XCTAssertEqual(refreshed.name, "New")
        XCTAssertEqual(refreshed.executablePath, "/Applications/New.app/Contents/MacOS/New")
        XCTAssertEqual(refreshed.appGroupName, "New")
        XCTAssertEqual(refreshed.contextDetail, "Renderer")
    }

    func testExecReplacementChangesLiveImageForSamePID() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exec /bin/sleep 15"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let pid = Int32(process.processIdentifier)
        let deadline = Date().addingTimeInterval(3)
        var current = ""
        while Date() < deadline {
            current = ProcessMonitor.readProcessPath(pid: pid)
            if current.hasSuffix("/sleep") { break }
            usleep(10_000)
        }
        XCTAssertEqual(process.processIdentifier, pid)
        XCTAssertTrue(current.hasSuffix("/sleep"), "proc_pidpath should observe post-exec image")
    }

    func testNetworkRatesUse64BitPerInterfaceBaselines() {
        var rates = NetworkRateAccumulator()
        let t0 = Date(timeIntervalSince1970: 100)
        _ = rates.sample([.init(identity: 1, rxBytes: 4_294_967_200, txBytes: 8_000)], at: t0)
        let crossing = rates.sample([.init(identity: 1, rxBytes: 4_294_968_200, txBytes: 9_000)], at: t0.addingTimeInterval(1))
        XCTAssertEqual(crossing.rxPerSec, 1_000, accuracy: 0.001)
        XCTAssertEqual(crossing.txPerSec, 1_000, accuracy: 0.001)
    }

    func testInterfaceAddRemoveResetAndShortInterval() {
        var rates = NetworkRateAccumulator()
        let t0 = Date(timeIntervalSince1970: 200)
        _ = rates.sample([.init(identity: 1, rxBytes: 100, txBytes: 100), .init(identity: 2, rxBytes: 500, txBytes: 500)], at: t0)
        let added = rates.sample(
            [
                .init(identity: 1, rxBytes: 200, txBytes: 300),
                .init(identity: 2, rxBytes: 700, txBytes: 600),
                .init(identity: 3, rxBytes: 10_000, txBytes: 10_000),
            ],
            at: t0.addingTimeInterval(1)
        )
        XCTAssertEqual(added.rxPerSec, 300, accuracy: 0.001)
        XCTAssertEqual(added.txPerSec, 300, accuracy: 0.001)
        let resetAndRemoved = rates.sample([.init(identity: 1, rxBytes: 5, txBytes: 5), .init(identity: 3, rxBytes: 10_100, txBytes: 10_200)], at: t0.addingTimeInterval(2))
        XCTAssertEqual(resetAndRemoved.rxPerSec, 100, accuracy: 0.001)
        XCTAssertEqual(resetAndRemoved.txPerSec, 200, accuracy: 0.001)
        var shortIntervalRates = NetworkRateAccumulator()
        _ = shortIntervalRates.sample([.init(identity: 9, rxBytes: 1_000, txBytes: 2_000)], at: t0)
        let short = shortIntervalRates.sample([.init(identity: 9, rxBytes: 1_100, txBytes: 2_100)], at: t0.addingTimeInterval(0.01))
        XCTAssertEqual(short.rxPerSec, 0)
        XCTAssertEqual(short.txPerSec, 0)
    }

    func testLiveNetRTIfList2ReturnsEnInterfacesWhenActive() {
        // Walks heterogeneous routing messages (RTM_IFINFO2 interleaved with RTM_NEWADDR)
        // without aborting on shorter address records.
        let counters = VitalsSampler.readNetworkInterfaceCounters()
        XCTAssertFalse(counters.isEmpty, "Expected at least one active en* interface from NET_RT_IFLIST2")
        XCTAssertTrue(counters.contains { $0.rxBytes > 0 || $0.txBytes > 0 })
    }

    private func identity(path: String, name: String, args: String) -> ProcessMonitor.CachedIdentity {
        .init(uid: getuid(), startAbstime: 123, startTimeSec: 456, startTimeUsec: 7, hasFullArgs: true, commandLine: args, name: name, executablePath: path, appGroupName: nil, contextDetail: nil)
    }
}
