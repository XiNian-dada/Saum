import XCTest
import os
@testable import SaumCore

final class ProcessTreeTests: XCTestCase {
    func testExactPIDSearchFindsProcessBeyondRowLimitWithoutTextMatches() {
        let fixture = """
          101     1   501  99.0 200000 10:00 /bin/echo 102
          102     1   501   0.0   1000 05:00 /bin/sleep 10
        """
        let entries = ProcessMonitor.parsePSOutput(fixture, currentUID: 501, sustainedByPID: [:])
        let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)
        for isTreeMode in [true, false] {
            let display = ProcessDisplayDeriver.derive(
                isTreeMode: isTreeMode, sortByCPU: true, query: "pid:102",
                roots: tree.roots, flatEntries: entries, ancestorChainByPID: tree.ancestorChainByPID,
                expandedPIDs: [], inspectedPID: 102, runawayThresholdSeconds: 180, language: .en,
                maxTreeRoots: 1, maxTreeVisibleRows: 1, maxFlatRows: 1
            )
            XCTAssertEqual(display.rows.map(\.id), [102])
            XCTAssertEqual(display.matchedCount, 1)
            XCTAssertEqual(display.inspectedEntry?.pid, 102)
        }
    }

    func testTerminationRejectsProcessThatExitedDuringConfirmation() throws {
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/bin/sleep")
        fixture.arguments = ["30"]
        try fixture.run()
        defer { if fixture.isRunning { fixture.terminate() } }
        let target = try XCTUnwrap(SystemActions.processTerminationTarget(pid: fixture.processIdentifier, name: "sleep"))
        fixture.terminate()
        fixture.waitUntilExit()
        guard case .failure(.processError) = SystemActions.terminateUserProcess(target, language: .en) else {
            return XCTFail("An exited process cannot be a confirmed termination target")
        }
    }

    func testGracefulTerminationEscalatesToForceKillWhenSIGTERMIsIgnored() throws {
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/bin/sh")
        fixture.arguments = ["-c", "trap '' TERM; sleep 30"]
        try fixture.run()
        let pid = fixture.processIdentifier
        defer {
            if fixture.isRunning {
                kill(pid, SIGKILL)
                fixture.waitUntilExit()
            }
        }

        // Wait briefly for `/bin/sh` to install the SIGTERM trap before testing escalation.
        Thread.sleep(forTimeInterval: 0.15)

        let target = try XCTUnwrap(SystemActions.processTerminationTarget(pid: pid, name: "sh"))
        XCTAssertFalse(target.isGUIApplication)

        guard case .success(.sigterm) = SystemActions.requestGracefulTermination(target, language: .en) else {
            return XCTFail("Expected CLI process graceful termination to use SIGTERM")
        }

        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(SystemActions.isProcessStillRunning(target), "Process ignoring SIGTERM should remain alive")

        guard case .success = SystemActions.forceTerminateUserProcess(target, language: .en) else {
            return XCTFail("Expected SIGKILL to force-terminate stubborn process")
        }
        fixture.waitUntilExit()

        XCTAssertFalse(SystemActions.isProcessStillRunning(target))
        guard case .failure(.processError) = SystemActions.forceTerminateUserProcess(target, language: .en) else {
            return XCTFail("An exited process must fail identity revalidation before SIGKILL")
        }
    }

    func testIdentityExtractionForRuntimesAndAppHelpers() {
        let nodeCmd = "/opt/homebrew/Cellar/node/23.11.0/bin/node tests/scene.test.mjs"
        let nodeId = ProcessMonitor.extractIdentity(fromCommandLine: nodeCmd)
        XCTAssertEqual(nodeId.name, "node")
        XCTAssertNil(nodeId.appGroupName)
        XCTAssertEqual(nodeId.contextDetail, "tests/scene.test.mjs")

        let pyCmd = "/Library/Frameworks/Python.framework/Versions/3.11/Resources/Python.app/Contents/MacOS/Python /Users/bernard/Code/OutlookManager/server.py"
        let pyId = ProcessMonitor.extractIdentity(fromCommandLine: pyCmd)
        XCTAssertEqual(pyId.name, "Python")
        XCTAssertEqual(pyId.appGroupName, "Python")
        XCTAssertEqual(pyId.contextDetail, "OutlookManager/server.py")

        let edgeCmd = "/Applications/Microsoft Edge.app/Contents/Frameworks/Microsoft Edge Framework.framework/Versions/158.0.4370.33/Helpers/Microsoft Edge Helper (Aperitif Renderer).app/Contents/MacOS/Microsoft Edge Helper (Aperitif Renderer) --type=renderer --pdf-upsell-enabled"
        let edgeId = ProcessMonitor.extractIdentity(fromCommandLine: edgeCmd)
        XCTAssertEqual(edgeId.name, "Microsoft Edge Helper (Aperitif Renderer)")
        XCTAssertEqual(edgeId.appGroupName, "Microsoft Edge")
        XCTAssertEqual(edgeId.contextDetail, "Renderer")
    }

    func testProcessTreeAggregationAndReparentedGrouping() {
        let psSample = """
         1781     1   501   2.0 200000 10:00 /Applications/Antigravity.app/Contents/MacOS/Antigravity
         1813  1781   501   1.0 500000 10:00 /Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone
         5656  1813   501   0.0   2000 05:00 zsh -c node --test tests/scene.test.mjs
         5659  5656   501  99.0  30000 05:00 /opt/homebrew/Cellar/node/23.11.0/bin/node tests/scene.test.mjs
         1882     1   501   0.5 300000 10:00 /Applications/ChatGPT.app/Contents/MacOS/ChatGPT
         1902     1   501   0.1  10000 10:00 /Applications/ChatGPT.app/Contents/Frameworks/Codex Framework.framework/Versions/158.0/Helpers/browser_crashpad_handler --ptype=crashpad-handler
        """

        let entries = ProcessMonitor.parsePSOutput(psSample, currentUID: 501, sustainedByPID: [:])
        let built = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)

        XCTAssertEqual(built.roots.count, 2)

        let agyRoot = built.roots[0]
        XCTAssertEqual(agyRoot.entry.pid, 1781)
        XCTAssertEqual(agyRoot.totalProcessCount, 4)
        XCTAssertEqual(agyRoot.totalCPUPercent, 102.0, accuracy: 0.01)
        XCTAssertEqual(agyRoot.totalRSSBytes, (200000 + 500000 + 2000 + 30000) * 1024)

        let chain5659 = built.ancestorChainByPID[5659]?.map(\.pid)
        XCTAssertEqual(chain5659, [1781, 1813, 5656, 5659])

        // Reparented crashpad handler (ppid=1) grouped under ChatGPT (ppid=1)
        let chatRoot = built.roots[1]
        XCTAssertEqual(chatRoot.entry.pid, 1882)
        XCTAssertEqual(chatRoot.totalProcessCount, 2)
        XCTAssertEqual(chatRoot.children.first?.entry.pid, 1902)
    }

    func testCollectAllPIDsRespectsPIDCountAndExpandsWhenBufferFills() {
        let actualPIDs = (1...320).map { pid_t($0 * 3) }
        var callIndex = 0
        var observedByteSizes: [Int32] = []

        let collected = ProcessMonitor.collectAllPIDs { buffer, byteSize in
            callIndex += 1
            if buffer == nil || byteSize == 0 {
                // Report an underestimate (120 PIDs) so initial buffer (184 PIDs) fills completely.
                return 120
            }
            observedByteSizes.append(byteSize)
            let maxPIDSlots = Int(byteSize) / MemoryLayout<pid_t>.stride
            let writeCount = min(maxPIDSlots, actualPIDs.count)
            if let buffer {
                for idx in 0..<writeCount {
                    buffer[idx] = actualPIDs[idx]
                }
            }
            return Int32(writeCount)
        }

        XCTAssertEqual(collected, actualPIDs)
        XCTAssertGreaterThanOrEqual(observedByteSizes.count, 2, "Should retry with larger buffer when initial capacity fills")
        XCTAssertEqual(observedByteSizes.first, Int32((120 + 64) * MemoryLayout<pid_t>.stride))
    }

    func testSameAppGroupMergeIsLinearWhenPrimaryAtTail() {
        let helperCount = 1_000
        var entries: [ProcessEntry] = []
        entries.reserveCapacity(helperCount + 1)
        for i in 0..<helperCount {
            entries.append(
                ProcessEntry(
                    pid: Int32(2000 + i),
                    ppid: 1,
                    uid: 501,
                    cpuPercent: 0.1,
                    rssBytes: 4096,
                    elapsedText: "01:00",
                    name: "MegaApp Helper \(i)",
                    executablePath: "/Applications/MegaApp.app/Contents/Frameworks/Helper.app/Contents/MacOS/MegaApp Helper",
                    appGroupName: "MegaApp",
                    isOwnedByCurrentUser: true,
                    sustainedHighCPUSeconds: 0
                )
            )
        }
        // Put the exact primary binary at the very tail of the 1,000-node group (worst case for old O(K^2)).
        entries.append(
            ProcessEntry(
                pid: 9999,
                ppid: 1,
                uid: 501,
                cpuPercent: 1.5,
                rssBytes: 65536,
                elapsedText: "02:00",
                name: "MegaApp",
                executablePath: "/Applications/MegaApp.app/Contents/MacOS/MegaApp",
                appGroupName: "MegaApp",
                isOwnedByCurrentUser: true,
                sustainedHighCPUSeconds: 0
            )
        )

        let t0 = CFAbsoluteTimeGetCurrent()
        let built = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(built.roots.count, 1)
        XCTAssertEqual(built.roots[0].entry.pid, 9999)
        XCTAssertEqual(built.roots[0].totalProcessCount, helperCount + 1)
        XCTAssertEqual(built.roots[0].children.count, helperCount)
        XCTAssertLessThan(elapsedMs, 150.0, "1,000-sibling merge should be linear (took \(String(format: "%.1f", elapsedMs)) ms)")
    }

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

    func testProcessDisplayDeriverRowEquatableAndFlatModeIndependence() {
        let makeEntry: (Int32, String, Double, UInt64, String) -> ProcessEntry = { pid, name, cpu, rss, etime in
            ProcessEntry(
                pid: pid,
                ppid: 1,
                uid: 501,
                cpuPercent: cpu,
                rssBytes: rss,
                elapsedText: etime,
                name: name,
                executablePath: "/Applications/\(name).app/Contents/MacOS/\(name)",
                commandLine: "/Applications/\(name).app/Contents/MacOS/\(name) --flag",
                appGroupName: name,
                isOwnedByCurrentUser: true,
                sustainedHighCPUSeconds: 0
            )
        }

        let snap1 = [
            makeEntry(101, "Alpha", 1.21, 100 * 1024 * 1024, "05:00"),
            makeEntry(102, "Beta", 0.01, 50 * 1024 * 1024, "12:30")
        ]
        let snap2 = [
            makeEntry(101, "Alpha", 1.24, 100 * 1024 * 1024 + 1024, "05:04"),
            makeEntry(102, "Beta", 0.02, 50 * 1024 * 1024 + 512, "12:34")
        ]

        let tree1 = ProcessTreeBuilder.buildTree(from: snap1, sortByCPU: true)
        let tree2 = ProcessTreeBuilder.buildTree(from: snap2, sortByCPU: true)

        let derived1 = ProcessDisplayDeriver.derive(
            isTreeMode: true,
            sortByCPU: true,
            query: "",
            roots: tree1.roots,
            flatEntries: snap1,
            ancestorChainByPID: tree1.ancestorChainByPID,
            expandedPIDs: [],
            inspectedPID: nil,
            runawayThresholdSeconds: 180,
            language: .en
        )
        let derived2 = ProcessDisplayDeriver.derive(
            isTreeMode: true,
            sortByCPU: true,
            query: "",
            roots: tree2.roots,
            flatEntries: snap2,
            ancestorChainByPID: tree2.ancestorChainByPID,
            expandedPIDs: [],
            inspectedPID: nil,
            runawayThresholdSeconds: 180,
            language: .en
        )

        // Per-second elapsedText changes and sub-0.1% CPU noise must NOT invalidate DerivedProcessRow equality.
        XCTAssertEqual(derived1.rows, derived2.rows)

        // Flat mode computes directly from flatEntries without traversing process tree roots.
        let flatDerived = ProcessDisplayDeriver.derive(
            isTreeMode: false,
            sortByCPU: true,
            query: "beta",
            roots: [],
            flatEntries: snap1,
            ancestorChainByPID: tree1.ancestorChainByPID,
            expandedPIDs: [],
            inspectedPID: nil,
            runawayThresholdSeconds: 180,
            language: .en
        )
        XCTAssertEqual(flatDerived.matchedCount, 1)
        XCTAssertEqual(flatDerived.rows.map(\.id), [102])
    }

    func testLRUCacheEvictsPerItemAndPreservesHotKeys() {
        let cache = LRUCache<Int, String>(capacity: 64)

        // Warm 20 hot keys and 50 cold keys (70 total > 64 capacity).
        for id in 0..<20 {
            cache.set(id, value: "hot-\(id)")
        }
        for id in 20..<70 {
            // Keep touching hot keys between cold insertions so hot keys remain MRU.
            _ = cache.get(id % 20)
            cache.set(id, value: "cold-\(id)")
        }

        XCTAssertEqual(cache.count, 64, "Per-item LRU must remain full at capacity instead of clearing the whole table")
        XCTAssertEqual(cache.evictions, 6)

        // Every hot key must still be cached with 100% hit rate.
        let hitsBefore = cache.hits
        for id in 0..<20 {
            XCTAssertEqual(cache.get(id), "hot-\(id)")
        }
        XCTAssertEqual(cache.hits - hitsBefore, 20)
    }

    func testParseProcArgs2BufferStopsAtArgcAndFallsBackToExecPath() {
        var bytes: [UInt8] = []
        // Little-endian argc = 3
        let argc: Int32 = 3
        withUnsafeBytes(of: argc.littleEndian) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: "/usr/local/bin/node".utf8)
        bytes.append(contentsOf: [0, 0, 0, 0]) // exec_path NUL + alignment padding
        bytes.append(contentsOf: "/usr/local/bin/node".utf8)
        bytes.append(0)
        bytes.append(contentsOf: "--max-old-space-size=4096".utf8)
        bytes.append(0)
        bytes.append(contentsOf: "server.js".utf8)
        bytes.append(0)
        // Trailing envp entry must NEVER be read past argc
        bytes.append(contentsOf: "SECRET_TOKEN=should_not_appear".utf8)
        bytes.append(0)

        let parsed = bytes.withUnsafeBufferPointer { ProcessMonitor.parseProcArgs2Buffer($0) }
        XCTAssertEqual(parsed, "/usr/local/bin/node --max-old-space-size=4096 server.js")

        // argc = 0 falls back to exec_path
        var execOnly: [UInt8] = []
        withUnsafeBytes(of: Int32(0).littleEndian) { execOnly.append(contentsOf: $0) }
        execOnly.append(contentsOf: "/Applications/Test.app/Contents/MacOS/Test".utf8)
        execOnly.append(0)
        let parsedExec = execOnly.withUnsafeBufferPointer { ProcessMonitor.parseProcArgs2Buffer($0) }
        XCTAssertEqual(parsedExec, "/Applications/Test.app/Contents/MacOS/Test")

        // Truncated/negative argc returns nil
        let shortBuf: [UInt8] = [1, 2]
        XCTAssertNil(shortBuf.withUnsafeBufferPointer { ProcessMonitor.parseProcArgs2Buffer($0) })
    }

    func testFormatElapsedTimeMatchesPSEtimeFormat() {
        XCTAssertEqual(ProcessMonitor.formatElapsedTime(startTimeSec: 0, nowSec: 1_700_000_000), "00:00")
        XCTAssertEqual(ProcessMonitor.formatElapsedTime(startTimeSec: 1_000, nowSec: 1_309), "05:09")
        XCTAssertEqual(ProcessMonitor.formatElapsedTime(startTimeSec: 1_000, nowSec: 1_000 + 2 * 3600 + 3 * 60 + 4), "02:03:04")
        XCTAssertEqual(ProcessMonitor.formatElapsedTime(startTimeSec: 1_000, nowSec: 1_000 + 3 * 86_400 + 4 * 3600 + 5 * 60 + 6), "3-04:05:06")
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
            var ri = rusage_info_v6()
            ri.ri_phys_footprint = (pid == 99001) ? 16_000_000 : 32_000_000
            ri.ri_proc_start_abstime = UInt64(pid) * 1_000
            return (0, 0, ri)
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

        // 3. If KERN_PROC_ALL fails (returns nil), falls back cleanly to `/bin/ps`.
        let fallbackOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(8),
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

        // 4. Past systemPSRefreshInterval (+45s), runs periodic compact `/bin/ps` refresh for system metrics.
        let periodicOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(45),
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

        @Sendable func makeRI(pid: Int32, footprint: UInt64, ticks: UInt64) -> rusage_info_v6 {
            var ri = rusage_info_v6()
            ri.ri_phys_footprint = footprint
            ri.ri_user_time = ticks
            ri.ri_proc_start_abstime = UInt64(pid) * 1_000
            return ri
        }

        // 1. Seed cleanly via `/bin/ps` with native rusage baselines for 1001, 1002, 1003.
        let t0 = Date(timeIntervalSince1970: 1_700_000_100)
        _ = await monitor.sampleFullProcessesOutcome(
            now: t0,
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { kinfo },
            pathProvider: { _ in "" },
            rusageProvider: { pid in (0, 0, makeRI(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 100_000)) }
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
                return (0, 0, makeRI(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 200_000))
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
                return (0, 0, makeRI(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 300_000))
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
            rusageProvider: { pid in (0, 0, makeRI(pid: pid, footprint: UInt64(pid) * 10_000, ticks: 500_000)) }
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
