import XCTest
@testable import SysPulseCore

final class MenuBarIconTests: XCTestCase {
    func testEachReadingCanBeStyledAndResetIndependently() throws {
        var prefs = UserPreferences()
        prefs.menuBarDotOnly = true
        for metric in MenuBarMetric.allCases {
            for icon in metric.icons {
                prefs.menuBarIcons[metric] = icon
                let data = try JSONEncoder().encode(prefs)
                let restored = try JSONDecoder().decode(UserPreferences.self, from: data)
                XCTAssertEqual(restored, prefs)
                XCTAssertEqual(restored.menuBarIcons[metric], icon)
            }
        }
        prefs.menuBarIcons[.battery] = .battery
        XCTAssertEqual(prefs.menuBarIcons[.fan], .speedRing)
        prefs.menuBarIcons = .init()
        XCTAssertTrue(prefs.menuBarDotOnly)
        for metric in MenuBarMetric.allCases {
            XCTAssertEqual(prefs.menuBarIcons[metric], metric.icons.first)
        }
    }

    func testLegacyAndUnknownStylesKeepOtherSettings() throws {
        for json in [#"{"showMenuBarCPU":false}"#, #"{"showMenuBarCPU":false,"menuBarIcons":[]}"#] {
            let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data(json.utf8))
            XCTAssertFalse(prefs.showMenuBarCPU)
            XCTAssertEqual(prefs.menuBarIcons, .init())
        }
        let json = #"{"menuBarIcons":{"cpu":"futureIcon","temp":"pie","fan":"blades","futureMetric":"cpu"},"showMenuBarBattery":true}"#
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data(json.utf8))
        XCTAssertEqual(prefs.menuBarIcons[.cpu], .chip)
        XCTAssertEqual(prefs.menuBarIcons[.temp], .thermometer)
        XCTAssertEqual(prefs.menuBarIcons[.fan], .blades)
        XCTAssertTrue(prefs.showMenuBarBattery)
    }
}
