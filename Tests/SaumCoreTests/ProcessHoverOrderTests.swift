import XCTest
@testable import SaumCore

final class ProcessHoverOrderTests: XCTestCase {
    func testOverviewKeepsTargetsButUpdatesNumbersAndRejectsReusedPID() {
        func root(_ id: Int32, _ cpu: Double, name: String = "App") -> ProcessNode {
            let entry = ProcessEntry(
                pid: id, ppid: 1, uid: 501, cpuPercent: cpu, rssBytes: 100, elapsedText: "1:00",
                name: name, executablePath: "/bin/\(name)", isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
            )
            return ProcessNode(entry: entry, children: [], totalCPUPercent: cpu, totalRSSBytes: 100, totalProcessCount: 1, ancestorNames: [])
        }
        let slots = OverviewProcessSlot.top(in: [root(2, 80), root(3, 70), root(4, 60), root(5, 50), root(6, 40)])
        let current = [root(6, 95), root(3, 90), root(4, 80, name: "Other"), root(7, 78), root(2, 1)]
        XCTAssertEqual(slots.map(\.id), [2, 3, 4, 5])
        XCTAssertEqual(slots.map { $0.liveNode(in: current)?.totalCPUPercent }, [1, 90, nil, nil])
        XCTAssertEqual(OverviewProcessSlot.top(in: current).map(\.id), [6, 3, 4, 7])
    }

    func testPreservesInitialPIDOrderWhileRowMetricsRemainLive() {
        let entries = makeEntries(cpuFirst: 80, cpuSecond: 20)
        let initial = ProcessDisplayDeriver.derive(
            isTreeMode: false, sortByCPU: true, query: "", roots: [], flatEntries: entries,
            ancestorChainByPID: [:], expandedPIDs: [], inspectedPID: nil,
            runawayThresholdSeconds: 180, language: .en
        )
        let order = ProcessHoverOrder(rows: initial.rows)
        let updatedEntries = makeEntries(cpuFirst: 5, cpuSecond: 95)
        let live = ProcessDisplayDeriver.derive(
            isTreeMode: false, sortByCPU: true, query: "", roots: [], flatEntries: updatedEntries,
            ancestorChainByPID: [:], expandedPIDs: [], inspectedPID: nil,
            runawayThresholdSeconds: 180, language: .en, hoverOrder: order
        )

        XCTAssertEqual(live.rows.map(\.id), [2, 3])
        XCTAssertEqual(live.rows.map(\.cpuText), ["5.0%", "95.0%"])
    }

    func testOrderedNodesAndEntriesRespectLimitAndPreserveUnrankedOrder() {
        let initialEntries: [ProcessEntry] = (0..<600).map { (idx: Int) -> ProcessEntry in
            let cpu = Double(600 - idx)
            let rss = UInt64(600 - idx) * 1024
            return ProcessEntry(
                pid: Int32(1_000 + idx), ppid: 1, uid: 501,
                cpuPercent: cpu, rssBytes: rss, elapsedText: "1:00",
                name: "proc-\(idx)", executablePath: "/bin/proc-\(idx)", commandLine: "proc-\(idx)",
                isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
            )
        }
        let initialTree = ProcessTreeBuilder.buildTree(from: initialEntries, sortByCPU: true)
        let initialDisplay = ProcessDisplayDeriver.derive(
            isTreeMode: true, sortByCPU: true, query: "", roots: initialTree.roots, flatEntries: initialEntries,
            ancestorChainByPID: initialTree.ancestorChainByPID, expandedPIDs: [], inspectedPID: nil,
            runawayThresholdSeconds: 180, language: .en, maxTreeRoots: 50
        )
        let order = ProcessHoverOrder(rows: initialDisplay.rows)

        // Reverse CPU ordering and drop 10 of the previously ranked PIDs so unranked items must backfill.
        let droppedPIDs = Set((1_000..<1_010).map(Int32.init))
        let nextEntries: [ProcessEntry] = (0..<600).compactMap { idx in
            let pid = Int32(1_000 + idx)
            guard !droppedPIDs.contains(pid) else { return nil }
            return ProcessEntry(
                pid: pid, ppid: 1, uid: 501,
                cpuPercent: Double(idx + 1), rssBytes: UInt64(idx + 1) * 1024, elapsedText: "1:04",
                name: "proc-\(idx)", executablePath: "/bin/proc-\(idx)", commandLine: "proc-\(idx)",
                isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
            )
        }
        let nextTree = ProcessTreeBuilder.buildTree(from: nextEntries, sortByCPU: true)
        let fullOrderedNodes = order.orderedNodes(nextTree.roots)
        let limitedNodes = order.orderedNodes(nextTree.roots, limit: 50)
        XCTAssertEqual(limitedNodes.map(\.id), Array(fullOrderedNodes.prefix(50).map(\.id)))
        XCTAssertEqual(Array(limitedNodes.prefix(40).map(\.id)), (1_010..<1_050).map(Int32.init))
        XCTAssertEqual(Array(limitedNodes.dropFirst(40).map(\.id)), Array(nextTree.roots.prefix(10).map(\.id)))

        let sortedFlat = ProcessTreeBuilder.sortFlatEntries(nextEntries, sortByCPU: true)
        let fullOrderedEntries = order.orderedEntries(sortedFlat)
        let limitedEntries = order.orderedEntries(sortedFlat, limit: 60)
        XCTAssertEqual(limitedEntries.map(\.pid), Array(fullOrderedEntries.prefix(60).map(\.pid)))
        XCTAssertTrue(order.orderedNodes(nextTree.roots, limit: 0).isEmpty)
        XCTAssertTrue(order.orderedEntries(sortedFlat, limit: 0).isEmpty)

        let emptyOrder = ProcessHoverOrder(rows: [])
        XCTAssertEqual(emptyOrder.orderedNodes(nextTree.roots, limit: 12).map(\.id), Array(nextTree.roots.prefix(12).map(\.id)))
    }

