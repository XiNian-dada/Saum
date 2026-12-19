import SwiftUI
import SaumCore

/// Architecture: maps ear placement to a continuous GeometryEffect and draws per-model earbud silhouettes in Canvas.
/// Invariant: the left bud is authored in local coordinates. The right bud mirrors that geometry about its own canvas.
/// Troubleshooting: for inverted tips or clipped lifts, verify the inward-facing axis, mirrored transform, and rim clearance.
enum AirPodsVectorDrawing {
    static func linearGradient(
        _ colors: [Color],
        from startPoint: CGPoint,
        to endPoint: CGPoint
    ) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors), startPoint: startPoint, endPoint: endPoint)
    }

    static func fillRadialGradient(
        _ context: GraphicsContext, in rect: CGRect, colors: [Color], endRadius: CGFloat
    ) {
        context.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: colors),
                center: CGPoint(x: rect.midX, y: rect.midY),
                startRadius: 0.5,
                endRadius: endRadius
            )
        )
    }

    static func fillAndStroke(
        _ path: Path,
        in context: GraphicsContext,
        fill: GraphicsContext.Shading,
        outline: Color,
        lineWidth: CGFloat
    ) {
        context.fill(path, with: fill)
        context.stroke(path, with: .color(outline), lineWidth: lineWidth)
    }

    static func fillRounded(
        _ context: GraphicsContext,
        at center: CGPoint,
        angle: Angle,
        size: CGSize,
        radius: CGFloat,
        color: Color
    ) {
        var transformed = context
        transformed.translateBy(x: center.x, y: center.y)
        transformed.rotate(by: angle)
        transformed.fill(
            Path(roundedRect: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height), cornerRadius: radius),
            with: .color(color)
        )
    }

    static func fillEllipse(_ context: GraphicsContext, at center: CGPoint, angle: Angle, size: CGSize, color: Color) {
        var transformed = context
        transformed.translateBy(x: center.x, y: center.y)
        transformed.rotate(by: angle)
        transformed.fill(
            Path(ellipseIn: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)),
            with: .color(color)
        )
    }
}

struct AirPodsEarLift: GeometryEffect {
    struct Metrics: Sendable {
        let tx: CGFloat
        let ty: CGFloat
        let angle: CGFloat
        let scale: CGFloat
    }

    nonisolated static func metrics(
        lift: CGFloat,
        direction: CGFloat,
        spec: AirPodsCaseSpec,
        seatedY: CGFloat
    ) -> Metrics {
        let unit = min(max(lift, 0), 1)
        let arc = max(0, lift)
        let tx = direction * spec.budSpreadX * arc * arc
        let ty = (spec.liftedCenter.y - seatedY) * lift
        let convergence = spec.liftedCenter.x * CGFloat(AirPods3DSceneRig.unitScale) * sin(AirPodsCaseSpec.viewingPitch) / CGFloat(AirPods3DSceneRig.cameraZ)
        let tilt = spec.isDarkShell ? 0.18 * sin(unit * .pi) : convergence * unit
        let angle = direction * (spec.budSeatedTilt * (1 - unit) + tilt)
        let scale = 0.86 + 0.14 * unit
        return Metrics(tx: tx, ty: ty, angle: angle, scale: scale)
    }

    var lift: CGFloat
    let direction: CGFloat
    let spec: AirPodsCaseSpec
    let seatedY: CGFloat

    nonisolated var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    nonisolated func effectValue(size: CGSize) -> ProjectionTransform {
        // Lead vertically to clear the front rim, then fan along a clean arc with subtle mid-flight tilt.
        let m = Self.metrics(lift: lift, direction: direction, spec: spec, seatedY: seatedY)
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        var transform = CGAffineTransform(translationX: m.tx + cx, y: m.ty + cy)
        transform = transform.rotated(by: m.angle)
        transform = transform.scaledBy(x: m.scale, y: m.scale)
        transform = transform.translatedBy(x: -cx, y: -cy)
        return ProjectionTransform(transform)
    }
}

// MARK: - Per-Model Hand-Drawn Vector Earbuds

