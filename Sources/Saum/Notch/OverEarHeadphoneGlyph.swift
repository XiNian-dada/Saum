import SwiftUI
import SaumCore

// MARK: - Refined Vector Over-Ear Headsets (AirPods Max & Beats Over-Ear)

/// Architecture: selects a model-specific Canvas drawing while animating a shared front-facing 54 × 28 point glyph.
/// Invariant: local normalized paths keep their physical scale. Sweep sheen is source-atop clipped to the glyph.
/// Troubleshooting: if the band or cups jump, check fixed frame order and model selection before changing path coordinates.
/// Pure SwiftUI vector over-ear headphones in Saum's crisp luminous peripheral language (no charging case).
/// - AirPods Max: open knit-mesh canopy headband + brushed aluminum earcups + Digital Crown nub.
struct OverEarHeadphoneGlyph: View, Animatable {
    let model: AirPodsModel
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let unit = min(max(progress, 0), 1)
        let sweepPulse = sin(unit * .pi)
        let isMax = model == .airPodsMax
        let yawDegrees: Double = (isMax ? -22.0 : 20.0) * (1.0 - unit)
        let settleY: CGFloat = -2.2 * (1.0 - unit)
        let scale: CGFloat = 0.94 + 0.06 * unit

        ZStack {
            // Subtle studio halo pulse on magnetic arrival.
            if sweepPulse > 0.03 {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.18 * sweepPulse), .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: 15
                        )
                    )
                    .frame(width: 30, height: 26)
            }

            OverEarHeadphoneCanvas(model: model, sweepPulse: sweepPulse, progress: unit)
                .frame(width: 28, height: 26)
                .rotation3DEffect(.degrees(yawDegrees), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                .offset(y: settleY)
        }
        .frame(width: 54, height: 28)
        .scaleEffect(scale)
        .opacity(0.76 + 0.24 * unit)
    }
}

private struct OverEarHeadphoneCanvas: View {
    let model: AirPodsModel
    let sweepPulse: CGFloat
    let progress: CGFloat

    var body: some View {
        Canvas { ctx, size in
            switch model {
            case .airPodsMax:
                drawAirPodsMax(in: ctx, size: size)
            case .beatsFlex:
                drawBeatsFlex(in: ctx, size: size)
            case .beatsPill:
                drawBeatsPill(in: ctx, size: size)
            default:
                drawBeatsOverEar(in: ctx, size: size)
            }

            guard sweepPulse > 0.03 else { return }
            var sheenContext = ctx
            sheenContext.blendMode = .sourceAtop
            sheenContext.translateBy(
                x: size.width * 0.5 - 16 + 32 * progress,
                y: size.height * 0.5
            )
            sheenContext.rotate(by: .degrees(20))
            let sheenRect = CGRect(x: -4, y: -15, width: 8, height: 30)
            sheenContext.fill(
                Path(sheenRect),
                with: .linearGradient(
                    Gradient(colors: [.clear, Color.white.opacity(0.45 * sweepPulse), .clear]),
                    startPoint: CGPoint(x: sheenRect.minX, y: 0),
                    endPoint: CGPoint(x: sheenRect.maxX, y: 0)
                )
            )
        }
    }

