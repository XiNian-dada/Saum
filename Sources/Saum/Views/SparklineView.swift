import SwiftUI
import SaumCore

/// Draws the bounded telemetry history published by AppState. Only a new sample or
/// a change in the selected sample needs to update the trace.
struct SparklineView: View {
    let samples: [TrendSample]
    var maxValue: Double = 100
    let color: Color
    var chartHeight: CGFloat = 24
    var leader: ((Date) -> String?)?
    var accessibilityTitle = ""
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredIndex: Int?
    @State private var accessibilitySelectedIndex: Int?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let inset: CGFloat = 6
            if samples.count >= 2, maxValue.isFinite, maxValue > 0,
               size.width > 2 * inset, size.height > 2 * inset, samples.allSatisfy(\.value.isFinite) {
                let plot = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
                let step = plot.width / CGFloat(samples.count - 1)
                Canvas { context, _ in
                    let points = samples.enumerated().map { index, sample in
                        let fraction = min(max(sample.value / maxValue, 0), 1)
                        return CGPoint(x: plot.minX + CGFloat(index) * step, y: plot.maxY - CGFloat(fraction) * plot.height)
                    }
                    drawTrace(in: &context, points: points, plot: plot, size: size)
                }
                .contentShape(Rectangle())
                .focusable()
                .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                    selectSample(by: press.key == .rightArrow ? 1 : -1)
                    return .handled
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityTitle)
                .accessibilityValue(accessibilityValue(for: accessibilitySelectedIndex ?? samples.count - 1))
                .accessibilityAdjustableAction { direction in
                    selectSample(by: direction == .increment ? 1 : -1)
                }
                .onContinuousHover { phase in
                    let next: Int?
                    switch phase {
                    case .active(let location):
                        // TrendHoverSelection already reserves 2.5 pt at each end for its standard dot.
                        let extra = inset - 2.5
                        next = TrendHoverSelection.index(at: location.x - extra, width: size.width - 2 * extra, sampleCount: samples.count)
                    case .ended:
                        next = nil
                    }
                    if next != hoveredIndex { hoveredIndex = next }
                }
                .overlay(alignment: .topLeading) {
                    if let hoveredIndex, samples.indices.contains(hoveredIndex) {
                        let x = plot.minX + CGFloat(hoveredIndex) * step
                        tooltip(for: samples[hoveredIndex])
                            .padding(.horizontal, SaumSpace.xxs)
                            .alignmentGuide(.leading) { dimensions in
                                let available = max(0, size.width - dimensions.width)
                                return -min(max(0, x - dimensions.width / 2), available)
                            }
                            .alignmentGuide(.top) { $0.height + SaumSpace.xs }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onChange(of: samples.count) { _, count in
                    if let index = hoveredIndex, index >= count { hoveredIndex = nil }
                    if let index = accessibilitySelectedIndex, index >= count { accessibilitySelectedIndex = max(0, count - 1) }
                }
                .onDisappear {
                    hoveredIndex = nil
                    accessibilitySelectedIndex = nil
                }
            }
        }
        .frame(height: chartHeight)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private func drawTrace(in context: inout GraphicsContext, points: [CGPoint], plot: CGRect, size: CGSize) {
        guard points.count >= 2, let first = points.first, let last = points.last else { return }
        let scale = max(1, displayScale)
        let pixel = 1 / scale
        func aligned(_ coordinate: CGFloat) -> CGFloat {
            (floor(coordinate * scale) + 0.5) * pixel
        }

        var guides = Path()
        for quarter in 1...3 {
            let y = aligned(plot.minY + CGFloat(quarter) * plot.height / 4)
            guides.move(to: CGPoint(x: plot.minX, y: y))
            guides.addLine(to: CGPoint(x: plot.maxX, y: y))
        }
        context.stroke(guides, with: .color(.primary.opacity(0.055)), lineWidth: pixel)

        let line = curve(through: points)
        var area = line
        area.addLine(to: CGPoint(x: last.x, y: size.height))
        area.addLine(to: CGPoint(x: first.x, y: size.height))
        area.closeSubpath()
        context.fill(
            area,
            with: .linearGradient(
                Gradient(colors: [color.opacity(0.28), color.opacity(0.11), color.opacity(0)]),
                startPoint: CGPoint(x: 0, y: line.boundingRect.minY),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: SaumStroke.glyph, lineCap: .round, lineJoin: .round))

        if let hoveredIndex, points.indices.contains(hoveredIndex) {
            let point = points[hoveredIndex]
            var crosshair = Path()
            crosshair.move(to: CGPoint(x: aligned(point.x), y: 0))
            crosshair.addLine(to: CGPoint(x: aligned(point.x), y: size.height))
            crosshair.move(to: CGPoint(x: plot.minX, y: aligned(point.y)))
            crosshair.addLine(to: CGPoint(x: plot.maxX, y: aligned(point.y)))
            context.stroke(crosshair, with: .color(.primary.opacity(0.26)), lineWidth: pixel)
            if hoveredIndex != points.count - 1 { drawBeacon(in: &context, at: last) }
            drawBeacon(in: &context, at: point, selected: true)
        } else {
            drawBeacon(in: &context, at: last)
        }
    }

