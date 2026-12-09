import XCTest
@testable import SaumCore

final class NotchSystemEventQueueTests: XCTestCase {
    func testLatestEventOfEachKindReplacesEarlierEntry() {
        var queue = NotchSystemEventQueue()
        queue.enqueue(.network, priority: 20)
        queue.enqueue(.network, priority: 40)
        queue.enqueue(.battery, priority: 80)

        XCTAssertEqual(queue.popNext(), .battery)
        XCTAssertEqual(queue.popNext(), .network)
        XCTAssertNil(queue.popNext())
    }

    func testPriorityThenFIFOOrder() {
        var queue = NotchSystemEventQueue()
        queue.enqueue(.network, priority: 20)
        queue.enqueue(.privacy, priority: 30)
        queue.enqueue(.bluetooth, priority: 30)

        XCTAssertEqual(queue.popNext(), .privacy)
        XCTAssertEqual(queue.popNext(), .bluetooth)
        XCTAssertEqual(queue.popNext(), .network)
    }

    func testLowBatteryEventRemainsQueued() {
        var queue = NotchSystemEventQueue()
        queue.enqueue(.battery, priority: 100)
        for kind in NotchSystemEventQueue.Kind.allCases where kind != .battery {
            queue.enqueue(kind, priority: 1)
        }

        var delivered: [NotchSystemEventQueue.Kind] = []
        while let next = queue.popNext() {
            delivered.append(next)
        }
        XCTAssertTrue(delivered.contains(.battery))
        XCTAssertTrue(delivered.contains(.lowBattery))
        XCTAssertTrue(delivered.contains(.criticalBattery))
    }
}