/// Pure SwiftUI vector earbud silhouettes modeled after each Apple AirPods & Beats generation.
/// Left earbuds draw natively and Right earbuds mirror horizontally for exact bilateral symmetry.
/// Orientation convention:
/// - AirPods 3 / 4 / Pro 1 / Pro 2 / Pro 3 / Beats Fit Pro: Left speaker/silicone tip points RIGHT (inward).
///   Right speaker/silicone tip points LEFT (inward), matching the real front-facing charging case.
/// - AirPods 1 / 2: classic tall slender silhouette with long vertical stem & round acoustic head.
struct AirPodsVectorEarbud: View {
    let model: AirPodsModel
    let right: Bool

    private var canvasSize: CGSize {
        AirPodsCaseSpec.spec(for: model).budCanvasSize
    }

    var body: some View {
        let size = canvasSize
        Canvas { context, canvasSize in
            var ctx = context
            if right {
                ctx.translateBy(x: canvasSize.width, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            switch model {
            case .airPodsGen1_2:
                drawGen1_2(in: &ctx, size: canvasSize)
            case .airPodsGen3:
                drawGen3(in: &ctx, size: canvasSize)
            case .airPodsGen4:
                drawGen4(in: &ctx, size: canvasSize)
            case .airPodsPro1:
                drawPro(in: &ctx, size: canvasSize, generation: 1)
            case .airPodsPro3:
                drawPro(in: &ctx, size: canvasSize, generation: 3)
            case .beatsEarbuds, .powerbeatsPro2, .powerbeatsFit, .beatsSoloBuds, .beatsStudioBudsPlus:
                drawBeats(in: ctx, size: canvasSize)
            default:
                drawPro(in: &ctx, size: canvasSize, generation: 2)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func porcelainFill(in size: CGSize) -> GraphicsContext.Shading {
        AirPodsVectorDrawing.linearGradient(
            [Color(white: 0.99), Color(white: 0.87)],
            from: CGPoint(x: 0, y: 0),
            to: CGPoint(x: 0, y: size.height)
        )
    }

    private func stemFill(x0: CGFloat, x1: CGFloat) -> GraphicsContext.Shading {
        AirPodsVectorDrawing.linearGradient(
            [Color(white: 0.82), Color(white: 0.98), Color(white: 0.86)],
            from: CGPoint(x: x0, y: 0),
            to: CGPoint(x: x1, y: 0)
        )
    }

    private func drawStem(in ctx: inout GraphicsContext, rect: CGRect, cornerRadius: CGFloat, capRect: CGRect, capCornerRadius: CGFloat, capColor: Color) {
        ctx.fill(Path(roundedRect: rect, cornerRadius: cornerRadius), with: stemFill(x0: rect.minX, x1: rect.maxX))
        ctx.fill(Path(roundedRect: capRect, cornerRadius: capCornerRadius), with: .color(capColor))
    }

    private func siliconeFill(in rect: CGRect) -> GraphicsContext.Shading {
        AirPodsVectorDrawing.linearGradient(
            [Color.white, Color(white: 0.91)],
            from: CGPoint(x: rect.minX, y: rect.minY),
            to: CGPoint(x: rect.maxX, y: rect.maxY)
        )
    }

    private func closedContour(from start: CGPoint, through curves: [(CGPoint, CGPoint, CGPoint)]) -> Path {
        Path { path in
            path.move(to: start)
            for (end, control1, control2) in curves {
                path.addCurve(to: end, control1: control1, control2: control2)
            }
            path.closeSubpath()
        }
    }

    private func drawPorcelain(_ path: Path, in context: GraphicsContext, size: CGSize, outlineOpacity: Double) {
        AirPodsVectorDrawing.fillAndStroke(
            path,
            in: context,
            fill: porcelainFill(in: size),
            outline: .white.opacity(outlineOpacity),
            lineWidth: 0.45
        )
    }

    // AirPods 1 / 2: iconic long slender vertical stem + classic smooth round acoustic head + silver tip.
    private func drawGen1_2(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Long slender stem on the right side (matching classic AirPods 1/2 front pair).
        let stemRect = CGRect(x: w * 0.59, y: h * 0.24, width: w * 0.22, height: h * 0.74)

        // Silver metallic charging cap flush at the very bottom of the long stem.
        let capRect = CGRect(x: stemRect.minX, y: stemRect.maxY - 1.25, width: stemRect.width, height: 1.25)
        drawStem(in: &ctx, rect: stemRect, cornerRadius: w * 0.11, capRect: capRect, capCornerRadius: w * 0.11, capColor: Color(white: 0.66))

        // Smooth classic round acoustic head.
        let head = closedContour(
            from: CGPoint(x: w * 0.10, y: h * 0.22),
            through: [
                (CGPoint(x: w * 0.56, y: h * 0.04), CGPoint(x: w * 0.12, y: h * 0.07), CGPoint(x: w * 0.34, y: h * 0.02)),
                (CGPoint(x: w * 0.85, y: h * 0.30), CGPoint(x: w * 0.78, y: h * 0.06), CGPoint(x: w * 0.87, y: h * 0.18)),
                (CGPoint(x: w * 0.58, y: h * 0.43), CGPoint(x: w * 0.83, y: h * 0.40), CGPoint(x: w * 0.70, y: h * 0.44)),
                (CGPoint(x: w * 0.10, y: h * 0.22), CGPoint(x: w * 0.34, y: h * 0.43), CGPoint(x: w * 0.09, y: h * 0.34))
            ]
        )
        drawPorcelain(head, in: ctx, size: size, outlineOpacity: 0.42)

        // Optical sensor dot + top curved side vent.
        let sensor = CGRect(x: w * 0.26, y: h * 0.20, width: 0.72, height: 0.72)
        ctx.fill(Path(ellipseIn: sensor), with: .color(Color(white: 0.16)))

        AirPodsVectorDrawing.fillRounded(ctx, at: CGPoint(x: w * 0.63, y: h * 0.13), angle: .degrees(38),
                                         size: CGSize(width: 1.3, height: 0.44), radius: 0.22, color: Color(white: 0.20))
    }

    // AirPods 3: shorter stem on outer-left, fuller contoured open-fit head pointing RIGHT (inward), prominent top-left black vent.
    private func drawGen3(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Short contoured stem on outer-left.
        let stemRect = CGRect(x: w * 0.16, y: h * 0.38, width: w * 0.27, height: h * 0.59)
        let capRect = CGRect(x: stemRect.minX, y: stemRect.maxY - 1.1, width: stemRect.width, height: 1.1)
        drawStem(in: &ctx, rect: stemRect, cornerRadius: w * 0.13, capRect: capRect, capCornerRadius: w * 0.13, capColor: Color(white: 0.65))

        // Contoured open-fit acoustic head sweeping right (inward).
        let head = closedContour(
            from: CGPoint(x: w * 0.07, y: h * 0.30),
            through: [
                (CGPoint(x: w * 0.45, y: h * 0.04), CGPoint(x: w * 0.06, y: h * 0.12), CGPoint(x: w * 0.24, y: h * 0.03)),
                (CGPoint(x: w * 0.94, y: h * 0.36), CGPoint(x: w * 0.72, y: h * 0.05), CGPoint(x: w * 0.95, y: h * 0.20)),
                (CGPoint(x: w * 0.62, y: h * 0.62), CGPoint(x: w * 0.94, y: h * 0.54), CGPoint(x: w * 0.79, y: h * 0.64)),
                (CGPoint(x: w * 0.07, y: h * 0.30), CGPoint(x: w * 0.38, y: h * 0.60), CGPoint(x: w * 0.08, y: h * 0.47))
            ]
        )
        drawPorcelain(head, in: ctx, size: size, outlineOpacity: 0.42)

        // Prominent angled outer-top black vent (signature AirPods 3 detail).
        AirPodsVectorDrawing.fillRounded(ctx, at: CGPoint(x: w * 0.34, y: h * 0.24), angle: .degrees(32),
                                         size: CGSize(width: 2.64, height: 1.52), radius: 0.76, color: Color(white: 0.14))

        // Inward-facing dark elliptical speaker nozzle on right edge.
        AirPodsVectorDrawing.fillEllipse(ctx, at: CGPoint(x: w * 0.80, y: h * 0.44), angle: .degrees(28),
                                         size: CGSize(width: 1.8, height: 3.4), color: Color(white: 0.16))
    }

    // AirPods 4: ultra-compact contoured open-fit head pointing RIGHT (inward), compact front sensor pill.
    private func drawGen4(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Compact short stem on outer-left.
        let stemRect = CGRect(x: w * 0.20, y: h * 0.40, width: w * 0.26, height: h * 0.57)
        let capRect = CGRect(x: stemRect.minX, y: stemRect.maxY - 1.05, width: stemRect.width, height: 1.05)
        drawStem(in: &ctx, rect: stemRect, cornerRadius: w * 0.13, capRect: capRect, capCornerRadius: w * 0.13, capColor: Color(white: 0.65))

        // Slightly sleeker, more compact AirPods 4 open-fit head sweeping right (inward).
        let head = closedContour(
            from: CGPoint(x: w * 0.10, y: h * 0.30),
            through: [
                (CGPoint(x: w * 0.48, y: h * 0.05), CGPoint(x: w * 0.10, y: h * 0.13), CGPoint(x: w * 0.28, y: h * 0.04)),
                (CGPoint(x: w * 0.92, y: h * 0.35), CGPoint(x: w * 0.72, y: h * 0.06), CGPoint(x: w * 0.93, y: h * 0.20)),
                (CGPoint(x: w * 0.60, y: h * 0.60), CGPoint(x: w * 0.91, y: h * 0.52), CGPoint(x: w * 0.76, y: h * 0.62)),
                (CGPoint(x: w * 0.10, y: h * 0.30), CGPoint(x: w * 0.37, y: h * 0.59), CGPoint(x: w * 0.11, y: h * 0.46))
            ]
        )
        drawPorcelain(head, in: ctx, size: size, outlineOpacity: 0.42)

        // Subtle upper-rim acoustic slit + compact inner-front sensor pill (AirPods 4 signature).
        AirPodsVectorDrawing.fillRounded(ctx, at: CGPoint(x: w * 0.34, y: h * 0.12), angle: .degrees(-26),
                                         size: CGSize(width: 2.3, height: 0.64), radius: 0.32, color: Color(white: 0.20))

        AirPodsVectorDrawing.fillRounded(ctx, at: CGPoint(x: w * 0.45, y: h * 0.31), angle: .degrees(34),
                                         size: CGSize(width: 2.1, height: 1.16), radius: 0.58, color: Color(white: 0.15))

        // Inward-facing dark speaker port on right side.
        AirPodsVectorDrawing.fillEllipse(ctx, at: CGPoint(x: w * 0.80, y: h * 0.40), angle: .degrees(20),
                                         size: CGSize(width: 0.86, height: 2.8), color: Color(white: 0.14))
    }

    // AirPods Pro 1 / 2 / 3: short stem on outer-left, sculpted porcelain head, conical silicone ear tip
    // pointing RIGHT (inward) — matching Pro 3's true front-facing charging case orientation across all Pro gens!
    private func drawPro(in ctx: inout GraphicsContext, size: CGSize, generation: Int) {
        let w = size.width
        let h = size.height

        // Short Pro stem on outer-left.
        let stemRect = CGRect(x: w * 0.17, y: h * 0.37, width: w * 0.24, height: h * 0.58)
        let capRect = CGRect(x: stemRect.minX + 0.15, y: stemRect.maxY - 0.78, width: stemRect.width - 0.3, height: 0.78)
        drawStem(in: &ctx, rect: stemRect, cornerRadius: w * 0.12, capRect: capRect, capCornerRadius: 0.55, capColor: Color(white: 0.64))

        // Sculpted porcelain main acoustic body (Pro 3 is slightly sleeker/tapered).
        let bodyRight: CGFloat = generation == 3 ? 0.72 : 0.74
        let body = closedContour(
            from: CGPoint(x: w * 0.06, y: h * 0.28),
            through: [
                (CGPoint(x: w * 0.38, y: h * 0.05), CGPoint(x: w * 0.06, y: h * 0.12), CGPoint(x: w * 0.21, y: h * 0.04)),
                (CGPoint(x: w * bodyRight, y: h * 0.30), CGPoint(x: w * 0.58, y: h * 0.06), CGPoint(x: w * bodyRight, y: h * 0.16)),
                (CGPoint(x: w * 0.44, y: h * 0.56), CGPoint(x: w * bodyRight, y: h * 0.46), CGPoint(x: w * 0.60, y: h * 0.57)),
                (CGPoint(x: w * 0.06, y: h * 0.28), CGPoint(x: w * 0.24, y: h * 0.55), CGPoint(x: w * 0.06, y: h * 0.42))
            ]
        )
        drawPorcelain(body, in: ctx, size: size, outlineOpacity: 0.45)

        // Distinct conical silicone ear tip extending RIGHT (inward).
        let tipRect = CGRect(x: w * 0.54, y: h * 0.17, width: w * 0.42, height: h * 0.44)
        let tip = closedContour(
            from: CGPoint(x: w * 0.62, y: h * 0.19),
            through: [
                (CGPoint(x: w * 0.94, y: h * 0.37), CGPoint(x: w * 0.78, y: h * 0.16), CGPoint(x: w * 0.96, y: h * 0.24)),
                (CGPoint(x: w * 0.66, y: h * 0.60), CGPoint(x: w * 0.93, y: h * 0.51), CGPoint(x: w * 0.80, y: h * 0.62)),
                (CGPoint(x: w * 0.62, y: h * 0.19), CGPoint(x: w * 0.54, y: h * 0.54), CGPoint(x: w * 0.52, y: h * 0.28))
            ]
        )
        ctx.fill(tip, with: siliconeFill(in: tipRect))
        ctx.stroke(tip, with: .color(Color(white: 0.78)), lineWidth: 0.22)

        // Subtle curved collar seam separating silicone tip from glossy porcelain shell.
        var collar = Path()
        collar.move(to: CGPoint(x: w * 0.62, y: h * 0.20))
        collar.addQuadCurve(
            to: CGPoint(x: w * 0.64, y: h * 0.57),
            control: CGPoint(x: w * 0.54, y: h * 0.39)
        )
        ctx.stroke(collar, with: .color(Color(white: 0.65).opacity(0.52)), lineWidth: 0.26)

        // Dark recessed acoustic port on the inward tip face.
        let portCenter = CGPoint(x: w * 0.885, y: h * 0.41)
        let portAngle = Angle.degrees(24)
        let portW: CGFloat = generation == 3 ? 0.64 : 0.43
        let portH: CGFloat = generation == 3 ? 1.8 : 1.5
        AirPodsVectorDrawing.fillEllipse(ctx, at: portCenter, angle: portAngle,
                                         size: CGSize(width: portW, height: portH), color: Color(white: 0.34))
        AirPodsVectorDrawing.fillEllipse(ctx, at: portCenter, angle: portAngle,
                                         size: CGSize(width: portW * 0.64, height: portH * 0.68), color: Color(white: 0.15))

        // Generation-distinct outer acoustic vent:
        // - Pro 1: longer iconic angled side grille
        // - Pro 2: compact angled vent + top pressure relief slit
        // - Pro 3: sleeker rounded compact top-outer vent
        let vent: (center: CGPoint, angle: Angle, width: CGFloat, height: CGFloat, cornerRadius: CGFloat)
        switch generation {
        case 1:
            vent = (CGPoint(x: w * 0.29, y: h * 0.24), .degrees(36), 3.8, 1.24, 0.62)
        case 2:
            vent = (CGPoint(x: w * 0.30, y: h * 0.24), .degrees(34), 2.7, 1.24, 0.62)
        default:
            vent = (CGPoint(x: w * 0.28, y: h * 0.22), .degrees(34), 1.8, 1.08, 0.54)
        }
        AirPodsVectorDrawing.fillRounded(
            ctx, at: vent.center, angle: vent.angle, size: CGSize(width: vent.width, height: vent.height),
            radius: vent.cornerRadius, color: Color(white: 0.14)
        )
    }

}
