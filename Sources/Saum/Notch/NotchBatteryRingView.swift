import SwiftUI
import SaumCore

enum NotchBatteryRingMetrics {
    static let standardSize: CGFloat = 24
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
        let trim = progressOverride ?? CGFloat(clamped) / 100.0
        let inset = lineWidth * 0.5

        ZStack {
            Circle()
                .inset(by: inset)
                .stroke(Color.white.opacity(trackOpacity), lineWidth: lineWidth)
            Circle()
                .inset(by: inset)
                .trim(from: 0, to: trim)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center()
        }
        .frame(width: size, height: size)
    }
}
