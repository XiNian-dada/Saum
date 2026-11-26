import Foundation

extension Bundle {
    // SwiftPM executables and the signed .app keep the resource bundle in different locations.
    package static let sysPulseResources = Bundle.main.url(forResource: "SysPulse_SysPulseCore", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? Bundle.module
}

/// User-selectable interface language with system-locale auto detection.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    public var id: String { rawValue }

    /// Resolves effective `.lproj` code (`zh-Hans` or `en`).
    public static func resolveCode(
        for language: AppLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch language {
        case .zhHans:
            return "zh-Hans"
        case .en:
            return "en"
        case .system:
            if let first = preferredLanguages.first?.lowercased(), first.hasPrefix("zh") {
                return "zh-Hans"
            }
            return "en"
        }
    }
}

/// High-performance, thread-safe localization loader backed by immutable in-memory `.strings` tables
/// (zero per-call filesystem `fcntl`/`stat`, `CFBundle`, or `Locale` allocations).
public enum L10n {
    public static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static let cachedSystemCode: String = AppLanguage.resolveCode(for: .system)
    private static let cachedTables: [String: [String: String]] = [
        "en": loadTable(forCode: "en"),
        "zh-Hans": loadTable(forCode: "zh-Hans")
    ]

    public static func resolvedLanguageCode(for language: AppLanguage) -> String {
        switch language {
        case .zhHans:
            return "zh-Hans"
        case .en:
            return "en"
        case .system:
            return cachedSystemCode
        }
    }

    public static func string(_ key: String, language: AppLanguage = .system) -> String {
        let code = resolvedLanguageCode(for: language)

        if let localized = cachedTables[code]?[key] {
            return localized
        }
        if code != "en", let fallback = cachedTables["en"]?[key] {
            return fallback
        }
        return key
    }

    public static func format(_ key: String, language: AppLanguage = .system, _ args: CVarArg...) -> String {
        let template = string(key, language: language)
        return String(format: template, locale: posixLocale, arguments: args)
    }

    public static func allKeys(for languageCode: String) -> Set<String> {
        if let cached = cachedTables[languageCode], !cached.isEmpty {
            return Set(cached.keys)
        }
        return Set(loadTable(forCode: languageCode).keys)
    }

    private static func candidateCodes(for code: String) -> [String] {
        var list = [code]
        let lower = code.lowercased()
        if lower != code {
            list.append(lower)
        }
        return list
    }

    private static func loadTable(forCode code: String) -> [String: String] {
        guard let path = stringsFilePath(forCode: code),
              let dict = NSDictionary(contentsOfFile: path) as? [String: String] else {
            return [:]
        }
        return dict
    }

    private static func stringsFilePath(forCode code: String) -> String? {
        for candidate in candidateCodes(for: code) {
            if let lproj = Bundle.sysPulseResources.path(forResource: candidate, ofType: "lproj") {
                let target = (lproj as NSString).appendingPathComponent("Localizable.strings")
                if FileManager.default.fileExists(atPath: target) {
                    return target
                }
            }
            if let lproj = Bundle.main.path(forResource: candidate, ofType: "lproj") {
                let target = (lproj as NSString).appendingPathComponent("Localizable.strings")
                if FileManager.default.fileExists(atPath: target) {
                    return target
                }
            }
        }
        return nil
    }
}
