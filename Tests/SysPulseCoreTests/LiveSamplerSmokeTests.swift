import XCTest
@testable import SysPulseCore

final class LiveSamplerSmokeTests: XCTestCase {
    func testVitalsSamplerLive() async throws {
        let sampler = VitalsSampler()
        _ = await sampler.sample()
        try await Task.sleep(for: .milliseconds(120))
        let second = await sampler.sample()

        XCTAssertGreaterThan(second.memoryTotalBytes, 0)
        XCTAssertGreaterThan(second.diskTotalBytes, 0)
        XCTAssertGreaterThanOrEqual(second.cpuTotalPercent, 0)
        XCTAssertLessThanOrEqual(second.cpuTotalPercent, 100)
        XCTAssertGreaterThan(second.uptimeSeconds, 0)
    }

    func testSMCReadFansLive() throws {
        let client = SMCClient()
        let fans = try client.readFans()
        XCTAssertGreaterThanOrEqual(fans.count, 1)
        for fan in fans {
            XCTAssertGreaterThan(fan.minRPM, 0)
            XCTAssertGreaterThan(fan.maxRPM, fan.minRPM)
            XCTAssertGreaterThanOrEqual(fan.actualRPM, 0)
        }
    }

    func testBatteryAndThermalTelemetryLive() throws {
        let client = SMCClient()
        let thermal = client.readThermalAndPower()
        let socTemp = try XCTUnwrap(thermal.socPeakTempC)
        XCTAssertGreaterThan(socTemp, 10)
        XCTAssertLessThan(socTemp, 120)

        let bat = try XCTUnwrap(BatteryMonitor.readTelemetry(smcClient: client))
        XCTAssertTrue(bat.isPresent)
        XCTAssertGreaterThan(bat.designCapacityMah, 0)
        XCTAssertGreaterThan(bat.cycleCount, 0)
        XCTAssertTrue(bat.supportsChargeControl)
    }

    func testScanLargeLogsFiltersByThreshold() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("syspulse-log-test-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let smallFile = tempDir.appendingPathComponent("small.log")
        let bigFile = tempDir.appendingPathComponent("big.log")
        try Data(repeating: 0x41, count: 128).write(to: smallFile)
        try Data(repeating: 0x42, count: 4096).write(to: bigFile)

        let scanned = NetworkLogAuditor.scanLargeLogs(in: tempDir, minSizeBytes: 1024)
        XCTAssertEqual(scanned.count, 1)
        XCTAssertEqual(scanned.first?.name, "big.log")
        XCTAssertEqual(scanned.first?.sizeBytes, 4096)
    }
}
