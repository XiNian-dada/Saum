import Foundation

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

/// Thread-safe localization loader backed by `.lproj/Localizable.strings` inside `Bundle.module` / `Bundle.main`.
public enum L10n {
    public static func string(_ key: String, language: AppLanguage = .system) -> String {
        let code = AppLanguage.resolveCode(for: language)
        if let bundle = localizedBundle(forCode: code) {
            let localized = bundle.localizedString(forKey: key, value: nil, table: "Localizable")
            if localized != key {
                return localized
            }
        }
        if code != "en", let enBundle = localizedBundle(forCode: "en") {
            let fallback = enBundle.localizedString(forKey: key, value: nil, table: "Localizable")
            if fallback != key {
                return fallback
            }
        }
        return key
    }

    public static func format(_ key: String, language: AppLanguage = .system, _ args: CVarArg...) -> String {
        let template = string(key, language: language)
        return String(format: template, locale: Locale(identifier: "en_US_POSIX"), arguments: args)
    }

    public static func allKeys(for languageCode: String) -> Set<String> {
        guard let path = stringsFilePath(forCode: languageCode),
              let dict = NSDictionary(contentsOfFile: path) as? [String: String] else {
            return []
        }
        return Set(dict.keys)
    }

    private static func candidateCodes(for code: String) -> [String] {
        var list = [code]
        let lower = code.lowercased()
        if lower != code {
            list.append(lower)
        }
        return list
    }

    private static func localizedBundle(forCode code: String) -> Bundle? {
        for candidate in candidateCodes(for: code) {
            if let path = Bundle.module.path(forResource: candidate, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle
            }
            if let path = Bundle.main.path(forResource: candidate, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle
            }
        }
        return nil
    }

    private static func stringsFilePath(forCode code: String) -> String? {
        for candidate in candidateCodes(for: code) {
            if let lproj = Bundle.module.path(forResource: candidate, ofType: "lproj") {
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
