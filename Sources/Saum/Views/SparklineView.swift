import SwiftUI
import SaumCore

/// Draws the bounded telemetry history. Hover and keyboard state live in a separate layer.
struct SparklineView: View {
    let samples: [TrendSample]
    var maxValue: Double = 100
    let color: Color
    var chartHeight: CGFloat = 24
    var leader: ((Date) -> String?)?
    var accessibilityTitle = ""
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let inset: CGFloat = 6
            if samples.count >= 2, let last = samples.last, maxValue.isFinite, maxValue > 0,
               size.width > 2 * inset, size.height > 2 * inset, samples.allSatisfy(\.value.isFinite) {
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
                let pixel = 1 / max(1, displayScale)
                let plot = SparklinePlot(
                    rect: rect,
                    step: rect.width / CGFloat(samples.count - 1),
                    maximum: maxValue,
                    pixel: pixel
                )
                ZStack {
                    Canvas { context, _ in
                        let points = samples.enumerated().map { plot.point(at: $0.offset, value: $0.element.value) }
                        drawTrace(in: &context, points: points, plot: rect, size: size, pixel: pixel)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    SparklineInteractionLayer(
                        samples: samples, plot: plot, size: size, pixel: pixel, color: color,
                        lastPoint: plot.point(at: samples.count - 1, value: last.value),
                        leader: leader, accessibilityTitle: accessibilityTitle
                    )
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

    private func drawTrace(in context: inout GraphicsContext, points: [CGPoint], plot: CGRect, size: CGSize, pixel: CGFloat) {
        guard points.count >= 2, let first = points.first, let last = points.last else { return }
        var guides = Path()
        for quarter in 1...3 {
            let y = alignedCoordinate(plot.minY + CGFloat(quarter) * plot.height / 4, pixel: pixel)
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

        drawBeacon(in: &context, at: last, color: color)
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
}

private struct SparklinePlot {
    let rect: CGRect
    let step: CGFloat
    let maximum: Double
    let pixel: CGFloat

    func point(at index: Int, value: Double) -> CGPoint {
        let fraction = CGFloat(min(max(value / maximum, 0), 1))
        let raw = CGPoint(x: rect.minX + CGFloat(index) * step, y: rect.maxY - fraction * rect.height)
        return alignedPlotPoint(raw, in: rect, pixel: pixel)
    }
}

private struct SparklineInteractionLayer: View {
    let samples: [TrendSample]
    let plot: SparklinePlot
    let size: CGSize
    let pixel: CGFloat
    let color: Color
    let lastPoint: CGPoint
    let leader: ((Date) -> String?)?
    let accessibilityTitle: String
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hoveredSample: (index: Int, sampleCount: Int)?
    @State private var accessibilitySelectedIndex: Int?

    private var navigationIndex: Int {
        let lastIndex = samples.count - 1
        return min(accessibilitySelectedIndex ?? lastIndex, lastIndex)
    }

    private var selection: (index: Int, sample: TrendSample, point: CGPoint)? {
        guard let hoveredSample, hoveredSample.sampleCount <= samples.count, samples.indices.contains(hoveredSample.index) else { return nil }
        let index = hoveredSample.index
        let sample = samples[index]
        return (index, sample, plot.point(at: index, value: sample.value))
    }

    var body: some View {
        let selection = selection
        Rectangle().fill(.clear)
            .contentShape(Rectangle())
            .overlay {
                if let selection {
                    Canvas { context, _ in
                        drawSelection(in: &context, at: selection.point, isLastSample: selection.index == samples.count - 1)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                if let selection {
                    tooltip(for: selection.sample)
                        .padding(.horizontal, SaumSpace.xxs)
                        .alignmentGuide(.leading) { dimensions in
                            let available = max(0, size.width - dimensions.width)
                            return -min(max(0, selection.point.x - dimensions.width / 2), available)
                        }
                        .alignmentGuide(.top) { $0.height + SaumSpace.xs }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .focusable()
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                selectSample(by: press.key == .rightArrow ? 1 : -1)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityTitle)
            .accessibilityValue(accessibilityValue(for: navigationIndex))
            .accessibilityAdjustableAction { direction in
                selectSample(by: direction == .increment ? 1 : -1)
            }
            .onContinuousHover { phase in
                let next: Int?
                switch phase {
                case .active(let location):
                    // The core selector already reserves 2.5 pt at each end for its dot.
                    let extra = plot.rect.minX - 2.5
                    next = TrendHoverSelection.index(at: location.x - extra, width: plot.rect.width + 5, sampleCount: samples.count)
                case .ended:
                    next = nil
                }
                if let next {
                    if hoveredSample?.index != next || hoveredSample?.sampleCount != samples.count {
                        hoveredSample = (next, samples.count)
                    }
                } else if hoveredSample != nil {
                    hoveredSample = nil
                }
            }
            .onChange(of: samples.count) { _, count in
                if let hoveredSample, hoveredSample.sampleCount > count { self.hoveredSample = nil }
                if let index = accessibilitySelectedIndex, index >= count { accessibilitySelectedIndex = count > 0 ? count - 1 : nil }
            }
            .onDisappear {
                hoveredSample = nil
                accessibilitySelectedIndex = nil
            }
    }

    private func drawSelection(in context: inout GraphicsContext, at point: CGPoint, isLastSample: Bool) {
        var crosshair = Path()
        crosshair.move(to: CGPoint(x: point.x, y: 0))
        crosshair.addLine(to: CGPoint(x: point.x, y: size.height))
        crosshair.move(to: CGPoint(x: plot.rect.minX, y: point.y))
        crosshair.addLine(to: CGPoint(x: plot.rect.maxX, y: point.y))

        var guides = context
        if !isLastSample {
            // Keep the trace's end marker above guides without redrawing it here.
            var mask = Path(CGRect(origin: .zero, size: size))
            mask.addEllipse(in: beaconBounds(at: lastPoint, radius: 3.5))
            guides.clip(to: mask, style: FillStyle(eoFill: true))
        }
        guides.stroke(crosshair, with: .color(.primary.opacity(0.26)), lineWidth: pixel)
        drawBeacon(in: &context, at: point, color: color, selected: true)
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
        let next = navigationIndex + offset
        guard samples.indices.contains(next) else { return }
        accessibilitySelectedIndex = next
        hoveredSample = (next, samples.count)
    }

    private func accessibilityValue(for index: Int) -> String {
        guard samples.indices.contains(index) else { return "—" }
        let sample = samples[index]
        let time = sample.timestamp.formatted(.dateTime.hour().minute().second())
        let value = (sample.value / 100).formatted(.percent.precision(.fractionLength(1)))
        return [time, value, leader?(sample.timestamp)].compactMap { $0 }.joined(separator: ", ")
    }
}

private func alignedCoordinate(_ coordinate: CGFloat, pixel: CGFloat) -> CGFloat {
    (floor(coordinate / pixel) + 0.5) * pixel
}

private func alignedPlotPoint(_ point: CGPoint, in rect: CGRect, pixel: CGFloat) -> CGPoint {
    let clamped = CGPoint(
        x: min(max(point.x, rect.minX), rect.maxX),
        y: min(max(point.y, rect.minY), rect.maxY)
    )
    let aligned = CGPoint(
        x: alignedCoordinate(clamped.x, pixel: pixel),
        y: alignedCoordinate(clamped.y, pixel: pixel)
    )
    return CGPoint(
        x: min(max(aligned.x, rect.minX), rect.maxX),
        y: min(max(aligned.y, rect.minY), rect.maxY)
    )
}

private func beaconBounds(at point: CGPoint, radius: CGFloat) -> CGRect {
    CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
}

private func drawBeacon(in context: inout GraphicsContext, at point: CGPoint, color: Color, selected: Bool = false) {
    func disc(_ radius: CGFloat) -> Path {
        Path(ellipseIn: beaconBounds(at: point, radius: radius))
    }
    context.fill(disc(selected ? 6 : 5), with: .color(color.opacity(selected ? 0.24 : 0.16)))
    context.fill(disc(selected ? 4 : 3.5), with: .color(Color(nsColor: .windowBackgroundColor)))
    context.fill(disc(selected ? 3 : 2.5), with: .color(color))
}
