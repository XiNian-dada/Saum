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

/// Semantic colors. Reserve red for real problems and orange for warnings.
enum SaumPalette {
    static let critical = Color.red
    static let warning = Color.orange
    static let normal = Color.green
    static let neutral = Color.secondary
    static let info = Color.blue
    /// Keep the system hue legible even where the selection pill and hover overlap.
    static let keyboardFocus = Color(nsColor: NSColor(name: nil) { appearance in
        var ink = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {
            let focus = NSColor.keyboardFocusIndicatorColor.withAlphaComponent(1)
            let label = NSColor.labelColor.withAlphaComponent(1)
            ink = focus.blended(withFraction: 0.35, of: label) ?? focus
        }
        return ink
    })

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

    static let nsInfo = NSColor.systemBlue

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

/// Shared spacing for popover groups. Inset rows follow the outer card's curvature.
enum SaumSpace {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let section: CGFloat = 12
    static let content: CGFloat = 14
    static let list: CGFloat = SaumRadius.card - SaumRadius.row
}

enum SaumStroke {
    static let hairline: CGFloat = 0.5
    static let increased: CGFloat = 1
    static let regular: CGFloat = 1
    static let glyph: CGFloat = 1.5
    static let focus: CGFloat = 2
    static let ring: CGFloat = 2.5
}

/// Static lighting shared by cards and gauges. Only the gauge's fill width moves.
@MainActor
enum SaumSurface {
    static let darkRim = LinearGradient(
        colors: [.clear, .white.opacity(0.22), .clear],
        startPoint: .leading, endPoint: .trailing
    )
    static let increasedDarkRim = LinearGradient(
        colors: [.white.opacity(0.50), .white.opacity(0.38), .white.opacity(0.32)],
        startPoint: .top, endPoint: .bottom
    )
    static let lightCatchlight = LinearGradient(
        colors: [.white.opacity(0.76), .white.opacity(0)],
        startPoint: .top, endPoint: .center
    )
    static let gaugeSheen = LinearGradient(
        colors: [.white.opacity(0.26), .white.opacity(0.06), .white.opacity(0)],
        startPoint: .top, endPoint: .bottom
    )
}

/// Shared Notch geometry insets after accounting for top concave earRadius.
enum NotchLayout {
    static let wingOuterInset: CGFloat = 14
    static let cardInset: CGFloat = 14
    static let compactCardInset: CGFloat = 12
    static let cutoutGap: CGFloat = 8
}

/// Corner radius scale. Inner shapes use a smaller step than the container they sit in.
enum SaumRadius {
    /// Floating utility panels (Clipboard, Overflow shelf).
    static let panel: CGFloat = 20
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
    /// Concentric inset rows inside tile containers (10 - 4 = 6).
    static let insetRow: CGFloat = 6
    /// Small chips and badges.
    static let chip: CGFloat = 5
}

/// Type ramp for the black notch island, on integer sizes of the macOS ramp.
/// If a size is missing here, pick from 10, 11, 12, 13, 15, 17, 20, 22.
enum NotchType {
    /// 17 semibold: expanded card titles (track title, device name).
    static let title = Font.system(size: 17, weight: .semibold)
    /// 15 semibold: medium card headings and compact hero titles.
    static let title2 = Font.system(size: 15, weight: .semibold)
    /// 13 semibold: wing labels and row titles.
    static let headline = Font.system(size: 13, weight: .semibold)
    /// 13 regular: body text.
    static let body = Font.system(size: 13)
    /// 12 semibold: section subheaders and compact titles.
    static let calloutSemibold = Font.system(size: 12, weight: .semibold)
    /// 12 medium: secondary controls and action labels.
    static let calloutMedium = Font.system(size: 12, weight: .medium)
    /// 12 regular: secondary lines such as artist or status.
    static let callout = Font.system(size: 12)
    /// 11 semibold: compact badges, tabs, and footer labels.
    static let captionSemibold = Font.system(size: 11, weight: .semibold)
    /// 11 medium: captions and elapsed / remaining times.
    static let caption = Font.system(size: 11, weight: .medium)
    /// 11 regular: muted secondary metadata lines.
    static let captionRegular = Font.system(size: 11)
    /// 10 semibold: the floor, for units and badges.
    static let micro = Font.system(size: 10, weight: .semibold)
    /// 9 semibold rounded: strictly reserved for compact numerals inside tiny circular battery rings.
    static let glyphNumeral = Font.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit()
    /// Compact numerals: compact HUD readings, wing percentages, timer digits.
    static let numeralCompact = Font.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit()
    /// Semantic SF Symbol sizes for pure-black Notch surfaces.
    static let iconCompact = Font.system(size: 11, weight: .semibold)
    static let iconRegular = Font.system(size: 13, weight: .medium)
    static let iconMedium = Font.system(size: 15, weight: .semibold)
    static let iconLarge = Font.system(size: 17, weight: .semibold)
    static let iconHero = Font.system(size: 20, weight: .semibold)

    /// Optical title weight on pure-black Notch surfaces: PingFang SC `.medium` matches
    /// SF Pro `.semibold` stroke density under light-on-dark halation.
    static func titleWeight(for language: AppLanguage) -> Font.Weight {
        AppLanguage.resolveCode(for: language) == "zh-Hans" ? .medium : .semibold
    }

