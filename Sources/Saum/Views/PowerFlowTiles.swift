import SwiftUI
import SaumCore

struct PowerFlowSourceTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: String
    let accent: Color
    var iconColor: Color? = nil
    let value: String?
    let caption: String
    let language: AppLanguage

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(BatteryInk(tint: iconColor ?? accent))
                .frame(minWidth: 26, minHeight: 16)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            Text(value ?? "—")
                .font(.title2.weight(.semibold))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(value == nil ? BatteryInk.caption : Color.primary)
            Text(caption)
                .font(.caption.weight(.medium))
                .foregroundStyle(BatteryInk.caption)
                .monospacedDigit()
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SaumSpace.md)
        .padding(.vertical, SaumSpace.xxs)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { PowerFlowNodeSurface(accent: accent) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(caption))
        .accessibilityValue(Text(value ?? L10n.string("pressure.unknown", language: language)))
    }
}

struct PowerFlowDestinationTile: View {
    let icon: String
    let accent: Color
    let title: String
    let watts: Double?
    let share: Double
    let language: AppLanguage

    var body: some View {
        let value = watts.map { L10n.format("overview.power_fmt", language: language, $0) }
        let heading = HStack(spacing: SaumSpace.xs) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(BatteryInk(tint: accent))
                .frame(minWidth: 18)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(BatteryInk.caption)
        }
        let reading = Text(value ?? "—")
            .font(.callout.weight(.semibold))
            .fontDesign(.rounded)
            .monospacedDigit()
            .foregroundStyle(watts == nil ? BatteryInk.caption : Color.primary)

        VStack(alignment: .leading, spacing: SaumSpace.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SaumSpace.xs) {
                    heading
                    Spacer(minLength: 0)
                    reading
                }
                VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                    heading
                    reading
                }
            }
            AnimatedGaugeBar(progress: share, tint: accent, height: 4)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SaumSpace.sm)
        .padding(.vertical, SaumSpace.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { PowerFlowNodeSurface(accent: accent) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value ?? L10n.string("pressure.unknown", language: language)))
    }
}

// Static optics stay outside the animated conduit and never affect its bounds.
private struct PowerFlowNodeSurface: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let accent: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        let dark = colorScheme == .dark
        let contrast = colorSchemeContrast == .increased
        let wash = LinearGradient(
            colors: [accent.opacity(dark ? 0.13 : 0.11), accent.opacity(dark ? 0.06 : 0.035)],
            startPoint: .top, endPoint: .bottom
        )
        let rim = LinearGradient(
            stops: [
                .init(color: .white.opacity(dark ? 0.40 : 0.94), location: 0),
                .init(color: accent.opacity(dark ? 0.32 : 0.24), location: 0.38),
                .init(color: .primary.opacity(dark ? 0.11 : 0.16), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
        shape.fill(wash)
            .background {
                if reduceTransparency { shape.fill(Color(nsColor: .controlBackgroundColor)) }
            }
            .overlay {
                if contrast {
                    shape.strokeBorder(Color.primary.opacity(0.76), lineWidth: SaumStroke.increased)
                } else {
                    shape.strokeBorder(rim, lineWidth: SaumStroke.hairline)
                }
            }
    }
}
