import XCTest
@testable import SysPulseCore

final class AnomalyAndSMCFormatTests: XCTestCase {
    func testSMCStructLayoutIs80Bytes() {
        XCTAssertEqual(SMCClient.structSize, 80)
        XCTAssertEqual(SMCClient.structStride, 80)
    }

    func testSMCFloatAndFPE2Codecs() {
        let m1Bytes: [UInt8] = [0x40, 0xa0, 0xba, 0x44]
        let decoded = SMCClient.decodeFloat(m1Bytes)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded!, 1493.0078, accuracy: 0.01)

        let roundTrip = SMCClient.encodeFloat(decoded!)
        XCTAssertEqual(roundTrip, m1Bytes)
        XCTAssertEqual(SMCClient.decodeFloat(SMCClient.encodeFloat(2500.0))!, 2500.0, accuracy: 0.001)

        let fpe2Bytes = SMCClient.encodeFPE2(2500.0)
        XCTAssertEqual(fpe2Bytes.count, 2)
        let decodedFPE2 = SMCClient.decodeFPE2(fpe2Bytes)
        XCTAssertEqual(decodedFPE2!, 2500.0, accuracy: 0.25)
    }

    func testClampRPMRespectsHardwareBounds() {
        XCTAssertEqual(SMCClient.clampRPM(0, min: 1499, max: 4296), 1499)
        XCTAssertEqual(SMCClient.clampRPM(500, min: 1499, max: 4296), 1499)
        XCTAssertEqual(SMCClient.clampRPM(9000, min: 1499, max: 4296), 4296)
        XCTAssertEqual(SMCClient.clampRPM(3000, min: 1499, max: 4296), 3000)
    }

    func testRunawayCPUTracker() {
        var tracker = RunawayCPUTracker(cpuThresholdPercent: 85.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let d0 = tracker.update(samples: [.init(pid: 5659, name: "node", cpuPercent: 95)], at: t0)
        XCTAssertEqual(d0[5659], 0)

        let d1 = tracker.update(samples: [.init(pid: 5659, name: "node", cpuPercent: 98)], at: t0.addingTimeInterval(120))
        XCTAssertEqual(d1[5659] ?? -1, 120, accuracy: 0.01)

        // Drops below threshold -> resets
        let d2 = tracker.update(samples: [.init(pid: 5659, name: "node", cpuPercent: 10)], at: t0.addingTimeInterval(150))
        XCTAssertNil(d2[5659])

        // Rises again -> starts fresh at 0
        let d3 = tracker.update(samples: [.init(pid: 5659, name: "node", cpuPercent: 92)], at: t0.addingTimeInterval(200))
        XCTAssertEqual(d3[5659], 0)
    }

    func testAnomalyEngineLevels() {
        let healthyVitals = SystemVitals(
            timestamp: Date(),
            cpuTotalPercent: 12,
            cpuUserPercent: 8,
            cpuSystemPercent: 4,
            load1: 1.2,
            load5: 1.4,
            load15: 1.5,
            logicalCores: 10,
            memoryTotalBytes: 32 * 1024 * 1024 * 1024,
            memoryUsedBytes: 14 * 1024 * 1024 * 1024,
            memoryAppBytes: 9 * 1024 * 1024 * 1024,
            memoryWiredBytes: 3 * 1024 * 1024 * 1024,
            memoryCompressedBytes: 2 * 1024 * 1024 * 1024,
            memoryCachedBytes: 6 * 1024 * 1024 * 1024,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            memoryPressure: .normal,
            diskTotalBytes: 460 * 1024 * 1024 * 1024,
            diskFreeBytes: 69 * 1024 * 1024 * 1024,
            diskImportantFreeBytes: 75 * 1024 * 1024 * 1024,
            diskMountPath: "/System/Volumes/Data",
            netRxBytesPerSec: 1024,
            netTxBytesPerSec: 512,
            uptimeSeconds: 1800
        )

        let clean = AnomalyEngine.evaluate(
            vitals: healthyVitals,
            processes: [],
            startupItems: [],
            listeningPorts: [],
            largeLogs: []
        )
        XCTAssertEqual(clean.level, .healthy)
        XCTAssertTrue(clean.anomalies.isEmpty)

        // Warning scenario: exposed port + runaway CPU (200s) + 120MB log
        let warnPort = ListeningPort(
            id: "1",
            command: "Python",
            pid: 812,
            user: "bernard",
            protocolVersion: "IPv4",
            address: "*",
            port: 5001,
            isExposedToNetwork: true,
            isExpectedSystemService: false
        )
        let warnProc = ProcessEntry(
            pid: 5659,
            ppid: 5657,
            uid: 501,
            cpuPercent: 99.3,
            rssBytes: 35 * 1024 * 1024,
            elapsedText: "05:00",
            name: "node",
            executablePath: "/opt/homebrew/bin/node",
            isOwnedByCurrentUser: true,
            sustainedHighCPUSeconds: 200
        )
        let warnLog = LargeLogEntry(
            path: "/Users/bernard/Library/Logs/test.log",
            name: "test.log",
            sizeBytes: 120 * 1024 * 1024,
            modifiedAt: nil
        )

        let warningEval = AnomalyEngine.evaluate(
            vitals: healthyVitals,
            processes: [warnProc],
            startupItems: [],
            listeningPorts: [warnPort],
            largeLogs: [warnLog]
        )
        XCTAssertEqual(warningEval.level, .warning)
        XCTAssertEqual(warningEval.anomalies.count, 3)

        // Critical scenario: crash loop LaunchAgent
        let critStartup = StartupItem(
            id: "loop",
            label: "com.bernard.hymt2-translator",
            scope: .userAgent,
            plistPath: "/Users/bernard/Library/LaunchAgents/com.bernard.hymt2-translator.plist",
            executablePath: "/opt/homebrew/bin/llama-server",
            isLoaded: true,
            isRunning: false,
            pid: nil,
            isDisabled: false,
            lastExitCode: 1,
            runs: 157,
            keepAlive: true,
            runAtLoad: true,
            issue: .crashLoop(runs: 157, exitCode: 1),
            isThirdParty: true
        )
        let critEval = AnomalyEngine.evaluate(
            vitals: healthyVitals,
            processes: [warnProc],
            startupItems: [critStartup],
            listeningPorts: [warnPort],
            largeLogs: [warnLog]
        )
        XCTAssertEqual(critEval.level, .critical)

        // Split telemetry + audit evaluation must match unified evaluation exactly.
        let telemetryOnly = AnomalyEngine.evaluateTelemetryAnomalies(
            vitals: healthyVitals,
            processes: [warnProc]
        )
        let auditOnly = AnomalyEngine.evaluateAuditAnomalies(
            startupItems: [critStartup],
            listeningPorts: [warnPort],
            largeLogs: [warnLog]
        )
        let merged = AnomalyEngine.merge(telemetry: telemetryOnly, audit: auditOnly)
        XCTAssertEqual(merged.level, critEval.level)
        XCTAssertEqual(merged.anomalies, critEval.anomalies)
    }

    func testProcessSnapshotCommitGuardBlocksRaceConditions() {
        var guardState = ProcessSnapshotCommitGuard()

        // 1. Open -> immediately close before full sample finishes: reject commit.
        let closedToken = guardState.beginFullSample()
        XCTAssertFalse(guardState.commitFullSample(token: closedToken, isPopoverOpen: false))

        // 2. Rapidly superseded full sample: older request cannot overwrite newer request.
        let oldReq = guardState.beginFullSample()
        let newReq = guardState.beginFullSample()
        XCTAssertFalse(guardState.commitFullSample(token: oldReq, isPopoverOpen: true))
        XCTAssertTrue(guardState.commitFullSample(token: newReq, isPopoverOpen: true))

        // 3. Rapid sort flip: stale sort rebuild cannot commit after newer sort starts.
        let sortA = guardState.beginSortRebuild()
        let sortB = guardState.beginSortRebuild()
        XCTAssertFalse(guardState.canCommitSortRebuild(token: sortA))
        XCTAssertTrue(guardState.canCommitSortRebuild(token: sortB))

        // 4. Sort rebuild against snapshot N cannot commit after snapshot N+1 arrives.
        let sortOldSnap = guardState.beginSortRebuild()
        let nextSnap = guardState.beginFullSample()
        XCTAssertTrue(guardState.commitFullSample(token: nextSnap, isPopoverOpen: true))
        XCTAssertFalse(guardState.canCommitSortRebuild(token: sortOldSnap))

        // 5. Reclaim invalidates any late-arriving sample or sort task from previous lifecycle epoch.
        let lateSample = guardState.beginFullSample()
        let lateSort = guardState.beginSortRebuild()
        let lateDerive = guardState.beginDisplayDerivation()
        guardState.invalidateOnReclaim()
        XCTAssertFalse(guardState.commitFullSample(token: lateSample, isPopoverOpen: true))
        XCTAssertFalse(guardState.canCommitSortRebuild(token: lateSort))
        XCTAssertFalse(guardState.commitDisplayDerivation(token: lateDerive))
    }

    func testProcessSnapshotCommitGuardBlocksSortAndSearchInterleaving() {
        var guardState = ProcessSnapshotCommitGuard()
        let snap1 = guardState.beginFullSample()
        XCTAssertTrue(guardState.commitFullSample(token: snap1, isPopoverOpen: true, builtSortRevision: guardState.sortRevision))

        // 1. Search started before sort flip cannot commit once sort rebuild starts.
        let searchBeforeSort = guardState.beginDisplayDerivation()
        let sortToken = guardState.beginSortRebuild()
        XCTAssertFalse(guardState.commitDisplayDerivation(token: searchBeforeSort))

        // 2. User changes search query while sort rebuild is in flight:
        //    sort rebuild may commit its sorted tree, but its bundled display (built for older displayInputRevision) must NOT overwrite.
        let searchRev = guardState.noteDisplayInputChanged()
        XCTAssertTrue(guardState.commitSortRebuild(token: sortToken))
        XCTAssertFalse(guardState.canCommitBundledDisplay(displayInputRevision: sortToken.displayInputRevision))
        XCTAssertTrue(guardState.canCommitBundledDisplay(displayInputRevision: searchRev))

        // 3. Fresh derivation on the newly committed sort succeeds and advances committedDisplayInputRevision.
        let freshDerive = guardState.beginDisplayDerivation()
        XCTAssertTrue(guardState.commitDisplayDerivation(token: freshDerive))
        XCTAssertEqual(guardState.committedDisplayInputRevision, searchRev)

        // 4. Derivation started on snapshot N cannot commit after snapshot N+1 arrives.
        let deriveOnSnap1 = guardState.beginDisplayDerivation()
        let snap2 = guardState.beginFullSample()
        XCTAssertTrue(guardState.commitFullSample(token: snap2, isPopoverOpen: true, builtSortRevision: guardState.sortRevision))
        XCTAssertFalse(guardState.commitDisplayDerivation(token: deriveOnSnap1))

        // 5. Derivation started before a newer query/toggle cannot commit after bundled display commits.
        let slowDerive = guardState.beginDisplayDerivation()
        let nextRev = guardState.noteDisplayInputChanged()
        guardState.markBundledDisplayCommitted(displayInputRevision: nextRev)
        XCTAssertFalse(guardState.commitDisplayDerivation(token: slowDerive))
        XCTAssertEqual(guardState.committedDisplayInputRevision, nextRev)
    }

    func testScanCacheCandidatesSupportsCancellationAndHardlinkDeduplication() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("syspulse-cache-test-\(UUID().uuidString)")
        let dirA = root.appendingPathComponent("DirA")
        let dirB = root.appendingPathComponent("DirB")
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let file1 = dirA.appendingPathComponent("blob.bin")
        let link1 = dirA.appendingPathComponent("blob-hardlink.bin")
        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        try payload.write(to: file1)
        try fm.linkItem(at: file1, to: link1)

        let file2 = dirB.appendingPathComponent("other.bin")
        try payload.write(to: file2)

        // Hardlink should only be counted once (not 2x).
        let uncancelled = NetworkLogAuditor.scanCacheCandidates(
            [("DirA", dirA), ("DirB", dirB)],
            minSizeBytes: 1024
        )
        XCTAssertEqual(uncancelled.count, 2)
        let sizeA = try XCTUnwrap(uncancelled.first(where: { $0.name == "DirA" })?.sizeBytes)
        let sizeB = try XCTUnwrap(uncancelled.first(where: { $0.name == "DirB" })?.sizeBytes)
        XCTAssertEqual(sizeA, sizeB, "Hardlink in DirA should be deduplicated to match single file allocation in DirB")

        // Cancellation stops scanning immediately.
        let cancelled = NetworkLogAuditor.scanCacheCandidates(
            [("DirA", dirA), ("DirB", dirB)],
            minSizeBytes: 1024,
            isCancelled: { true }
        )
        XCTAssertTrue(cancelled.isEmpty)
    }
}
