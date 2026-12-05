import SwiftUI
import SaumCore

// MARK: - Refined Vector Over-Ear Headsets (AirPods Max & Beats Over-Ear)

/// Pure SwiftUI vector over-ear headphones in Saum's crisp luminous peripheral language (no charging case).
/// - AirPods Max: open knit-mesh canopy headband + brushed aluminum earcups + Digital Crown nub.
/// - Beats Over-Ear: continuous satin-graphite arch headband + folding hinge collars + oval cushions + crimson accent.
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

            OverEarHeadphoneCanvas(model: model)
                .frame(width: 28, height: 26)
                .overlay {
                    if sweepPulse > 0.03 {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [.clear, Color.white.opacity(0.45 * sweepPulse), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: 8, height: 30)
                            .rotationEffect(.degrees(20))
                            .offset(x: -16 + 32 * unit)
                            .mask {
                                OverEarHeadphoneCanvas(model: model)
                                    .frame(width: 28, height: 26)
                            }
                    }
                }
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
        }
    }

    private func drawAirPodsMax(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let cx = w * 0.5

        // Translucent knit-mesh canopy inside the arched stainless frame.
        var canopy = Path()
        canopy.move(to: CGPoint(x: w * 0.16, y: h * 0.54))
        canopy.addCurve(
            to: CGPoint(x: w * 0.84, y: h * 0.54),
            control1: CGPoint(x: w * 0.15, y: h * 0.05),
            control2: CGPoint(x: w * 0.85, y: h * 0.05)
        )
        canopy.addLine(to: CGPoint(x: w * 0.78, y: h * 0.54))
        canopy.addCurve(
            to: CGPoint(x: w * 0.22, y: h * 0.54),
            control1: CGPoint(x: w * 0.78, y: h * 0.16),
            control2: CGPoint(x: w * 0.22, y: h * 0.16)
        )
        canopy.closeSubpath()
        ctx.fill(canopy, with: .color(Color.white.opacity(0.24)))

        // Outer stainless-steel arch rails + telescoping earcup stems.
        var outerBand = Path()
        outerBand.move(to: CGPoint(x: w * 0.15, y: h * 0.57))
        outerBand.addCurve(
            to: CGPoint(x: w * 0.85, y: h * 0.57),
            control1: CGPoint(x: w * 0.13, y: h * 0.04),
            control2: CGPoint(x: w * 0.87, y: h * 0.04)
        )
        ctx.stroke(
            outerBand,
            with: .linearGradient(
                Gradient(colors: [Color(white: 0.96), Color(white: 0.74)]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: h * 0.55)
            ),
            style: StrokeStyle(lineWidth: 1.55, lineCap: .round)
        )

        // Crisp inner arch border emphasizing AirPods Max's open knit canopy.
        var innerBand = Path()
        innerBand.move(to: CGPoint(x: w * 0.22, y: h * 0.48))
        innerBand.addCurve(
            to: CGPoint(x: w * 0.78, y: h * 0.48),
            control1: CGPoint(x: w * 0.24, y: h * 0.16),
            control2: CGPoint(x: w * 0.76, y: h * 0.16)
        )
        ctx.stroke(innerBand, with: .color(Color.white.opacity(0.55)), style: StrokeStyle(lineWidth: 0.75, lineCap: .round))

        // Brushed aluminum anodized earcups + soft inward memory-foam cushions.
        let aluminumFill: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [Color(white: 0.98), Color(white: 0.76)]),
            startPoint: CGPoint(x: 0, y: -6),
            endPoint: CGPoint(x: 0, y: 6)
        )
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
        var band = Path()
        band.move(to: CGPoint(x: w * 0.16, y: h * 0.60))
        band.addCurve(
            to: CGPoint(x: w * 0.84, y: h * 0.60),
            control1: CGPoint(x: w * 0.13, y: h * 0.04),
            control2: CGPoint(x: w * 0.87, y: h * 0.04)
        )
        ctx.stroke(
            band,
            with: .linearGradient(
                Gradient(colors: [Color(white: 0.48), Color(white: 0.26)]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: h * 0.60)
            ),
            style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
        )
        ctx.stroke(
            band,
            with: .color(.white.opacity(0.28)),
            style: StrokeStyle(lineWidth: 0.65, lineCap: .round)
        )

        // Metallic folding hinge collars.
        for sign in [-1.0, 1.0] {
            let hx = cx + CGFloat(sign) * w * 0.34
            ctx.fill(
                Path(roundedRect: CGRect(x: hx - 1.3, y: h * 0.49, width: 2.6, height: 1.15), cornerRadius: 0.4),
                with: .color(Color(white: 0.74))
            )
        }

        // Sculpted oval leatherette earcups + subtle crimson Beats medallion dot.
        let cupFill: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [Color(white: 0.46), Color(white: 0.22)]),
            startPoint: CGPoint(x: 0, y: -5.5),
            endPoint: CGPoint(x: 0, y: 5.5)
        )
        for sign in [-1.0, 1.0] {
            var cupCtx = ctx
            cupCtx.translateBy(x: cx + CGFloat(sign) * w * 0.275, y: h * 0.72)
            cupCtx.rotate(by: .degrees(sign * -14))

            // Padded oval inner leatherette cushion.
            let padRect = CGRect(x: sign < 0 ? 0.4 : -4.2, y: -5.2, width: 3.8, height: 10.4)
            cupCtx.fill(Path(ellipseIn: padRect), with: .color(Color(white: 0.18)))
            cupCtx.stroke(Path(ellipseIn: padRect), with: .color(.white.opacity(0.22)), lineWidth: 0.45)

            // Outer oval shell.
            let shellRect = CGRect(x: sign < 0 ? -3.3 : -1.1, y: -5.4, width: 4.4, height: 10.8)
            cupCtx.fill(Path(ellipseIn: shellRect), with: cupFill)
            cupCtx.stroke(Path(ellipseIn: shellRect), with: .color(.white.opacity(0.40)), lineWidth: 0.5)

            // Subtle Beats crimson medallion dot on the outer curve.
            let dotX: CGFloat = sign < 0 ? -2.2 : 0.6
            cupCtx.fill(
                Path(ellipseIn: CGRect(x: dotX, y: -0.9, width: 1.6, height: 1.8)),
                with: .color(Color(red: 0.91, green: 0.18, blue: 0.24))
            )
        }
    }

    private func drawBeatsFlex(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // U-shaped flexible neckband resting upward around collar contour.
        var collar = Path()
        collar.move(to: CGPoint(x: w * 0.22, y: h * 0.26))
        collar.addCurve(
            to: CGPoint(x: w * 0.78, y: h * 0.26),
            control1: CGPoint(x: w * 0.10, y: h * 0.92),
            control2: CGPoint(x: w * 0.90, y: h * 0.92)
        )
        ctx.stroke(
            collar,
            with: .linearGradient(
                Gradient(colors: [Color(white: 0.34), Color(white: 0.20)]),
                startPoint: CGPoint(x: 0, y: h * 0.2),
                endPoint: CGPoint(x: 0, y: h * 0.85)
            ),
            style: StrokeStyle(lineWidth: 2.1, lineCap: .round)
        )
        ctx.stroke(
            collar,
            with: .color(.white.opacity(0.24)),
            style: StrokeStyle(lineWidth: 0.5, lineCap: .round)
        )

        // Left & right magnetic earbud heads at top tips.
        for sign in [-1.0, 1.0] {
            let ex = w * 0.5 + CGFloat(sign) * w * 0.28
            let budRect = CGRect(x: ex - 2.3, y: h * 0.14, width: 4.6, height: 4.6)
            ctx.fill(Path(ellipseIn: budRect), with: .color(Color(white: 0.32)))
            ctx.stroke(Path(ellipseIn: budRect), with: .color(.white.opacity(0.40)), lineWidth: 0.45)
            ctx.fill(
                Path(ellipseIn: CGRect(x: ex - 0.75, y: h * 0.14 + 1.55, width: 1.5, height: 1.5)),
                with: .color(Color(red: 0.91, green: 0.18, blue: 0.24))
            )
        }
    }

    private func drawBeatsPill(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Horizontal capsule speaker silhouette.
        let pillRect = CGRect(x: w * 0.08, y: h * 0.30, width: w * 0.84, height: h * 0.40)
        let pillPath = Path(roundedRect: pillRect, cornerRadius: h * 0.20)
        ctx.fill(
            pillPath,
            with: .linearGradient(
                Gradient(colors: [Color(white: 0.44), Color(white: 0.20)]),
                startPoint: CGPoint(x: 0, y: pillRect.minY),
                endPoint: CGPoint(x: 0, y: pillRect.maxY)
            )
        )
        ctx.stroke(pillPath, with: .color(.white.opacity(0.42)), lineWidth: 0.55)

        // Inner front acoustic grille zone + signature crimson Beats center dot.
        let grilleRect = pillRect.insetBy(dx: 2.0, dy: 1.8)
        ctx.fill(
            Path(roundedRect: grilleRect, cornerRadius: grilleRect.height * 0.5),
            with: .color(Color(white: 0.15).opacity(0.82))
        )
        let dotSize: CGFloat = 2.4
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.5 - dotSize * 0.5, y: h * 0.5 - dotSize * 0.5, width: dotSize, height: dotSize)),
            with: .color(Color(red: 0.91, green: 0.18, blue: 0.24))
        )
    }
}