    /// Harmonic-mean tangents keep flat runs level and prevent overshoot at peaks and valleys.
    private func curve(through points: [CGPoint]) -> Path {
        func tangent(at index: Int) -> CGFloat {
            if index == 0 { return points[1].y - points[0].y }
            let incoming = points[index].y - points[index - 1].y
            guard index + 1 < points.count else { return incoming }
            let outgoing = points[index + 1].y - points[index].y
            guard incoming * outgoing > 0 else { return 0 }
            return 2 * incoming * outgoing / (incoming + outgoing)
        }

        var path = Path()
        path.move(to: points[0])
        var slope = tangent(at: 0)
        for index in 1..<points.count {
            let previous = points[index - 1]
            let point = points[index]
            let dx = (point.x - previous.x) / 3
            let nextSlope = tangent(at: index)
            path.addCurve(
                to: point,
                control1: CGPoint(x: previous.x + dx, y: previous.y + slope / 3),
                control2: CGPoint(x: point.x - dx, y: point.y - nextSlope / 3)
            )
            slope = nextSlope
        }
        return path
    }

    private func drawBeacon(in context: inout GraphicsContext, at point: CGPoint, selected: Bool = false) {
        func disc(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        }
        context.fill(disc(selected ? 6 : 5), with: .color(color.opacity(selected ? 0.24 : 0.16)))
        context.fill(disc(selected ? 4 : 3.5), with: .color(Color(nsColor: .windowBackgroundColor)))
        context.fill(disc(selected ? 3 : 2.5), with: .color(color))
    }

    private func tooltip(for sample: TrendSample) -> some View {
        VStack(spacing: SaumSpace.xxs) {
            if let name = leader?(sample.timestamp) {
                Text(name).lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: SaumSpace.xs) {
                Text(sample.timestamp, format: .dateTime.hour().minute().second())
                    .foregroundStyle(Color.overviewSecondary(contrast))
                Text(sample.value / 100, format: .percent.precision(.fractionLength(1)))
                    .fontWeight(.semibold)
                    .layoutPriority(1)
            }
            .lineLimit(1)
            .monospacedDigit()
        }
        .font(.caption2.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SaumSpace.sm)
        .padding(.vertical, 3)
        .liquidGlassSurface(in: RoundedRectangle(cornerRadius: SaumRadius.chip, style: .continuous))
    }

    private func selectSample(by offset: Int) {
        let next = (accessibilitySelectedIndex ?? samples.count - 1) + offset
        guard samples.indices.contains(next) else { return }
        accessibilitySelectedIndex = next
        hoveredIndex = next
    }

    private func accessibilityValue(for index: Int) -> String {
        guard samples.indices.contains(index) else { return "—" }
        let sample = samples[index]
        let time = sample.timestamp.formatted(.dateTime.hour().minute().second())
        let value = (sample.value / 100).formatted(.percent.precision(.fractionLength(1)))
        return [time, value, leader?(sample.timestamp)].compactMap { $0 }.joined(separator: ", ")
    }
}
