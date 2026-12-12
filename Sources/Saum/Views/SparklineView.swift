import SwiftUI

/// Lightweight SwiftUI Canvas sparkline with smooth midpoint curves and live endpoint glow.
struct SparklineView: View {
    let values: [Double]
    var maxValue: Double = 100
    let color: Color
    var chartHeight: CGFloat = 24

    var body: some View {
        Canvas { context, size in
            guard values.count >= 2, maxValue > 0 else { return }

            let width = max(0, size.width - 5)
            let height = size.height
            let stepX = width / CGFloat(values.count - 1)

            let points: [CGPoint] = values.enumerated().map { idx, raw in
                let x = 2.5 + CGFloat(idx) * stepX
                let clamped = min(max(raw / maxValue, 0), 1)
                let y = height - CGFloat(clamped) * (height - 6) - 3
                return CGPoint(x: x, y: y)
            }

            var linePath = Path()
            var fillPath = Path()

            if let first = points.first {
                linePath.move(to: first)
                fillPath.move(to: CGPoint(x: first.x, y: height))
                fillPath.addLine(to: first)

                if points.count == 2 {
                    linePath.addLine(to: points[1])
                    fillPath.addLine(to: points[1])
                } else {
                    for idx in 1..<points.count {
                        let prev = points[idx - 1]
                        let curr = points[idx]
                        let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
                        linePath.addQuadCurve(to: mid, control: prev)
                        fillPath.addQuadCurve(to: mid, control: prev)
                    }
                    if let last = points.last {
                        linePath.addLine(to: last)
                        fillPath.addLine(to: last)
                    }
                }
            }

            if let last = points.last {
                fillPath.addLine(to: CGPoint(x: last.x, y: height))
                fillPath.closeSubpath()

                context.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [color.opacity(0.24), .clear]),
                        startPoint: CGPoint(x: 0, y: linePath.boundingRect.minY),
                        endPoint: CGPoint(x: 0, y: height)
                    )
                )
                context.stroke(
                    linePath,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                )

                let dotRect = CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: dotRect), with: .color(color))
            }
        }
        .frame(height: chartHeight)
    }
}
