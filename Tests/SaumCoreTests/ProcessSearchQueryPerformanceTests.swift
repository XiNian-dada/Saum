import Foundation
import XCTest
@testable import SaumCore

final class ProcessSearchQueryPerformanceTests: XCTestCase {
    func testMatchesExpectedASCIIAndPIDQueries() {
        let entry = makeEntry(pid: 1984, name: "WindowServer", commandLine: "/Applications/Chrome.app --type=renderer")
        XCTAssertTrue(ProcessSearchQuery("windowserver").matches(entry))
        XCTAssertTrue(ProcessSearchQuery("--TYPE=Renderer").matches(entry))
        XCTAssertTrue(ProcessSearchQuery("pid:1984").matches(entry))
        XCTAssertTrue(ProcessSearchQuery("PID:1984").matches(entry))
        XCTAssertTrue(ProcessSearchQuery("pid:1234").matches(makeEntry(pid: 1234, name: "worker", commandLine: "worker")))
        XCTAssertTrue(ProcessSearchQuery("98").matches(entry))
        XCTAssertFalse(ProcessSearchQuery("pid:984").matches(entry))
    }

    func testCJKAndBridgedNonContiguousStrings() {
        let cjkEntry = makeEntry(pid: 42, name: "微信", commandLine: "微信")
        XCTAssertTrue(ProcessSearchQuery("微信").matches(cjkEntry))

        let source = NSString(string: "prefix WindowServer suffix")
        let bridged = source.substring(with: NSRange(location: 0, length: source.length))
        let entry = makeEntry(pid: 7, name: bridged, commandLine: bridged)
        XCTAssertEqual(ProcessSearchQuery("windowserver").matches(entry), entry.name.localizedCaseInsensitiveContains("windowserver"))
    }

    func testASCIIQueriesMatchLocalizedCaseInsensitiveContains() {
        let entries = [
            makeEntry(pid: 1984, name: "WindowServer", commandLine: "/usr/libexec/WindowServer --type=renderer"),
            makeEntry(pid: 320, name: "Google Chrome Helper", commandLine: "--type=renderer"),
            makeEntry(pid: 88, name: "Safari", commandLine: "/Applications/Safari.app")
        ]
        for query in ["WindowServer", "--type=renderer", "chrome", "98"] {
            let matcher = ProcessSearchQuery(query)
            for entry in entries {
                let expected = entry.name.localizedCaseInsensitiveContains(query)
                    || (entry.appGroupName?.localizedCaseInsensitiveContains(query) ?? false)
                    || (entry.contextDetail?.localizedCaseInsensitiveContains(query) ?? false)
                    || entry.commandLine.localizedCaseInsensitiveContains(query)
                    || (query.allSatisfy(\.isNumber) && String(entry.pid).contains(query))
                XCTAssertEqual(matcher.matches(entry), expected, "Query \(query) against pid \(entry.pid)")
            }
        }
    }

    func testThousandLongCommandLinesCompleteWithinSanityBudget() {
        let rows = (0..<1_000).map { index in
            makeEntry(pid: Int32(10_000 + index), name: "worker-\(index)",
                      commandLine: String(repeating: "--argument=value ", count: 120) + "--type=renderer")
        }
        let query = ProcessSearchQuery("--type=renderer")
        let start = CFAbsoluteTimeGetCurrent()
        let matches = rows.lazy.filter(query.matches).count
        let elapsedMilliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1_000
        XCTAssertEqual(matches, rows.count)
        XCTAssertLessThan(elapsedMilliseconds, 100, "1,000 rows with 2KB commands took \(elapsedMilliseconds) ms")
    }

    func testCancelledSearchDoesNotReturnPartialDisplayResults() {
        let entry = makeEntry(pid: 42, name: "worker", commandLine: "worker --task=refresh")
        let tree = ProcessTreeBuilder.buildTree(from: [entry], sortByCPU: true)

        for isTreeMode in [true, false] {
            let display = ProcessDisplayDeriver.derive(
                isTreeMode: isTreeMode, sortByCPU: true, query: "worker",
                roots: tree.roots, flatEntries: [entry], ancestorChainByPID: tree.ancestorChainByPID,
                expandedPIDs: [], inspectedPID: nil, runawayThresholdSeconds: 180, language: .en,
                shouldCancel: { true }
            )
            XCTAssertTrue(display.rows.isEmpty)
            XCTAssertEqual(display.matchedCount, 0)
        }
    }

