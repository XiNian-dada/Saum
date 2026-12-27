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
        let compactHeight = layout.cutoutHeight + 28
        let reduced = reduceMotion
        let fadeHeight = reduced ? layout.height : compactHeight
        // A large outgoing card can have room for both rows. Only mount the destination row.
        return ZStack(alignment: .top) {
            if layout.wing > 0 {
                NotchWingLayout(wing: layout.wing, cutout: cutoutWidth, height: layout.cutoutHeight) {
                    source
                } trailing: {
                    level()
                }
                .visualEffect { content, proxy in
                    let width = proxy.bounds(of: .named("notch.surface"))?.width ?? layout.width
                    let available = layout.wing + (width - layout.width) / 2
                    let fadeStart = layout.centeredWingWidth - 14
                    return content.opacity(min(1, max(0, (available - fadeStart) / 14)))
                }
                .transition(.identity)
            } else {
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
                .transition(.identity)
            }
            title
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
                .frame(height: 28)
                .visualEffect { content, proxy in
                    let height = proxy.bounds(of: .named("notch.surface"))?.height ?? layout.height
                    let titleY = reduced ? layout.height - 28 : max(layout.cutoutHeight, height - 28)
                    return content
                        .offset(y: titleY)
                        .opacity(min(1, max(0, (height - fadeHeight + 14) / 14)))
                }
        }
    }

    private var parsedPercent: Int? {
        guard hud.subtitle.hasSuffix("%"), let value = Int(hud.subtitle.dropLast()) else { return nil }
        return min(100, max(0, value))
    }

    private var batteryFillColor: Color {
        guard let parsedPercent else { return NotchInk.primary }
        if parsedPercent <= 10 { return SaumPalette.critical }
        if parsedPercent <= 20 { return SaumPalette.warning }
        return NotchInk.primary
    }

    private var source: some View {
        ZStack {
            Group {
                if hud.motionKind == .powerDisconnected {
                    Image(systemName: hud.symbolName)
                        .symbolRenderingMode(.monochrome)
                        .font(NotchType.calloutSemibold)
                        .foregroundStyle(batteryFillColor)
                        .frame(width: 28, height: 20)
                } else {
                    Image(systemName: "powerplug.fill")
                        .symbolRenderingMode(.monochrome)
                        .font(NotchType.headline)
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
            .truncationMode(.tail)
            .transaction { $0.animation = nil }
            .contentTransition(.identity)
    }

    private func level(alignment: Alignment = .center) -> some View {
        let tint = hud.motionKind == .powerDisconnected ? batteryFillColor : SaumPalette.normal
        return Text(verbatim: hud.subtitle)
            .font(NotchType.calloutMedium.monospacedDigit())
            .foregroundStyle(hud.motionKind == .powerDisconnected ? hud.tint : NotchInk.secondary)
            .lineLimit(1)
            .fixedSize()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .frame(width: 36, height: 22, alignment: alignment)
            .overlay(alignment: .bottom) {
                if let parsedPercent {
                    SaumSeamBar(
                        progress: CGFloat(parsedPercent) / 100,
                        barHeight: 2,
                        leadingColor: tint.opacity(0.78),
                        trailingColor: tint,
                        gleamIntensity: 0.7
                    )
                    .frame(height: 2)
                    .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: hud.subtitle)
    }
}
