import XCTest
@testable import SysPulseCore

final class LocalizationTests: XCTestCase {
    func testEnglishAndSimplifiedChineseKeyParity() {
        let enKeys = L10n.allKeys(for: "en")
        let zhKeys = L10n.allKeys(for: "zh-Hans")

        XCTAssertFalse(enKeys.isEmpty, "en.lproj Localizable.strings must not be empty")
        XCTAssertFalse(zhKeys.isEmpty, "zh-Hans.lproj Localizable.strings must not be empty")

        let missingInZh = enKeys.subtracting(zhKeys).sorted()
        let missingInEn = zhKeys.subtracting(enKeys).sorted()
        XCTAssertEqual(missingInZh, [], "Keys missing in zh-Hans.lproj: \(missingInZh)")
        XCTAssertEqual(missingInEn, [], "Keys missing in en.lproj: \(missingInEn)")
    }

    func testSystemLocaleResolution() {
        XCTAssertEqual(
            AppLanguage.resolveCode(for: .system, preferredLanguages: ["zh-Hans-US", "en-US"]),
            "zh-Hans"
        )
        XCTAssertEqual(
            AppLanguage.resolveCode(for: .system, preferredLanguages: ["zh-Hant-TW"]),
            "zh-Hans"
        )
        XCTAssertEqual(
            AppLanguage.resolveCode(for: .system, preferredLanguages: ["en-US"]),
            "en"
        )
        XCTAssertEqual(AppLanguage.resolveCode(for: .zhHans, preferredLanguages: ["en-US"]), "zh-Hans")
        XCTAssertEqual(AppLanguage.resolveCode(for: .en, preferredLanguages: ["zh-Hans-US"]), "en")
    }

    func testLocalizedStringsAndAnomalyEngine() {
        XCTAssertEqual(L10n.string("tab.processes", language: .zhHans), "进程")
        XCTAssertEqual(L10n.string("tab.processes", language: .en), "Processes")
        XCTAssertEqual(L10n.format("fans.msg.applied_rpm_fmt", language: .zhHans, 2500), "已应用目标转速 2500 RPM。")

        let port = ListeningPort(
            id: "test",
            command: "Python",
            pid: 812,
            user: "bernard",
            protocolVersion: "IPv4",
            address: "*",
            port: 5001,
            isExposedToNetwork: true,
            isExpectedSystemService: false
        )
        let evalZh = AnomalyEngine.evaluate(
            vitals: nil,
            processes: [],
            startupItems: [],
            listeningPorts: [port],
            largeLogs: [],
            language: .zhHans
        )
        XCTAssertEqual(evalZh.level, .warning)
        XCTAssertTrue(evalZh.anomalies[0].title.contains("Python"))
        XCTAssertTrue(evalZh.anomalies[0].title.contains("5001"))
    }
}
