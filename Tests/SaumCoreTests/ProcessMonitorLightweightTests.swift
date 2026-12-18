import Darwin
import XCTest
@testable import SaumCore

final class ProcessMonitorLightweightTests: XCTestCase {
    func testUserPIDCollectionExcludesOtherUsers() {
        let pids = ProcessMonitor.collectUserPIDs(uid: getuid())
        XCTAssertTrue(pids.contains(getpid()))
        if getuid() != 0 {
            XCTAssertFalse(pids.contains(1))
        }
    }

    func testDefaultThresholdKeepsIdentityCacheBoundedToActiveEntries() async {
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0)
        await monitor.trimIdleCaches()

        let entries = await monitor.sampleLightweightUserProcesses()
        let identityCount = await monitor.cachedIdentityEntryCount()
        XCTAssertLessThanOrEqual(identityCount, entries.count + 2)
    }

    func testZeroThresholdResolvesIdentitiesAndTracksAcrossSamples() async {
        let monitor = ProcessMonitor(cpuThresholdPercent: 0.0)
        let start = Date()
        _ = await monitor.sampleLightweightUserProcesses(now: start)

        let entries = await monitor.sampleLightweightUserProcesses(
            now: start.addingTimeInterval(2)
        )
        let identityCount = await monitor.cachedIdentityEntryCount()

        XCTAssertGreaterThan(identityCount, 0)
        XCTAssertTrue(entries.contains { $0.sustainedHighCPUSeconds >= 2 })
    }
}
