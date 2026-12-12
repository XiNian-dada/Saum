import SwiftUI
import SaumCore

struct AirPodsCasePose {
    var lidOpen: Bool
    var leftLifted: Bool
    var rightLifted: Bool

    init(lidOpen: Bool, leftLifted: Bool, rightLifted: Bool) {
        self.lidOpen = lidOpen
        self.leftLifted = leftLifted
        self.rightLifted = rightLifted
    }

    init(placement: NotchAudioNotice.Placement?) {
        leftLifted = placement?.left == true
        rightLifted = placement?.right == true
        lidOpen = leftLifted || rightLifted
    }

    func moving(to placement: NotchAudioNotice.Placement) -> Self {
        var pose = self
        // A missing update leaves that ear where it was last shown.
        pose.leftLifted = placement.left ?? leftLifted
        pose.rightLifted = placement.right ?? rightLifted
        let bothSeated = placement.left == false && placement.right == false
        pose.lidOpen = pose.leftLifted || pose.rightLifted || (lidOpen && !bothSeated)
        return pose
    }
}

struct AirPodsCaseSpec: Sendable {
    static let bottomEdge: CGFloat = 27.2
    static let closedLiftY: CGFloat = -2.6
    static let viewingPitch: CGFloat = 0.14
    var seatedCenterY: CGFloat { Self.bottomEdge - bodyHeight + 2.65 }
    var liftedCenter: CGPoint { CGPoint(x: budOriginSpreadX + budSpreadX, y: seatedCenterY + budLiftY) }
    let width: CGFloat
    let bodyHeight: CGFloat
    let lidHeight: CGFloat
    let cornerRadius: CGFloat
    let caseDepth: CGFloat
    let lidOpenScaleY: CGFloat
    let budOriginSpreadX: CGFloat
    let budSpreadX: CGFloat
    let budLiftY: CGFloat
    let budSeatedTilt: CGFloat
    let isDarkShell: Bool
    let hidesClosedLED: Bool
    let budCanvasSize: CGSize

