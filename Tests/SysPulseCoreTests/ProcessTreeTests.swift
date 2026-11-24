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
}
