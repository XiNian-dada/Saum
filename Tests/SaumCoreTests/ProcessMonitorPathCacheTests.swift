import XCTest
@testable import SaumCore

final class ProcessMonitorPathCacheTests: XCTestCase {
    func testUnchangedProcessIdentityReusesPathWithinTTL() {
        let now = Date(timeIntervalSince1970: 1_000)
        let state = ProcessPathProbeState(path: "/Applications/Example.app/Contents/MacOS/Example", probedAt: now)

        XCTAssertFalse(state.shouldProbe(now: now.addingTimeInterval(30), reused: false, cpuRegressed: false))
    }

    func testPIDReuseImmediatelyReprobesPath() {
        let now = Date(timeIntervalSince1970: 1_000)
        let state = ProcessPathProbeState(path: "/Applications/Old.app/Contents/MacOS/Old", probedAt: now)

        XCTAssertTrue(state.shouldProbe(now: now.addingTimeInterval(1), reused: true, cpuRegressed: false))
        XCTAssertTrue(state.shouldProbe(now: now.addingTimeInterval(1), reused: false, cpuRegressed: true))
    }

    func testPathRefreshesAfterTTL() {
        let now = Date(timeIntervalSince1970: 1_000)
        let state = ProcessPathProbeState(path: "/Applications/Example.app/Contents/MacOS/Example", probedAt: now)

        XCTAssertFalse(state.shouldProbe(now: now.addingTimeInterval(59), reused: false, cpuRegressed: false))
        XCTAssertTrue(state.shouldProbe(now: now.addingTimeInterval(60), reused: false, cpuRegressed: false))
    }
}
