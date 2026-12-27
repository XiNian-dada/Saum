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

    func testDiskAndNetworkBurstsRequireSustainedSamples() throws {
        var activity = RecentActivity()
        let start = Date()
        let highDiskRead = RecentActivity.diskBurstThresholdBytesPerSecond
        let highNetworkReceive = RecentActivity.networkBurstThresholdBytesPerSecond

        activity.record(at: start, cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: highDiskRead, netRxBytesPerSec: highNetworkReceive)
        activity.record(at: start.addingTimeInterval(4), cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: highDiskRead, netRxBytesPerSec: highNetworkReceive)
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(4)).isEmpty)

        activity.record(at: start.addingTimeInterval(8), cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: highDiskRead, netRxBytesPerSec: highNetworkReceive)
        let episode = try XCTUnwrap(activity.episodes(at: start.addingTimeInterval(8)).first)
        XCTAssertTrue(episode.diskBurst)
        XCTAssertTrue(episode.networkBurst)
        XCTAssertEqual(activity.point(at: start.addingTimeInterval(8))?.diskBurst, true)
        XCTAssertEqual(activity.point(at: start.addingTimeInterval(8))?.networkBurst, true)
    }

    func testBurstCandidateResetsAfterSamplingGap() {
        var activity = RecentActivity()
        let start = Date()
        let high = RecentActivity.networkBurstThresholdBytesPerSecond
        for offset in [0.0, 4.0, 20.0, 24.0] {
            activity.record(at: start.addingTimeInterval(offset), cpu: 5, memory: 40, pressure: .normal,
                            netRxBytesPerSec: high)
        }
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(24)).isEmpty)
        activity.record(at: start.addingTimeInterval(28), cpu: 5, memory: 40, pressure: .normal,
                        netRxBytesPerSec: high)
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(28)).first?.networkBurst == true)
    }

    func testMissingAndZeroRatesResetOnlyTheirDimension() {
        var activity = RecentActivity()
        let start = Date()
        let diskHigh = RecentActivity.diskBurstThresholdBytesPerSecond
        let networkHigh = RecentActivity.networkBurstThresholdBytesPerSecond

        activity.record(at: start, cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: diskHigh, netRxBytesPerSec: networkHigh)
        activity.record(at: start.addingTimeInterval(4), cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: diskHigh)
        activity.record(at: start.addingTimeInterval(8), cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: diskHigh, netRxBytesPerSec: networkHigh)
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(8)).first?.diskBurst == true)
        XCTAssertFalse(activity.episodes(at: start.addingTimeInterval(8)).first?.networkBurst == true)

        activity.record(at: start.addingTimeInterval(12), cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: 0, netRxBytesPerSec: networkHigh)
        activity.record(at: start.addingTimeInterval(16), cpu: 5, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: diskHigh, netRxBytesPerSec: networkHigh)
        let episodes = activity.episodes(at: start.addingTimeInterval(16))
        XCTAssertTrue(episodes.first?.networkBurst == true)
        XCTAssertFalse(episodes.first?.diskBurst == true)
    }

    func testInvalidRatesAndRepeatedTimestampsDoNotTriggerBursts() {
        var activity = RecentActivity()
        let start = Date()
        let invalidRates = [Double.nan, .infinity, -.infinity, -1]
        for (index, invalid) in invalidRates.enumerated() {
            activity.record(at: start.addingTimeInterval(Double(index * 4)), cpu: 5, memory: 40, pressure: .normal,
                            diskReadBytesPerSec: invalid, netRxBytesPerSec: invalid)
        }
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(12)).isEmpty)

        let high = RecentActivity.networkBurstThresholdBytesPerSecond
        activity.record(at: start.addingTimeInterval(16), cpu: 5, memory: 40, pressure: .normal, netRxBytesPerSec: high)
        activity.record(at: start.addingTimeInterval(20), cpu: 5, memory: 40, pressure: .normal, netRxBytesPerSec: high)
        activity.record(at: start.addingTimeInterval(20), cpu: 5, memory: 40, pressure: .normal, netRxBytesPerSec: high)
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(20)).isEmpty)
        activity.record(at: start.addingTimeInterval(19), cpu: 5, memory: 40, pressure: .normal, netRxBytesPerSec: high)
        XCTAssertTrue(activity.episodes(at: start.addingTimeInterval(20)).isEmpty)
    }

    func testResourceBurstMergesWithContinuingCPUEpisodeAndKeepsPeak() throws {
        var activity = RecentActivity()
        let start = Date()
        let high = RecentActivity.diskBurstThresholdBytesPerSecond
        activity.record(at: start, cpu: 90, memory: 40, pressure: .normal, diskReadBytesPerSec: 0)
        activity.record(at: start.addingTimeInterval(4), cpu: 90, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: high)
        activity.record(at: start.addingTimeInterval(8), cpu: 90, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: high)
        activity.record(at: start.addingTimeInterval(12), cpu: 90, memory: 40, pressure: .normal,
                        diskReadBytesPerSec: high)

        let episodes = activity.episodes(at: start.addingTimeInterval(12))
        let episode = try XCTUnwrap(episodes.first)
        XCTAssertEqual(episodes.count, 1)
        XCTAssertTrue(episode.diskBurst)
        XCTAssertEqual(episode.peak.cpu, 90)
        XCTAssertEqual(episode.maxDiskReadBytesPerSec, high)
    }

    func testFifteenMinuteWindowDropsOldResourcePeak() throws {
        var activity = RecentActivity()
        let start = Date()
        let high = RecentActivity.diskBurstThresholdBytesPerSecond
        let oldPeak = high * 2
        for offset in [0.0, 4.0, 8.0] {
            activity.record(at: start.addingTimeInterval(offset), cpu: 5, memory: 40, pressure: .normal,
                            diskReadBytesPerSec: oldPeak)
        }
        for offset in [1_000.0, 1_004.0, 1_008.0] {
            activity.record(at: start.addingTimeInterval(offset), cpu: 5, memory: 40, pressure: .normal,
                            diskReadBytesPerSec: high)
        }

        let episode = try XCTUnwrap(activity.episodes(at: start.addingTimeInterval(1_008)).first)
        XCTAssertEqual(episode.maxDiskReadBytesPerSec, high)
    }

    func testRedactedSnapshotRemovesPathsAddressesAndLongFields() {
        let tokenName = ["to", "ken"].joined()
        let tokenValue = ["alpha", "beta", "gamma"].joined(separator: "-")
        let privateKeyName = ["PRI", "VATE_KEY"].joined()
        let privateKeyValue = ["line", "one"].joined(separator: "-")
        let pemBegin = ["-----BEGIN ", ["PRIVATE", "KEY"].joined(separator: " "), "-----"].joined()
        let pemEnd = ["-----END ", ["PRIVATE", "KEY"].joined(separator: " "), "-----"].joined()
        let pem = [pemBegin, "body-", tokenValue, pemEnd].joined(separator: "\n")
        let authorization = ["Authorization", ":\nBearer ", tokenValue].joined()
        let cookie = ["Cookie", ":\nsession=", tokenValue].joined()
        let env = "\(privateKeyName)=\(privateKeyValue)"
        let query = "\(tokenName)=\(tokenValue)"
        let input = RecentActivity.SnapshotInput(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            appVersion: "1.2.3",
            systemSummary: "macOS /Users/alice/Private /private/var/tmp/snapshot 192.168.1.9 [2001:db8::7] [::1]:8080",
            anomalies: [
                "https://example.com/private/diagnostic?\(query)",
                [authorization, cookie, env, pem].joined(separator: "\n")
            ],
            topProcesses: [.init(name: "/Users/alice/bin/tool", cpuPercent: 99.95)],
            startupIssueCount: 1,
            listeningPortCount: 2,
            largeLogCount: 3,
            batterySummary: String(repeating: "界", count: 500)
        )
        let summary = RecentActivity.redactedDiagnosticSummary(input)
        XCTAssertFalse(summary.contains("/Users/alice"))
        XCTAssertFalse(summary.contains("/private/var"))
        XCTAssertFalse(summary.contains("192.168.1.9"))
        XCTAssertFalse(summary.contains("2001:db8::7"))
        XCTAssertFalse(summary.contains("::1"))
        XCTAssertFalse(summary.contains("https://"))
        XCTAssertFalse(summary.contains(tokenValue))
        XCTAssertFalse(summary.contains(privateKeyName))
        XCTAssertFalse(summary.contains("PRIVATE KEY"))
        XCTAssertFalse(summary.contains(String(repeating: "界", count: 500)))
        XCTAssertTrue(summary.contains("界"))
        XCTAssertLessThan(summary.count, 4_000)
    }
}
