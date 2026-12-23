import SwiftUI
import SaumCore

/// Architecture: Displays power focus feedback in hardware-notch wings or the compact centered layout.
/// Geometry invariant: Source, title, and level share fixed anchors across the cutout and compact variants.
/// Lifecycle invariant: HUD content is a pure projection of one model payload and owns no timers.
/// Troubleshooting: Check cutoutHeight, wing width, and parsedPercent before changing visual thresholds.

struct NotchPowerHUD: View {
    let hud: NotchFocusHUD
    let layout: NotchPowerLayout
    let language: AppLanguage
    var reduceMotionOverride: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    var body: some View {
        Group {
            if layout.cutoutHeight == 0 {
                HStack(spacing: 6) {
                    source
                        .frame(width: 36, alignment: .leading)
                    title
                        .frame(maxWidth: .infinity, alignment: .center)
                    level(alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .frame(height: layout.height)
            } else {
                notchedContent
            }
        }
        .frame(width: layout.bodyWidth, height: layout.height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(hud.title) \(hud.subtitle)"))
    }

    private var notchedContent: some View {
        let cutoutWidth = layout.bodyWidth - 2 * layout.wing
        let wingWidth = max(54, layout.wing)
        let compactHeight = layout.cutoutHeight + 28
        // Keep both rows at fixed anchors. A departing row must clear the title
        // before it moves up, even if available menu bar space reverses mid-flight.
        return ZStack(alignment: .top) {
            HStack(spacing: cutoutWidth) {
                source
                    .padding(.leading, 10)
                    .frame(width: wingWidth, alignment: .leading)
                level()
                    .padding(.trailing, 10)
                    .frame(width: wingWidth, alignment: .trailing)
            }
            .frame(height: layout.cutoutHeight)
            .visualEffect { content, proxy in
                let width = proxy.bounds(of: .named("notch.surface"))?.width ?? layout.width
                let available = layout.wing + (width - layout.width) / 2
                return content.opacity(min(1, max(0, (available - 40) / 14)))
            }
            HStack(spacing: 10) {
                source
                level()
            }
            .frame(height: 22)
            .padding(.top, layout.cutoutHeight)
            .visualEffect { content, proxy in
                let height = proxy.bounds(of: .named("notch.surface"))?.height ?? layout.height
                return content.opacity(min(1, max(0, (height - compactHeight - 14) / 8)))
            }
            title
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
                .frame(height: 28)
                .visualEffect { content, proxy in
                    let height = proxy.bounds(of: .named("notch.surface"))?.height ?? layout.height
                    return content
                        .offset(y: max(layout.cutoutHeight, height - 28))
                        .opacity(min(1, max(0, (height - compactHeight + 14) / 14)))
                }
        }
    }

    private var parsedPercent: Int {
        let digits = hud.subtitle.prefix { $0.isNumber }
        return min(100, max(0, Int(digits) ?? 0))
    }

    private var batteryFillColor: Color {
        if parsedPercent <= 10 { return SaumPalette.critical }
        if parsedPercent <= 20 { return SaumPalette.warning }
        return Color.white.opacity(0.90)
    }

    private var source: some View {
        ZStack {
            Group {
                if hud.motionKind == .powerDisconnected {
                    NotchBatteryGlyph(
                        percent: parsedPercent,
                        fillColor: batteryFillColor,
                        reduceMotion: reduceMotion
                    )
                    .scaleEffect(0.88)
                    .frame(width: 28, height: 20)
                } else {
                    Image(systemName: "powerplug.fill")
                        .symbolRenderingMode(.monochrome)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(SaumPalette.normal)
                        .frame(width: 28, height: 20)
                }
            }
            .id(hud.motionKind)
            .transition(.opacity)
        }
        .frame(width: 28, height: 20)
    }

    private var title: some View {
        Text(verbatim: hud.title)
            .font(NotchType.calloutTitle(for: language))
            .foregroundStyle(NotchInk.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .transaction { $0.animation = nil }
            .contentTransition(.identity)
    }

    private func level(alignment: Alignment = .center) -> some View {
        Text(verbatim: hud.subtitle)
            .font(NotchType.callout.weight(.medium).monospacedDigit())
            .foregroundStyle(hud.motionKind == .powerDisconnected ? hud.tint : NotchInk.secondary)
            .lineLimit(1)
            .fixedSize()
            .frame(width: 36, alignment: alignment)
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: hud.subtitle)
    }
}
