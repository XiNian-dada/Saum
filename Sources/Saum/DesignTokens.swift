import AppKit
import SaumCore
import SwiftUI

// Shared design tokens for the Apple-native polish pass.
//
// Text: the popover, Settings and Onboarding use SwiftUI text styles. macOS sizes:
// .largeTitle 26, .title 22, .title2 17, .title3 15, .headline 13 bold, .body 13,
// .callout 12, .subheadline 11, .footnote 10. The notch island uses `NotchType`.
// No half-point sizes and nothing below 10 pt. Digits that change use `.monospacedDigit()`.
//
// Color: system semantic colors only, so light/dark, Increase Contrast and the user's
// accent color resolve automatically. Severity goes through `SaumPalette`.
//
// Shape: radii come from `SaumRadius` and always use `style: .continuous`.

/// Semantic colors. Red is for real problems only; warnings are orange.
enum SaumPalette {
    static let critical = Color.red
    static let warning = Color.orange
    static let normal = Color.green
    static let neutral = Color.secondary
    static let info = Color.blue
    /// Privacy indicators, matching the system camera / microphone / screen-recording dots.
    static let cameraInUse = Color.green
    static let microphoneInUse = Color.orange
    static let screenRecordingInUse = Color.red

    static func color(for level: HealthLevel) -> Color {
        switch level {
        case .healthy: normal
        case .warning: warning
        case .critical: critical
        }
    }

    /// AppKit equivalents for CALayer / CGContext drawing. Resolve `cgColor` inside
    /// `NSAppearance.performAsCurrentDrawingAppearance` of the view that draws it.
    static func nsColor(for level: HealthLevel) -> NSColor {
        switch level {
        case .healthy: .systemGreen
        case .warning: .systemOrange
        case .critical: .systemRed
        }
    }
}

/// Corner radius scale. Inner shapes use a smaller step than the container they sit in.
enum SaumRadius {
    /// Popover cards and grouped sections.
    static let card: CGFloat = 16
    /// Nested secondary cards and inspector drawers inside a card.
    static let subcard: CGFloat = 12
    /// Tiles and inset panels inside a card.
    static let tile: CGFloat = 10
    /// Hover rows, list rows, text fields.
    static let row: CGFloat = 8
    /// Compact interactive controls inside rows/headers.
    static let control: CGFloat = 8
    /// Menu items inside popovers/dropdowns.
    static let menuItem: CGFloat = 7
    /// Small chips and badges.
    static let chip: CGFloat = 5
}

/// Type ramp for the black notch island, on integer sizes of the macOS ramp.
/// If a size is missing here, pick from 10, 11, 12, 13, 15, 17, 20, 22.
enum NotchType {
    /// 17 semibold: expanded card titles (track title, device name).
    static let title = Font.system(size: 17, weight: .semibold)
    /// 13 semibold: wing labels and row titles.
    static let headline = Font.system(size: 13, weight: .semibold)
    /// 13 regular: body text.
    static let body = Font.system(size: 13)
    /// 12 regular: secondary lines such as artist or status.
    static let callout = Font.system(size: 12)
    /// 11 medium: captions and elapsed / remaining times.
    static let caption = Font.system(size: 11, weight: .medium)
    /// 10 semibold: the floor, for units and badges.
    static let micro = Font.system(size: 10, weight: .semibold)
    /// Large numerals: timers, temperatures, hero percentages.
    static let numeral = Font.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()
}

extension SaumMotion {
    /// Reduce Motion replacement: a short fade carries the same change without movement.
    static let reducedFade: Animation = .easeOut(duration: 0.16)

    static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedFade : animation
    }
}
