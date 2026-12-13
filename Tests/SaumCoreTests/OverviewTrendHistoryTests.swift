import XCTest
@testable import SaumCore

final class OverviewTrendHistoryTests: XCTestCase {
    func testTrendSamplesRetainTheirRealSampleTimestamp() {
        let first = Date(timeIntervalSince1970: 1_000)
        let sample = TrendSample(timestamp: first, value: 12)
        XCTAssertEqual(sample.timestamp, first)
        XCTAssertEqual(sample.value, 12)
    }

    func testHoverSelectionClampsToRealSampleEndpoints() {
        XCTAssertEqual(TrendHoverSelection.index(at: -10, width: 100, sampleCount: 4), 0)
        XCTAssertEqual(TrendHoverSelection.index(at: 100, width: 100, sampleCount: 4), 3)
        XCTAssertNil(TrendHoverSelection.index(at: 10, width: 0, sampleCount: 4))
    }
}
