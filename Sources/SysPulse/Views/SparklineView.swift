import SwiftUI

/// Lightweight SwiftUI Canvas sparkline with smooth midpoint curves and live endpoint glow.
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

            let points: [CGPoint] = values.enumerated().map { idx, raw in
                let x = CGFloat(idx) * stepX
                let clamped = min(max(raw / maxValue, 0), 1)
                let y = height - CGFloat(clamped) * (height - 4) - 2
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
                        Gradient(colors: [color.opacity(0.22), .clear]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: height)
                    )
                )
                context.stroke(
                    linePath,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                )

                let haloRect = CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: haloRect), with: .color(color.opacity(0.25)))

                let dotRect = CGRect(x: last.x - 1.75, y: last.y - 1.75, width: 3.5, height: 3.5)
                context.fill(Path(ellipseIn: dotRect), with: .color(color))
            }
        }
        .frame(height: 24)
    }
}
