import XCTest
@testable import SaumCore

final class RecentActivityTests: XCTestCase {
    func testRecoveryPeakAndGap() throws {
        var activity = RecentActivity()
        let start = Date()
        for (offset, cpu) in [(0, 90), (4, 95), (8, 10), (40, 86), (70, 87)] {
            activity.record(at: start.addingTimeInterval(Double(offset)), cpu: Double(cpu), memory: 56, pressure: .normal, watts: Double(100 - cpu))
        }
        let records = activity.episodes(at: start.addingTimeInterval(70))
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.last?.peak.cpu, 95)
        XCTAssertEqual(records.last?.maxPower, 10)
        XCTAssertEqual(records.last?.recovered, true)
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(980)).isEmpty)
    }

    func testBoundedRankingAndStaleSamples() {
        var activity = RecentActivity()
        let start = Date()
        let entries = (1...5).map { i in
            ProcessEntry(pid: Int32(i), ppid: 0, uid: 501, cpuPercent: Double(i), rssBytes: UInt64(6 - i),
                         elapsedText: "", name: "proc", executablePath: "", isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0)
        }
        activity.recordProcesses(entries, at: start)
        activity.record(at: start, cpu: 1, memory: 90, pressure: .warning)
        XCTAssertEqual(activity.point(at: start)?.leaders.map(\.id), [5, 4, 3])
        XCTAssertEqual(activity.point(at: start)?.memoryLeader?.id, 1)
        let later = start.addingTimeInterval(17)
        activity.record(at: later, cpu: 2, memory: 30, pressure: .normal, temperature: 93)
        XCTAssertTrue(activity.point(at: later)?.leaders.isEmpty == true)
        XCTAssertEqual(activity.episodes(at: later).count, 2)
        activity.record(at: start.addingTimeInterval(901), cpu: 2, memory: 30, pressure: .normal)
        XCTAssertNil(activity.point(at: start))
    }
}
