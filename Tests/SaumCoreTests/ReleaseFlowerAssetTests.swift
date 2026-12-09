import XCTest
@testable import SaumCore

final class ReleaseFlowerAssetTests: XCTestCase {
    func testResourceNameNormalizesValidCodenames() {
        XCTAssertEqual(ReleaseFlowerAsset.resourceName(forCodename: "Primrose"), "flower-primrose")
        XCTAssertEqual(ReleaseFlowerAsset.resourceName(forCodename: "Camellia"), "flower-camellia")
        XCTAssertEqual(ReleaseFlowerAsset.resourceName(forCodename: "  Primrose  "), "flower-primrose")
        XCTAssertEqual(ReleaseFlowerAsset.resourceName(forCodename: "Blue Lotus"), "flower-blue-lotus")
    }

    func testResourceNameRejectsEmptyAndUnsafeInputs() {
        XCTAssertNil(ReleaseFlowerAsset.resourceName(forCodename: nil))
        XCTAssertNil(ReleaseFlowerAsset.resourceName(forCodename: ""))
        XCTAssertNil(ReleaseFlowerAsset.resourceName(forCodename: "   "))
        XCTAssertNil(ReleaseFlowerAsset.resourceName(forCodename: "../secret"))
        XCTAssertNil(ReleaseFlowerAsset.resourceName(forCodename: "primrose/../../etc"))
        XCTAssertNil(ReleaseFlowerAsset.resourceName(forCodename: "primrose.svg"))
    }

    func testBundledReleaseFlowersExistAndAreMonochromeTransparentSVGs() throws {
        for codename in ReleaseFlowerAsset.bundledCodenames {
            let url = try XCTUnwrap(
                ReleaseFlowerAsset.resourceURL(forCodename: codename),
                "Missing SVG asset for codename \(codename)"
            )
            let svg = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(svg.contains("<svg"), "Expected valid SVG root for \(codename)")
            XCTAssertTrue(svg.contains("viewBox=\"0 0 512 512\""), "Expected canonical 512x512 viewBox for \(codename)")
            XCTAssertFalse(svg.contains("<rect"), "Botanical template SVG for \(codename) must keep transparent background")
        }
        XCTAssertNil(ReleaseFlowerAsset.resourceURL(forCodename: "NonexistentFlower"))
    }
}