    func testZeroCopyTreeSearchMatchesFilterNodeParity() {
        let psSample = """
          101     1   501   2.0 200000 10:00 /Applications/Browser.app/Contents/MacOS/Browser
          102   101   501  14.0 300000 10:00 /Applications/Browser.app/Contents/Helpers/Browser Helper --type=renderer
          103   102   501   1.0  20000 09:00 /bin/worker /tmp/项目/目标
          104     1   501   0.5  50000 10:00 /Applications/Browser.app/Contents/Frameworks/crashpad_handler --type=crashpad
          201     1   501   8.0 150000 10:00 /Applications/Editor.app/Contents/MacOS/Editor
          202   201   501   3.0  80000 08:00 /usr/local/bin/node helper-server.js
          301     1     0   0.2  10000 10:00 /usr/libexec/system_helper --daemon
          401     1   501   0.1   5000 05:00 /bin/unrelated
        """
        let entries = ProcessMonitor.parsePSOutput(psSample, currentUID: 501, sustainedByPID: [:])
        let tree = ProcessTreeBuilder.buildTree(from: entries, sortByCPU: true)

        let baseline = ProcessDisplayDeriver.derive(
            isTreeMode: true, sortByCPU: true, query: "", roots: tree.roots, flatEntries: entries,
            ancestorChainByPID: tree.ancestorChainByPID, expandedPIDs: [], inspectedPID: nil,
            runawayThresholdSeconds: 180, language: .en
        )
        XCTAssertFalse(baseline.isFiltered)
        let hoverOrder = ProcessHoverOrder(rows: baseline.rows)

        for query in ["renderer", "crashpad", "helper", "目标", "pid:202", "absent"] {
            for useHover in [false, true] {
                let actual = ProcessDisplayDeriver.derive(
                    isTreeMode: true, sortByCPU: true, query: query, roots: tree.roots, flatEntries: entries,
                    ancestorChainByPID: tree.ancestorChainByPID, expandedPIDs: [], inspectedPID: 202,
                    runawayThresholdSeconds: 180, language: .en,
                    maxTreeRoots: 2, maxTreeVisibleRows: 5,
                    hoverOrder: useHover ? hoverOrder : nil
                )
                let referenceRoots = tree.roots.compactMap { ProcessDisplayDeriver.filterNode($0, query: query) }
                let orderedRefRoots = useHover ? hoverOrder.orderedNodes(referenceRoots, limit: 2) : Array(referenceRoots.prefix(2))
                var expectedPIDs: [Int32] = []
                func collect(_ node: ProcessNode) {
                    guard expectedPIDs.count < 5 else { return }
                    expectedPIDs.append(node.entry.pid)
                    let kids = useHover ? hoverOrder.orderedNodes(node.children) : node.children
                    for kid in kids {
                        if expectedPIDs.count >= 5 { break }
                        collect(kid)
                    }
                }
                for root in orderedRefRoots { collect(root) }

                XCTAssertTrue(actual.isFiltered)
                XCTAssertEqual(actual.rows.map(\.id), expectedPIDs, "Tree parity failed for query='\(query)' hover=\(useHover)")
                XCTAssertEqual(actual.totalProcessCount, entries.count)
                if query == "absent" {
                    XCTAssertEqual(actual.matchedCount, 0)
                } else {
                    XCTAssertGreaterThan(actual.matchedCount, 0)
                }
            }
        }
    }

    func testPresortedFlatSearchMatchesUnsortedParityAndSetsIsFiltered() {
        let entries: [ProcessEntry] = (0..<120).map { idx in
            let name = idx < 90 ? "worker-\(idx)" : "helper-\(idx)"
            return ProcessEntry(
                pid: Int32(10_000 + idx), ppid: 1, uid: idx.isMultiple(of: 5) ? 0 : 501,
                cpuPercent: Double((idx * 17) % 100) + Double(idx % 7) * 0.1,
                rssBytes: UInt64((idx * 31) % 500 + 1) * 1_048_576,
                elapsedText: "01:00",
                name: name,
                executablePath: "/usr/local/bin/\(name)",
                commandLine: "/usr/local/bin/\(name) --slot=\(idx)",
                isOwnedByCurrentUser: !idx.isMultiple(of: 5),
                sustainedHighCPUSeconds: 0
            )
        }

        for sortByCPU in [true, false] {
            let presorted = ProcessTreeBuilder.sortFlatEntries(entries, sortByCPU: sortByCPU)
            for query in ["", "worker", "helper-95", "pid:10042", "no-match-xyz"] {
                let expected = ProcessDisplayDeriver.derive(
                    isTreeMode: false, sortByCPU: sortByCPU, query: query, roots: [],
                    flatEntries: entries, flatEntriesArePresorted: false,
                    ancestorChainByPID: [:], expandedPIDs: [], inspectedPID: 10_042,
                    runawayThresholdSeconds: 180, language: .en
                )
                let actual = ProcessDisplayDeriver.derive(
                    isTreeMode: false, sortByCPU: sortByCPU, query: query, roots: [],
                    flatEntries: presorted, flatEntriesArePresorted: true,
                    ancestorChainByPID: [:], expandedPIDs: [], inspectedPID: 10_042,
                    runawayThresholdSeconds: 180, language: .en
                )
                XCTAssertEqual(actual, expected, "Flat parity mismatch sortByCPU=\(sortByCPU) query='\(query)'")
                XCTAssertEqual(actual.isFiltered, !query.isEmpty)
                if query == "worker" {
                    XCTAssertEqual(actual.matchedCount, 90)
                    XCTAssertEqual(actual.rows.count, 60)
                }
            }
        }
    }

    private func makeEntry(pid: Int32, name: String, commandLine: String) -> ProcessEntry {
        ProcessEntry(pid: pid, ppid: 1, uid: 501, cpuPercent: 0, rssBytes: 0, elapsedText: "00:01",
                     name: name, executablePath: commandLine, commandLine: commandLine, isOwnedByCurrentUser: true,
                     sustainedHighCPUSeconds: 0)
    }
}