    static func spec(for model: AirPodsModel) -> AirPodsCaseSpec {
        switch model {
        case .airPodsGen1_2:
            AirPodsCaseSpec(
                width: 16.23, bodyHeight: 12.54, lidHeight: 7.06, cornerRadius: 4.4, caseDepth: 7.80,
                lidOpenScaleY: 1.14, budOriginSpreadX: 3.55, budSpreadX: 11.8, budLiftY: -9.6,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: false,
                budCanvasSize: CGSize(width: 9.2, height: 16.4)
            )
        case .airPodsGen3:
            AirPodsCaseSpec(
                width: 20.63, bodyHeight: 11.09, lidHeight: 6.51, cornerRadius: 4.8, caseDepth: 8.11,
                lidOpenScaleY: 1.24, budOriginSpreadX: 4.55, budSpreadX: 11.2, budLiftY: -10.2,
                budSeatedTilt: -0.26, isDarkShell: false, hidesClosedLED: false,
                budCanvasSize: CGSize(width: 10, height: 12.9)
            )
        case .airPodsGen4:
            AirPodsCaseSpec(
                width: 18.99, bodyHeight: 11.04, lidHeight: 6.48, cornerRadius: 4.7, caseDepth: 8.04,
                lidOpenScaleY: 1.18, budOriginSpreadX: 4.20, budSpreadX: 11.2, budLiftY: -10.2,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: true,
                budCanvasSize: CGSize(width: 9.6, height: 12.7)
            )
        case .airPodsPro1:
            AirPodsCaseSpec(
                width: 22.8, bodyHeight: 10.8, lidHeight: 6.6, cornerRadius: 5.0, caseDepth: 9.6,
                lidOpenScaleY: 1.18, budOriginSpreadX: 4.7, budSpreadX: 11.4, budLiftY: -10.4,
                budSeatedTilt: -0.32, isDarkShell: false, hidesClosedLED: false,
                budCanvasSize: CGSize(width: 12.4, height: 12.9)
            )
        case .airPodsPro3:
            AirPodsCaseSpec(
                width: 23.4, bodyHeight: 11.2, lidHeight: 6.6, cornerRadius: 5.1, caseDepth: 9.6,
                lidOpenScaleY: 1.20, budOriginSpreadX: 4.9, budSpreadX: 11.4, budLiftY: -10.4,
                budSeatedTilt: -0.29, isDarkShell: false, hidesClosedLED: true,
                budCanvasSize: CGSize(width: 10.4, height: 13.5)
            )
        case .beatsSoloBuds, .beatsEarbuds:
            AirPodsCaseSpec(
                width: 24, bodyHeight: 8.0, lidHeight: 5.2, cornerRadius: 6.5, caseDepth: 12,
                lidOpenScaleY: 1.32, budOriginSpreadX: 5.1, budSpreadX: 10.4, budLiftY: -11.2,
                budSeatedTilt: -0.55, isDarkShell: true, hidesClosedLED: true,
                budCanvasSize: CGSize(width: 9.0, height: 9.0)
            )
        case .beatsStudioBudsPlus:
            AirPodsCaseSpec(
                width: 23.6, bodyHeight: 11.6, lidHeight: 4.4, cornerRadius: 8.2, caseDepth: 10,
                lidOpenScaleY: 1.34, budOriginSpreadX: 4.6, budSpreadX: 11.2, budLiftY: -8.8,
                budSeatedTilt: -0.24, isDarkShell: true, hidesClosedLED: false,
                budCanvasSize: CGSize(width: 8.4, height: 8.0)
            )
        case .powerbeatsPro2:
            AirPodsCaseSpec(
                width: 21.4, bodyHeight: 5.6, lidHeight: 5.4, cornerRadius: 5.4, caseDepth: 20,
                lidOpenScaleY: 3.0, budOriginSpreadX: 5.0, budSpreadX: 11.4, budLiftY: -15.4,
                budSeatedTilt: -0.72, isDarkShell: true, hidesClosedLED: false,
                budCanvasSize: CGSize(width: 13.8, height: 12.8)
            )
        case .powerbeatsFit:
            AirPodsCaseSpec(
                width: 21, bodyHeight: 5.2, lidHeight: 5.8, cornerRadius: 5.4, caseDepth: 20,
                lidOpenScaleY: 2.74, budOriginSpreadX: 4.2, budSpreadX: 11.8, budLiftY: -15.0,
                budSeatedTilt: -0.42, isDarkShell: true, hidesClosedLED: false,
                budCanvasSize: CGSize(width: 9.7, height: 11.6)
            )
        default:
            // AirPods Pro 2 (canonical Pro default)
            AirPodsCaseSpec(
                width: 22.8, bodyHeight: 10.8, lidHeight: 6.6, cornerRadius: 5.0, caseDepth: 9.6,
                lidOpenScaleY: 1.18, budOriginSpreadX: 4.7, budSpreadX: 11.4, budLiftY: -10.4,
                budSeatedTilt: -0.32, isDarkShell: false, hidesClosedLED: false,
                budCanvasSize: CGSize(width: 12.6, height: 12.9)
            )
        }
    }
}

// MARK: - Model-Proportioned Charging Case + Refined Vector Earbuds

/// Renders an Apple / Beats charging case in each model's authentic physical aspect ratio
/// with continuous hinged lid, recessed twin earbud wells, front occlusion, and model-distinct
/// hand-drawn vector earbuds driven by the magnetic lift / return sequencer.
struct AirPodsCaseGlyph: View {
    let model: AirPodsModel
    let pose: AirPodsCasePose

    private var spec: AirPodsCaseSpec {
        AirPodsCaseSpec.spec(for: model)
    }

