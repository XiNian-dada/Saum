import SwiftUI
import SaumCore

/// Architecture: Draws a bounded telemetry history from values sampled by AppState.
/// Performance: This view performs no sampling or timers. Closed panels stop publishing history upstream.
/// Troubleshooting: Check sample ordering, empty history, and the supplied range before investigating a flat line.
struct SparklineView: View {
    let samples: [TrendSample]
    var maxValue: Double = 100
    let color: Color
    var chartHeight: CGFloat = 24
    var leader: ((Date) -> String?)?
    @State private var hoveredIndex: Int?

    var body: some View {
        Canvas { context, size in
            guard samples.count >= 2, maxValue > 0 else { return }

            let width = max(0, size.width - 5)
            let height = size.height
            let stepX = width / CGFloat(samples.count - 1)

            let points: [CGPoint] = samples.enumerated().map { idx, sample in
                let x = 2.5 + CGFloat(idx) * stepX
                let clamped = min(max(sample.value / maxValue, 0), 1)
                let y = height - CGFloat(clamped) * (height - 6) - 3
                return CGPoint(x: x, y: y)
            }

            guard let first = points.first, let last = points.last else { return }

            var linePath = Path()
            linePath.move(to: first)
            if points.count == 2 {
                linePath.addLine(to: last)
            } else {
                for idx in 1..<points.count {
                    let prev = points[idx - 1]
                    let curr = points[idx]
                    let middle = (prev.x + curr.x) / 2
                    linePath.addCurve(
                        to: curr,
                        control1: CGPoint(x: middle, y: prev.y),
                        control2: CGPoint(x: middle, y: curr.y)
                    )
                }
            }

            var fillPath = linePath
            fillPath.addLine(to: CGPoint(x: last.x, y: height))
            fillPath.addLine(to: CGPoint(x: first.x, y: height))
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
        .frame(height: chartHeight)
        .overlay {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    if let hoveredIndex, samples.indices.contains(hoveredIndex) {
                        let sample = samples[hoveredIndex]
                        let fraction = samples.count > 1 ? CGFloat(hoveredIndex) / CGFloat(samples.count - 1) : 0
                        let horizontalPosition = 2.5 + fraction * max(0, geometry.size.width - 5)
                        let verticalPosition = chartHeight - CGFloat(min(max(sample.value / maxValue, 0), 1)) * (chartHeight - 6) - 3
                        Path { path in
                            path.move(to: CGPoint(x: horizontalPosition, y: 0))
                            path.addLine(to: CGPoint(x: horizontalPosition, y: chartHeight))
                        }
                        .stroke(color.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        Circle()
                            .fill(color)
                            .frame(width: 5, height: 5)
                            .position(x: horizontalPosition, y: verticalPosition)
                        VStack(spacing: 2) {
                            if let name = leader?(sample.timestamp) {
                                Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: max(96, geometry.size.width - 16))
                            }
                            HStack(spacing: 6) {
                            Text(sample.timestamp, format: .dateTime.hour().minute().second())
                            Text(sample.value, format: .number.precision(.fractionLength(1))) + Text(verbatim: "%")
                            }
                        }
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .liquidGlassSurface(in: RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous))
                        .frame(maxWidth: .infinity, alignment: fraction < 0.5 ? .leading : .trailing)
                        .offset(y: leader?(sample.timestamp) == nil ? -23 : -37)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    let next: Int?
                    switch phase {
                    case .active(let location):
                        next = TrendHoverSelection.index(at: location.x, width: geometry.size.width, sampleCount: samples.count)
                    case .ended:
                        next = nil
                    }
                    if next != hoveredIndex { hoveredIndex = next }
                }
            }
        }
        .onDisappear { hoveredIndex = nil }
    }
}