    /// Keep normalized control points literal: different models share construction, not geometry.
    private func bandPath(size: CGSize, ends: ClosedRange<CGFloat>, baseline: CGFloat, controls: ClosedRange<CGFloat>, controlY: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: size.width * ends.lowerBound, y: size.height * baseline))
            path.addCurve(
                to: CGPoint(x: size.width * ends.upperBound, y: size.height * baseline),
                control1: CGPoint(x: size.width * controls.lowerBound, y: size.height * controlY),
                control2: CGPoint(x: size.width * controls.upperBound, y: size.height * controlY)
            )
        }
    }

    /// Reuse the same immutable path for its fill and hairline so their edges stay perfectly aligned.
    private func drawOval(_ rect: CGRect, in context: GraphicsContext, fill: GraphicsContext.Shading,
                          outline: Color, width: CGFloat) {
        AirPodsVectorDrawing.fillAndStroke(Path(ellipseIn: rect), in: context, fill: fill, outline: outline, lineWidth: width)
    }

    private func grayscaleGradient(_ shades: [Double], from start: CGFloat, to end: CGFloat) -> GraphicsContext.Shading {
        AirPodsVectorDrawing.linearGradient(
            shades.map { Color(white: $0) },
            from: CGPoint(x: 0, y: start),
            to: CGPoint(x: 0, y: end)
        )
    }

    private func stroke(_ path: Path, in context: GraphicsContext, with shading: GraphicsContext.Shading, width: CGFloat) {
        context.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: .round))
    }

    private func drawAirPodsMax(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let cx = w * 0.5

        // Translucent knit-mesh canopy inside the arched stainless frame.
        var canopy = bandPath(size: size, ends: 0.16...0.84, baseline: 0.54, controls: 0.15...0.85, controlY: 0.05)
        canopy.addLine(to: CGPoint(x: w * 0.78, y: h * 0.54))
        canopy.addCurve(
            to: CGPoint(x: w * 0.22, y: h * 0.54),
            control1: CGPoint(x: w * 0.78, y: h * 0.16),
            control2: CGPoint(x: w * 0.22, y: h * 0.16)
        )
        canopy.closeSubpath()
        ctx.fill(canopy, with: .color(Color.white.opacity(0.24)))

        // Outer stainless-steel arch rails + telescoping earcup stems.
        let outerBand = bandPath(size: size, ends: 0.15...0.85, baseline: 0.57, controls: 0.13...0.87, controlY: 0.04)
        stroke(outerBand, in: ctx, with: grayscaleGradient([0.96, 0.74], from: 0, to: h * 0.55), width: 1.55)

        // Crisp inner arch border emphasizing AirPods Max's open knit canopy.
        let innerBand = bandPath(size: size, ends: 0.22...0.78, baseline: 0.48, controls: 0.24...0.76, controlY: 0.16)
        stroke(innerBand, in: ctx, with: .color(Color.white.opacity(0.55)), width: 0.75)

        // Brushed aluminum anodized earcups + soft inward memory-foam cushions.
        let aluminumFill = grayscaleGradient([0.98, 0.76], from: -6, to: 6)
        for sign in [-1.0, 1.0] {
            var cupCtx = ctx
            cupCtx.translateBy(x: cx + CGFloat(sign) * w * 0.285, y: h * 0.72)
            cupCtx.rotate(by: .degrees(sign * -13))

            // Memory-foam inner cushion (facing inward toward center).
            let cushionRect = CGRect(x: sign < 0 ? 0.6 : -4.4, y: -5.4, width: 3.8, height: 10.8)
            cupCtx.fill(Path(roundedRect: cushionRect, cornerRadius: 1.9), with: .color(Color(white: 0.52)))
            let cushionInner = CGRect(x: sign < 0 ? 1.8 : -3.4, y: -4.4, width: 1.6, height: 8.8)
            cupCtx.fill(Path(roundedRect: cushionInner, cornerRadius: 0.8), with: .color(Color(white: 0.30)))

            // Rounded-rectangular anodized aluminum shell.
            let shellRect = CGRect(x: sign < 0 ? -3.4 : -1.0, y: -5.7, width: 4.4, height: 11.4)
            let shellPath = Path(roundedRect: shellRect, cornerRadius: 2.1)
            cupCtx.fill(shellPath, with: aluminumFill)
            cupCtx.stroke(shellPath, with: .color(.white.opacity(0.60)), lineWidth: 0.5)

            // Signature Digital Crown nub at top of right earcup.
            if sign > 0 {
                let crown = CGRect(x: 0.4, y: -6.7, width: 1.7, height: 1.35)
                cupCtx.fill(Path(roundedRect: crown, cornerRadius: 0.45), with: .color(Color(white: 0.90)))
            }
        }
    }

    private func drawBeatsOverEar(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let cx = w * 0.5

        // Continuous sculpted matte-graphite arch headband.
        let band = bandPath(size: size, ends: 0.16...0.84, baseline: 0.60, controls: 0.13...0.87, controlY: 0.04)
        stroke(band, in: ctx, with: grayscaleGradient([0.48, 0.26], from: 0, to: h * 0.60), width: 2.8)
        stroke(band, in: ctx, with: .color(.white.opacity(0.28)), width: 0.65)

        // Metallic folding hinge collars.
        for sign in [-1.0, 1.0] {
            let hx = cx + CGFloat(sign) * w * 0.34
            ctx.fill(
                Path(roundedRect: CGRect(x: hx - 1.3, y: h * 0.49, width: 2.6, height: 1.15), cornerRadius: 0.4),
                with: .color(Color(white: 0.74))
            )
        }

        let cupFill = grayscaleGradient([0.46, 0.22], from: -5.5, to: 5.5)
        for sign in [-1.0, 1.0] {
            var cupCtx = ctx
            cupCtx.translateBy(x: cx + CGFloat(sign) * w * 0.275, y: h * 0.72)
            cupCtx.rotate(by: .degrees(sign * -14))
            if model == .beatsSolo4 { cupCtx.scaleBy(x: 0.89, y: 0.84) }

            // Padded oval inner leatherette cushion.
            let padRect = CGRect(x: sign < 0 ? 0.4 : -4.2, y: -5.2, width: 3.8, height: 10.4)
            drawOval(padRect, in: cupCtx, fill: .color(Color(white: 0.18)), outline: .white.opacity(0.22), width: 0.45)

            // Outer oval shell.
            let shellRect = CGRect(x: sign < 0 ? -3.3 : -1.1, y: -5.4, width: 4.4, height: 10.8)
            drawOval(shellRect, in: cupCtx, fill: cupFill, outline: .white.opacity(0.40), width: 0.5)

            let mark = CGRect(x: sign < 0 ? -2.1 : 0.5, y: -1.2, width: 1.6, height: 2.4)
            cupCtx.stroke(BeatsMark().path(in: mark), with: .color(.white.opacity(0.7)), lineWidth: 0.38)
        }
    }

    private func drawBeatsFlex(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // U-shaped flexible neckband resting upward around collar contour.
        let collar = bandPath(size: size, ends: 0.22...0.78, baseline: 0.26, controls: 0.10...0.90, controlY: 0.92)
        stroke(collar, in: ctx, with: grayscaleGradient([0.34, 0.20], from: h * 0.2, to: h * 0.85), width: 2.1)
        stroke(collar, in: ctx, with: .color(.white.opacity(0.24)), width: 0.5)

        // Left & right magnetic earbud heads at top tips.
        for sign in [-1.0, 1.0] {
            let ex = w * 0.5 + CGFloat(sign) * w * 0.28
            let budRect = CGRect(x: ex - 2.3, y: h * 0.14, width: 4.6, height: 4.6)
            drawOval(budRect, in: ctx, fill: .color(Color(white: 0.32)), outline: .white.opacity(0.40), width: 0.45)
            let mark = CGRect(x: ex - 0.8, y: budRect.midY - 1.2, width: 1.6, height: 2.4)
            ctx.stroke(BeatsMark().path(in: mark), with: .color(.white.opacity(0.8)), lineWidth: 0.38)
        }
    }

    private func drawBeatsPill(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Horizontal capsule speaker silhouette.
        let pillRect = CGRect(x: w * 0.08, y: h * 0.30, width: w * 0.84, height: h * 0.40)
        let pillPath = Path(roundedRect: pillRect, cornerRadius: h * 0.20)
        ctx.fill(pillPath, with: grayscaleGradient([0.44, 0.20], from: pillRect.minY, to: pillRect.maxY))
        ctx.stroke(pillPath, with: .color(.white.opacity(0.42)), lineWidth: 0.55)

        let grilleRect = pillRect.insetBy(dx: 2.0, dy: 1.8)
        ctx.fill(
            Path(roundedRect: grilleRect, cornerRadius: grilleRect.height * 0.5),
            with: .color(Color(white: 0.15).opacity(0.82))
        )
        let mark = CGRect(x: pillRect.midX - 1.3, y: pillRect.midY - 1.95, width: 2.6, height: 3.9)
        ctx.stroke(BeatsMark().path(in: mark), with: .color(.white.opacity(0.85)), lineWidth: 0.58)
    }
}
