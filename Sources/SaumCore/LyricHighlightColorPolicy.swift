import Foundation

public struct LyricHighlightRGB: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public static let white = LyricHighlightRGB(red: 1, green: 1, blue: 1)

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Ensures album-art accents used as lyric glyph colors stay vivid and readable against the black notch.
public enum LyricHighlightColorPolicy {
    /// A 0.22 sRGB relative luminance yields 5.4:1 contrast against pure black (above WCAG AA 4.5:1)
    /// while preserving rich reds, blues, purples, and warm tones instead of washing them out to white.
    public static let minimumRelativeLuminance = 0.22
    private static let liftedTargetLuminance = 0.25
    private static let minimumColorSaturation = 0.08
    private static let minimumColorChroma = 0.04

    public static func relativeLuminance(red: Double, green: Double, blue: Double) -> Double {
        0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public static func shouldUseAccent(red: Double, green: Double, blue: Double, alpha: Double = 1) -> Bool {
        let components = [red, green, blue, alpha]
        guard components.allSatisfy({ $0.isFinite && (0...1).contains($0) }), alpha >= 0.95 else { return false }
        return relativeLuminance(red: red, green: green, blue: blue) >= minimumRelativeLuminance
    }

    /// Resolves a readable OLED-black lyric highlight color that preserves the album's hue.
    /// Truly monochrome/achromatic accents fall back to pure white; darker colorful accents
    /// (deep reds, royal blues, purples) are gently lifted toward white until comfortably legible.
    public static func resolveRGB(red: Double, green: Double, blue: Double, alpha: Double = 1) -> LyricHighlightRGB {
        let components = [red, green, blue, alpha]
        guard components.allSatisfy({ $0.isFinite && (0...1).contains($0) }), alpha >= 0.95 else {
            return .white
        }
        let maxC = max(red, max(green, blue))
        let minC = min(red, min(green, blue))
        let chroma = maxC - minC
        let saturation = maxC > 0.001 ? chroma / maxC : 0
        guard chroma >= minimumColorChroma, saturation >= minimumColorSaturation else {
            return .white
        }
        if relativeLuminance(red: red, green: green, blue: blue) >= minimumRelativeLuminance {
            return LyricHighlightRGB(red: red, green: green, blue: blue)
        }

        // Gently lift dark saturated hues toward white just enough to hit legible contrast while preserving hue.
        var low = 0.0
        var high = 0.72
        for _ in 0..<14 {
            let mid = (low + high) * 0.5
            let liftedR = red + (1 - red) * mid
            let liftedG = green + (1 - green) * mid
            let liftedB = blue + (1 - blue) * mid
            if relativeLuminance(red: liftedR, green: liftedG, blue: liftedB) >= liftedTargetLuminance {
                high = mid
            } else {
                low = mid
            }
        }
        return LyricHighlightRGB(
            red: min(1, red + (1 - red) * high),
            green: min(1, green + (1 - green) * high),
            blue: min(1, blue + (1 - blue) * high)
        )
    }

    private static func linear(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
}
