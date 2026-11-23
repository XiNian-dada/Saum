import SwiftUI

/// Lightweight SwiftUI Canvas sparkline for 60-second CPU & Memory trends.
struct SparklineView: View {
    let values: [Double]
    var maxValue: Double = 100
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard values.count >= 2, maxValue > 0 else { return }

            let width = size.width
            let height = size.height
            let stepX = width / CGFloat(values.count - 1)

            var linePath = Path()
            var fillPath = Path()

            for (idx, raw) in values.enumerated() {
                let x = CGFloat(idx) * stepX
                let clamped = min(max(raw / maxValue, 0), 1)
                let y = height - CGFloat(clamped) * (height - 2) - 1

                if idx == 0 {
                    linePath.move(to: CGPoint(x: x, y: y))
                    fillPath.move(to: CGPoint(x: x, y: height))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                } else {
                    linePath.addLine(to: CGPoint(x: x, y: y))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                }
            }

            if let lastX = values.indices.last.map({ CGFloat($0) * stepX }) {
                fillPath.addLine(to: CGPoint(x: lastX, y: height))
                fillPath.closeSubpath()
            }

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [color.opacity(0.24), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: height)
                )
            )
            context.stroke(linePath, with: .color(color), lineWidth: 1.4)
        }
        .frame(height: 20)
    }
}
