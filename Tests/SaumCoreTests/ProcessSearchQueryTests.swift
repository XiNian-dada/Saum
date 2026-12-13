import XCTest
@testable import SaumCore

final class ProcessSearchQueryTests: XCTestCase {
    func testTreeSearchMatchesEachEntryOnceAndKeepsMatchingAncestors() {
        let entries = ProcessMonitor.parsePSOutput(
            """
            101     1   501   0.0 20000 10:00 /bin/root
            102   101   501   0.0 10000 09:00 /bin/worker /tmp/项目/目标
            103   102   501   0.0  5000 08:00 /bin/worker-helper
            104     1   501   0.0  4000 07:00 /bin/TARGET
            105     1   501   0.0  3000 06:00 /bin/target-helper target
            """,
            currentUID: 501,
            sustainedByPID: [:]
        )
        let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)

        let localized = ProcessDisplayDeriver.derive(
            isTreeMode: true, sortByCPU: true, query: "目标", roots: tree.roots,
            flatEntries: entries, ancestorChainByPID: tree.ancestorChainByPID,
            expandedPIDs: [], inspectedPID: nil, runawayThresholdSeconds: 180, language: .en
        )
        XCTAssertEqual(localized.matchedCount, 1)
        XCTAssertEqual(localized.rows.map(\.id), [101, 102])

        let pid = ProcessDisplayDeriver.derive(
            isTreeMode: true, sortByCPU: true, query: "PID:104", roots: tree.roots,
            flatEntries: entries, ancestorChainByPID: tree.ancestorChainByPID,
            expandedPIDs: [], inspectedPID: nil, runawayThresholdSeconds: 180, language: .en,
            maxTreeRoots: 1, maxTreeVisibleRows: 1
        )
        XCTAssertEqual(pid.matchedCount, 1)
        XCTAssertEqual(pid.rows.map(\.id), [104])

        let insensitive = ProcessDisplayDeriver.derive(
            isTreeMode: true, sortByCPU: true, query: "target", roots: tree.roots,
            flatEntries: entries, ancestorChainByPID: tree.ancestorChainByPID,
            expandedPIDs: [], inspectedPID: nil, runawayThresholdSeconds: 180, language: .en
        )
        XCTAssertEqual(insensitive.matchedCount, 2)
        XCTAssertEqual(insensitive.rows.map(\.id), [104, 105])

        let truncated = ProcessDisplayDeriver.derive(
            isTreeMode: true, sortByCPU: true, query: "target", roots: tree.roots,
            flatEntries: entries, ancestorChainByPID: tree.ancestorChainByPID,
            expandedPIDs: [], inspectedPID: nil, runawayThresholdSeconds: 180, language: .en,
            maxTreeVisibleRows: 1
        )
        XCTAssertEqual(truncated.matchedCount, 2)
        XCTAssertEqual(truncated.rows.count, 1)

        let missing = ProcessDisplayDeriver.derive(
            isTreeMode: true, sortByCPU: true, query: "absent", roots: tree.roots,
            flatEntries: entries, ancestorChainByPID: tree.ancestorChainByPID,
            expandedPIDs: [], inspectedPID: nil, runawayThresholdSeconds: 180, language: .en
        )
        XCTAssertEqual(missing.matchedCount, 0)
        XCTAssertTrue(missing.rows.isEmpty)
    }
}
