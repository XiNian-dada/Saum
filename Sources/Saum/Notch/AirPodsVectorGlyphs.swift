import SwiftUI
import SaumCore

/// Architecture: stores model proportions and composes the charging-case shell with state-driven vector earbuds.
/// Invariant: all case geometry is expressed in the shared 54 × 28 point canvas. Raised ears remain within the case stage.
/// Troubleshooting: when a model looks off-center, inspect its AirPodsCaseSpec and bottom-edge anchor before editing paths.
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

    private static let defaultSpec = AirPodsCaseSpec(
        width: 22.8, bodyHeight: 10.8, lidHeight: 6.6, cornerRadius: 5.0, caseDepth: 9.6,
        lidOpenScaleY: 1.18, budOriginSpreadX: 4.7, budSpreadX: 11.4, budLiftY: -10.4,
        budSeatedTilt: -0.32, isDarkShell: false, hidesClosedLED: false,
        budCanvasSize: CGSize(width: 12.6, height: 12.9)
    )
    private static let beatsBudsSpec = AirPodsCaseSpec(
        width: 24, bodyHeight: 8.0, lidHeight: 5.2, cornerRadius: 6.5, caseDepth: 12,
        lidOpenScaleY: 1.32, budOriginSpreadX: 5.1, budSpreadX: 10.4, budLiftY: -11.2,
        budSeatedTilt: -0.55, isDarkShell: true, hidesClosedLED: true, budCanvasSize: CGSize(width: 9.0, height: 9.0)
    )

    private static let modelSpecs: [AirPodsModel: AirPodsCaseSpec] = [
        .airPodsGen1_2: AirPodsCaseSpec(
            width: 16.23, bodyHeight: 12.54, lidHeight: 7.06, cornerRadius: 4.4, caseDepth: 7.80,
            lidOpenScaleY: 1.14, budOriginSpreadX: 3.55, budSpreadX: 11.8, budLiftY: -9.6,
            budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: false, budCanvasSize: CGSize(width: 9.2, height: 16.4)
        ),
        .airPodsGen3: AirPodsCaseSpec(
            width: 20.63, bodyHeight: 11.09, lidHeight: 6.51, cornerRadius: 4.8, caseDepth: 8.11,
            lidOpenScaleY: 1.24, budOriginSpreadX: 4.55, budSpreadX: 11.2, budLiftY: -10.2,
            budSeatedTilt: -0.26, isDarkShell: false, hidesClosedLED: false, budCanvasSize: CGSize(width: 10, height: 12.9)
        ),
        .airPodsGen4: AirPodsCaseSpec(
            width: 18.99, bodyHeight: 11.04, lidHeight: 6.48, cornerRadius: 4.7, caseDepth: 8.04,
            lidOpenScaleY: 1.18, budOriginSpreadX: 4.20, budSpreadX: 11.2, budLiftY: -10.2,
            budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: true, budCanvasSize: CGSize(width: 9.6, height: 12.7)
        ),
        .airPodsPro1: AirPodsCaseSpec(
            width: 22.8, bodyHeight: 10.8, lidHeight: 6.6, cornerRadius: 5.0, caseDepth: 9.6,
            lidOpenScaleY: 1.18, budOriginSpreadX: 4.7, budSpreadX: 11.4, budLiftY: -10.4,
            budSeatedTilt: -0.32, isDarkShell: false, hidesClosedLED: false, budCanvasSize: CGSize(width: 12.4, height: 12.9)
        ),
        .airPodsPro3: AirPodsCaseSpec(
            width: 23.4, bodyHeight: 11.2, lidHeight: 6.6, cornerRadius: 5.1, caseDepth: 9.6,
            lidOpenScaleY: 1.20, budOriginSpreadX: 4.9, budSpreadX: 11.4, budLiftY: -10.4,
            budSeatedTilt: -0.29, isDarkShell: false, hidesClosedLED: true, budCanvasSize: CGSize(width: 10.4, height: 13.5)
        ),
        .beatsStudioBudsPlus: AirPodsCaseSpec(
            width: 23.6, bodyHeight: 11.6, lidHeight: 4.4, cornerRadius: 8.2, caseDepth: 10,
            lidOpenScaleY: 1.34, budOriginSpreadX: 4.6, budSpreadX: 11.2, budLiftY: -8.8,
            budSeatedTilt: -0.24, isDarkShell: true, hidesClosedLED: false, budCanvasSize: CGSize(width: 8.4, height: 8.0)
        ),
        .powerbeatsPro2: AirPodsCaseSpec(
            width: 21.4, bodyHeight: 5.6, lidHeight: 5.4, cornerRadius: 5.4, caseDepth: 20,
            lidOpenScaleY: 3.0, budOriginSpreadX: 5.0, budSpreadX: 11.4, budLiftY: -15.4,
            budSeatedTilt: -0.72, isDarkShell: true, hidesClosedLED: false, budCanvasSize: CGSize(width: 13.8, height: 12.8)
        ),
        .powerbeatsFit: AirPodsCaseSpec(
            width: 21, bodyHeight: 5.2, lidHeight: 5.8, cornerRadius: 5.4, caseDepth: 20,
            lidOpenScaleY: 2.74, budOriginSpreadX: 4.2, budSpreadX: 11.8, budLiftY: -15.0,
            budSeatedTilt: -0.42, isDarkShell: true, hidesClosedLED: false, budCanvasSize: CGSize(width: 9.7, height: 11.6)
        )
    ]

    static func spec(for model: AirPodsModel) -> AirPodsCaseSpec {
        if model == .beatsSoloBuds || model == .beatsEarbuds { return beatsBudsSpec }
        return modelSpecs[model] ?? defaultSpec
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
        // Optically center the closed case in the wing and settle downward on open for lid and lifted-earbud headroom.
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
