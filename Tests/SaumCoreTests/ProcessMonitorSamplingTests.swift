import Darwin
import XCTest
import os
@testable import SaumCore

enum ProcessTestFixtures {
    static func entry(
        pid: Int32, name: String, cpuPercent: Double = 0, rssBytes: UInt64 = 0, elapsedText: String = "00:00",
        ppid: Int32 = 1, uid: UInt32 = 501, executablePath: String? = nil, commandLine: String? = nil,
        appGroupName: String? = nil, contextDetail: String? = nil, isOwnedByCurrentUser: Bool = true,
        sustainedHighCPUSeconds: TimeInterval = 0, energyImpact: Double? = nil
    ) -> ProcessEntry {
        let path = executablePath ?? "/Applications/\(name).app/Contents/MacOS/\(name)"
        return ProcessEntry(
            pid: pid, ppid: ppid, uid: uid, cpuPercent: cpuPercent, energyImpact: energyImpact, rssBytes: rssBytes,
            elapsedText: elapsedText, name: name, executablePath: path, commandLine: commandLine ?? "",
            appGroupName: appGroupName, contextDetail: contextDetail, isOwnedByCurrentUser: isOwnedByCurrentUser,
            sustainedHighCPUSeconds: sustainedHighCPUSeconds
        )
    }

    static func rusage(pid: Int32, footprint: UInt64, ticks: UInt64 = 0) -> rusage_info_v6 {
        var info = rusage_info_v6()
        info.ri_phys_footprint = footprint
        info.ri_user_time = ticks
        info.ri_proc_start_abstime = UInt64(pid) * 1_000
        return info
    }
}

final class ProcessMonitorSamplingTests: XCTestCase {
    func testLightweightSamplingPrunesExitedProcessesUnderChurn() async throws {
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0)
        let t0 = Date()
        _ = await monitor.sampleLightweightUserProcesses(now: t0)
        let baselineCount = await monitor.cachedIdentityEntryCount()

        // Spawn 4 rounds of short-lived child processes, sample while alive, then let them exit and re-sample.
        for round in 0..<4 {
            var procs: [Process] = []
            for _ in 0..<6 {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sleep")
                p.arguments = ["0.25"]
                try p.run()
                procs.append(p)
            }
            _ = await monitor.sampleLightweightUserProcesses(now: t0.addingTimeInterval(Double(round * 2 + 1)))
            for p in procs {
                p.waitUntilExit()
            }
            _ = await monitor.sampleLightweightUserProcesses(now: t0.addingTimeInterval(Double(round * 2 + 2)))
        }

