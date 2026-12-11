import XCTest
@testable import SaumCore

final class MemoryReclaimTests: XCTestCase {
    func testBreakdownPreservesBytesAndNormalRatios() {
        let breakdown = MemoryBreakdown(vitals: makeVitals(
            total: 1_000, used: 600, app: 300, wired: 200, compressed: 100, cached: 250,
            swapUsed: 100, swapTotal: 400, pressure: .warning
        ))
        XCTAssertEqual(breakdown.totalBytes, 1_000)
        XCTAssertEqual(breakdown.usedBytes, 600)
        XCTAssertEqual(breakdown.appBytes, 300)
        XCTAssertEqual(breakdown.wiredBytes, 200)
        XCTAssertEqual(breakdown.compressedBytes, 100)
        XCTAssertEqual(breakdown.cachedBytes, 250)
        XCTAssertEqual(breakdown.freeBytes, 150)
        XCTAssertEqual(breakdown.swapUsedBytes, 100)
        XCTAssertEqual(breakdown.swapTotalBytes, 400)
        XCTAssertEqual(breakdown.pressure, .warning)
        XCTAssertEqual(breakdown.appFraction, 0.3, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.wiredFraction, 0.2, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.compressedFraction, 0.1, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.cachedFraction, 0.25, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.freeFraction, 0.15, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.swapFraction, 0.25, accuracy: 0.000_001)
    }

    func testBreakdownNormalizesOvercommittedComponents() {
        let breakdown = MemoryBreakdown(vitals: makeVitals(total: 100, used: 150, app: 60, wired: 40, compressed: 20, cached: 80))
        XCTAssertEqual(breakdown.freeBytes, 0)
        XCTAssertEqual(breakdown.appFraction, 0.3, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.wiredFraction, 0.2, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.compressedFraction, 0.1, accuracy: 0.000_001)
        XCTAssertEqual(breakdown.cachedFraction, 0.4, accuracy: 0.000_001)
        assertValidFractions(breakdown)
        XCTAssertEqual(breakdown.freeFraction, 0, accuracy: 0.000_001)
    }

    func testBreakdownSaturatesFreeBytesWhenAccountingOverflows() {
        let breakdown = MemoryBreakdown(vitals: makeVitals(
            total: .max, used: .max, app: .max, wired: .max, compressed: .max, cached: .max
        ))
        XCTAssertEqual(breakdown.freeBytes, 0)
        XCTAssertEqual(breakdown.appFraction, 0.25)
        XCTAssertEqual(breakdown.wiredFraction, 0.25)
        XCTAssertEqual(breakdown.compressedFraction, 0.25)
        XCTAssertEqual(breakdown.cachedFraction, 0.25)
        XCTAssertEqual(breakdown.freeFraction, 0)
        assertValidFractions(breakdown)
    }

    func testBreakdownZeroTotalHasZeroMemoryFractions() {
        let breakdown = MemoryBreakdown(vitals: makeVitals(total: 0, used: 100, app: 10, wired: 20, compressed: 30, cached: 40))
        XCTAssertEqual(breakdown.freeBytes, 0)
        XCTAssertEqual(breakdown.appFraction, 0)
        XCTAssertEqual(breakdown.wiredFraction, 0)
        XCTAssertEqual(breakdown.compressedFraction, 0)
        XCTAssertEqual(breakdown.cachedFraction, 0)
        XCTAssertEqual(breakdown.freeFraction, 0)
        XCTAssertEqual(breakdown.swapFraction, 0)
    }

    func testBreakdownHandlesFullyFreeAndExactlyAccountedMemory() {
        let free = MemoryBreakdown(vitals: makeVitals(total: 100, used: 0, app: 0, wired: 0, compressed: 0, cached: 0))
        XCTAssertEqual(free.freeBytes, 100)
        XCTAssertEqual(free.freeFraction, 1)
        let accounted = MemoryBreakdown(vitals: makeVitals(total: 100, used: 75, app: 50, wired: 20, compressed: 5, cached: 25))
        XCTAssertEqual(accounted.freeBytes, 0)
        XCTAssertEqual(accounted.freeFraction, 0)
    }

