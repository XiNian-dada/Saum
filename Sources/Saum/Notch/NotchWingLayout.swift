import SwiftUI

/// Both slots start at the straight wall, after the ear radius has been removed.
/// The camera gap and slot centers stay fixed as a label or device state changes.
struct NotchWingLayout<Leading: View, Trailing: View>: View {
    let wing: CGFloat
    let cutout: CGFloat
    let height: CGFloat
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: cutout) {
            leading.frame(width: wing, height: height)
            trailing.frame(width: wing, height: height)
        }
    }
}
