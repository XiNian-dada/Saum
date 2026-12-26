import Darwin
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

        let pyCmd = "/Library/Frameworks/Python.framework/Versions/3.11/Resources/Python.app/Contents/MacOS/Python " +
            "/Users/bernard/Code/OutlookManager/server.py"
        let pyId = ProcessMonitor.extractIdentity(fromCommandLine: pyCmd)
        XCTAssertEqual(pyId.name, "Python")
        XCTAssertEqual(pyId.appGroupName, "Python")
        XCTAssertEqual(pyId.contextDetail, "OutlookManager/server.py")

        let edgeCmd = "/Applications/Microsoft Edge.app/Contents/Frameworks/Microsoft Edge Framework.framework/" +
            "Versions/158.0.4370.33/Helpers/Microsoft Edge Helper (Aperitif Renderer).app/" +
            "Contents/MacOS/Microsoft Edge Helper (Aperitif Renderer) --type=renderer --pdf-upsell-enabled"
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
         1902     1   501   0.1  10000 10:00 /Applications/ChatGPT.app/Contents/Frameworks/Codex Framework.framework/Versions/\(
             "158.0/Helpers/browser_crashpad_handler --ptype=crashpad-handler"
         )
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

    func testReparentedAppGroupsKeepUIDBundlePathAndParentIdentity() {
        let roots: [(pid: Int32, helper: Int32, uid: UInt32, path: String)] = [
            (3101, 3102, 501, "/Applications/SharedApp.app"),
            (3201, 3202, 502, "/Applications/SharedApp.app"),
            (3301, 3302, 501, "/Users/test/Applications/SharedApp.app"),
        ]
        var entries = roots.flatMap { group in
            [
                ProcessTestFixtures.entry(
                    pid: group.pid, name: "SharedApp", cpuPercent: 1, uid: group.uid,
                    executablePath: "\(group.path)/Contents/MacOS/SharedApp",
                    commandLine: "\(group.path)/Contents/MacOS/SharedApp", appGroupName: "SharedApp"
                ),
                ProcessTestFixtures.entry(
                    pid: group.helper, name: "SharedApp Helper", cpuPercent: 0.1, uid: group.uid,
                    executablePath: "\(group.path)/Contents/Helpers/SharedApp Helper",
                    commandLine: "\(group.path)/Contents/Helpers/SharedApp Helper", appGroupName: "SharedApp"
                ),
            ]
        }
        for pid in [3401, 3402] {
            entries.append(ProcessTestFixtures.entry(
                pid: Int32(pid), name: "SharedApp", cpuPercent: 0.1, ppid: 77, uid: 501,
                commandLine: "/Applications/SharedApp.app/Contents/MacOS/SharedApp", appGroupName: "SharedApp"
            ))
        }

        let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: false)

        XCTAssertEqual(tree.roots.count, 5)
        for group in roots {
            let root = tree.roots.first { $0.entry.pid == group.pid }
            XCTAssertEqual(root?.totalProcessCount, 2)
            XCTAssertEqual(root?.children.map(\.entry.pid), [group.helper])
        }
        for pid in [3401, 3402] {
            let root = tree.roots.first { $0.entry.pid == pid }
            XCTAssertEqual(root?.totalProcessCount, 1, "non-launchd children must not be merged as reparented helpers")
        }
    }

    func testPSParserRejectsInvalidCPUAndOverflowingRSS() {
        let fixture = """
        301 1 501 nan 4096 10:00 /usr/bin/true
        302 1 501 inf 4096 10:00 /usr/bin/true
        303 1 501 -0.1 4096 10:00 /usr/bin/true
        304 1 501 1.0 18446744073709551615 10:00 /usr/bin/true
        305 1 501 1.0 4096 10:00 /usr/bin/true
        """
        let entries = ProcessMonitor.parsePSOutput(fixture, currentUID: 501, sustainedByPID: [:])
        XCTAssertEqual(entries.map(\.pid), [305])
        XCTAssertEqual(entries.first?.rssBytes, 4_194_304)

        var missingPIDs: [Int32] = []
        let compact = ProcessMonitor.parseCompactPSOutput(
            fixture,
            ownPID: -1,
            knownPathsByPID: [:],
            startAbstimeByPID: [:],
            startTimeByPID: [:],
            cachedIdentityByPID: [:],
            missingPIDs: &missingPIDs
        )
        XCTAssertEqual(compact.map(\.pid), [305])
        XCTAssertEqual(compact.first?.rssBytes, 4_194_304)
        XCTAssertEqual(missingPIDs, [305])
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

    func testProcessDisplayDeriverRowEquatableAndFlatModeIndependence() {
        let makeEntry: (Int32, String, Double, UInt64, String) -> ProcessEntry = { pid, name, cpu, rss, etime in
            ProcessTestFixtures.entry(
                pid: pid, name: name, cpuPercent: cpu, rssBytes: rss, elapsedText: etime,
                commandLine: "/Applications/\(name).app/Contents/MacOS/\(name) --flag", appGroupName: name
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
        XCTAssertEqual(
            ProcessMonitor.formatElapsedTime(
                startTimeSec: 1_000, nowSec: 1_000 + 3 * 86_400 + 4 * 3600 + 5 * 60 + 6
            ),
            "3-04:05:06"
        )
    }

    func testFastFormattersMatchObjCStringFormatByteForByte() {
        let byteSamples: [UInt64] = [
            0, 1, 512, 1_023, 1_024, 1_535, 1_536, 1_537, 2_560, 1_048_575,
            1_048_576, 1_572_864, 2_621_440, 1_073_741_823, 1_073_741_824,
            1_073_741_824 + 53_687_091, 1_073_741_824 + 53_687_092,
            1_342_177_280, 1_610_612_736, 1_879_048_192,
            16 * 1_073_741_824, (1 << 53) - 1, 1 << 53, UInt64.max / 2
        ]
        for count in byteSamples {
            let kb = 1024.0
            let mb = kb * 1024.0
            let gb = mb * 1024.0
            let val = Double(count)
            let reference: String
            if val >= gb {
                reference = String(format: "%.1f GB", val / gb)
            } else if val >= mb {
                reference = String(format: "%.0f MB", val / mb)
            } else if val >= kb {
                reference = String(format: "%.0f KB", val / kb)
            } else {
                reference = "\(count) B"
            }
            XCTAssertEqual(SaumFormat.bytes(count), reference, "Byte format mismatch for \(count)")
        }

        let cpuSamples: [Double] = [
            0.0, -0.0, 0.04, 0.05, 0.06, 0.15, 0.25, 0.35, 0.75, 1.24, 1.25, 1.35,
            12.34, 84.94, 84.95, 84.99, 85.0, 99.94, 99.95, 100.0, 1234.56, -1.25, .infinity, .nan
        ]
        for cpu in cpuSamples {
            let actual = ProcessDisplayFormatting.metrics(cpuPercent: cpu, rssBytes: 4096)
            XCTAssertEqual(actual.cpuText, String(format: "%.1f%%", cpu), "CPU format mismatch for \(cpu)")
            XCTAssertEqual(actual.isHighCPU, cpu >= 85.0)
            XCTAssertEqual(actual.rssText, "4 KB")
        }
    }

    func testNativeHotPathReusesPathProbeTTLWithin60Seconds() async {
        let myPID = getpid()
        let myUID = getuid()
        let monitor = ProcessMonitor(cpuThresholdPercent: 85.0, systemPSRefreshInterval: 120.0, enableNativeHotPath: true)
        let probedPIDs = OSAllocatedUnfairLock(initialState: [Int32]())

        let seedPS = """
          \(myPID)     1   \(myUID)   1.5  50000 00:10 /Applications/Saum.app/Contents/MacOS/Saum
             415     1      88  12.0 200000 10:00 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
        """
        let runner: @Sendable ([String], TimeInterval) async -> CommandResult = { _, _ in
            CommandResult(exitCode: 0, stdout: seedPS, stderr: "", timedOut: false)
        }
        let seedKInfo: [ProcessMonitor.NativeKInfoProc] = [
            .init(pid: myPID, ppid: 1, uid: myUID, startTimeSec: 1_700_000_000, startTimeUsec: 123, comm: "Saum"),
            .init(pid: 415, ppid: 1, uid: 88, startTimeSec: 1_699_990_000, startTimeUsec: 456, comm: "WindowServer")
        ]
        let rusage: @Sendable (Int32) -> (ok: Int32, err: Int32, info: rusage_info_v6) = { pid in
            (0, 0, ProcessTestFixtures.rusage(pid: pid, footprint: 32_000_000))
        }
        let pathProvider: @Sendable (Int32) -> String = { pid in
            probedPIDs.withLock { $0.append(pid) }
            switch pid {
            case 415: return "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
            case 99_001: return "/opt/homebrew/bin/node"
            default: return "/Applications/Saum.app/Contents/MacOS/Saum"
            }
        }

        let t0 = Date(timeIntervalSince1970: 1_700_000_100)
        _ = await monitor.sampleFullProcessesOutcome(
            now: t0, psRunner: runner, nativeOverrides: nil,
            kinfoProvider: { seedKInfo }, pathProvider: pathProvider, rusageProvider: rusage
        )
        probedPIDs.withLock { $0.removeAll() }

        // Warm tick (+4s): unchanged PIDs must reuse 60s TTL cache; only newly spawned PID 99001 probes proc_pidpath.
        let warmKInfo = seedKInfo + [
            .init(pid: 99_001, ppid: myPID, uid: myUID, startTimeSec: 1_700_000_102, startTimeUsec: 0, comm: "node")
        ]
        _ = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(4), psRunner: runner, nativeOverrides: nil,
            kinfoProvider: { warmKInfo }, argsProvider: { _ in "/opt/homebrew/bin/node app.js" },
            pathProvider: pathProvider, rusageProvider: rusage
        )
        let backendWarm = await monitor.lastFullSampleBackend
        XCTAssertEqual(backendWarm, .nativeHotPath)
        XCTAssertEqual(probedPIDs.withLock { $0 }, [99_001])
        probedPIDs.withLock { $0.removeAll() }

        // Expired TTL tick (+61s from seed, +57s from warm): seeded PIDs expire and re-probe while 99001 stays cached.
        _ = await monitor.sampleFullProcessesOutcome(
            now: t0.addingTimeInterval(61), psRunner: runner, nativeOverrides: nil,
            kinfoProvider: { warmKInfo }, argsProvider: { _ in "/opt/homebrew/bin/node app.js" },
            pathProvider: pathProvider, rusageProvider: rusage
        )
        let backendExpired = await monitor.lastFullSampleBackend
        XCTAssertEqual(backendExpired, .nativeHotPath)
        XCTAssertEqual(Set(probedPIDs.withLock { $0 }), Set([myPID, 415]))
    }
}
