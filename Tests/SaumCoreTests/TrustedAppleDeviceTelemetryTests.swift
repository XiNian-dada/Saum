import XCTest
@testable import SaumCore

final class TrustedAppleDeviceTelemetryTests: XCTestCase {
    func testEstimatesHealthFromActualAndDesignCapacity() {
        let device = TrustedAppleDeviceTelemetry(
            locationID: 1,
            productType: "iPad8,12",
            name: "iPad Pro",
            rawMaximumCapacityMAh: 8_251,
            designCapacityMAh: 9_633,
            nominalCapacityMAh: 8_383
        )

        XCTAssertEqual(device.healthEstimatePercent, 86)
    }

    func testMissingInvalidAndFullHealthCapacitiesStayWellDefined() {
        let missing = TrustedAppleDeviceTelemetry(locationID: 1, productType: "iPad", name: "iPad")
        XCTAssertNil(missing.healthEstimatePercent)

        let zeroDesign = TrustedAppleDeviceTelemetry(
            locationID: 2,
            productType: "iPad",
            name: "iPad",
            rawMaximumCapacityMAh: 1,
            designCapacityMAh: 0
        )
        XCTAssertNil(zeroDesign.healthEstimatePercent)

        let replacementBattery = TrustedAppleDeviceTelemetry(
            locationID: 3,
            productType: "iPad",
            name: "iPad",
            rawMaximumCapacityMAh: 10_100,
            designCapacityMAh: 10_000
        )
        XCTAssertEqual(replacementBattery.healthEstimatePercent, 100)
    }

    func testReportedBatteryAndStorageValuesAreBounded() {
        let device = TrustedAppleDeviceTelemetry(
            locationID: 1,
            productType: "iPad",
            name: "iPad",
            chargePercent: 140,
            temperatureC: 125,
            storageCapacityBytes: 100,
            storageAvailableBytes: 140
        )

        XCTAssertEqual(device.chargePercent, 100)
        XCTAssertNil(device.temperatureC)
        XCTAssertEqual(device.storageAvailableBytes, 100)
    }
}
