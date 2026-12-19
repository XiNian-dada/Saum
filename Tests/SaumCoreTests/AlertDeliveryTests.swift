import XCTest
@testable import SaumCore

final class AlertDeliveryTests: XCTestCase {
    func testEscalationAndIndependentDestinations() {
        let start = Date()
        func alert(_ duration: Double) -> [Anomaly] {
            let process = ProcessEntry(pid: 3, ppid: 1, uid: 501, cpuPercent: 97, rssBytes: 0,
                                       elapsedText: "", name: "helper", executablePath: "", appGroupName: "Editor",
                                       isOwnedByCurrentUser: true, sustainedHighCPUSeconds: duration)
            return AnomalyEngine.evaluateTelemetryAnomalies(vitals: nil, processes: [process])
        }
        var system = AlertDelivery()
        var island = AlertDelivery()
        XCTAssertTrue(system.due(alert(180), now: start).first?.title.contains("Editor") == true)
        XCTAssertTrue(system.due(alert(300), now: start.addingTimeInterval(120)).isEmpty)
        XCTAssertEqual(island.due(alert(300), now: start.addingTimeInterval(120)).count, 1)
        XCTAssertEqual(system.due(alert(600), now: start.addingTimeInterval(420)).first?.severity, .critical)
        XCTAssertTrue(system.due(alert(601), now: start.addingTimeInterval(421)).isEmpty)
        XCTAssertEqual(system.due(alert(1200), now: start.addingTimeInterval(1020)).count, 1)
    }

    func testSwapGrowthRequiresMultipleIncreasesAndExpires() {
        var trend = SwapGrowth()
        let start = Date()
        let mib: UInt64 = 1 << 20
        for (seconds, used) in [(0, 5000), (4, 5600), (8, 5600)] {
            trend.observe(UInt64(used) * mib, at: start.addingTimeInterval(Double(seconds)))
            XCTAssertFalse(trend.isRapid)
        }
        trend.observe(5700 * mib, at: start.addingTimeInterval(12))
        XCTAssertTrue(trend.isRapid)
        trend.observe(5700 * mib, at: start.addingTimeInterval(38))
        XCTAssertFalse(trend.isRapid)
        trend.observe(5000 * mib, at: start.addingTimeInterval(39))
        XCTAssertFalse(trend.isRapid)
    }

    func testCriticalReplacesVisibleWarning() {
        var queue = NotchNotificationQueue()
        for level in [HealthLevel.warning, .critical] {
            XCTAssertTrue(queue.enqueue(.init(id: "same", source: .saum, appName: "Saum", title: "CPU", body: "95%", severity: level)))
        }
        XCTAssertEqual(queue.items.map(\.severity), [.critical])
    }
}