    func testBreakdownFractionsRemainBoundedForUnevenExtremeComponents() {
        let fixtures: [(UInt64, UInt64, UInt64, UInt64, UInt64)] = [
            (1, .max, 1, 1, 1), (1, 7, 1, 1, 1), (3, 1, 1, 1, 1),
            (.max, .max - 1, 1, 1, 1), (.max, 1, .max, .max / 3, .max / 7)
        ]
        for (total, app, wired, compressed, cached) in fixtures {
            assertValidFractions(MemoryBreakdown(vitals: makeVitals(
                total: total, used: total, app: app, wired: wired, compressed: compressed, cached: cached
            )))
        }
    }

    func testBreakdownClampsSwapAndHandlesZeroSwapCapacity() {
        let overCapacity = MemoryBreakdown(vitals: makeVitals(swapUsed: .max, swapTotal: 1))
        XCTAssertEqual(overCapacity.swapFraction, 1)
        let unavailable = MemoryBreakdown(vitals: makeVitals(swapUsed: 100, swapTotal: 0))
        XCTAssertEqual(unavailable.swapFraction, 0)
    }

    func testBreakdownSignificanceThresholdsAreInclusive() {
        let below = MemoryBreakdown(vitals: makeVitals(cached: 268_435_455, swapUsed: 1_073_741_823))
        XCTAssertFalse(below.hasMeaningfulCache)
        XCTAssertFalse(below.hasSignificantSwap)
        let boundary = MemoryBreakdown(vitals: makeVitals(cached: 268_435_456, swapUsed: 1_073_741_824))
        XCTAssertTrue(boundary.hasMeaningfulCache)
        XCTAssertTrue(boundary.hasSignificantSwap)
    }

    func testPlannerExcludesSelfFrontmostSystemAndOtherUsers() {
        let roots = [
            makeNode(pid: 0), makeNode(pid: 1), makeNode(pid: -1), makeNode(pid: 42), makeNode(pid: 43),
            makeNode(pid: 44, owned: false), makeNode(pid: 45)
        ]
        let result = MemoryReclaimPlanner.candidates(from: roots, currentPID: 42, frontmostPID: 43, appContextByPID: [:])
        XCTAssertEqual(result.map(\.pid), [45])
    }

    func testPlannerExcludesAncestorsContainingSelfOrFrontmostAtAnyDepth() {
        let roots = [
            makeNode(pid: 100, children: [makeNode(pid: 101, children: [makeNode(pid: 42)])]),
            makeNode(pid: 200, children: [makeNode(pid: 201, children: [makeNode(pid: 43)])]),
            makeNode(pid: 300, children: [makeNode(pid: 301)])
        ]
        let contexts = Dictionary(uniqueKeysWithValues: roots.map { ($0.entry.pid, regularApp()) })
        let result = MemoryReclaimPlanner.candidates(from: roots, currentPID: 42, frontmostPID: 43, appContextByPID: contexts)
        XCTAssertEqual(result.map(\.pid), [300])
    }

    func testPlannerExcludesProtectedBundleIdentifiersCaseInsensitively() {
        let identifiers = [
            "com.apple.Finder", "COM.APPLE.DOCK", "com.apple.SystemUIServer", "com.apple.WindowManager",
            "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.loginwindow", "com.apple.spotlight",
            "com.apple.coreservicesuiagent", "com.apple.securityagent", "com.apple.universalcontrol",
            "com.apple.wallpaper.agent", "com.apple.textinputmenuagent", "com.apple.airplayuiagent",
            "COM.APPLE.INPUTMETHOD.SCIM"
        ]
        let roots = identifiers.enumerated().map { makeNode(pid: Int32(100 + $0.offset)) }
        let contexts = Dictionary(uniqueKeysWithValues: identifiers.enumerated().map {
            (Int32(100 + $0.offset), regularApp(bundleIdentifier: $0.element))
        })
        XCTAssertTrue(MemoryReclaimPlanner.candidates(
            from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: contexts
        ).isEmpty)
    }

