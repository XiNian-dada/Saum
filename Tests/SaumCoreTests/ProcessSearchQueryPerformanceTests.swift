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

    private func makeEntry(pid: Int32, name: String, commandLine: String) -> ProcessEntry {
        ProcessEntry(pid: pid, ppid: 1, uid: 501, cpuPercent: 0, rssBytes: 0, elapsedText: "00:01",
                     name: name, executablePath: commandLine, commandLine: commandLine, isOwnedByCurrentUser: true,
                     sustainedHighCPUSeconds: 0)
    }
}
