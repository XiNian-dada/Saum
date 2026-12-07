import Darwin
import XCTest
@testable import SaumCore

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
        let fans: [FanInfo]
        do {
            fans = try client.readFans()
        } catch SMCError.serviceNotFound, SMCError.openFailed {
            throw XCTSkip("AppleSMC hardware service unavailable on virtualized/headless host")
        } catch SMCError.smcFailure(let key, _, let result) where key == "FNum" && (result == 0x82 || result == 0x84) {
            throw XCTSkip("Host SMC does not expose readable fan count key FNum (result=\(result), virtualized/fanless host)")
        }
        guard !fans.isEmpty else {
            throw XCTSkip("Host reports zero fans (fanless Mac or virtual machine)")
        }
        for fan in fans {
            XCTAssertGreaterThan(fan.minRPM, 0)
            XCTAssertGreaterThan(fan.maxRPM, fan.minRPM)
            XCTAssertGreaterThanOrEqual(fan.actualRPM, 0)
        }
    }

    func testBatteryAndThermalTelemetryLive() throws {
        let client = SMCClient()
        let thermal = client.readThermalAndPower()
        if let socTemp = thermal.socPeakTempC {
            XCTAssertGreaterThan(socTemp, 10)
            XCTAssertLessThan(socTemp, 120)
        }

        guard let bat = BatteryMonitor.readTelemetry(smcClient: client), bat.isPresent else {
            throw XCTSkip("No internal AppleSmartBattery present on desktop/virtualized host")
        }
        XCTAssertGreaterThan(bat.designCapacityMah, 0)
        XCTAssertGreaterThanOrEqual(bat.cycleCount, 0)
    }

    func testScanLargeLogsFiltersByThreshold() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("saum-log-test-\(UUID().uuidString)")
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

    func testLargeLogSnapshotDistinguishesInvalidDirectoryFromEmptyDirectory() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("saum-audit-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let empty = NetworkLogAuditor.scanLargeLogsSnapshot(in: directory)
        XCTAssertTrue(empty.isComplete)
        XCTAssertTrue(empty.entries.isEmpty)
        let invalid = directory.appendingPathComponent("file")
        try Data().write(to: invalid)
        let unreadable = NetworkLogAuditor.scanLargeLogsSnapshot(in: invalid)
        XCTAssertFalse(unreadable.isComplete)
        XCTAssertTrue(unreadable.entries.isEmpty)
    }

    func testListAllPIDsMatchesReadableHostPIDCoverage() throws {
        let byteCapacity = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        XCTAssertGreaterThan(byteCapacity, 0)

        let slotCount = Int(byteCapacity) / MemoryLayout<pid_t>.stride + 128
        var refBuf = [pid_t](repeating: 0, count: slotCount)
        let refBytes = refBuf.withUnsafeMutableBufferPointer { ptr in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, ptr.baseAddress, Int32(slotCount * MemoryLayout<pid_t>.stride))
        }
        let refPIDs = Set(refBuf.prefix(max(0, Int(refBytes) / MemoryLayout<pid_t>.stride)).filter { $0 > 0 })
        let listedPIDs = Set(ProcessMonitor.listAllPIDs().filter { $0 > 0 })

        XCTAssertTrue(listedPIDs.contains(getpid()))

        let readableRef = refPIDs.filter { pid in
            var ri = rusage_info_v6()
            return withUnsafeMutablePointer(to: &ri) { ptr in
                proc_pid_rusage(pid, RUSAGE_INFO_V6, UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)) == 0
            }
        }
        guard !readableRef.isEmpty else {
            throw XCTSkip("No readable process rusage samples in current sandbox")
        }

        let covered = readableRef.intersection(listedPIDs).count
        let coverageRatio = Double(covered) / Double(readableRef.count)
        XCTAssertGreaterThanOrEqual(coverageRatio, 0.95, "Expected >=95% readable PID coverage, got \(covered)/\(readableRef.count)")
    }

    func testVitalsSamplerDoesNotAccumulateMachHostPortRefs() async {
        let sampler = VitalsSampler()
        _ = await sampler.sample(includeThermalPower: false, lightweightClosedMode: true)

        let probePort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, probePort) }

        var refsBefore: mach_port_urefs_t = 0
        XCTAssertEqual(mach_port_get_refs(mach_task_self_, probePort, MACH_PORT_RIGHT_SEND, &refsBefore), KERN_SUCCESS)

        for _ in 0..<32 {
            _ = await sampler.sample(includeThermalPower: false, lightweightClosedMode: true)
        }

        var refsAfter: mach_port_urefs_t = 0
        XCTAssertEqual(mach_port_get_refs(mach_task_self_, probePort, MACH_PORT_RIGHT_SEND, &refsAfter), KERN_SUCCESS)
        XCTAssertEqual(refsAfter, refsBefore, "Mach host port send-right urefs should remain constant across samples")
    }

    func testNativeFullProcessHotPathMatchesLiveHostCoverageAndTree() async throws {
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0, systemPSRefreshInterval: 30.0, enableNativeHotPath: true)
        let t0 = Date()
        let seedOutcome = await monitor.sampleFullProcessesOutcome(now: t0)
        guard case .complete(let seeded) = seedOutcome else {
            return XCTFail("Expected .complete seed snapshot")
        }
        XCTAssertGreaterThan(seeded.count, 50)
        let seedBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(seedBackend, .psSeed)

        try await Task.sleep(for: .milliseconds(250))
        let warmOutcome = await monitor.sampleFullProcessesOutcome(now: t0.addingTimeInterval(2.0))
        guard case .complete(let nativeEntries) = warmOutcome else {
            return XCTFail("Expected .complete native snapshot")
        }
        let warmBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(warmBackend, .nativeHotPath)

        // Verify live PID parity against KERN_PROC_ALL and presence of current test host process with real memory/path.
        let ownPID = getpid()
        let selfEntry = try XCTUnwrap(nativeEntries.first(where: { $0.pid == ownPID }))
        XCTAssertGreaterThan(selfEntry.rssBytes, 0)
        XCTAssertFalse(selfEntry.executablePath.isEmpty)
        XCTAssertFalse(selfEntry.commandLine.isEmpty)

        let ratio = Double(nativeEntries.count) / Double(max(1, seeded.count))
        XCTAssertGreaterThanOrEqual(ratio, 0.90, "Native hot path count \(nativeEntries.count) diverged from ps seed \(seeded.count)")

        let built = ProcessTreeBuilder.buildTree(from: nativeEntries, sortByCPU: true)
        XCTAssertFalse(built.roots.isEmpty)
    }

    func testReadProcessCommandLineLiveGrowsBeyondInitial16KBBufferOnXNU() throws {
        let bigArg = String(repeating: "Z", count: 4_000)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c", "sleep 2; true", "saum_sh",
            bigArg, bigArg, bigArg, bigArg, bigArg, bigArg,
            "__SAUM_TAIL_SENTINEL__"
        ]
        try proc.run()
        defer {
            if proc.isRunning { proc.terminate() }
            proc.waitUntilExit()
        }
        usleep(120_000)

        var scratch: [UInt8] = []
        let cmd = ProcessMonitor.readProcessCommandLine(pid: proc.processIdentifier, scratchBuffer: &scratch)
        let resolved = try XCTUnwrap(cmd, "Expected live KERN_PROCARGS2 to grow past 16 KB and parse full command line")
        XCTAssertGreaterThan(scratch.count, 16_384)
        XCTAssertTrue(resolved.contains("__SAUM_TAIL_SENTINEL__"))
    }
}