        let finalCount = await monitor.cachedIdentityEntryCount()
        // Allow normal background OS variance, but confirm 24 exited children did not accumulate permanently.
        XCTAssertLessThan(finalCount - baselineCount, 18, "Identity cache grew unboundedly from \(baselineCount) to \(finalCount)")
    }

    func testFullSamplingUsesEffectiveNativeCPUForRunawayTrackerAndReportsDegradedTimeout() async {
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0)
        let psText = """
          5001     1   501  12.0  50000 05:00 /usr/local/bin/worker-hot
          5002     1   501  95.0  50000 05:00 /usr/local/bin/worker-cool
        """
        let runner: @Sendable ([String], TimeInterval) async -> CommandResult = { _, _ in
            CommandResult(exitCode: 0, stdout: psText, stderr: "", timedOut: false)
        }

        let overrides: [Int32: ProcessMonitor.NativeRusageOverride] = [
            5001: .init(cpuPercent: 96.0, energyImpact: 98.0, footprintBytes: 12_000_000, startAbstime: 1001),
            5002: .init(cpuPercent: 5.0, energyImpact: 5.0, footprintBytes: 8_000_000, startAbstime: 1002)
        ]

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let first = await monitor.sampleFullProcessesOutcome(now: t0, psRunner: runner, nativeOverrides: overrides)
        guard case .complete(let firstEntries) = first else {
            return XCTFail("Expected .complete outcome")
        }
        XCTAssertEqual(firstEntries.first(where: { $0.pid == 5001 })?.cpuPercent, 96.0)
        XCTAssertEqual(firstEntries.first(where: { $0.pid == 5001 })?.sustainedHighCPUSeconds, 0)

        let second = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(200),
            psRunner: runner,
            nativeOverrides: overrides
        )
        guard case .complete(let secondEntries) = second else {
            return XCTFail("Expected .complete outcome")
        }
        let hot = secondEntries.first(where: { $0.pid == 5001 })
        let cool = secondEntries.first(where: { $0.pid == 5002 })
        XCTAssertEqual(hot?.cpuPercent, 96.0)
        XCTAssertEqual(hot?.sustainedHighCPUSeconds ?? -1, 200.0, accuracy: 0.01)
        XCTAssertEqual(cool?.cpuPercent, 5.0)
        XCTAssertEqual(cool?.sustainedHighCPUSeconds ?? -1, 0.0, accuracy: 0.01)

        // Inject a timed-out `/bin/ps` and verify degraded outcome is explicitly surfaced.
        let timeoutRunner: @Sendable ([String], TimeInterval) async -> CommandResult = { _, _ in
            CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: true)
        }
        let degraded = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(210),
            psRunner: timeoutRunner,
            nativeOverrides: overrides
        )
        if case .complete = degraded {
            XCTFail("Expected .degradedLightweight on timed-out /bin/ps")
        }
    }

    func testNativeHotPathEliminatesPSForkAndFallsBackCleanly() async {
        let myPID = getpid()
        let myUID = getuid()
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0, systemPSRefreshInterval: 30.0, enableNativeHotPath: true)

        struct Counter: Sendable {
            var psCalls = 0
            var argsQueriedPIDs: [Int32] = []
        }
        let counter = OSAllocatedUnfairLock(initialState: Counter())

        let seedPS = """
          \(myPID)     1   \(myUID)   1.5  50000 00:10 /Applications/Saum.app/Contents/MacOS/Saum
             415     1      88  12.0 200000 10:00 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
        """
        let runner: @Sendable ([String], TimeInterval) async -> CommandResult = { args, _ in
            counter.withLock { $0.psCalls += 1 }
            if args.contains("-p") {
                return CommandResult(exitCode: 0, stdout: "", stderr: "", timedOut: false)
            }
            return CommandResult(exitCode: 0, stdout: seedPS, stderr: "", timedOut: false)
        }

        let seedKInfo: [ProcessMonitor.NativeKInfoProc] = [
            .init(pid: myPID, ppid: 1, uid: myUID, startTimeSec: 1_700_000_000, startTimeUsec: 123, comm: "Saum"),
            .init(pid: 415, ppid: 1, uid: 88, startTimeSec: 1_699_990_000, startTimeUsec: 456, comm: "WindowServer")
        ]

        let fakeRusage: @Sendable (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6) = { pid in
            let footprint: UInt64 = pid == 99001 ? 16_000_000 : 32_000_000
            return (0, 0, ProcessTestFixtures.rusage(pid: pid, footprint: footprint))
        }

        let seedPathProvider: @Sendable (Int32) -> String = { pid in
            pid == 415
                ? "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
                : "/Applications/Saum.app/Contents/MacOS/Saum"
        }

        // 1. First sample seeds baseline via `/bin/ps`.
        let t0 = Date(timeIntervalSince1970: 1_700_000_100)
        let seedOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0,
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { seedKInfo },
            pathProvider: seedPathProvider,
            rusageProvider: fakeRusage
        )
        guard case .complete(let seeded) = seedOutcome else { return XCTFail("Expected .complete on seed") }
        XCTAssertEqual(seeded.count, 2)
        XCTAssertEqual(counter.withLock { $0.psCalls }, 1)
        let seedBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(seedBackend, .psSeed)

        // 2. Warm tick (+4s) adds a brand-new user process + a brand-new root process with failing args:
        //    must use zero-fork nativeHotPath (psCalls stays 1!) and only query KERN_PROCARGS2 for the new user PID.
        let warmKInfo: [ProcessMonitor.NativeKInfoProc] = seedKInfo + [
            .init(pid: 99001, ppid: myPID, uid: myUID, startTimeSec: 1_700_000_102, startTimeUsec: 0, comm: "node"),
            .init(pid: 99002, ppid: 1, uid: 0, startTimeSec: 1_700_000_103, startTimeUsec: 0, comm: "roothelper")
        ]
        let warmOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(4),
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { warmKInfo },
            argsProvider: { pid in
                counter.withLock { $0.argsQueriedPIDs.append(pid) }
                return pid == 99001 ? "/opt/homebrew/bin/node script.mjs" : nil
            },
            pathProvider: { pid in
                switch pid {
                case 99001: return "/opt/homebrew/bin/node"
                case 99002: return "" // Forces fallback to kinfo.comm ("roothelper")
                default: return ""
                }
            },
            rusageProvider: fakeRusage
        )
        guard case .complete(let warmEntries) = warmOutcome else { return XCTFail("Expected .complete on native hot path") }
        let warmBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(warmBackend, .nativeHotPath)
        XCTAssertEqual(counter.withLock { $0.psCalls }, 1, "Warm native hot path must NOT fork /bin/ps")
        XCTAssertEqual(counter.withLock { $0.argsQueriedPIDs }, [99001], "Should query KERN_PROCARGS2 ONLY for new/cache-miss user PIDs")

        let nodeRow = warmEntries.first(where: { $0.pid == 99001 })
        XCTAssertEqual(nodeRow?.name, "node")
        XCTAssertEqual(nodeRow?.contextDetail, "script.mjs")

        let rootFallbackRow = warmEntries.first(where: { $0.pid == 99002 })
        XCTAssertEqual(rootFallbackRow?.name, "roothelper", "Should fall back to kinfo.comm when proc_pidpath is empty")

        let wsRow = warmEntries.first(where: { $0.pid == 415 })
        XCTAssertEqual(wsRow?.rssBytes, 200_000 * 1024, "Should preserve seeded RSS for unchanged non-user PID")

        // A real idle trim happens after 12s, before the 30s system metrics expire.
        await monitor.trimIdleCaches(now: t0.addingTimeInterval(16))
        let reopened = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(18), psRunner: runner, nativeOverrides: nil,
            kinfoProvider: { seedKInfo }, pathProvider: seedPathProvider, rusageProvider: fakeRusage
        )
        guard case .complete(let rows) = reopened else { return XCTFail("Expected a complete snapshot after trim") }
        XCTAssertEqual(rows.first { $0.pid == 415 }?.rssBytes, 200_000 * 1024)
        let reopenedBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(reopenedBackend, .nativeHotPath)
        XCTAssertEqual(counter.withLock { $0.psCalls }, 1)

        // 3. If KERN_PROC_ALL fails (returns nil), falls back cleanly to `/bin/ps`.
        let fallbackOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(22),
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { nil },
            pathProvider: seedPathProvider,
            rusageProvider: fakeRusage
        )
        guard case .complete = fallbackOutcome else { return XCTFail("Expected .complete on fallback") }
        let fallbackBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(fallbackBackend, .psFallback)
        XCTAssertEqual(counter.withLock { $0.psCalls }, 2)

        // 4. Reclaim after the new baseline expires, then run a periodic system refresh.
        await monitor.trimIdleCaches(now: t0.addingTimeInterval(52))
        let periodicOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(53),
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { seedKInfo },
            pathProvider: seedPathProvider,
            rusageProvider: fakeRusage
        )
        guard case .complete = periodicOutcome else { return XCTFail("Expected .complete on periodic refresh") }
        let periodicBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(periodicBackend, .psPeriodicSystemRefresh)
        XCTAssertEqual(counter.withLock { $0.psCalls }, 3)

        // The same PID and UID with a different birth microsecond must not inherit RSS.
        let reused = ProcessMonitor.NativeKInfoProc(pid: 415, ppid: 1, uid: 88, startTimeSec: 1_699_990_000,
                                                   startTimeUsec: 457, comm: "WindowServer")
        let replaced = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(55), psRunner: runner, nativeOverrides: nil,
            kinfoProvider: { [seedKInfo[0], reused] }, pathProvider: seedPathProvider, rusageProvider: fakeRusage
        )
        guard case .complete(let newRows) = replaced else { return XCTFail("Expected a complete snapshot after PID reuse") }
        XCTAssertEqual(newRows.first { $0.pid == 415 }?.rssBytes, 0)
        XCTAssertEqual(counter.withLock { $0.psCalls }, 3)
    }

    func testTruncatedOrCancelledPSSnapshotDegradesWithoutPoisoningSeed() async {
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0, systemPSRefreshInterval: 30.0, enableNativeHotPath: true)
        let myPID = getpid()
        let myUID = getuid()
        let samplePS = """
          \(myPID)     1   \(myUID)   1.0  20000 00:05 /Applications/Saum.app/Contents/MacOS/Saum
        """
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Truncated `/bin/ps` with exitCode == 0 must degrade and NOT mark full seed complete.
        let truncatedOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0,
            psRunner: { _, _ in
                CommandResult(exitCode: 0, stdout: samplePS, stderr: "", timedOut: false, truncated: true, cancelled: false)
            },
            nativeOverrides: nil,
            kinfoProvider: { nil }
        )
        if case .complete = truncatedOutcome {
            XCTFail("Truncated /bin/ps output must NOT be treated as a complete snapshot")
        }
        let truncBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(truncBackend, .degradedLightweight)

        // 2. Cancelled `/bin/ps` returns empty degraded outcome immediately.
        let cancelledOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(1),
            psRunner: { _, _ in
                CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: false, truncated: false, cancelled: true)
            },
            nativeOverrides: nil,
            kinfoProvider: { nil }
        )
        XCTAssertEqual(cancelledOutcome, .degradedLightweight([]))

        // 3. Empty exit-0 `/bin/ps` must also degrade rather than committing an empty process tree.
        let emptyOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(2),
            psRunner: { _, _ in
                CommandResult(exitCode: 0, stdout: "", stderr: "", timedOut: false, truncated: false, cancelled: false)
            },
            nativeOverrides: nil,
            kinfoProvider: { nil }
        )
        if case .complete = emptyOutcome {
            XCTFail("Empty /bin/ps output must NOT commit .complete([])")
        }

        // 4. Subsequent clean seed must still request full `args=` because earlier truncated seed was rejected.
        let cap = OSAllocatedUnfairLock(initialState: [String]())
        let validSeed = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(3),
            psRunner: { args, _ in
                cap.withLock { $0 = args }
                return CommandResult(exitCode: 0, stdout: samplePS, stderr: "", timedOut: false, truncated: false, cancelled: false)
            },
            nativeOverrides: nil,
            kinfoProvider: { nil }
        )
        guard case .complete(let entries) = validSeed else {
            return XCTFail("Expected clean seed to succeed")
        }
        XCTAssertEqual(entries.count, 1)
        XCTAssertTrue(cap.withLock { $0 }.joined(separator: " ").contains("args="), "Truncated first run must not have marked seed complete")
    }

    func testReadProcessCommandLineGrowsOnDarwinShortBufferAndRejectsTruncatedCeiling() {
        func buildProcArgs2(execPath: String, args: [String], envEntries: [String] = []) -> [UInt8] {
            var bytes: [UInt8] = []
            let argc = Int32(args.count)
            withUnsafeBytes(of: argc.littleEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: execPath.utf8)
            bytes.append(contentsOf: [0, 0, 0, 0])
            for arg in args {
                bytes.append(contentsOf: arg.utf8)
                bytes.append(0)
            }
            for env in envEntries {
                bytes.append(contentsOf: env.utf8)
                bytes.append(0)
            }
            return bytes
        }

        // 1. 24 KB argv payload exceeds initial 16 KB buffer; simulate XNU returning rc=0 with size == buf.count.
        let bigChunk = String(repeating: "X", count: 4_000)
        let largePayload = buildProcArgs2(
            execPath: "/bin/sh",
            args: ["/bin/sh", "-c", "sleep 2", bigChunk, bigChunk, bigChunk, bigChunk, bigChunk, bigChunk, "TAIL_SENTINEL"]
        )
        XCTAssertGreaterThan(largePayload.count, 16_384)

        var fetchCapacities: [Int] = []
        let xnuShortBufferFetcher: (pid_t, inout [UInt8]) -> (rc: Int32, err: Int32, size: Int) = { _, buf in
            fetchCapacities.append(buf.count)
            let copyLen = min(buf.count, largePayload.count)
            for idx in 0..<copyLen { buf[idx] = largePayload[idx] }
            return (0, 0, copyLen)
        }

        var scratch: [UInt8] = []
        let resolved = ProcessMonitor.readProcessCommandLine(
            pid: 1234,
            scratchBuffer: &scratch,
            maxBufferSize: 65_536,
            fetcher: xnuShortBufferFetcher
        )
        XCTAssertEqual(fetchCapacities, [16_384, 65_536], "Should grow buffer when XNU returns rc=0 with truncated full buffer")
        XCTAssertNotNil(resolved)
        XCTAssertTrue(resolved?.hasSuffix("TAIL_SENTINEL") == true)

        // 2. When payload still truncates at maxBufferSize, must return nil instead of parsing partial argv.
        var smallScratch: [UInt8] = []
        let rejected = ProcessMonitor.readProcessCommandLine(
            pid: 1234,
            scratchBuffer: &smallScratch,
            maxBufferSize: 16_384,
            fetcher: xnuShortBufferFetcher
        )
        XCTAssertNil(rejected, "Truncated argv at buffer ceiling must return nil")

        // 3. Even if a filled 16 KB buffer happens to contain >= argc + 1 NUL bytes (simulating XNU's
        //    stack-tail copy on short buffers where prefix bytes are chopped), must NEVER parse a filled buffer:
        //    grow until `size < cap`, and return nil if still filled at `maxBufferSize`.
        let hugeEnv = "HUGE_ENV=" + String(repeating: "E", count: 20_000)
        let fullEnvPayload = buildProcArgs2(
            execPath: "/usr/bin/env",
            args: ["/usr/bin/env", "node", "app.js"],
            envEntries: ["A=1", "B=2", "C=3", hugeEnv]
        )
        XCTAssertGreaterThan(fullEnvPayload.count, 16_384)
        let xnuTailCopyFetcher: (pid_t, inout [UInt8]) -> (rc: Int32, err: Int32, size: Int) = { _, buf in
            if buf.count < fullEnvPayload.count {
                // Simulate XNU copying `[argc]` + tail suffix of size `buf.count - 4` containing NUL-separated env strings!
                for idx in 0..<4 { buf[idx] = fullEnvPayload[idx] }
                let tailStart = fullEnvPayload.count - (buf.count - 4)
                for idx in 4..<buf.count { buf[idx] = fullEnvPayload[tailStart + idx - 4] }
                return (0, 0, buf.count)
            }
            for idx in 0..<fullEnvPayload.count { buf[idx] = fullEnvPayload[idx] }
            return (0, 0, fullEnvPayload.count)
        }

        var envFetchCaps: [Int] = []
        var envScratch: [UInt8] = []
        let envResolved = ProcessMonitor.readProcessCommandLine(
            pid: 1234,
            scratchBuffer: &envScratch,
            maxBufferSize: 65_536
        ) { pid, buf in
            envFetchCaps.append(buf.count)
            return xnuTailCopyFetcher(pid, &buf)
        }
        XCTAssertEqual(envFetchCaps, [16_384, 65_536], "Filled buffer must grow even if suffix contains >= argc+1 NUL bytes")
        XCTAssertEqual(envResolved, "/usr/bin/env node app.js")

        var cappedScratch: [UInt8] = []
        let rejectedAtCap = ProcessMonitor.readProcessCommandLine(
            pid: 1234,
            scratchBuffer: &cappedScratch,
            maxBufferSize: 16_384,
            fetcher: xnuTailCopyFetcher
        )
        XCTAssertNil(rejectedAtCap, "Filled buffer at ceiling must return nil rather than parsing chopped suffix")
    }

    func testPartialNativeRusageFailureFallsBackToPSInsteadOfPublishingZeros() async {
        let myUID = getuid()
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0, systemPSRefreshInterval: 120.0, enableNativeHotPath: true)

        let state = OSAllocatedUnfairLock(initialState: 0)

        let fullPS = """
          1001     1   \(myUID)  12.5  40000 05:00 /usr/local/bin/worker-a
          1002     1   \(myUID)  22.0  80000 05:00 /usr/local/bin/worker-b
          1003     1   \(myUID)  35.0 120000 05:00 /usr/local/bin/worker-c
           415     1      88   5.0 200000 10:00 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
        """
        let compactPS = """
          1001     1   \(myUID)  12.5  40000 05:04
          1002     1   \(myUID)  22.0  80000 05:04
          1003     1   \(myUID)  35.0 120000 05:04
           415     1      88   5.0 200000 10:04
        """
        let runner: @Sendable ([String], TimeInterval) async -> CommandResult = { args, _ in
            state.withLock { $0 += 1 }
            let wantsArgs = args.joined(separator: " ").contains("args=")
            return CommandResult(exitCode: 0, stdout: wantsArgs ? fullPS : compactPS, stderr: "", timedOut: false)
        }

        let kinfo: [ProcessMonitor.NativeKInfoProc] = [
            .init(pid: 1001, ppid: 1, uid: myUID, startTimeSec: 1_700_000_000, startTimeUsec: 1, comm: "worker-a"),
            .init(pid: 1002, ppid: 1, uid: myUID, startTimeSec: 1_700_000_000, startTimeUsec: 2, comm: "worker-b"),
            .init(pid: 1003, ppid: 1, uid: myUID, startTimeSec: 1_700_000_000, startTimeUsec: 3, comm: "worker-c"),
            .init(pid: 415, ppid: 1, uid: 88, startTimeSec: 1_699_990_000, startTimeUsec: 4, comm: "WindowServer")
        ]



        // 1. Seed cleanly via `/bin/ps` with native rusage baselines for 1001, 1002, 1003.
        let t0 = Date(timeIntervalSince1970: 1_700_000_100)
        _ = await monitor.sampleFullProcessesOutcome(
            now: t0,
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { kinfo },
            pathProvider: { _ in "" },
            rusageProvider: { pid in (0, 0, ProcessTestFixtures.rusage(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 100_000)) }
        )
        XCTAssertEqual(state.withLock { $0 }, 1)

        // 2. Partial live failure: 2 of 3 user PIDs succeed (67%), 1 fails with EPERM.
        //    Must fall back to `/bin/ps` rather than publishing worker-c as 0% CPU / 0 B RSS!
        let partialOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(4),
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { kinfo },
            pathProvider: { _ in "" },
            rusageProvider: { pid in
                if pid == 1003 {
                    return (-1, EPERM, rusage_info_v6())
                }
                return (0, 0, ProcessTestFixtures.rusage(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 200_000))
            }
        )
        guard case .complete(let fallbackEntries) = partialOutcome else {
            return XCTFail("Expected .complete via /bin/ps fallback")
        }
        let partialBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(partialBackend, .psFallback)
        XCTAssertEqual(state.withLock { $0 }, 2)
        let workerC = fallbackEntries.first(where: { $0.pid == 1003 })
        XCTAssertEqual(workerC?.cpuPercent, 35.0, "Fallback /bin/ps must supply real CPU instead of 0%")
        XCTAssertEqual(workerC?.rssBytes, 120_000 * 1024, "Fallback /bin/ps must supply real RSS instead of 0 B")

        // 3. Transiently exited user PID (ESRCH) is omitted cleanly without triggering /bin/ps fallback or publishing 0%/0B.
        let esrchOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(8),
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { kinfo },
            pathProvider: { _ in "" },
            rusageProvider: { pid in
                if pid == 1003 {
                    return (-1, ESRCH, rusage_info_v6())
                }
                return (0, 0, ProcessTestFixtures.rusage(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 300_000))
            }
        )
        guard case .complete(let esrchEntries) = esrchOutcome else {
            return XCTFail("Expected .complete via nativeHotPath when dead PID returns ESRCH")
        }
        let esrchBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(esrchBackend, .nativeHotPath)
        XCTAssertEqual(state.withLock { $0 }, 2, "Transient ESRCH should not force /bin/ps fallback")
        XCTAssertNil(esrchEntries.first(where: { $0.pid == 1003 }), "Exited ESRCH process must not be published with 0%/0B")

        // 4. Stale previousRusage delta window (dt > 60s while systemPSRefreshInterval is 120s) falls back to `/bin/ps`.
        let aliveKInfo = kinfo.filter { $0.pid != 1003 }
        let staleDeltaOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(80),
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { aliveKInfo },
            pathProvider: { _ in "" },
            rusageProvider: { pid in (0, 0, ProcessTestFixtures.rusage(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 500_000)) }
        )
        guard case .complete = staleDeltaOutcome else {
            return XCTFail("Expected .complete via /bin/ps fallback on stale delta window")
        }
        let staleBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(staleBackend, .psFallback)
        XCTAssertGreaterThanOrEqual(state.withLock { $0 }, 3)
    }

    func testCancellationDuringChunkedDeltaPSDoesNotMutateCachesOrRunawayTracker() async {
        let myUID = getuid()
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0, systemPSRefreshInterval: 0.0, enableNativeHotPath: false)

        let seedPS = """
          2001     1   \(myUID)  95.0  50000 05:00 /usr/local/bin/hot-worker
        """
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let seedOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0,
            psRunner: { _, _ in
                CommandResult(exitCode: 0, stdout: seedPS, stderr: "", timedOut: false)
            },
            nativeOverrides: [
                2001: .init(cpuPercent: 95.0, energyImpact: 95.0, footprintBytes: 50_000 * 1024, startAbstime: 2001)
            ]
        )
        guard case .complete(let seeded) = seedOutcome else {
            return XCTFail("Expected seed to complete")
        }
        XCTAssertEqual(seeded.count, 1)
        let baselineCacheCount = await monitor.cachedIdentityEntryCount()
        XCTAssertEqual(baselineCacheCount, 1)

        // Build a compact ps snapshot with 160 newly spawned missing PIDs (2 chunks of 80) + existing PID 2001 at 0% CPU.
        // Cancel during chunk 1: chunk 2 must NOT run, identity cache must NOT be overwritten,
        // and PID 2001's active RunawayCPUTracker entry must NOT be reset by the cancelled 0% sample!
        var compactLines = ["  2001     1   \(myUID)   0.0  50000 05:10"]
        for pid in 3000..<3160 {
            compactLines.append("  \(pid)     1   \(myUID)   0.1   1000 00:01")
        }
        let compactPS = compactLines.joined(separator: "\n")

        let counter = OSAllocatedUnfairLock(initialState: 0)

        let cancelledOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(50),
            psRunner: { args, _ in
                if args.contains("-p") {
                    counter.withLock { $0 += 1 }
                    return CommandResult(exitCode: -1, stdout: "", stderr: "", timedOut: false, truncated: false, cancelled: true)
                }
                return CommandResult(exitCode: 0, stdout: compactPS, stderr: "", timedOut: false)
            },
            nativeOverrides: [
                2001: .init(cpuPercent: 0.0, energyImpact: 0.0, footprintBytes: 50_000 * 1024, startAbstime: 2001)
            ]
        )

        XCTAssertEqual(cancelledOutcome, .degradedLightweight([]))
        XCTAssertEqual(counter.withLock { $0 }, 1, "Cancellation on chunk 1 must stop before launching chunk 2")
        let cacheCountAfterCancel = await monitor.cachedIdentityEntryCount()
        XCTAssertEqual(cacheCountAfterCancel, baselineCacheCount, "Cancelled delta ps must not overwrite identity cache")

        // Next clean sample at t0 + 200s must still show 200s continuous runaway duration for PID 2001
        // (proving the cancelled 0% sample never updated RunawayCPUTracker).
        let followUp = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(200),
            psRunner: { _, _ in
                CommandResult(exitCode: 0, stdout: "  2001     1   \(myUID)  95.0  50000 08:20", stderr: "", timedOut: false)
            },
            nativeOverrides: [
                2001: .init(cpuPercent: 95.0, energyImpact: 95.0, footprintBytes: 50_000 * 1024, startAbstime: 2001)
            ]
        )
        guard case .complete(let followEntries) = followUp else {
            return XCTFail("Expected follow-up sample to succeed")
        }
        let hot = followEntries.first(where: { $0.pid == 2001 })
        XCTAssertEqual(hot?.sustainedHighCPUSeconds ?? -1, 200.0, accuracy: 0.01)
    }
}
