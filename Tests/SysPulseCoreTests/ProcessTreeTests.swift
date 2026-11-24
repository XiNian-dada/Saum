import XCTest
@testable import SysPulseCore

final class ProcessTreeTests: XCTestCase {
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

        final class Counter: @unchecked Sendable {
            var psCalls = 0
            var argsQueriedPIDs: [Int32] = []
        }
        let counter = Counter()

        let seedPS = """
          \(myPID)     1   \(myUID)   1.5  50000 00:10 /Applications/SysPulse.app/Contents/MacOS/SysPulse
             415     1      88  12.0 200000 10:00 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
        """
        let runner: @Sendable ([String], TimeInterval) async -> CommandResult = { args, _ in
            counter.psCalls += 1
            if args.contains("-p") {
                return CommandResult(exitCode: 0, stdout: "", stderr: "", timedOut: false)
            }
            return CommandResult(exitCode: 0, stdout: seedPS, stderr: "", timedOut: false)
        }

        let seedKInfo: [ProcessMonitor.NativeKInfoProc] = [
            .init(pid: myPID, ppid: 1, uid: myUID, startTimeSec: 1_700_000_000, startTimeUsec: 123, comm: "SysPulse"),
            .init(pid: 415, ppid: 1, uid: 88, startTimeSec: 1_699_990_000, startTimeUsec: 456, comm: "WindowServer")
        ]

        // 1. First sample seeds baseline via `/bin/ps`.
        let t0 = Date(timeIntervalSince1970: 1_700_000_100)
        let seedOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0,
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { seedKInfo },
            pathProvider: { pid in
                pid == 415
                    ? "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
                    : "/Applications/SysPulse.app/Contents/MacOS/SysPulse"
            }
        )
        guard case .complete(let seeded) = seedOutcome else { return XCTFail("Expected .complete on seed") }
        XCTAssertEqual(seeded.count, 2)
        XCTAssertEqual(counter.psCalls, 1)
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
                counter.argsQueriedPIDs.append(pid)
                return pid == 99001 ? "/opt/homebrew/bin/node script.mjs" : nil
            },
            pathProvider: { pid in
                switch pid {
                case 99001: return "/opt/homebrew/bin/node"
                case 99002: return "" // Forces fallback to kinfo.comm ("roothelper")
                default: return ""
                }
            }
        )
        guard case .complete(let warmEntries) = warmOutcome else { return XCTFail("Expected .complete on native hot path") }
        let warmBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(warmBackend, .nativeHotPath)
        XCTAssertEqual(counter.psCalls, 1, "Warm native hot path must NOT fork /bin/ps")
        XCTAssertEqual(counter.argsQueriedPIDs, [99001], "Should query KERN_PROCARGS2 ONLY for new/cache-miss user PIDs")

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
            kinfoProvider: { nil }
        )
        guard case .complete = fallbackOutcome else { return XCTFail("Expected .complete on fallback") }
        let fallbackBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(fallbackBackend, .psFallback)
        XCTAssertEqual(counter.psCalls, 2)

        // 4. Past systemPSRefreshInterval (+45s), runs periodic compact `/bin/ps` refresh for system metrics.
        let periodicOutcome = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(45),
            psRunner: runner,
            nativeOverrides: nil,
            kinfoProvider: { seedKInfo }
        )
        guard case .complete = periodicOutcome else { return XCTFail("Expected .complete on periodic refresh") }
        let periodicBackend = await monitor.lastFullSampleBackend
        XCTAssertEqual(periodicBackend, .psPeriodicSystemRefresh)
        XCTAssertEqual(counter.psCalls, 3)
    }
}
