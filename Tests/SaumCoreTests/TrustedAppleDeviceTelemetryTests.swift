import XCTest
@testable import SaumCore

final class TrustedAppleDeviceTelemetryTests: XCTestCase {
    func testCardsDistinguishLocationsAndProductChangesButKeepIdentityOnRefresh() {
        func device(_ port: UInt32, _ product: String, _ charge: Int = 80) -> TrustedAppleDeviceTelemetry {
            .init(locationID: port, productType: product, name: "iPhone", chargePercent: charge)
        }
        let first = device(1, "iPhone17,1")
        XCTAssertNotEqual(first.id, device(2, "iPhone17,1").id)
        XCTAssertNotEqual(first.id, device(1, "iPhone17,2").id)
        XCTAssertEqual(first.id, device(1, "iPhone17,1", 83).id)
    }

    func testProbeDecodeUsesTheSameBoundsAsTheInitializer() throws {
        let data = Data("""
        {"locationID":1,"productType":"iPad","name":"iPad","chargePercent":-7,"cycleCount":-1,
         "temperatureC":128,"storageCapacityBytes":40,"storageAvailableBytes":90,"rawMaximumCapacityMAh":0}
        """.utf8)
        let device = try JSONDecoder().decode(TrustedAppleDeviceTelemetry.self, from: data)
        XCTAssertEqual(device.chargePercent, 0)
        XCTAssertEqual(device.storageAvailableBytes, 40)
        XCTAssertNil(device.cycleCount)
        XCTAssertNil(device.temperatureC)
        XCTAssertNil(device.rawMaximumCapacityMAh)
        let high = TrustedAppleDeviceTelemetry(locationID: 1, productType: "iPhone", name: "iPhone", rawMaximumCapacityMAh: .max, designCapacityMAh: 1)
        XCTAssertEqual(high.healthEstimatePercent, 100)
        XCTAssertEqual(try JSONDecoder().decode(TrustedAppleDeviceTelemetry.self, from: JSONEncoder().encode(high)), high)
    }

    func testOldPreferencesRequireOptInAndRememberTheChoice() throws {
        var prefs = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        XCTAssertFalse(prefs.showTrustedAppleDevices)
        prefs.showTrustedAppleDevices = true
        XCTAssertTrue(try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(prefs)).showTrustedAppleDevices)
    }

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
