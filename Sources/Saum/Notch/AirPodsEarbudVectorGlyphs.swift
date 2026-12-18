import SwiftUI
import SaumCore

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
        .linearGradient(
            Gradient(colors: [Color(white: 0.99), Color(white: 0.87)]),
            startPoint: CGPoint(x: 0, y: 0),
            endPoint: CGPoint(x: 0, y: size.height)
        )
    }

    private func stemFill(x0: CGFloat, x1: CGFloat) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: [Color(white: 0.82), Color(white: 0.98), Color(white: 0.86)]),
            startPoint: CGPoint(x: x0, y: 0),
            endPoint: CGPoint(x: x1, y: 0)
        )
    }

    private func drawStem(in ctx: inout GraphicsContext, rect: CGRect, cornerRadius: CGFloat, capRect: CGRect, capCornerRadius: CGFloat, capColor: Color) {
        ctx.fill(Path(roundedRect: rect, cornerRadius: cornerRadius), with: stemFill(x0: rect.minX, x1: rect.maxX))
        ctx.fill(Path(roundedRect: capRect, cornerRadius: capCornerRadius), with: .color(capColor))
    }

    private func siliconeFill(in rect: CGRect) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: [Color.white, Color(white: 0.91)]),
            startPoint: CGPoint(x: rect.minX, y: rect.minY),
            endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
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
        var head = Path()
        head.move(to: CGPoint(x: w * 0.10, y: h * 0.22))
        head.addCurve(
            to: CGPoint(x: w * 0.56, y: h * 0.04),
            control1: CGPoint(x: w * 0.12, y: h * 0.07),
            control2: CGPoint(x: w * 0.34, y: h * 0.02)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.85, y: h * 0.30),
            control1: CGPoint(x: w * 0.78, y: h * 0.06),
            control2: CGPoint(x: w * 0.87, y: h * 0.18)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.58, y: h * 0.43),
            control1: CGPoint(x: w * 0.83, y: h * 0.40),
            control2: CGPoint(x: w * 0.70, y: h * 0.44)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.10, y: h * 0.22),
            control1: CGPoint(x: w * 0.34, y: h * 0.43),
            control2: CGPoint(x: w * 0.09, y: h * 0.34)
        )
        head.closeSubpath()
        ctx.fill(head, with: porcelainFill(in: size))
        ctx.stroke(head, with: .color(.white.opacity(0.42)), lineWidth: 0.45)

        // Optical sensor dot + top curved side vent.
        let sensor = CGRect(x: w * 0.26, y: h * 0.20, width: 0.72, height: 0.72)
        ctx.fill(Path(ellipseIn: sensor), with: .color(Color(white: 0.16)))

        var ventCtx = ctx
        ventCtx.translateBy(x: w * 0.63, y: h * 0.13)
        ventCtx.rotate(by: .degrees(38))
        ventCtx.fill(
            Path(roundedRect: CGRect(x: -0.65, y: -0.22, width: 1.3, height: 0.44), cornerRadius: 0.22),
            with: .color(Color(white: 0.20))
        )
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
        var head = Path()
        head.move(to: CGPoint(x: w * 0.07, y: h * 0.30))
        head.addCurve(
            to: CGPoint(x: w * 0.45, y: h * 0.04),
            control1: CGPoint(x: w * 0.06, y: h * 0.12),
            control2: CGPoint(x: w * 0.24, y: h * 0.03)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.36),
            control1: CGPoint(x: w * 0.72, y: h * 0.05),
            control2: CGPoint(x: w * 0.95, y: h * 0.20)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.62, y: h * 0.62),
            control1: CGPoint(x: w * 0.94, y: h * 0.54),
            control2: CGPoint(x: w * 0.79, y: h * 0.64)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.07, y: h * 0.30),
            control1: CGPoint(x: w * 0.38, y: h * 0.60),
            control2: CGPoint(x: w * 0.08, y: h * 0.47)
        )
        head.closeSubpath()
        ctx.fill(head, with: porcelainFill(in: size))
        ctx.stroke(head, with: .color(.white.opacity(0.42)), lineWidth: 0.45)

        // Prominent angled outer-top black vent (signature AirPods 3 detail).
        var ventCtx = ctx
        ventCtx.translateBy(x: w * 0.34, y: h * 0.24)
        ventCtx.rotate(by: .degrees(32))
        ventCtx.fill(
            Path(roundedRect: CGRect(x: -1.32, y: -0.76, width: 2.64, height: 1.52), cornerRadius: 0.76),
            with: .color(Color(white: 0.14))
        )

        // Inward-facing dark elliptical speaker nozzle on right edge.
        var speakerCtx = ctx
        speakerCtx.translateBy(x: w * 0.80, y: h * 0.44)
        speakerCtx.rotate(by: .degrees(28))
        speakerCtx.fill(
            Path(ellipseIn: CGRect(x: -0.9, y: -1.7, width: 1.8, height: 3.4)),
            with: .color(Color(white: 0.16))
        )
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
        var head = Path()
        head.move(to: CGPoint(x: w * 0.10, y: h * 0.30))
        head.addCurve(
            to: CGPoint(x: w * 0.48, y: h * 0.05),
            control1: CGPoint(x: w * 0.10, y: h * 0.13),
            control2: CGPoint(x: w * 0.28, y: h * 0.04)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.92, y: h * 0.35),
            control1: CGPoint(x: w * 0.72, y: h * 0.06),
            control2: CGPoint(x: w * 0.93, y: h * 0.20)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.60, y: h * 0.60),
            control1: CGPoint(x: w * 0.91, y: h * 0.52),
            control2: CGPoint(x: w * 0.76, y: h * 0.62)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.10, y: h * 0.30),
            control1: CGPoint(x: w * 0.37, y: h * 0.59),
            control2: CGPoint(x: w * 0.11, y: h * 0.46)
        )
        head.closeSubpath()
        ctx.fill(head, with: porcelainFill(in: size))
        ctx.stroke(head, with: .color(.white.opacity(0.42)), lineWidth: 0.45)

        // Subtle upper-rim acoustic slit + compact inner-front sensor pill (AirPods 4 signature).
        var topSlit = ctx
        topSlit.translateBy(x: w * 0.34, y: h * 0.12)
        topSlit.rotate(by: .degrees(-26))
        topSlit.fill(
            Path(roundedRect: CGRect(x: -1.15, y: -0.32, width: 2.3, height: 0.64), cornerRadius: 0.32),
            with: .color(Color(white: 0.20))
        )

        var sensorCtx = ctx
        sensorCtx.translateBy(x: w * 0.45, y: h * 0.31)
        sensorCtx.rotate(by: .degrees(34))
        sensorCtx.fill(
            Path(roundedRect: CGRect(x: -1.05, y: -0.58, width: 2.1, height: 1.16), cornerRadius: 0.58),
            with: .color(Color(white: 0.15))
        )

        // Inward-facing dark speaker port on right side.
        var speakerCtx = ctx
        speakerCtx.translateBy(x: w * 0.80, y: h * 0.40)
        speakerCtx.rotate(by: .degrees(20))
        speakerCtx.fill(
            Path(ellipseIn: CGRect(x: -0.43, y: -1.4, width: 0.86, height: 2.8)),
            with: .color(Color(white: 0.14))
        )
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
        var body = Path()
        body.move(to: CGPoint(x: w * 0.06, y: h * 0.28))
        body.addCurve(
            to: CGPoint(x: w * 0.38, y: h * 0.05),
            control1: CGPoint(x: w * 0.06, y: h * 0.12),
            control2: CGPoint(x: w * 0.21, y: h * 0.04)
        )
        body.addCurve(
            to: CGPoint(x: w * bodyRight, y: h * 0.30),
            control1: CGPoint(x: w * 0.58, y: h * 0.06),
            control2: CGPoint(x: w * bodyRight, y: h * 0.16)
        )
        body.addCurve(
            to: CGPoint(x: w * 0.44, y: h * 0.56),
            control1: CGPoint(x: w * bodyRight, y: h * 0.46),
            control2: CGPoint(x: w * 0.60, y: h * 0.57)
        )
        body.addCurve(
            to: CGPoint(x: w * 0.06, y: h * 0.28),
            control1: CGPoint(x: w * 0.24, y: h * 0.55),
            control2: CGPoint(x: w * 0.06, y: h * 0.42)
        )
        body.closeSubpath()
        ctx.fill(body, with: porcelainFill(in: size))
        ctx.stroke(body, with: .color(.white.opacity(0.45)), lineWidth: 0.45)

        // Distinct conical silicone ear tip extending RIGHT (inward).
        let tipRect = CGRect(x: w * 0.54, y: h * 0.17, width: w * 0.42, height: h * 0.44)
        var tip = Path()
        tip.move(to: CGPoint(x: w * 0.62, y: h * 0.19))
        tip.addCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.37),
            control1: CGPoint(x: w * 0.78, y: h * 0.16),
            control2: CGPoint(x: w * 0.96, y: h * 0.24)
        )
        tip.addCurve(
            to: CGPoint(x: w * 0.66, y: h * 0.60),
            control1: CGPoint(x: w * 0.93, y: h * 0.51),
            control2: CGPoint(x: w * 0.80, y: h * 0.62)
        )
        tip.addCurve(
            to: CGPoint(x: w * 0.62, y: h * 0.19),
            control1: CGPoint(x: w * 0.54, y: h * 0.54),
            control2: CGPoint(x: w * 0.52, y: h * 0.28)
        )
        tip.closeSubpath()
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
        var portCtx = ctx
        portCtx.translateBy(x: w * 0.885, y: h * 0.41)
        portCtx.rotate(by: .degrees(24))
        let portW: CGFloat = generation == 3 ? 0.64 : 0.43
        let portH: CGFloat = generation == 3 ? 1.8 : 1.5
        portCtx.fill(
            Path(ellipseIn: CGRect(x: -portW * 0.5, y: -portH * 0.5, width: portW, height: portH)),
            with: .color(Color(white: 0.34))
        )
        portCtx.fill(
            Path(ellipseIn: CGRect(x: -portW * 0.32, y: -portH * 0.34, width: portW * 0.64, height: portH * 0.68)),
            with: .color(Color(white: 0.15))
        )

        // Generation-distinct outer acoustic vent:
        // - Pro 1: longer iconic angled side grille
        // - Pro 2: compact angled vent + top pressure relief slit
        // - Pro 3: sleeker rounded compact top-outer vent
        var ventCtx = ctx
        if generation == 1 {
            ventCtx.translateBy(x: w * 0.29, y: h * 0.24)
            ventCtx.rotate(by: .degrees(36))
            ventCtx.fill(
                Path(roundedRect: CGRect(x: -1.9, y: -0.62, width: 3.8, height: 1.24), cornerRadius: 0.62),
                with: .color(Color(white: 0.14))
            )
        } else if generation == 2 {
            ventCtx.translateBy(x: w * 0.30, y: h * 0.24)
            ventCtx.rotate(by: .degrees(34))
            ventCtx.fill(
                Path(roundedRect: CGRect(x: -1.35, y: -0.62, width: 2.7, height: 1.24), cornerRadius: 0.62),
                with: .color(Color(white: 0.14))
            )
        } else {
            ventCtx.translateBy(x: w * 0.28, y: h * 0.22)
            ventCtx.rotate(by: .degrees(34))
            ventCtx.fill(
                Path(roundedRect: CGRect(x: -0.9, y: -0.54, width: 1.8, height: 1.08), cornerRadius: 0.54),
                with: .color(Color(white: 0.14))
            )
        }
    }

}
