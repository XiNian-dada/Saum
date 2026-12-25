import SwiftUI
import SaumCore

enum NotchBatteryRingMetrics {
    static let standardSize: CGFloat = 24
}

/// Resolve both endpoints on each animation frame. A zero-length round stroke can
/// leave a dot, and two overlapping caps can create a bright seam at full charge.
private struct NotchBatteryArc: Shape {
    var progress: CGFloat
    let inset: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress > 0, rect.width > 2 * inset, rect.height > 2 * inset else { return Path() }
        let circle = Path(ellipseIn: rect.insetBy(dx: inset, dy: inset))
        return progress >= 1 ? circle : circle.trimmedPath(from: 0, to: progress)
    }
}

/// Shared circular battery level ring for Notch Island cards and peripheral badges,
/// using unified semantic battery thresholds (`HealthLevel.battery`).
struct NotchBatteryRingView<Center: View>: View {
    static var standardSize: CGFloat { 24 }
    let percent: Int
    var isCharging: Bool = false
    var size: CGFloat = NotchBatteryRingMetrics.standardSize
    var lineWidth: CGFloat = 2.0
    var trackOpacity: Double = 0.20
    var progressOverride: CGFloat? = nil
    @ViewBuilder let center: () -> Center
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static func ringColor(percent: Int, isCharging: Bool = false) -> Color {
        switch HealthLevel.battery(percent: percent, isCharging: isCharging) {
        case .critical: return SaumPalette.critical
        case .warning: return SaumPalette.warning
        case .healthy: return isCharging ? SaumPalette.normal : NotchInk.secondary
        }
    }

    var body: some View {
        let clamped = min(100, max(0, percent))
        let color = Self.ringColor(percent: clamped, isCharging: isCharging)
        let trim = clamped == 0 ? 0 : min(1, max(0, progressOverride ?? CGFloat(clamped) / 100.0))
        let inset = lineWidth * 0.5
        let ring = Circle().inset(by: inset)
        let arc = NotchBatteryArc(progress: trim, inset: inset)
        let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        let increased = contrast == .increased

        ZStack {
            ring.stroke(.white.opacity(increased ? max(0.30, trackOpacity) : trackOpacity), lineWidth: lineWidth)
            arc.stroke(color, style: stroke)
                .overlay {
                    if !increased && !reduceTransparency {
                        // Use the same trim and end caps so the highlight never leads the charge.
                        arc.stroke(AngularGradient(stops: [
                            .init(color: .white.opacity(0.16), location: 0),
                            .init(color: .white.opacity(0.32), location: 0.08),
                            .init(color: .clear, location: 0.28),
                            .init(color: .clear, location: 0.72),
                            .init(color: .white.opacity(0.16), location: 1)
                        ], center: .center), style: stroke)
                    }
                }
                .rotationEffect(.degrees(-90))
            center()
                .monospacedDigit()
        }
        .frame(width: size, height: size)
    }
}
