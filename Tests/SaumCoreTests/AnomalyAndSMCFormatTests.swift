import XCTest
@testable import SaumCore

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

    func testDiskFullIsCriticalAndUnavailableDiskIsIgnored() {
        let fullDiskVitals = SystemVitals(
            timestamp: Date(), cpuTotalPercent: 0, cpuUserPercent: 0, cpuSystemPercent: 0,
            load1: 0, load5: 0, load15: 0, logicalCores: 8,
            memoryTotalBytes: 16, memoryUsedBytes: 0, memoryAppBytes: 0, memoryWiredBytes: 0,
            memoryCompressedBytes: 0, memoryCachedBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0,
            memoryPressure: .normal, diskTotalBytes: 460 * 1024 * 1024 * 1024, diskFreeBytes: 0,
            diskImportantFreeBytes: 0, diskMountPath: "/", netRxBytesPerSec: 0, netTxBytesPerSec: 0,
            uptimeSeconds: 0
        )
        let fullDisk = AnomalyEngine.evaluate(
            vitals: fullDiskVitals, processes: [], startupItems: [], listeningPorts: [], largeLogs: []
        )
        XCTAssertEqual(fullDisk.level, .critical)
        XCTAssertTrue(fullDisk.anomalies.contains { $0.id == "disk-low" && $0.severity == .critical })

        let unavailableDiskVitals = SystemVitals(
            timestamp: Date(), cpuTotalPercent: 0, cpuUserPercent: 0, cpuSystemPercent: 0,
            load1: 0, load5: 0, load15: 0, logicalCores: 8,
            memoryTotalBytes: 16, memoryUsedBytes: 0, memoryAppBytes: 0, memoryWiredBytes: 0,
            memoryCompressedBytes: 0, memoryCachedBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0,
            memoryPressure: .normal, diskTotalBytes: 0, diskFreeBytes: 0,
            diskImportantFreeBytes: 0, diskMountPath: "/", netRxBytesPerSec: 0, netTxBytesPerSec: 0,
            uptimeSeconds: 0
        )
        let unavailableDisk = AnomalyEngine.evaluate(
            vitals: unavailableDiskVitals, processes: [], startupItems: [], listeningPorts: [], largeLogs: []
        )
        XCTAssertFalse(unavailableDisk.anomalies.contains { $0.id == "disk-low" })
    }

    func testPortAppMuteKeySuppressesAllPortsOfTrustedProgram() {
        let pythonPortA = ListeningPort(
            id: "py-5001",
            command: "Python",
            pid: 812,
            user: "bernard",
            protocolVersion: "IPv4",
            address: "*",
            port: 5001,
            isExpectedSystemService: false
        )
        let pythonPortB = ListeningPort(
            id: "py-8080",
            command: "Python",
            pid: 813,
            user: "bernard",
            protocolVersion: "IPv4",
            address: "0.0.0.0",
            port: 8080,
            isExpectedSystemService: false
        )
        let nodePort = ListeningPort(
            id: "node-3000",
            command: "node",
            pid: 900,
            user: "bernard",
            protocolVersion: "IPv4",
            address: "*",
            port: 3000,
            isExpectedSystemService: false
        )

        let raw = AnomalyEngine.evaluateAuditAnomalies(
            startupItems: [],
            listeningPorts: [pythonPortA, pythonPortB, nodePort],
            largeLogs: []
        )
        XCTAssertEqual(raw.count, 3)

        let appMuteKey = AnomalyEngine.portAppMuteKey(command: "Python")
        XCTAssertEqual(appMuteKey, "port-app:Python")
        XCTAssertEqual(AnomalyEngine.portAppMuteKey(forPortMuteKey: "port:Python:5001"), "port-app:Python")
        XCTAssertNil(AnomalyEngine.portAppMuteKey(forPortMuteKey: "log:/tmp/a.log"))

        let filtered = AnomalyEngine.filter(
            anomalies: raw,
            mutedKeys: [appMuteKey],
            snoozedUntil: [:],
            now: Date()
        )
        XCTAssertEqual(filtered.active.count, 1)
        XCTAssertEqual(filtered.active.first?.muteKey, "port:node:3000")
        XCTAssertEqual(filtered.suppressed.count, 2)
        XCTAssertEqual(filtered.level, .warning)
    }

    func testRestoreListedAlertsKeepsOtherApplicationsAndHiddenRules() {
        var prefs = UserPreferences()
        let deadline = Date().addingTimeInterval(3600)
        prefs.mutedAnomalyKeys = ["port-app:Python", "port-app:node", "port:Python:5001", "port:Python:5002"]
        prefs.snoozedAnomalyUntil = ["port:Python:5001": deadline, "startup:helper": deadline]
        prefs.snoozedAnomalyUntilReboot = ["log:/tmp/a.log": "boot", "cpu:other": "boot"]
        prefs.snoozedAnomalyUntilAC = ["port-app:Python", "cpu:other"]

        AnomalyEngine.restoreAlerts(["port:Python:5001", "log:/tmp/a.log"], in: &prefs)

        XCTAssertEqual(prefs.mutedAnomalyKeys, ["port-app:node", "port:Python:5002"])
        XCTAssertEqual(prefs.snoozedAnomalyUntil, ["startup:helper": deadline])
        XCTAssertEqual(prefs.snoozedAnomalyUntilReboot, ["cpu:other": "boot"])
        XCTAssertEqual(prefs.snoozedAnomalyUntilAC, ["cpu:other"])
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
        let root = fm.temporaryDirectory.appendingPathComponent("saum-cache-test-\(UUID().uuidString)")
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

    func testAnomalyFilterSupportsMutingSnoozingAndExactSeverityCounts() {
        let now = Date(timeIntervalSince1970: 10_000)

        let critStartup = StartupItem(
            id: "loop",
            label: "com.example.loop",
            scope: .userAgent,
            plistPath: "/Users/test/Library/LaunchAgents/com.example.loop.plist",
            executablePath: "/usr/local/bin/broken",
            isLoaded: true,
            isRunning: false,
            pid: nil,
            isDisabled: false,
            lastExitCode: 1,
            runs: 20,
            keepAlive: true,
            runAtLoad: true,
            issue: .crashLoop(runs: 20, exitCode: 1),
            isThirdParty: true
        )
        let portV4 = ListeningPort(
            id: "854-IPv4-*-9020",
            command: "Atoll",
            pid: 854,
            user: "bernard",
            protocolVersion: "IPv4",
            address: "*",
            port: 9020,
            isExpectedSystemService: false
        )
        let portV6 = ListeningPort(
            id: "854-IPv6-*-9020",
            command: "Atoll",
            pid: 854,
            user: "bernard",
            protocolVersion: "IPv6",
            address: "*",
            port: 9020,
            isExpectedSystemService: false
        )
        let swapVitals = SystemVitals(
            timestamp: now,
            cpuTotalPercent: 10,
            cpuUserPercent: 7,
            cpuSystemPercent: 3,
            load1: 1.0,
            load5: 1.0,
            load15: 1.0,
            logicalCores: 10,
            memoryTotalBytes: 32 * 1024 * 1024 * 1024,
            memoryUsedBytes: 20 * 1024 * 1024 * 1024,
            memoryAppBytes: 12 * 1024 * 1024 * 1024,
            memoryWiredBytes: 4 * 1024 * 1024 * 1024,
            memoryCompressedBytes: 4 * 1024 * 1024 * 1024,
            memoryCachedBytes: 4 * 1024 * 1024 * 1024,
            swapUsedBytes: 5 * 1024 * 1024 * 1024,
            swapTotalBytes: 6 * 1024 * 1024 * 1024,
            memoryPressure: .normal,
            diskTotalBytes: 460 * 1024 * 1024 * 1024,
            diskFreeBytes: 100 * 1024 * 1024 * 1024,
            diskImportantFreeBytes: 100 * 1024 * 1024 * 1024,
            diskMountPath: "/System/Volumes/Data",
            netRxBytesPerSec: 0,
            netTxBytesPerSec: 0,
            uptimeSeconds: 3600
        )

        XCTAssertTrue(AnomalyEngine.evaluateTelemetryAnomalies(vitals: swapVitals, processes: []).isEmpty)
        let rising = AnomalyEngine.evaluateTelemetryAnomalies(vitals: swapVitals, processes: [], rapidSwapGrowth: true, language: .zhHans)
        XCTAssertEqual(rising.first?.title, L10n.string("anomaly.swap.growing", language: .zhHans))
        let raw = AnomalyEngine.evaluate(
            vitals: swapVitals,
            rapidSwapGrowth: true,
            processes: [],
            startupItems: [critStartup],
            listeningPorts: [portV4, portV6],
            largeLogs: [],
            language: .zhHans
        )
        XCTAssertEqual(raw.anomalies.count, 4)

        // Unfiltered: exact breakdown is 1 critical + 3 warnings (not 4 critical!).
        let unfiltered = AnomalyEngine.filter(
            anomalies: raw.anomalies,
            mutedKeys: [],
            snoozedUntil: [:],
            now: now
        )
        XCTAssertEqual(unfiltered.level, .critical)
        XCTAssertEqual(unfiltered.criticalCount, 1)
        XCTAssertEqual(unfiltered.warningCount, 3)
        XCTAssertTrue(unfiltered.suppressed.isEmpty)

        // Trusting port Atoll:9020 mutes both IPv4 & IPv6 listeners; muting critical startup downgrades health to .warning.
        let muted = AnomalyEngine.filter(
            anomalies: raw.anomalies,
            mutedKeys: [
                AnomalyEngine.portMuteKey(command: "Atoll", port: 9020),
                AnomalyEngine.startupMuteKey(label: "com.example.loop")
            ],
            snoozedUntil: [:],
            now: now
        )
        XCTAssertEqual(muted.level, .warning)
        XCTAssertEqual(muted.criticalCount, 0)
        XCTAssertEqual(muted.warningCount, 1)
        XCTAssertEqual(muted.active.map(\.muteKey), [AnomalyEngine.memoryMuteKey])
        XCTAssertEqual(muted.suppressed.count, 3)

        // Snoozing mem-pressure for 1 hour clears active alerts to .healthy; once expired it returns.
        let snoozed = AnomalyEngine.filter(
            anomalies: raw.anomalies,
            mutedKeys: [
                AnomalyEngine.portMuteKey(command: "Atoll", port: 9020),
                AnomalyEngine.startupMuteKey(label: "com.example.loop")
            ],
            snoozedUntil: [AnomalyEngine.memoryMuteKey: now.addingTimeInterval(3600)],
            now: now
        )
        XCTAssertEqual(snoozed.level, .healthy)
        XCTAssertTrue(snoozed.active.isEmpty)
        XCTAssertEqual(snoozed.suppressed.count, 4)

        let afterExpiry = AnomalyEngine.filter(
            anomalies: raw.anomalies,
            mutedKeys: [
                AnomalyEngine.portMuteKey(command: "Atoll", port: 9020),
                AnomalyEngine.startupMuteKey(label: "com.example.loop")
            ],
            snoozedUntil: [AnomalyEngine.memoryMuteKey: now.addingTimeInterval(3600)],
            now: now.addingTimeInterval(3601)
        )
        XCTAssertEqual(afterExpiry.level, .warning)
        XCTAssertEqual(afterExpiry.warningCount, 1)
    }

    func testUserPreferencesAlertSuppressionBackwardCompatibility() throws {
        // Legacy JSON without mute/snooze fields decodes cleanly with empty defaults.
        let legacyJSON = #"{"menuBarDotOnly":false,"showMenuBarCPU":true}"#
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.mutedAnomalyKeys, [])
        XCTAssertEqual(decodedLegacy.snoozedAnomalyUntil, [:])

        var prefs = UserPreferences()
        prefs.mutedAnomalyKeys = ["port:Atoll:9020", "startup:com.example.loop"]
        let deadline = Date(timeIntervalSince1970: 1_800_000_000)
        prefs.snoozedAnomalyUntil = ["mem-pressure": deadline]

        let encoded = try JSONEncoder().encode(prefs)
        let roundTrip = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        XCTAssertEqual(roundTrip.mutedAnomalyKeys, prefs.mutedAnomalyKeys)
        XCTAssertEqual(roundTrip.snoozedAnomalyUntil, prefs.snoozedAnomalyUntil)
        XCTAssertEqual(decodedLegacy.snoozedAnomalyUntilReboot, [:])
        XCTAssertEqual(decodedLegacy.snoozedAnomalyUntilAC, [])

        prefs.snoozedAnomalyUntilReboot = ["disk-write-burst": "BOOT-UUID-1"]
        prefs.snoozedAnomalyUntilAC = ["mem-pressure"]
        let encodedMulti = try JSONEncoder().encode(prefs)
        let roundTripMulti = try JSONDecoder().decode(UserPreferences.self, from: encodedMulti)
        XCTAssertEqual(roundTripMulti.snoozedAnomalyUntilReboot, prefs.snoozedAnomalyUntilReboot)
        XCTAssertEqual(roundTripMulti.snoozedAnomalyUntilAC, prefs.snoozedAnomalyUntilAC)
    }

    func testMultiOptionSnoozePresetsAndLifecycleTriggers() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12, minute: 30)))
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 0, minute: 0)))

        XCTAssertEqual(
            AnomalyEngine.snoozeDeadline(for: .oneHour, now: noon, calendar: calendar),
            noon.addingTimeInterval(3600)
        )
        XCTAssertEqual(
            AnomalyEngine.snoozeDeadline(for: .restOfToday, now: noon, calendar: calendar),
            midnight
        )
        XCTAssertNil(AnomalyEngine.snoozeDeadline(for: .untilReboot, now: noon, calendar: calendar))
        XCTAssertNil(AnomalyEngine.snoozeDeadline(for: .untilPluggedIn, now: noon, calendar: calendar))

        let memAnomaly = Anomaly(
            id: "mem-pressure",
            muteKey: AnomalyEngine.memoryMuteKey,
            severity: .warning,
            title: "Memory pressure",
            detail: "Swap used",
            advice: "",
            category: .memory,
            target: .memory
        )

        // Snoozed until reboot suppresses only while boot session matches.
        let rebootSuppressed = AnomalyEngine.filter(
            anomalies: [memAnomaly],
            mutedKeys: [],
            snoozedUntil: [:],
            snoozedUntilReboot: [AnomalyEngine.memoryMuteKey: "boot-A"],
            currentBootSessionID: "boot-A",
            now: noon
        )
        XCTAssertTrue(rebootSuppressed.active.isEmpty)
        XCTAssertEqual(rebootSuppressed.suppressed.count, 1)

        let afterReboot = AnomalyEngine.filter(
            anomalies: [memAnomaly],
            mutedKeys: [],
            snoozedUntil: [:],
            snoozedUntilReboot: [AnomalyEngine.memoryMuteKey: "boot-A"],
            currentBootSessionID: "boot-B",
            now: noon
        )
        XCTAssertEqual(afterReboot.active.count, 1)
        XCTAssertTrue(afterReboot.suppressed.isEmpty)

        // Snoozed until AC suppresses on battery and clears once plugged in.
        let onBattery = AnomalyEngine.filter(
            anomalies: [memAnomaly],
            mutedKeys: [],
            snoozedUntil: [:],
            snoozedUntilAC: [AnomalyEngine.memoryMuteKey],
            isExternalPowerConnected: false,
            now: noon
        )
        XCTAssertTrue(onBattery.active.isEmpty)
        XCTAssertEqual(onBattery.suppressed.count, 1)

        let onAC = AnomalyEngine.filter(
            anomalies: [memAnomaly],
            mutedKeys: [],
            snoozedUntil: [:],
            snoozedUntilAC: [AnomalyEngine.memoryMuteKey],
            isExternalPowerConnected: true,
            now: noon
        )
        XCTAssertEqual(onAC.active.count, 1)
        XCTAssertTrue(onAC.suppressed.isEmpty)
    }

    func testFormatDisplayValuesMatchFormattedPrecision() {
        let gb = UInt64(1024 * 1024 * 1024)
        let mb = UInt64(1024 * 1024)

        // Sub-0.1 GB jitter keeps identical formatted string and identical quantized roll value.
        let memA = UInt64(18.31 * Double(gb))
        let memB = UInt64(18.34 * Double(gb))
        let memC = UInt64(18.36 * Double(gb))
        XCTAssertEqual(SaumFormat.bytes(memA), "18.3 GB")
        XCTAssertEqual(SaumFormat.bytes(memB), "18.3 GB")
        XCTAssertEqual(SaumFormat.bytes(memC), "18.4 GB")
        XCTAssertEqual(SaumFormat.bytesDisplayValue(memA), SaumFormat.bytesDisplayValue(memB))
        XCTAssertLessThan(SaumFormat.bytesDisplayValue(memB), SaumFormat.bytesDisplayValue(memC))

        // Rate quantization stays silent for sub-0.1 MB/s jitter and moves monotonically across units.
        XCTAssertEqual(SaumFormat.rate(2.31 * Double(mb)), "2.3 MB/s")
        XCTAssertEqual(SaumFormat.rate(2.34 * Double(mb)), "2.3 MB/s")
        XCTAssertEqual(
            SaumFormat.rateDisplayValue(2.31 * Double(mb)),
            SaumFormat.rateDisplayValue(2.34 * Double(mb))
        )
        XCTAssertLessThan(SaumFormat.rateDisplayValue(100), SaumFormat.rateDisplayValue(420))
        XCTAssertLessThan(SaumFormat.rateDisplayValue(950 * 1024), SaumFormat.rateDisplayValue(1.1 * Double(mb)))

        // Technical identifiers (ports and PIDs) must never contain locale thousands separators.
        XCTAssertEqual(SaumFormat.endpoint(address: "127.0.0.1", port: 4001), "127.0.0.1:4001")
        XCTAssertEqual(SaumFormat.endpoint(address: "*", port: 65118), "*:65118")
        XCTAssertEqual(SaumFormat.pid(33335), "33335")
    }
}
