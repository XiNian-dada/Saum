import XCTest
@testable import SaumCore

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

    func testLocalizedStringsHaveNoDuplicateKeys() throws {
        for language in ["en", "zh-Hans"] {
            let url = localizedStringsURL(language: language)
            let contents = try String(contentsOf: url, encoding: .utf8)
            let expression = try NSRegularExpression(pattern: #"^\s*"((?:\\.|[^"\\])*)"\s*="#, options: [.anchorsMatchLines])
            let nsContents = contents as NSString
            let matches = expression.matches(
                in: contents,
                range: NSRange(location: 0, length: nsContents.length)
            )
            var occurrences: [String: Int] = [:]
            for match in matches {
                let key = nsContents.substring(with: match.range(at: 1))
                occurrences[key, default: 0] += 1
            }
            let duplicates = occurrences.filter { $0.value > 1 }.keys.sorted()
            XCTAssertEqual(duplicates, [], "Duplicate keys in \(language).lproj: \(duplicates)")
        }
    }

    func testPrintfFormatSpecifierParity() throws {
        let formatExpression = try NSRegularExpression(
            pattern: #"%%|%(?:\d+\$)?[-+#0']*(?:\*|\d*)?(?:\.(?:\*|\d+))?(?:hh|h|ll|l|L|z|t|j)?[@diuoxXfFeEgGaAcCsSp]"#
        )
        XCTAssertEqual(
            formatSpecifiers(in: "%@ %d %u %ld %lld %.1f %.2f %% used 80% limit", using: formatExpression),
            ["%@", "%d", "%u", "%ld", "%lld", "%.1f", "%.2f"]
        )
        let keys = L10n.allKeys(for: "en").union(L10n.allKeys(for: "zh-Hans")).sorted()
        for key in keys {
            let enValue = L10n.string(key, language: .en)
            let zhValue = L10n.string(key, language: .zhHans)
            let enFormat = formatSpecifiers(in: enValue, using: formatExpression)
            let zhFormat = formatSpecifiers(in: zhValue, using: formatExpression)
            XCTAssertEqual(zhFormat, enFormat, "Printf format mismatch for key \(key)")
        }
    }

    func testEnumBackedLocalizationKeysExistInBothLanguages() throws {
        let enumKeys = Set(
            MenuBarMetric.allCases.flatMap(\.icons).map(\.titleKey)
                + SystemProfile.allCases.map(\.titleKey)
                + PickedColorFormat.allCases.map(\.labelKey)
        )
        for language in ["en", "zh-Hans"] {
            let missing = enumKeys.subtracting(L10n.allKeys(for: language)).sorted()
            XCTAssertEqual(missing, [], "Enum-backed keys missing in \(language).lproj: \(missing)")
        }
        let previewSourceURL = localizedStringsURL(language: "en")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Saum/Notch/NotchIslandState.swift")
        let previewSource = try String(contentsOf: previewSourceURL, encoding: .utf8)
        let enumStart = try XCTUnwrap(previewSource.range(of: "enum NotchPreviewEffect:"))
        let titleStart = try XCTUnwrap(previewSource.range(of: "var titleKey:", range: enumStart.upperBound..<previewSource.endIndex))
        let previewRawValues = previewSource[enumStart.upperBound..<titleStart.lowerBound]
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("case ") }
            .flatMap { $0.dropFirst(5).split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertFalse(previewRawValues.isEmpty, "NotchPreviewEffect cases must be checked")
        let previewKeys = previewRawValues.map { rawValue -> String in
            switch rawValue {
            case "expand": "settings.notch.preview_expand"
            case "focusWork": "notch.focus.work"
            case "focusDND": "notch.focus.dnd"
            case "notification": "settings.notch.preview_notif_single"
            case "notificationBurst": "settings.notch.preview_notif_stack"
            case "schedule": "settings.notch.preview_schedule"
            case "powerConnected": "notch.power.connected"
            case "powerDisconnected": "notch.power.battery"
            default: "settings.notch.preview.\(rawValue)"
            }
        }
        for language in ["en", "zh-Hans"] {
            let missing = Set(previewKeys).subtracting(L10n.allKeys(for: language)).sorted()
            XCTAssertEqual(missing, [], "NotchPreviewEffect.titleKey missing in \(language): \(missing)")
        }
    }

    func testAllSourceLiteralLocalizationKeysExist() throws {
        let validKeys = L10n.allKeys(for: "zh-Hans").intersection(L10n.allKeys(for: "en"))
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources")

        let regex = try NSRegularExpression(
            pattern: #"(?:\b(?:t|f)|L10n\.(?:string|format))\(\s*"([^"\\]+)""#
        )
        let enumerator = FileManager.default.enumerator(
            at: sourcesDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        var missing: [String] = []
        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift",
                  let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let ns = content as NSString
            let matches = regex.matches(in: content, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                let key = ns.substring(with: match.range(at: 1))
                if !validKeys.contains(key) {
                    missing.append("\(fileURL.lastPathComponent): \(key)")
                }
            }
        }
        XCTAssertEqual(missing.sorted(), [], "Missing localization keys referenced in Sources/: \(missing)")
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

    private func localizedStringsURL(language: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SaumCore/Resources/\(language).lproj/Localizable.strings")
    }

    private func formatSpecifiers(in value: String, using expression: NSRegularExpression) -> [String] {
        let nsValue = value as NSString
        return expression.matches(
            in: value,
            range: NSRange(location: 0, length: nsValue.length)
        ).map { nsValue.substring(with: $0.range) }.filter { $0 != "%%" }
    }
}
