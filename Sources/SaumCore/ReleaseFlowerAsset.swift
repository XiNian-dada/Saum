import Foundation

/// Resolves monochrome botanical SVG emblems keyed by Saum release codename (e.g. `Primrose`, `Camellia`).
public enum ReleaseFlowerAsset {
    /// Release codenames that ship bundled botanical SVG assets in `SaumCore`.
    public static let bundledCodenames: [String] = ["Primrose", "Camellia"]

    /// Normalizes a release codename into its bundled SVG resource name (`flower-<slug>`).
    /// Returns `nil` for empty or unsafe inputs so arbitrary path segments can never be resolved.
    public static func resourceName(forCodename codename: String?) -> String? {
        guard let raw = codename?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        var slug = ""
        var previousWasHyphen = false
        for scalar in raw.unicodeScalars {
            if scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) {
                slug.append(Character(scalar).lowercased())
                previousWasHyphen = false
            } else if scalar == " " || scalar == "-" || scalar == "_" {
                if !slug.isEmpty && !previousWasHyphen {
                    slug.append("-")
                    previousWasHyphen = true
                }
            } else {
                return nil
            }
        }

        while slug.hasSuffix("-") {
            slug.removeLast()
        }
        guard !slug.isEmpty else { return nil }
        return "flower-\(slug)"
    }

    /// Resolves the bundled SVG URL for a release codename inside `SaumCore`'s resource bundle.
    public static func resourceURL(forCodename codename: String?, in bundle: Bundle? = nil) -> URL? {
        guard let name = resourceName(forCodename: codename) else { return nil }
        let targetBundle = bundle ?? Bundle.saumResources
        return targetBundle.url(forResource: name, withExtension: "svg")
    }
}
