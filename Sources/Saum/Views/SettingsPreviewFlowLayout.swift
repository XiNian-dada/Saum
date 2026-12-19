import SwiftUI

/// Architecture: Places settings preview chips into a wrapping flow using deterministic size proposals.
/// Performance: Layout computes positions in one pass and carries no persistent cache state.
/// Troubleshooting: Inspect proposed width and subview ideal sizes when a chip wraps unexpectedly.
struct SettingsPreviewFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
            subviews: subviews
        )
        for (subview, position) in zip(subviews, arrangement.positions) {
            subview.place(
                at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        let maxWidth = proposal.width ?? .infinity
        var positions: [CGPoint] = []
        positions.reserveCapacity(subviews.count)

        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            positions.append(CGPoint(x: currentX, y: currentY))
            lineHeight = max(lineHeight, size.height)
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
        }

        let totalHeight = subviews.isEmpty ? 0 : currentY + lineHeight
        let totalWidth = maxWidth.isFinite ? maxWidth : usedWidth
        return (CGSize(width: totalWidth, height: totalHeight), positions)
    }
}

struct SettingsPreviewChipButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let isDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        let shape = RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous)
        let fillColor: Color = {
            if configuration.isPressed {
                return Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.11)
            }
            return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055)
        }()
        let strokeColor = Color.primary.opacity(isHighContrast ? 0.36 : 0.12)

        configuration.label
            .font(.caption)
            .foregroundStyle(isDisabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(fillColor, in: shape)
            .overlay(
                shape.strokeBorder(strokeColor, lineWidth: isHighContrast ? 1.0 : 0.5)
            )
            .opacity(isDisabled ? 0.65 : (configuration.isPressed ? 0.85 : 1.0))
            .contentShape(shape)
    }
}
