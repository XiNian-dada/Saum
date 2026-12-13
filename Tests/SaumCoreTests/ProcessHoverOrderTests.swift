import XCTest
@testable import SaumCore

final class ProcessHoverOrderTests: XCTestCase {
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