    func testPlannerExcludesThirdPartyInputMethodsByPathAndBundleID() {
        let roots = [
            makeNode(pid: 201, name: "SogouInput", memory: 512 * 1024 * 1024, path: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput"),
            makeNode(pid: 202, name: "Squirrel", memory: 512 * 1024 * 1024, path: "/Users/test/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"),
            makeNode(pid: 203, name: "WeType", memory: 512 * 1024 * 1024, path: "/Applications/WeType.app/Contents/MacOS/WeType")
        ]
        let contexts: [Int32: MemoryReclaimAppContext] = [
            201: regularApp(bundleIdentifier: "com.sogou.inputmethod.sogou"),
            202: MemoryReclaimAppContext(isRegularApp: false, bundleIdentifier: "im.rime.Squirrel"),
            203: regularApp(bundleIdentifier: "com.tencent.wetype.inputmethod")
        ]
        XCTAssertTrue(MemoryReclaimPlanner.candidates(
            from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: contexts
        ).isEmpty)
    }

    func testLiveMemorySnapshotReadsConsistentCounters() {
        let snapshot = VitalsSampler.sampleMemorySnapshot()
        XCTAssertGreaterThan(snapshot.usedBytes, 0)
    }

    func testPlannerExcludesProtectedProcessNamesWithoutAppContext() {
        let names = [
            "launchd", "WindowServer", "LOGINWINDOW", "Dock", "Finder", "SystemUIServer", "ControlCenter",
            "NotificationCenter", "cfprefsd", "distnoted", "mds", "mds_stores", "kernel_task", "coreaudiod",
            "bluetoothd", "airportd", "UserEventAgent", "trustd", "secd", "securityd", "Siri", "Spotlight", "UniversalControl"
        ]
        let roots = names.enumerated().map { makeNode(pid: Int32(100 + $0.offset), name: $0.element) }
        XCTAssertTrue(MemoryReclaimPlanner.candidates(
            from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: [:]
        ).isEmpty)
    }

    func testPlannerExcludesLargeSystemBackgroundExecutables() {
        let paths = [
            "/System/Library/PrivateFrameworks/daemon", "/usr/libexec/daemon", "/usr/sbin/daemon",
            "/sbin/daemon", "/System/Volumes/Preboot/Cryptexes/OS/daemon"
        ]
        let roots = paths.enumerated().map { makeNode(pid: Int32(100 + $0.offset), path: $0.element) }
        let contexts = [Int32(101): MemoryReclaimAppContext(isRegularApp: false, bundleIdentifier: "com.example.daemon")]
        XCTAssertTrue(MemoryReclaimPlanner.candidates(
            from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: contexts
        ).isEmpty)
    }

    func testPlannerIncludesRegularAppsAtThresholdIncludingSystemSafari() {
        let minimum = MemoryReclaimPlanner.defaultMinAppMemoryBytes
        let roots = [
            makeNode(pid: 100, memory: minimum, path: "/Applications/Editor.app/Contents/MacOS/Editor"),
            makeNode(pid: 101, memory: minimum, path: "/System/Applications/Safari.app/Contents/MacOS/Safari"),
            makeNode(pid: 102, memory: minimum - 1)
        ]
        let contexts = Dictionary(uniqueKeysWithValues: roots.map { ($0.entry.pid, regularApp()) })
        let result = MemoryReclaimPlanner.candidates(from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: contexts)
        XCTAssertEqual(result.map(\.pid), [100, 101])
        XCTAssertTrue(result.allSatisfy(\.isGUIApp))
    }

    func testPlannerIncludesOnlyHeavyNonSystemBackgroundProcesses() {
        let minimum = MemoryReclaimPlanner.defaultMinBackgroundMemoryBytes
        let roots = [
            makeNode(pid: 100, memory: minimum, path: "/opt/homebrew/bin/node"),
            makeNode(pid: 101, memory: minimum - 1),
            makeNode(pid: 102, memory: minimum, path: "/Applications/Worker.app/Contents/MacOS/Worker")
        ]
        let contexts = [Int32(102): MemoryReclaimAppContext(isRegularApp: false, bundleIdentifier: "com.example.worker")]
        let result = MemoryReclaimPlanner.candidates(from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: contexts)
        XCTAssertEqual(result.map(\.pid), [100, 102])
        XCTAssertTrue(result.allSatisfy { !$0.isGUIApp })
        XCTAssertNil(result.first?.bundleIdentifier)
        XCTAssertEqual(result.last?.bundleIdentifier, "com.example.worker")
    }

    func testPlannerUsesAggregatedMemoryAndPreservesCandidateContext() throws {
        let child = makeNode(pid: 101, memory: 32 * 1024 * 1024, detail: "Renderer")
        let root = makeNode(
            pid: 100, name: "Editor Helper", memory: 32 * 1024 * 1024,
            path: "/Applications/Editor.app/Contents/MacOS/Editor", groupName: "Editor", children: [child]
        )
        let candidate = try XCTUnwrap(MemoryReclaimPlanner.candidates(
            from: [root], currentPID: 42, frontmostPID: nil,
            appContextByPID: [100: regularApp(bundleIdentifier: "com.example.editor")]
        ).first)
        XCTAssertEqual(candidate.id, 100)
        XCTAssertEqual(candidate.displayName, "Editor")
        XCTAssertEqual(candidate.executablePath, root.entry.executablePath)
        XCTAssertEqual(candidate.bundleIdentifier, "com.example.editor")
        XCTAssertEqual(candidate.totalMemoryBytes, 64 * 1024 * 1024)
        XCTAssertEqual(candidate.processCount, 2)
        XCTAssertEqual(candidate.contextDetail, "Renderer")
        XCTAssertTrue(candidate.isGUIApp)
        XCTAssertEqual(Set([candidate, candidate]).count, 1)
    }

    func testPlannerPrefersRootContextDetailToChildDetail() {
        let root = makeNode(pid: 100, detail: "Project", children: [makeNode(pid: 101, detail: "Renderer")])
        let result = MemoryReclaimPlanner.candidates(from: [root], currentPID: 42, frontmostPID: nil, appContextByPID: [:])
        XCTAssertEqual(result.first?.contextDetail, "Project")
    }

    func testPlannerSortsByMemoryThenCaseInsensitiveNameThenPIDAndTruncates() {
        let roots = [
            makeNode(pid: 104, name: "zeta", memory: 600_000_000),
            makeNode(pid: 103, name: "alpha", memory: 600_000_000),
            makeNode(pid: 102, name: "ALPHA", memory: 600_000_000),
            makeNode(pid: 105, name: "omega", memory: 900_000_000)
        ]
        let result = MemoryReclaimPlanner.candidates(from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: [:])
        XCTAssertEqual(result.map(\.pid), [105, 102, 103, 104])
        let truncated = MemoryReclaimPlanner.candidates(
            from: Array(roots.reversed()), currentPID: 42, frontmostPID: nil, appContextByPID: [:], maxCount: 3
        )
        XCTAssertEqual(truncated.map(\.pid), [105, 102, 103])
        for maximum in [0, -1, Int.min] {
            XCTAssertTrue(MemoryReclaimPlanner.candidates(
                from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: [:], maxCount: maximum
            ).isEmpty)
        }
    }

    func testPlannerHonorsCustomThresholdsAndDefaultCount() {
        let roots = (100..<112).map { makeNode(pid: Int32($0), memory: UInt64($0)) }
        let contexts = [Int32(100): regularApp(), Int32(101): regularApp()]
        let result = MemoryReclaimPlanner.candidates(
            from: roots, currentPID: 42, frontmostPID: nil, appContextByPID: contexts,
            minAppMemoryBytes: 101, minBackgroundMemoryBytes: 103
        )
        XCTAssertEqual(result.count, MemoryReclaimPlanner.defaultMaxCount)
        XCTAssertEqual(result.map(\.pid), [111, 110, 109, 108, 107, 106, 105, 104, 103, 101])
    }

    func testSnapshotPreservesVitalsAndExplicitCaptureTime() {
        let capturedAt = Date(timeIntervalSince1970: 1_000)
        let snapshot = MemoryReclaimSnapshot(vitals: makeVitals(used: 600, compressed: 100, cached: 200, swapUsed: 300), capturedAt: capturedAt)
        XCTAssertEqual(snapshot, MemoryReclaimSnapshot(
            usedBytes: 600, cachedBytes: 200, compressedBytes: 100, swapUsedBytes: 300, capturedAt: capturedAt
        ))
    }

    func testOutcomeReportsMemoryReductions() {
        let before = MemoryReclaimSnapshot(usedBytes: 900, cachedBytes: 500, compressedBytes: 200, swapUsedBytes: 300)
        let after = MemoryReclaimSnapshot(usedBytes: 600, cachedBytes: 100, compressedBytes: 150, swapUsedBytes: 200)
        let completedAt = Date(timeIntervalSince1970: 2_000)
        let outcome = MemoryReclaimOutcome(kind: .gracefulQuit(requestedCount: 3, exitedCount: 2), before: before, after: after, completedAt: completedAt)
        XCTAssertEqual(outcome.kind, .gracefulQuit(requestedCount: 3, exitedCount: 2))
        XCTAssertEqual(outcome.before, before)
        XCTAssertEqual(outcome.after, after)
        XCTAssertEqual(outcome.completedAt, completedAt)
        XCTAssertEqual(outcome.cachedReleasedBytes, 400)
        XCTAssertEqual(outcome.usedReducedBytes, 300)
        XCTAssertEqual(outcome.swapReducedBytes, 100)
    }

    func testOutcomeSaturatesWhenMemoryRisesConcurrentlyOrIsUnchanged() {
        let before = MemoryReclaimSnapshot(usedBytes: 0, cachedBytes: 0, compressedBytes: 0, swapUsedBytes: 0)
        let after = MemoryReclaimSnapshot(usedBytes: .max, cachedBytes: .max, compressedBytes: .max, swapUsedBytes: .max)
        for snapshot in [before, after] {
            let outcome = MemoryReclaimOutcome(kind: .fileCachePurge, before: before, after: snapshot)
            XCTAssertEqual(outcome.kind, .fileCachePurge)
            XCTAssertEqual(outcome.cachedReleasedBytes, 0)
            XCTAssertEqual(outcome.usedReducedBytes, 0)
            XCTAssertEqual(outcome.swapReducedBytes, 0)
        }
    }

    private func assertValidFractions(_ breakdown: MemoryBreakdown, file: StaticString = #filePath, line: UInt = #line) {
        let fractions = [breakdown.appFraction, breakdown.wiredFraction, breakdown.compressedFraction, breakdown.cachedFraction]
        for fraction in fractions + [breakdown.freeFraction] {
            XCTAssertTrue(fraction.isFinite, file: file, line: line)
            XCTAssertGreaterThanOrEqual(fraction, 0, file: file, line: line)
            XCTAssertLessThanOrEqual(fraction, 1, file: file, line: line)
        }
        let sum = fractions.reduce(0, +)
        XCTAssertLessThanOrEqual(sum, 1, file: file, line: line)
        XCTAssertEqual(breakdown.freeFraction, max(0, 1 - sum), file: file, line: line)
    }

    private func regularApp(bundleIdentifier: String? = "com.example.app") -> MemoryReclaimAppContext {
        MemoryReclaimAppContext(isRegularApp: true, bundleIdentifier: bundleIdentifier)
    }

    private func makeNode(
        pid: Int32,
        name: String = "worker",
        memory: UInt64 = 512 * 1024 * 1024,
        path: String = "/opt/homebrew/bin/node",
        owned: Bool = true,
        groupName: String? = nil,
        detail: String? = nil,
        children: [ProcessNode] = []
    ) -> ProcessNode {
        ProcessNode(
            entry: ProcessEntry(
                pid: pid, ppid: 1, uid: owned ? 501 : 0, cpuPercent: 0, rssBytes: memory, elapsedText: "00:01",
                name: name, executablePath: path, appGroupName: groupName, contextDetail: detail,
                isOwnedByCurrentUser: owned, sustainedHighCPUSeconds: 0
            ),
            children: children,
            totalCPUPercent: 0,
            totalRSSBytes: children.reduce(memory) { $0 + $1.totalRSSBytes },
            totalProcessCount: children.reduce(1) { $0 + $1.totalProcessCount },
            ancestorNames: []
        )
    }

    private func makeVitals(
        total: UInt64 = 1_000,
        used: UInt64 = 600,
        app: UInt64 = 300,
        wired: UInt64 = 200,
        compressed: UInt64 = 100,
        cached: UInt64 = 250,
        swapUsed: UInt64 = 0,
        swapTotal: UInt64 = 0,
        pressure: MemoryPressureLevel = .normal
    ) -> SystemVitals {
        SystemVitals(
            timestamp: Date(timeIntervalSince1970: 0), cpuTotalPercent: 0, cpuUserPercent: 0, cpuSystemPercent: 0,
            load1: 0, load5: 0, load15: 0, logicalCores: 8,
            memoryTotalBytes: total, memoryUsedBytes: used, memoryAppBytes: app, memoryWiredBytes: wired,
            memoryCompressedBytes: compressed, memoryCachedBytes: cached, swapUsedBytes: swapUsed,
            swapTotalBytes: swapTotal, memoryPressure: pressure, diskTotalBytes: 0, diskFreeBytes: 0,
            diskImportantFreeBytes: 0, diskMountPath: "/", netRxBytesPerSec: 0, netTxBytesPerSec: 0, uptimeSeconds: 0
        )
    }
}
