import SwiftUI

/// Architecture: Places settings preview chips into a wrapping flow using deterministic size proposals.
/// Performance: Layout computes positions in one pass and carries no persistent cache state.
/// Troubleshooting: Inspect proposed width and subview ideal sizes when a chip wraps unexpectedly.
struct SettingsPreviewFlowLayout: Layout {
    var horizontalSpacing: CGFloat = SaumSpace.sm
    var verticalSpacing: CGFloat = SaumSpace.sm

    private struct Placement {
        let origin: CGPoint
        let proposal: ProposedViewSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
            subviews: subviews
        )
        for (subview, placement) in zip(subviews, arrangement.placements) {
            subview.place(
                at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                proposal: placement.proposal
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, placements: [Placement]) {
        let maxWidth = proposal.width ?? .infinity
        // SwiftUI can probe the minimum size with a zero-width proposal. Leave text measurement to a usable width.
        guard maxWidth > 0 else { return (.zero, []) }
        var placements: [Placement] = []
        placements.reserveCapacity(subviews.count)

        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let idealSize = subview.sizeThatFits(.unspecified)
            let needsWrapping = idealSize.width > maxWidth
            let childProposal = needsWrapping ? ProposedViewSize(width: maxWidth, height: nil) : .unspecified
            let size = needsWrapping ? subview.sizeThatFits(childProposal) : idealSize
            if currentX > 0 && currentX + idealSize.width > maxWidth {
                currentX = 0
                currentY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            placements.append(Placement(origin: CGPoint(x: currentX, y: currentY), proposal: childProposal))
            lineHeight = max(lineHeight, size.height)
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
        }

        let totalHeight = subviews.isEmpty ? 0 : currentY + lineHeight
        let totalWidth = maxWidth.isFinite ? maxWidth : usedWidth
        return (CGSize(width: totalWidth, height: totalHeight), placements)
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
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SaumSpace.md)
            .padding(.vertical, SaumSpace.xs)
            .background(fillColor, in: shape)
            .overlay(
                shape.strokeBorder(strokeColor, lineWidth: isHighContrast ? SaumStroke.increased : SaumStroke.hairline)
            )
            .opacity(isDisabled ? 0.65 : (configuration.isPressed ? 0.85 : 1.0))
            .contentShape(shape)
    }
}