    static func headline(for language: AppLanguage) -> Font {
        .system(size: 13, weight: titleWeight(for: language))
    }

    static func calloutTitle(for language: AppLanguage) -> Font {
        .system(size: 12, weight: titleWeight(for: language))
    }
}

/// Four-tier white ink luminance ramp for pure-black Notch Island surfaces.
enum NotchInk {
    /// Primary titles, active dates, hero numerals.
    static let primary = Color.white.opacity(0.95)
    /// Regular rows, action labels, idle utility icons.
    static let secondary = Color.white.opacity(0.80)
    /// Weekday headers, secondary captions, timestamps.
    static let tertiary = Color.white.opacity(0.56)
    /// Disabled controls, muted placeholders.
    static let quaternary = Color.white.opacity(0.26)
}

/// Restrained dark-surface fill and top-lit specular highlight tokens for Bento cards & controls inside the pure-black shell.
enum NotchSurface {
    /// Cool-neutral lifted card fill (`#141516` equivalent on `#000000`).
    static let cardFill = Color.white.opacity(0.068)
    static let wellFill = Color.white.opacity(0.05)
    static let tileFill = Color.white.opacity(0.075)
    static let controlFill = Color.white.opacity(0.085)
    /// Top-lit inner catchlight (`inset 0 0.5px 0 rgba(255,255,255,0.14)`).
    static let cardTopRimOpacity: Double = 0.14
    static let cardBottomRimOpacity: Double = 0.03
    static let controlTopRimOpacity: Double = 0.15
    static let controlBottomRimOpacity: Double = 0.035
}

/// Shared geometry and luminance tokens for Saum's signature seam progress tracks on dark Notch surfaces.
enum SaumSeam {
    static let trackOpacity: Double = 0.17
    static let engagedTrackOpacity: Double = 0.24
    static let trackRimOpacity: Double = 0.05
    static let headGleamOpacity: Double = 0.42
    static let headGleamMaxWidth: CGFloat = 14
    static let compactHeight: CGFloat = 3.5
    static let standardHeight: CGFloat = 4.0
    static let engagedHeight: CGFloat = 6.0
    static let hudHeight: CGFloat = 5.5
}

/// Canonical reveal-stagger timings for Notch Island transitions:
/// outer silhouette starts at t = 0 -> flanking wings / header unfold at +35ms -> content / footer stagger.
enum SaumChoreography {
    static let wingDelay: Double = 0.035
    static let trailingWingDelay: Double = 0.05
    static let contentDelay: Double = 0.05
    static let footerDelay: Double = 0.065
    static let contentDelayMs: Int = 55
}

extension SaumMotion {
    /// Reduce Motion replacement: a short fade carries the same change without movement.
    static let reducedFade: Animation = .easeOut(duration: 0.15)

    static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedFade : animation
    }

    /// Unified asymmetric motion ramp for the Notch Island (dampingRatio = 1 - bounce, all <= 0.30s):
    /// - Expansion breathes lightly (0.30s) and collapse is critically damped (0.24s) with zero bezel rebound.
    enum Notch {
        // Container geometry
        static let hoverPeek: Animation = .spring(duration: 0.26, bounce: 0.12)
        static let expand: Animation = .spring(duration: 0.30, bounce: 0.14)
        static let collapse: Animation = .spring(duration: 0.24, bounce: 0.0)
        static let hud: Animation = .spring(duration: 0.28, bounce: 0.12)
        static let morph: Animation = .spring(duration: 0.28, bounce: 0.12)

        // Subview rhythm tiers
        static let content: Animation = .spring(duration: 0.26, bounce: 0.10)
        static let micro: Animation = .spring(duration: 0.19, bounce: 0.12)
        static let press: Animation = .spring(duration: 0.18, bounce: 0.14)
        static let exit: Animation = .easeOut(duration: 0.105)
        static let emphasis: Animation = .spring(duration: 0.24, bounce: 0.16)
        /// Slightly softer trailing spring for bottom corner expansion (total <= 0.30s).
        static let cornerLag: Animation = .spring(duration: 0.28, bounce: 0.06).delay(0.018)

        // Glyph choreography (unified from NotchMotionTokens)
        static let glyphSettle: Animation = .spring(duration: 0.26, bounce: 0.10)
        static let glyphSequence: Animation = .spring(duration: 0.27, bounce: 0.08)
        static let glyphEmphasis: Animation = .spring(duration: 0.30, bounce: 0.08)
        /// Continuous GPU orbital sweep strictly while a slow storage volume is actively mounting.
        static let pendingOrbit: Animation = .linear(duration: 0.85).repeatForever(autoreverses: false)
        /// Critically damped vertical rail glide for expanded Apple Music-style lyric lines.
        static let lyricRail: Animation = .spring(duration: 0.30, bounce: 0.0)
        /// Gentle 3-dot breathing wave for instrumental lyric interludes while actively playing.
        static let interludeDotPulse: Animation = .easeInOut(duration: 0.72).repeatForever(autoreverses: true)

        static let reducedFade: Animation = SaumMotion.reducedFade

        static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
            reduceMotion ? reducedFade : animation
        }
    }
}