    func testPresortedFlatModeWithHoverOrderMatchesUnsortedParity() {
        let initial: [ProcessEntry] = (0..<120).map { (idx: Int) -> ProcessEntry in
            let cpu = Double(120 - idx)
            let rss = UInt64(120 - idx) * 4096
            let name = idx.isMultiple(of: 2) ? "worker-\(idx)" : "daemon-\(idx)"
            return ProcessEntry(
                pid: Int32(2_000 + idx), ppid: 1, uid: 501,
                cpuPercent: cpu, rssBytes: rss, elapsedText: "1:00",
                name: name,
                executablePath: "/bin/p\(idx)", commandLine: "p\(idx)",
                isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
            )
        }
        let seedDisplay = ProcessDisplayDeriver.derive(
            isTreeMode: false, sortByCPU: true, query: "", roots: [], flatEntries: initial,
            ancestorChainByPID: [:], expandedPIDs: [], inspectedPID: nil,
            runawayThresholdSeconds: 180, language: .en
        )
        let order = ProcessHoverOrder(rows: seedDisplay.rows)

        let updated: [ProcessEntry] = initial.enumerated().map { idx, entry in
            ProcessEntry(
                pid: entry.pid, ppid: 1, uid: 501,
                cpuPercent: Double((idx * 37) % 100), rssBytes: UInt64((idx * 53) % 1000) * 4096, elapsedText: "1:04",
                name: entry.name, executablePath: entry.executablePath, commandLine: entry.commandLine,
                isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
            )
        }
        let presorted = ProcessTreeBuilder.sortFlatEntries(updated, sortByCPU: true)

        for query in ["", "worker"] {
            let expected = ProcessDisplayDeriver.derive(
                isTreeMode: false, sortByCPU: true, query: query, roots: [],
                flatEntries: updated, flatEntriesArePresorted: false,
                ancestorChainByPID: [:], expandedPIDs: [], inspectedPID: nil,
                runawayThresholdSeconds: 180, language: .en, hoverOrder: order
            )
            let actual = ProcessDisplayDeriver.derive(
                isTreeMode: false, sortByCPU: true, query: query, roots: [],
                flatEntries: presorted, flatEntriesArePresorted: true,
                ancestorChainByPID: [:], expandedPIDs: [], inspectedPID: nil,
                runawayThresholdSeconds: 180, language: .en, hoverOrder: order
            )
            XCTAssertEqual(actual, expected, "Mismatch for flat query '\(query)' with hoverOrder")
        }
    }

    private func makeEntries(cpuFirst: Double, cpuSecond: Double) -> [ProcessEntry] {
        [
            ProcessEntry(
                pid: 2, ppid: 1, uid: 501, cpuPercent: cpuFirst, rssBytes: 100, elapsedText: "1:00",
                name: "First", executablePath: "/bin/first", commandLine: "first",
                isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
            ),
            ProcessEntry(
                pid: 3, ppid: 1, uid: 501, cpuPercent: cpuSecond, rssBytes: 100, elapsedText: "1:00",
                name: "Second", executablePath: "/bin/second", commandLine: "second",
                isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
            )
        ]
    }
}