    private var shellGradient: LinearGradient {
        if spec.isDarkShell {
            return LinearGradient(
                colors: [Color(white: 0.36), Color(white: 0.17)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color(white: 0.99), Color(white: 0.87)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var cylindricalEdgeShade: LinearGradient {
        let edgeOpacity: Double = spec.isDarkShell ? 0.28 : 0.11
        return LinearGradient(
            stops: [
                .init(color: Color.black.opacity(edgeOpacity), location: 0.0),
                .init(color: .clear, location: 0.16),
                .init(color: .clear, location: 0.84),
                .init(color: Color.black.opacity(edgeOpacity), location: 1.0)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private static let cavityGradient = LinearGradient(
        colors: [Color(white: 0.11), Color(white: 0.21)],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        let g = spec
        let centerX: CGFloat = 27.0
        // Optically center the closed case in the wing; settle downward on open for lid & lifted-earbud headroom.
        let closedLiftY: CGFloat = pose.lidOpen ? 0.0 : AirPodsCaseSpec.closedLiftY
        let seated = pose.lidOpen && !pose.leftLifted && !pose.rightLifted
        let raisedBy: CGFloat = switch model {
        case .airPodsGen1_2: 2.4
        case .beatsSoloBuds, .beatsEarbuds: 5.7
        case .beatsStudioBudsPlus: 4.2
        case .powerbeatsPro2: 1.7
        case .powerbeatsFit: 2.4
        default: 3.5
        }
        let bottomEdge = AirPodsCaseSpec.bottomEdge - (seated ? raisedBy : 0)
        let openHeight: CGFloat = switch model {
        case .powerbeatsPro2, .powerbeatsFit: 6.3
        case .beatsSoloBuds, .beatsEarbuds: 8.0
        case .beatsStudioBudsPlus: 11.7
        default: g.bodyHeight + 0.9
        }
        let bodyHeight = pose.lidOpen ? openHeight : g.bodyHeight
        let bodyTopY = bottomEdge - bodyHeight
        let bodyCenterY = bottomEdge - bodyHeight * 0.5
        let seamY = bodyTopY + 0.25
        let lidCenterY = bodyTopY - g.lidHeight * 0.5 + 0.15
        let lidBottomCorner: CGFloat = pose.lidOpen ? g.cornerRadius * 0.82 : 0.6

        ZStack {
            // Single continuous top lid contour — crisp flat bottom meeting the body when shut (no pinched waist),
            // rounding smoothly into the open clamshell silhouette when hinged upward.
            let lidShape = UnevenRoundedRectangle(
                topLeadingRadius: g.cornerRadius,
                bottomLeadingRadius: lidBottomCorner,
                bottomTrailingRadius: lidBottomCorner,
                topTrailingRadius: g.cornerRadius,
                style: .continuous
            )
            lidShape
                .fill(shellGradient)
                .overlay { lidShape.fill(cylindricalEdgeShade).opacity(pose.lidOpen ? 0 : 1) }
                .overlay {
                    ZStack {
                        lidShape.fill(g.isDarkShell ? Self.cavityGradient : shellGradient)
                        if model != .powerbeatsFit && model != .powerbeatsPro2 {
                            HStack(spacing: g.width * 0.05) {
                                ForEach(0..<2) { _ in
                                    RoundedRectangle(cornerRadius: g.lidHeight * 0.46, style: .continuous)
                                        .fill(LinearGradient(colors: [.black.opacity(g.isDarkShell ? 0.46 : 0.32), .clear], startPoint: .top, endPoint: .bottom))
                                        .frame(width: g.width * 0.4, height: g.lidHeight * 0.88)
                                }
                            }
                            .offset(y: -0.2)
                        }
                    }
                    .clipShape(lidShape)
                    .opacity(pose.lidOpen ? 1 : 0)
                }
                .overlay {
                    lidShape.strokeBorder(
                        Color.white.opacity(g.isDarkShell ? 0.32 : (pose.lidOpen ? 0.80 : 0.48)),
                        lineWidth: pose.lidOpen && !g.isDarkShell ? 0.85 : 0.55
                    )
                }
                .frame(width: g.width, height: g.lidHeight * (pose.lidOpen ? g.lidOpenScaleY : 1))
                .scaleEffect(x: pose.lidOpen ? 0.92 : 1, y: 1)
                .position(x: centerX, y: lidCenterY - (pose.lidOpen ? g.lidHeight * (g.lidOpenScaleY - 1) / 2 : 0))

            Ellipse()
                .fill(shellGradient)
                .overlay {
                    HStack(spacing: g.width * 0.1) {
                        ForEach(0..<2) { _ in
                            Ellipse().fill(.black.opacity(g.isDarkShell ? 0.6 : 0.26)).frame(width: g.width * 0.31)
                        }
                    }
                }
                .frame(width: g.width - 0.25, height: g.caseDepth * sin(AirPodsCaseSpec.viewingPitch))
                .position(x: centerX, y: bodyTopY)
                .opacity(pose.lidOpen ? 1 : 0)

            Capsule()
                .fill(Color(white: g.isDarkShell ? 0.46 : 0.72).opacity(pose.lidOpen ? 0.52 : 0))
                .frame(width: g.width * 0.28, height: 0.9)
                .position(x: centerX, y: seamY - 0.55)

            // Left and right vector earbuds sit behind the front lower case wall until they clear the rim.
            ZStack {
                earbud(right: false, lifted: pose.leftLifted, spec: g, centerX: centerX, rimY: bodyTopY)
                earbud(right: true, lifted: pose.rightLifted, spec: g, centerX: centerX, rimY: bodyTopY)
            }
            .opacity(pose.lidOpen ? 1 : 0)

            // Front lower charging case body with crisp flat upper rim matching real Apple/Beats hardware.
            let bodyShape = UnevenRoundedRectangle(
                topLeadingRadius: 0.9,
                bottomLeadingRadius: g.cornerRadius,
                bottomTrailingRadius: g.cornerRadius,
                topTrailingRadius: 0.9,
                style: .continuous
            )
            bodyShape
                .fill(shellGradient)
                .overlay { bodyShape.fill(cylindricalEdgeShade) }
                .overlay {
                    bodyShape.strokeBorder(Color.white.opacity(g.isDarkShell ? 0.30 : 0.48), lineWidth: 0.55)
                }
                .frame(width: g.width, height: bodyHeight)
                .position(x: centerX, y: bodyCenterY)

            // Crisp horizontal lid seam and shallow centered thumb-lip recess (softens once lid opens).
            Capsule()
                .fill(.black.opacity(pose.lidOpen ? 0.06 : (g.isDarkShell ? 0.42 : 0.16)))
                .frame(width: g.width - 1.2, height: 0.32)
                .position(x: centerX, y: seamY)
            Capsule()
                .fill(.black.opacity(pose.lidOpen ? 0 : 0.14))
                .frame(width: g.width * 0.42, height: 0.52)
                .position(x: centerX, y: seamY + 0.15)

            if model == .beatsStudioBudsPlus {
                BeatsMark().stroke(BeatsMark.gold, lineWidth: 0.45)
                    .frame(width: 1.8, height: 2.7)
                    .position(x: centerX, y: bodyTopY + 4.2)
            }
            if !g.hidesClosedLED {
                Circle()
                    .fill(g.isDarkShell ? .white.opacity(0.45) : .black.opacity(0.30))
                    .frame(width: 0.58, height: 0.58)
                    .position(x: centerX, y: bodyTopY + bodyHeight * (g.isDarkShell ? 0.66 : 0.29))
            }
        }
        .compositingGroup()
        .offset(y: closedLiftY)
        .frame(width: 54, height: 28)
    }

    private func earbud(right: Bool, lifted: Bool, spec g: AirPodsCaseSpec, centerX: CGFloat, rimY: CGFloat) -> some View {
        let direction: CGFloat = right ? 1 : -1
        let inset: CGFloat = switch model {
        case .airPodsGen1_2: 3.2
        case .powerbeatsPro2: 1.6
        case .powerbeatsFit: -0.65
        case .airPodsPro1, .airPodsPro2, .airPodsPro3, .airPodsGen3: 0.95
        default: 0.25
        }
        let seatedY = rimY + inset
        return AirPodsVectorEarbud(model: model, right: right)
            .modifier(
                AirPodsEarLift(lift: lifted ? 1 : 0, direction: direction, spec: g, seatedY: seatedY)
            )
            .position(x: centerX + direction * g.budOriginSpreadX, y: seatedY)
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
/// - AirPods 3 / 4 / Pro 1 / Pro 2 / Pro 3 / Beats Fit Pro: Left speaker/silicone tip points RIGHT (inward);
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
        let stemPath = Path(roundedRect: stemRect, cornerRadius: w * 0.11)
        ctx.fill(stemPath, with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))

        // Silver metallic charging cap flush at the very bottom of the long stem.
        let capRect = CGRect(x: stemRect.minX, y: stemRect.maxY - 1.25, width: stemRect.width, height: 1.25)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: w * 0.11), with: .color(Color(white: 0.66)))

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
        ctx.fill(Path(roundedRect: stemRect, cornerRadius: w * 0.13), with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))
        let capRect = CGRect(x: stemRect.minX, y: stemRect.maxY - 1.1, width: stemRect.width, height: 1.1)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: w * 0.13), with: .color(Color(white: 0.65)))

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
        ctx.fill(Path(roundedRect: stemRect, cornerRadius: w * 0.13), with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))
        let capRect = CGRect(x: stemRect.minX, y: stemRect.maxY - 1.05, width: stemRect.width, height: 1.05)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: w * 0.13), with: .color(Color(white: 0.65)))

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
        ctx.fill(Path(roundedRect: stemRect, cornerRadius: w * 0.12), with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))
        let capRect = CGRect(x: stemRect.minX + 0.15, y: stemRect.maxY - 0.78, width: stemRect.width - 0.3, height: 0.78)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: 0.55), with: .color(Color(white: 0.64)))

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
