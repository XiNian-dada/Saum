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
