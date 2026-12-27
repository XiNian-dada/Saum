import SwiftUI

struct BatteryChargeGauge: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let percent: Int
    let tint: Color
    let limit: Int?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.percent == rhs.percent && lhs.tint == rhs.tint && lhs.limit == rhs.limit
    }

    var body: some View {
        let contrast = colorSchemeContrast == .increased
        let solid = reduceTransparency || contrast
        let track = solid ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.09)
        let fill = solid
            ? AnyShapeStyle(tint == .readableSecondary ? Color.primary : tint)
            : AnyShapeStyle(LinearGradient(colors: [tint.opacity(0.78), tint], startPoint: .leading, endPoint: .trailing))
        GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = CGFloat(min(100, max(0, percent))) / 100
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(track)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(fill)
                            .overlay {
                                if !solid {
                                    let glint = LinearGradient(colors: [.white.opacity(0.48), .clear, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom)
                                    Capsule().strokeBorder(glint, lineWidth: SaumStroke.regular)
                                }
                            }
                            .frame(width: width * fraction)
                    }
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(contrast ? 0.76 : solid ? 0.40 : 0.10), lineWidth: contrast ? SaumStroke.increased : SaumStroke.hairline))
                    .frame(height: 10)
                if let limit {
                    let tickWidth = min(width, contrast ? 6 : 4)
                    let center = (width * CGFloat(limit) / 100).rounded()
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white : Color.black)
                        .overlay(Capsule().strokeBorder(colorScheme == .dark ? Color.black : Color.white, lineWidth: SaumStroke.regular))
                        .frame(width: tickWidth, height: 16)
                        .offset(x: max(0, min(width - tickWidth, center - tickWidth / 2)))
                }
            }
            .frame(height: 16)
        }
        .frame(height: 16)
        .animation(reduceMotion ? nil : SaumMotion.metric, value: percent)
        .animation(reduceMotion ? nil : SaumMotion.panel, value: limit)
        .accessibilityHidden(true)
    }
}
