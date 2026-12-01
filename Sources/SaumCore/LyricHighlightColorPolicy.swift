import Foundation

/// Ensures album-art accents used as lyric glyph colors stay readable against the black notch.
public enum LyricHighlightColorPolicy {
    /// A 0.30 sRGB relative luminance gives more than 7:1 contrast against pure black.
    public static let minimumRelativeLuminance = 0.30

    public static func shouldUseAccent(red: Double, green: Double, blue: Double, alpha: Double = 1) -> Bool {
        let components = [red, green, blue, alpha]
        guard components.allSatisfy({ $0.isFinite && (0...1).contains($0) }), alpha >= 0.95 else { return false }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance >= minimumRelativeLuminance
    }

    private static func linear(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
}
