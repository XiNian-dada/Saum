import SwiftUI

/// Both slots start at the straight wall, after the ear radius has been removed.
/// Insets affect the contents only. Each slot occupies exactly `wing` points.
struct NotchWingLayout<Leading: View, Trailing: View>: View {
    let wing: CGFloat
    let cutout: CGFloat
    let height: CGFloat
    private let alignsToOuterEdges: Bool
    private let leading: Leading
    private let trailing: Trailing

    init(
        wing: CGFloat, cutout: CGFloat, height: CGFloat, alignsToOuterEdges: Bool = false,
        @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing
    ) {
        self.wing = wing
        self.cutout = cutout
        self.height = height
        self.alignsToOuterEdges = alignsToOuterEdges
        self.leading = leading()
        self.trailing = trailing()
    }

    static func contentWidth(for wing: CGFloat) -> CGFloat {
        max(0, wing - NotchLayout.wingOuterInset - NotchLayout.cutoutGap)
    }

    var body: some View {
        HStack(spacing: cutout) {
            slot(leading, outerEdge: .leading)
            slot(trailing, outerEdge: .trailing)
        }
    }

    private func slot<Content: View>(_ content: Content, outerEdge: HorizontalAlignment) -> some View {
        let isLeading = outerEdge == .leading
        let alignment: Alignment = isLeading ? .leading : .trailing
        return content
            .frame(width: alignsToOuterEdges ? Self.contentWidth(for: wing) : wing, height: height,
                   alignment: alignsToOuterEdges ? alignment : .center)
            .padding(isLeading ? .leading : .trailing, alignsToOuterEdges ? min(wing, NotchLayout.wingOuterInset) : 0)
            .frame(width: wing, alignment: alignsToOuterEdges ? alignment : .center)
    }
}
