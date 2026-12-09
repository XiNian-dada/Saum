import XCTest
@testable import SaumCore

final class OrderedUniqueFIFOTests: XCTestCase {
    func testDuplicateDoesNotChangeEvictionOrder() {
        var values = OrderedUniqueFIFO<String>(capacity: 2)
        XCTAssertNil(values.insert("first"))
        XCTAssertNil(values.insert("second"))
        XCTAssertNil(values.insert("first"))
        XCTAssertEqual(values.insert("third"), "first")
        XCTAssertFalse(values.contains("first"))
        XCTAssertTrue(values.contains("second"))
        XCTAssertTrue(values.contains("third"))
    }

    func testCapacityIsAtLeastOne() {
        var values = OrderedUniqueFIFO<String>(capacity: 0)
        XCTAssertNil(values.insert("first"))
        XCTAssertEqual(values.insert("second"), "first")
    }
}
