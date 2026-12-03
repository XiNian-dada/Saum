import AppKit
import CoreGraphics
import SceneKit
import SaumCore

/// Parametric, low-overhead real-time 3D PBR SceneKit rig calibrated directly to `AirPodsCaseGlyph`'s
/// `54 × 28` coordinate system (`unitScale = 0.1`, `heroGlyphScale = 3.15`, `176 × 112` stage).
/// At `(yaw = 0, pitch = 0)`, the charging case, hinged lid, LED, and seated/lifted earbuds
/// project onto the exact same screen coordinates as the 2D left-wing vector icon.
@MainActor
final class AirPods3DSceneRig {
    nonisolated static let unitScale: Float = 0.1
    nonisolated static let perspectiveScale: Float = 0.965
    nonisolated static let heroGlyphScale: Double = 3.15
    /// Vertical perspective FOV calibrated so `28pt * heroGlyphScale` maps to `2.8` SCN units inside `112pt` height.
    nonisolated static let cameraFieldOfView: CGFloat = 24.0
    nonisolated static let cameraZ: Float = {
        let visibleHeight: Double = 2.8 * (112.0 / (28.0 * heroGlyphScale))
        let halfFovRad = (Double(cameraFieldOfView) * 0.5) * .pi / 180.0
        return Float(visibleHeight / (2.0 * tan(halfFovRad)))
    }()

    let model: AirPodsModel
    let isOverEar: Bool
    let spec: AirPodsCaseSpec
    let scene: SCNScene
    let rootOffsetNode: SCNNode
    let pivotNode: SCNNode
    let lidPivotNode: SCNNode
    let budsContainerNode: SCNNode
    let leftBudNode: SCNNode
    let rightBudNode: SCNNode
    let ledNode: SCNNode
    let ledMaterial: SCNMaterial

    private let seamY: Float
    private let openLidAngle: Float
    private var currentLidOpen: CGFloat = 0
    private var currentLeftLift: CGFloat = 0
    private var currentRightLift: CGFloat = 0

    init(
        model: AirPodsModel,
        isOverEar: Bool = false,
        spec: AirPodsCaseSpec,
        scene: SCNScene,
        rootOffsetNode: SCNNode,
        pivotNode: SCNNode,
        lidPivotNode: SCNNode,
        budsContainerNode: SCNNode,
        leftBudNode: SCNNode,
        rightBudNode: SCNNode,
        ledNode: SCNNode,
        ledMaterial: SCNMaterial,
        seamY: Float,
        openLidAngle: Float
    ) {
        self.model = model
        self.isOverEar = isOverEar
        self.spec = spec
        self.scene = scene
        self.rootOffsetNode = rootOffsetNode
        self.pivotNode = pivotNode
        self.lidPivotNode = lidPivotNode
        self.budsContainerNode = budsContainerNode
        self.leftBudNode = leftBudNode
        self.rightBudNode = rightBudNode
        self.ledNode = ledNode
        self.ledMaterial = ledMaterial
        self.seamY = seamY
        self.openLidAngle = openLidAngle
        applyPose(lidOpen: isOverEar ? 1 : 0, leftLift: 0, rightLift: 0)
    }

    func applyPose(lidOpen: CGFloat, leftLift: CGFloat, rightLift: CGFloat) {
        guard !isOverEar else {
            rootOffsetNode.position = SCNVector3Zero
            return
        }
        let clampedLid = min(max(lidOpen, 0), 1)
        let clampedLeft = min(max(leftLift, 0), 1)
        let clampedRight = min(max(rightLift, 0), 1)
        currentLidOpen = clampedLid
        currentLeftLift = clampedLeft
        currentRightLift = clampedRight

        // Match `AirPodsCaseGlyph`'s closed vertical centering shift (-2.6 pt in SwiftUI = +0.26 SCN).
        rootOffsetNode.position = SCNVector3(0, Float(1.0 - clampedLid) * 2.6 * Self.unitScale, 0)

        // Hinged lid flips smoothly open backward around the rear metallic hinge axis.
        lidPivotNode.eulerAngles.x = CGFloat(Float(clampedLid) * openLidAngle)

        // Keep seated buds hidden while the lid is nearly closed, and raise gently into full resting display
        // once the hinged lid clears them so tips never poke through the rising outer dome.
        let innerVisibility = Float(min(1.0, max(0.0, (clampedLid - 0.26) / 0.20)))
        budsContainerNode.isHidden = innerVisibility <= 0.001
        budsContainerNode.opacity = CGFloat(innerVisibility)

        // Emerald status LED illuminates on lid open; flush-hidden when closed on AirPods 4 / Pro 3.
        if spec.hidesClosedLED {
            let isClosed = clampedLid <= 0.02
            ledNode.isHidden = isClosed
            ledNode.opacity = isClosed ? 0.0 : CGFloat(min(1.0, clampedLid * 3.0))
        } else {
            ledNode.isHidden = false
            ledNode.opacity = 1.0
        }
        let activeEmissive = NSColor(srgbRed: 0.14, green: 0.92, blue: 0.44, alpha: 1.0)
        let idleColor = spec.isDarkShell
            ? NSColor(white: 0.34, alpha: 1.0)
            : NSColor(white: 0.36, alpha: 1.0)
        let ledBlend = CGFloat(min(1.0, clampedLid * 2.2))
        ledMaterial.diffuse.contents = ledBlend > 0.08
            ? activeEmissive.blended(withFraction: 1.0 - ledBlend, of: idleColor) ?? activeEmissive
            : idleColor
        ledMaterial.emission.contents = NSColor(
            srgbRed: 0.16 * ledBlend,
            green: 0.90 * ledBlend,
            blue: 0.44 * ledBlend,
            alpha: 1.0
        )

        positionEarbud(leftBudNode, right: false, lift: clampedLeft, lidOpen: clampedLid)
        positionEarbud(rightBudNode, right: true, lift: clampedRight, lidOpen: clampedLid)
    }

    private func positionEarbud(_ node: SCNNode, right: Bool, lift: CGFloat, lidOpen: CGFloat) {
        let direction: CGFloat = right ? 1 : -1
        let clamped = min(max(lift, 0), 1)
        let clampedLid = min(max(lidOpen, 0), 1)
        let rawOpen = min(1.0, max(0.0, (clampedLid - 0.28) / 0.56))
        let openFactor = rawOpen * rawOpen * (3.0 - 2.0 * rawOpen)
        let m = AirPodsEarLift.metrics(lift: lift, direction: direction, spec: spec)
        let seamPt = (27.2 - spec.bodyHeight) + 0.25
        // Seat earbuds realistically inside the open charging tray (porcelain dome crown ~55% up
        // the open lid, lower head & downward silicone tip nestled into the rim with zero exposed
        // stem); converges smoothly to 0 at lift = 1 for pixel-exact 2D left-wing parity.
        let baseSeatedRaisePt: CGFloat
        switch model {
        case .airPodsGen1_2:
            baseSeatedRaisePt = 1.95
        case .airPodsGen3, .airPodsGen4:
            baseSeatedRaisePt = 2.02
        case .beatsEarbuds:
            baseSeatedRaisePt = 2.28
        default:
            baseSeatedRaisePt = 2.22
        }
        let seatedRaisePt: CGFloat = (baseSeatedRaisePt * openFactor - (1.0 - openFactor) * 1.35) * pow(1.0 - clamped, 2.0)
        let spreadScale = CGFloat(Self.perspectiveScale) + (1.0 - CGFloat(Self.perspectiveScale)) * clamped
        let gx = 27.0 + direction * spec.budOriginSpreadX * spreadScale + m.tx
        let gy = seamPt + 2.4 - seatedRaisePt + m.ty
        let zArc = Float(0.08 * sin(clamped * .pi))

        node.position = SCNVector3(
            Float(gx - 27.0) * Self.unitScale,
            Float(14.0 - gy) * Self.unitScale,
            zArc
        )
        // SwiftUI rotates CW for positive radians in Y-down space; SceneKit +Z rotates CCW in Y-up.
        node.eulerAngles.z = -m.angle
        let s = Float(m.scale)
        node.scale = SCNVector3(s, s, s)
    }
}

enum AirPodsSceneKitBuilder {
    struct DetachedRigComponents: @unchecked Sendable {
        let model: AirPodsModel
        let isOverEar: Bool
        let spec: AirPodsCaseSpec
        let scene: SCNScene
        let rootOffsetNode: SCNNode
        let pivotNode: SCNNode
        let lidPivotNode: SCNNode
        let budsContainerNode: SCNNode
        let leftBudNode: SCNNode
        let rightBudNode: SCNNode
        let ledNode: SCNNode
        let ledMaterial: SCNMaterial
        let seamY: Float
        let openLidAngle: Float
    }

    /// Cached procedural studio softbox HDRI reflection map (~128 KB).
    private static let studioEnvironmentImage: CGImage = makeStudioEnvironmentImage()

    @MainActor
    static func buildRig(for model: AirPodsModel) -> AirPods3DSceneRig {
        makeRig(from: buildDetachedComponents(for: model))
    }

    @MainActor
    static func makeRig(from components: DetachedRigComponents) -> AirPods3DSceneRig {
        AirPods3DSceneRig(
            model: components.model,
            isOverEar: components.isOverEar,
            spec: components.spec,
            scene: components.scene,
            rootOffsetNode: components.rootOffsetNode,
            pivotNode: components.pivotNode,
            lidPivotNode: components.lidPivotNode,
            budsContainerNode: components.budsContainerNode,
            leftBudNode: components.leftBudNode,
            rightBudNode: components.rightBudNode,
            ledNode: components.ledNode,
            ledMaterial: components.ledMaterial,
            seamY: components.seamY,
            openLidAngle: components.openLidAngle
        )
    }

    static func buildDetachedComponents(for model: AirPodsModel) -> DetachedRigComponents {
        if model.isOverEar {
            return buildOverEarDetachedComponents(for: model)
        }
        let spec = AirPodsCaseSpec.spec(for: model)
        let scene = SCNScene()
        scene.lightingEnvironment.contents = studioEnvironmentImage
        scene.lightingEnvironment.intensity = 1.05

        // Perspective-compensated front silhouette matching `AirPodsCaseGlyph` within ~1 px.
        let pScale = AirPods3DSceneRig.perspectiveScale
        let caseW = Float(spec.width) * AirPods3DSceneRig.unitScale * pScale
        let bodyH = Float(spec.bodyHeight) * AirPods3DSceneRig.unitScale * pScale
        let lidH = Float(spec.lidHeight) * AirPods3DSceneRig.unitScale * pScale
        let caseD = Float(spec.caseDepth) * AirPods3DSceneRig.unitScale * pScale
        let cornerR = Float(spec.cornerRadius) * AirPods3DSceneRig.unitScale * pScale
        let halfD = caseD * 0.5
        let scaledOriginSpreadX = Float(spec.budOriginSpreadX) * AirPods3DSceneRig.unitScale * pScale

        let bottomEdgePt = 27.2
        let bodyTopPt = bottomEdgePt - spec.bodyHeight
        let seamPt = bodyTopPt + 0.25
        let seamY = Float(14.0 - seamPt) * AirPods3DSceneRig.unitScale

        // Pivot around the vertical optical center of the open case so turntable sway stays centered.
        let pivotY = seamY + lidH * 0.22

        let rootOffsetNode = SCNNode()
        scene.rootNode.addChildNode(rootOffsetNode)

        let pivotNode = SCNNode()
        pivotNode.position = SCNVector3(0, pivotY, 0)
        rootOffsetNode.addChildNode(pivotNode)

        let modelRoot = SCNNode()
        modelRoot.position = SCNVector3(0, -pivotY, 0)
        pivotNode.addChildNode(modelRoot)

        let materials = MaterialPalette.make(isDarkShell: spec.isDarkShell)

        // 1. Lower charging case body (seam at y = 0 in local space -> placed at y = seamY).
        let bodyNode = makeLowerCaseNode(
            width: caseW,
            height: bodyH,
            depth: caseD,
            cornerRadius: cornerR,
            budOriginSpreadX: scaledOriginSpreadX,
            hasLanyardLoop: spec.hasLanyardLoop,
            materials: materials
        )
        bodyNode.position = SCNVector3(0, seamY, 0)
        modelRoot.addChildNode(bodyNode)

        // Subtle seam groove & thumb-lip recess on the front rim.
        let lipRecess = SCNBox(
            width: CGFloat(min(caseW * 0.28, 0.54)),
            height: 0.016,
            length: 0.020,
            chamferRadius: 0.007
        )
        lipRecess.firstMaterial = materials.lipGroove
        let lipNode = SCNNode(geometry: lipRecess)
        lipNode.position = SCNVector3(0, seamY - 0.010, halfD - 0.004)
        modelRoot.addChildNode(lipNode)

        // Front status LED embedded flush in lower body front face.
        let ledGeo = SCNCylinder(radius: 0.025, height: 0.002)
        ledGeo.radialSegmentCount = 20
        ledGeo.firstMaterial = materials.led
        let ledNode = SCNNode(geometry: ledGeo)
        ledNode.eulerAngles.x = .pi * 0.5
        ledNode.position = SCNVector3(0, seamY - bodyH * 0.44, halfD - 0.0002)
        modelRoot.addChildNode(ledNode)

        // 2. Articulated hinged upper lid.
        let hingeZ = -halfD * 0.90
        let lidPivotNode = SCNNode()
        lidPivotNode.position = SCNVector3(0, seamY, hingeZ)
        modelRoot.addChildNode(lidPivotNode)

        let lidBodyNode = makeUpperLidNode(
            width: caseW,
            height: lidH,
            depth: caseD,
            cornerRadius: cornerR,
            budOriginSpreadX: scaledOriginSpreadX,
            materials: materials
        )
        lidBodyNode.position = SCNVector3(0, 0, -hingeZ)
        lidPivotNode.addChildNode(lidBodyNode)

        // Rear metallic hinge pill fixed along back seam.
        let hingeGeo = SCNCapsule(capRadius: 0.026, height: CGFloat(caseW * 0.34))
        hingeGeo.radialSegmentCount = 16
        hingeGeo.capSegmentCount = 6
        hingeGeo.firstMaterial = materials.hingeMetal
        let hingeNode = SCNNode(geometry: hingeGeo)
        hingeNode.eulerAngles.z = .pi * 0.5
        hingeNode.position = SCNVector3(0, seamY + 0.005, -halfD * 0.94)
        modelRoot.addChildNode(hingeNode)

        // 3. Articulated Left and Right earbuds.
        let budsContainerNode = SCNNode()
        modelRoot.addChildNode(budsContainerNode)

        let leftBudNode = makeEarbudNode(model: model, spec: spec, right: false, materials: materials)
        let rightBudNode = makeEarbudNode(model: model, spec: spec, right: true, materials: materials)
        budsContainerNode.addChildNode(leftBudNode)
        budsContainerNode.addChildNode(rightBudNode)

        // 4. Studio lighting & calibrated front camera.
        installLighting(into: scene)

        let cameraNode = SCNNode()
        let cam = SCNCamera()
        cam.projectionDirection = .vertical
        cam.fieldOfView = AirPods3DSceneRig.cameraFieldOfView
        cam.zNear = 0.5
        cam.zFar = 40.0
        cameraNode.camera = cam
        cameraNode.position = SCNVector3(0, 0, AirPods3DSceneRig.cameraZ)
        scene.rootNode.addChildNode(cameraNode)

        return DetachedRigComponents(
            model: model,
            isOverEar: false,
            spec: spec,
            scene: scene,
            rootOffsetNode: rootOffsetNode,
            pivotNode: pivotNode,
            lidPivotNode: lidPivotNode,
            budsContainerNode: budsContainerNode,
            leftBudNode: leftBudNode,
            rightBudNode: rightBudNode,
            ledNode: ledNode,
            ledMaterial: materials.led,
            seamY: seamY,
            openLidAngle: -1.62
        )
    }

    // MARK: - Studio Lighting & Materials

    private struct MaterialPalette {
        let outerShell: SCNMaterial
        let earbudShell: SCNMaterial
        let innerDeck: SCNMaterial
        let deepWell: SCNMaterial
        let siliconeTip: SCNMaterial
        let acousticVent: SCNMaterial
        let hingeMetal: SCNMaterial
        let beatsAccent: SCNMaterial
        let led: SCNMaterial
        let lidMold: SCNMaterial
        let lipGroove: SCNMaterial

        static func make(isDarkShell: Bool) -> MaterialPalette {
            let outer = SCNMaterial()
            outer.lightingModel = .physicallyBased
            if isDarkShell {
                outer.diffuse.contents = NSColor(white: 0.22, alpha: 1.0)
                outer.roughness.contents = NSColor(white: 0.36, alpha: 1.0)
                outer.metalness.contents = NSColor(white: 0.04, alpha: 1.0)
                outer.clearCoat.contents = 0.25
                outer.clearCoatRoughness.contents = 0.25
            } else {
                outer.diffuse.contents = NSColor(white: 0.96, alpha: 1.0)
                outer.roughness.contents = NSColor(white: 0.14, alpha: 1.0)
                outer.metalness.contents = NSColor(white: 0.02, alpha: 1.0)
                outer.clearCoat.contents = 0.85
                outer.clearCoatRoughness.contents = 0.06
            }

            let earbud = SCNMaterial()
            earbud.lightingModel = .physicallyBased
            if isDarkShell {
                earbud.diffuse.contents = NSColor(white: 0.28, alpha: 1.0)
                earbud.roughness.contents = NSColor(white: 0.34, alpha: 1.0)
                earbud.metalness.contents = NSColor(white: 0.04, alpha: 1.0)
            } else {
                earbud.diffuse.contents = NSColor(white: 0.98, alpha: 1.0)
                earbud.roughness.contents = NSColor(white: 0.11, alpha: 1.0)
                earbud.metalness.contents = NSColor(white: 0.02, alpha: 1.0)
                earbud.clearCoat.contents = 0.90
                earbud.clearCoatRoughness.contents = 0.05
            }

            let deck = SCNMaterial()
            deck.lightingModel = .physicallyBased
            deck.diffuse.contents = NSColor(white: isDarkShell ? 0.14 : 0.945, alpha: 1.0)
            deck.roughness.contents = NSColor(white: isDarkShell ? 0.42 : 0.22, alpha: 1.0)
            deck.metalness.contents = NSColor(white: 0.02, alpha: 1.0)

            let well = SCNMaterial()
            well.lightingModel = .physicallyBased
            well.diffuse.contents = NSColor(white: isDarkShell ? 0.07 : 0.44, alpha: 1.0)
            well.roughness.contents = NSColor(white: 0.55, alpha: 1.0)
            well.metalness.contents = NSColor(white: 0.04, alpha: 1.0)

            let tip = SCNMaterial()
            tip.lightingModel = .physicallyBased
            tip.diffuse.contents = isDarkShell
                ? NSColor(white: 0.36, alpha: 1.0)
                : NSColor(srgbRed: 0.925, green: 0.918, blue: 0.894, alpha: 1.0)
            tip.roughness.contents = NSColor(white: 0.50, alpha: 1.0)
            tip.metalness.contents = NSColor(white: 0.0, alpha: 1.0)
            tip.clearCoat.contents = 0.06
            tip.clearCoatRoughness.contents = 0.42

            let vent = SCNMaterial()
            vent.lightingModel = .physicallyBased
            vent.diffuse.contents = NSColor(white: 0.11, alpha: 1.0)
            vent.roughness.contents = NSColor(white: 0.65, alpha: 1.0)
            vent.metalness.contents = NSColor(white: 0.12, alpha: 1.0)

            let hinge = SCNMaterial()
            hinge.lightingModel = .physicallyBased
            hinge.diffuse.contents = NSColor(white: 0.74, alpha: 1.0)
            hinge.roughness.contents = NSColor(white: 0.22, alpha: 1.0)
            hinge.metalness.contents = NSColor(white: 0.90, alpha: 1.0)

            let beats = SCNMaterial()
            beats.lightingModel = .physicallyBased
            beats.diffuse.contents = NSColor(srgbRed: 0.91, green: 0.18, blue: 0.24, alpha: 1.0)
            beats.roughness.contents = NSColor(white: 0.30, alpha: 1.0)
            beats.metalness.contents = NSColor(white: 0.10, alpha: 1.0)

            let led = SCNMaterial()
            led.lightingModel = .physicallyBased
            led.diffuse.contents = NSColor(white: 0.36, alpha: 1.0)
            led.roughness.contents = NSColor(white: 0.25, alpha: 1.0)
            led.metalness.contents = NSColor(white: 0.0, alpha: 1.0)

            let lidMold = SCNMaterial()
            lidMold.lightingModel = .physicallyBased
            lidMold.diffuse.contents = NSColor(white: isDarkShell ? 0.11 : 0.895, alpha: 1.0)
            lidMold.roughness.contents = NSColor(white: isDarkShell ? 0.48 : 0.34, alpha: 1.0)
            lidMold.metalness.contents = NSColor(white: 0.01, alpha: 1.0)

            let lipGroove = SCNMaterial()
            lipGroove.lightingModel = .physicallyBased
            lipGroove.diffuse.contents = NSColor(white: isDarkShell ? 0.14 : 0.78, alpha: 1.0)
            lipGroove.roughness.contents = NSColor(white: 0.28, alpha: 1.0)
            lipGroove.metalness.contents = NSColor(white: 0.10, alpha: 1.0)

            return MaterialPalette(
                outerShell: outer,
                earbudShell: earbud,
                innerDeck: deck,
                deepWell: well,
                siliconeTip: tip,
                acousticVent: vent,
                hingeMetal: hinge,
                beatsAccent: beats,
                led: led,
                lidMold: lidMold,
                lipGroove: lipGroove
            )
        }
    }

    private static func installLighting(into scene: SCNScene) {
        let keyNode = SCNNode()
        let keyLight = SCNLight()
        keyLight.type = .directional
        keyLight.intensity = 720
        keyLight.color = NSColor(srgbRed: 1.0, green: 0.99, blue: 0.98, alpha: 1.0)
        keyNode.light = keyLight
        keyNode.eulerAngles = SCNVector3(-0.55, 0.38, 0)
        scene.rootNode.addChildNode(keyNode)

        let rimNode = SCNNode()
        let rimLight = SCNLight()
        rimLight.type = .directional
        rimLight.intensity = 460
        rimLight.color = NSColor(srgbRed: 0.86, green: 0.92, blue: 1.0, alpha: 1.0)
        rimNode.light = rimLight
        rimNode.eulerAngles = SCNVector3(-0.22, -2.55, 0)
        scene.rootNode.addChildNode(rimNode)

        let fillNode = SCNNode()
        let fillLight = SCNLight()
        fillLight.type = .directional
        fillLight.intensity = 220
        fillLight.color = NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 1.0)
        fillNode.light = fillLight
        fillNode.eulerAngles = SCNVector3(0.18, -0.45, 0)
        scene.rootNode.addChildNode(fillNode)
    }

    private static func makeStudioEnvironmentImage() -> CGImage {
        let w = 256
        let h = 128
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: NSSize(width: 2, height: 2)).cgImage(forProposedRect: nil, context: nil, hints: nil)!
        }

        // Studio softbox gradient from bright overhead skybox to neutral dark charcoal floor.
        let bgColors: [CGColor] = [
            CGColor(srgbRed: 0.92, green: 0.94, blue: 0.98, alpha: 1.0),
            CGColor(srgbRed: 0.56, green: 0.58, blue: 0.62, alpha: 1.0),
            CGColor(srgbRed: 0.20, green: 0.21, blue: 0.24, alpha: 1.0),
            CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
        ]
        if let grad = CGGradient(colorsSpace: cs, colors: bgColors as CFArray, locations: [0.0, 0.36, 0.62, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: 0, y: 0), options: [])
        }

        // Crisp left/right vertical softbox reflector strips to accentuate cylindrical porcelain edges.
        let stripColors: [CGColor] = [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92),
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
        ]
        if let radial = CGGradient(colorsSpace: cs, colors: stripColors as CFArray, locations: [0.0, 1.0]) {
            for centerX in [CGFloat(w) * 0.22, CGFloat(w) * 0.78] {
                ctx.drawRadialGradient(
                    radial,
                    startCenter: CGPoint(x: centerX, y: CGFloat(h) * 0.64),
                    startRadius: 2,
                    endCenter: CGPoint(x: centerX, y: CGFloat(h) * 0.64),
                    endRadius: 34,
                    options: []
                )
            }
        }
        return ctx.makeImage()!
    }

    // MARK: - Case Half Geometry Builders

    private static func makeLowerCaseNode(
        width: Float,
        height: Float,
        depth: Float,
        cornerRadius: Float,
        budOriginSpreadX: Float,
        hasLanyardLoop: Bool,
        materials: MaterialPalette
    ) -> SCNNode {
        let root = SCNNode()

        let shellGeo = makeRoundedCaseHalf(
            width: width,
            height: height,
            depth: depth,
            cornerRadius: cornerRadius,
            isUpperLid: false,
            material: materials.outerShell
        )
        root.addChildNode(SCNNode(geometry: shellGeo))

        // Inner tray deck recessed just below outer porcelain rim.
        let inset: Float = 0.085
        let deckGeo = makeFlatStadiumCap(
            width: max(0.2, width - inset),
            depth: max(0.2, depth - inset),
            cornerRadius: max(0.06, cornerRadius - inset * 0.5),
            normalY: 1,
            material: materials.innerDeck
        )
        let deckNode = SCNNode(geometry: deckGeo)
        deckNode.position = SCNVector3(0, 0.002, 0)
        root.addChildNode(deckNode)

        // Sculpted twin dark charging wells framing left & right earbud sockets.
        for side in [-1.0 as Float, 1.0 as Float] {
            let wellGeo = SCNCylinder(radius: CGFloat(min(width * 0.16, 0.24)), height: 0.012)
            wellGeo.radialSegmentCount = 24
            wellGeo.firstMaterial = materials.deepWell
            let wellNode = SCNNode(geometry: wellGeo)
            wellNode.position = SCNVector3(side * budOriginSpreadX, 0.003, 0.0)
            wellNode.scale = SCNVector3(1.18, 1.0, 0.88)
            root.addChildNode(wellNode)
        }

        // Pro 2 / Pro 3 signature right-side metallic lanyard loop insert.
        if hasLanyardLoop {
            let loopGeo = SCNCapsule(capRadius: 0.018, height: CGFloat(min(height * 0.42, 0.38)))
            loopGeo.radialSegmentCount = 12
            loopGeo.firstMaterial = materials.hingeMetal
            let loopNode = SCNNode(geometry: loopGeo)
            loopNode.position = SCNVector3(width * 0.5 - 0.010, -height * 0.36, 0)
            root.addChildNode(loopNode)
        }

        return root
    }

    private static func makeUpperLidNode(
        width: Float,
        height: Float,
        depth: Float,
        cornerRadius: Float,
        budOriginSpreadX: Float,
        materials: MaterialPalette
    ) -> SCNNode {
        let root = SCNNode()

        let lidGeo = makeRoundedCaseHalf(
            width: width,
            height: height,
            depth: depth,
            cornerRadius: cornerRadius,
            isUpperLid: true,
            material: materials.outerShell
        )
        root.addChildNode(SCNNode(geometry: lidGeo))

        // Inner concave tray floor facing downward when shut / forward (+Z) when open.
        let inset: Float = 0.09
        let cavityGeo = makeFlatStadiumCap(
            width: max(0.2, width - inset),
            depth: max(0.2, depth - inset),
            cornerRadius: max(0.06, cornerRadius - inset * 0.5),
            normalY: -1,
            material: materials.innerDeck
        )
        let cavityNode = SCNNode(geometry: cavityGeo)
        cavityNode.position = SCNVector3(0, -0.002, 0)
        root.addChildNode(cavityNode)

        // Subtle twin sculpted white-on-white earbud recesses inside the open lid interior.
        for side in [-1.0 as Float, 1.0 as Float] {
            let moldGeo = SCNCylinder(radius: CGFloat(width * 0.162), height: 0.003)
            moldGeo.radialSegmentCount = 28
            moldGeo.firstMaterial = materials.lidMold
            let moldNode = SCNNode(geometry: moldGeo)
            moldNode.position = SCNVector3(side * budOriginSpreadX, -0.0025, 0.015)
            moldNode.scale = SCNVector3(1.08, 1.0, CGFloat((depth * 0.34) / max(0.05, width * 0.162)))
            root.addChildNode(moldNode)
        }

        return root
    }

    /// Generates a smooth, watertight rounded-cuboid half shell with exact `cornerRadius` in X-Y
    /// and rounded Z edges, lofted cleanly into a gently crowned pole cap with averaged smooth normals.
    private static func makeRoundedCaseHalf(
        width: Float,
        height: Float,
        depth: Float,
        cornerRadius: Float,
        isUpperLid: Bool,
        material: SCNMaterial
    ) -> SCNGeometry {
        let halfW = width * 0.5
        let halfD = depth * 0.5
        let signY: Float = isUpperLid ? 1 : -1
        let rXY = min(cornerRadius, min(halfW * 0.92, height * 0.94))
        let rZ = min(halfD * 0.80, rXY * 0.78)
        let straightH = max(0, height - rXY)

        struct RingSpec {
            let y: Float
            let hx: Float
            let hz: Float
            let rc: Float
        }

        var rings: [RingSpec] = []
        // Rim lip + straight wall
        let rimChamfer = min(0.028, max(0.008, straightH * 0.06))
        rings.append(RingSpec(y: 0, hx: halfW - rimChamfer * 0.45, hz: halfD - rimChamfer * 0.45, rc: min(halfD * 0.84, cornerRadius)))
        if straightH > rimChamfer * 1.5 {
            rings.append(RingSpec(y: signY * rimChamfer, hx: halfW, hz: halfD, rc: min(halfD * 0.84, cornerRadius)))
            rings.append(RingSpec(y: signY * straightH * 0.5, hx: halfW, hz: halfD, rc: min(halfD * 0.84, cornerRadius)))
            rings.append(RingSpec(y: signY * straightH, hx: halfW, hz: halfD, rc: min(halfD * 0.84, cornerRadius)))
        } else {
            rings.append(RingSpec(y: signY * rimChamfer, hx: halfW, hz: halfD, rc: min(halfD * 0.84, cornerRadius)))
        }

        // Smooth quarter-circle fillet transition around bottom/top edges
        let curveSteps = 8
        for k in 1...curveSteps {
            let alpha = (Float(k) / Float(curveSteps)) * (.pi * 0.5)
            let ca = cos(alpha)
            let sa = sin(alpha)
            let yVal = signY * (straightH + rXY * sa)
            let hx = max(0.04, (halfW - rXY) + rXY * ca)
            let hz = max(0.04, (halfD - rZ) + rZ * ca)
            let rc = max(0.015, min(hx, hz) * 0.86)
            rings.append(RingSpec(y: yVal, hx: hx, hz: hz, rc: rc))
        }

        // Gently crowned closing rings toward pole (prevents any flat-cap faceted shading)
        let lastRing = rings.last!
        rings.append(RingSpec(
            y: lastRing.y + signY * 0.006,
            hx: lastRing.hx * 0.52,
            hz: lastRing.hz * 0.52,
            rc: lastRing.rc * 0.52
        ))

        let perimSteps = 48
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity((rings.count + 1) * perimSteps + 2)

        for ring in rings {
            let pts = roundedRectPerimeter(hx: ring.hx, hz: ring.hz, r: ring.rc, count: perimSteps)
            for p in pts {
                vertices.append(SCNVector3(p.x, ring.y, p.y))
            }
        }
        // Dome apex center (outer shell smooth-shaded)
        let apexCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, lastRing.y + signY * 0.009, 0))

        var indices: [Int32] = []
        let ringCount = rings.count
        for r in 0..<(ringCount - 1) {
            let row0 = r * perimSteps
            let row1 = (r + 1) * perimSteps
            for j in 0..<perimSteps {
                let nextJ = (j + 1) % perimSteps
                let a = Int32(row0 + j)
                let b = Int32(row0 + nextJ)
                let c = Int32(row1 + j)
                let d = Int32(row1 + nextJ)
                if isUpperLid {
                    // Upper lid sweeps +Y; outer normals require CCW viewed from outside.
                    indices.append(contentsOf: [a, d, b, a, c, d])
                } else {
                    // Lower body sweeps -Y; reverse winding so front faces remain outward CCW.
                    indices.append(contentsOf: [a, b, d, a, d, c])
                }
            }
        }

        // Apex fan
        let lastRow = (ringCount - 1) * perimSteps
        for j in 0..<perimSteps {
            let nextJ = (j + 1) % perimSteps
            let a = Int32(lastRow + j)
            let b = Int32(lastRow + nextJ)
            if isUpperLid {
                indices.append(contentsOf: [a, apexCenterIdx, b])
            } else {
                indices.append(contentsOf: [a, b, apexCenterIdx])
            }
        }

        // Compute smooth normals on the outer shell ONLY so the flat y=0 seam cap never pulls row 0 normals inward.
        var normals = computeSmoothNormals(vertices: vertices, indices: indices)

        // Separate duplicated perimeter ring + center vertex for the flat seam cap with exact (0, ∓1, 0) normals.
        let rimCapStart = Int32(vertices.count)
        let flatNormal = SCNVector3(0, isUpperLid ? -1 : 1, 0)
        for j in 0..<perimSteps {
            vertices.append(vertices[j])
            normals.append(flatNormal)
        }
        let rimCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, 0, 0))
        normals.append(flatNormal)

        for j in 0..<perimSteps {
            let nextJ = (j + 1) % perimSteps
            let a = rimCapStart + Int32(j)
            let b = rimCapStart + Int32(nextJ)
            if isUpperLid {
                indices.append(contentsOf: [a, b, rimCenterIdx])
            } else {
                indices.append(contentsOf: [a, rimCenterIdx, b])
            }
        }

        let vertexSource = SCNGeometrySource(vertices: vertices)
        let normalSource = SCNGeometrySource(normals: normals)
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geo = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        geo.materials = [material]
        return geo
    }

    private static func makeFlatStadiumCap(
        width: Float,
        depth: Float,
        cornerRadius: Float,
        normalY: Float,
        material: SCNMaterial
    ) -> SCNGeometry {
        let pts = roundedRectPerimeter(hx: width * 0.5, hz: depth * 0.5, r: cornerRadius, count: 40)
        var vertices: [SCNVector3] = [SCNVector3(0, 0, 0)]
        for p in pts {
            vertices.append(SCNVector3(p.x, 0, p.y))
        }
        let normals = Array(repeating: SCNVector3(0, normalY, 0), count: vertices.count)
        var indices: [Int32] = []
        let n = pts.count
        for j in 0..<n {
            let a = Int32(1 + j)
            let b = Int32(1 + (j + 1) % n)
            if normalY > 0 {
                // CCW viewed from +Y looking down onto XZ plane
                indices.append(contentsOf: [0, b, a])
            } else {
                indices.append(contentsOf: [0, a, b])
            }
        }
        let vertexSource = SCNGeometrySource(vertices: vertices)
        let normalSource = SCNGeometrySource(normals: normals)
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geo = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        geo.materials = [material]
        return geo
    }

    /// Samples `count` points counter-clockwise in `(X, Z)` (`theta = 0` at `+X`, `pi/2` at `+Z`).
    private static func roundedRectPerimeter(hx: Float, hz: Float, r: Float, count: Int) -> [SIMD2<Float>] {
        let cx = max(0.001, hx - r)
        let cz = max(0.001, hz - r)
        let radius = max(0.001, min(r, min(hx, hz) - 0.001))
        var result: [SIMD2<Float>] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let angle = (Float(i) / Float(count)) * (2.0 * .pi)
            let dx = cos(angle)
            let dz = sin(angle)
            let qx = (dx >= 0 ? cx : -cx) + radius * dx
            let qz = (dz >= 0 ? cz : -cz) + radius * dz
            result.append(SIMD2<Float>(qx, qz))
        }
        return result
    }

    private static func computeSmoothNormals(vertices: [SCNVector3], indices: [Int32]) -> [SCNVector3] {
        var accum = Array(repeating: SIMD3<Float>(0, 0, 0), count: vertices.count)
        var i = 0
        while i + 2 < indices.count {
            let ia = Int(indices[i])
            let ib = Int(indices[i + 1])
            let ic = Int(indices[i + 2])
            let pa = SIMD3<Float>(Float(vertices[ia].x), Float(vertices[ia].y), Float(vertices[ia].z))
            let pb = SIMD3<Float>(Float(vertices[ib].x), Float(vertices[ib].y), Float(vertices[ib].z))
            let pc = SIMD3<Float>(Float(vertices[ic].x), Float(vertices[ic].y), Float(vertices[ic].z))
            let n = simd_cross(pb - pa, pc - pa)
            accum[ia] += n
            accum[ib] += n
            accum[ic] += n
            i += 3
        }
        return accum.map { v in
            let len = simd_length(v)
            let unit = len > 1e-6 ? (v / len) : SIMD3<Float>(0, 1, 0)
            return SCNVector3(unit.x, unit.y, unit.z)
        }
    }

    // MARK: - Per-Model Articulated 3D Earbud Builders

    /// Builds a symmetric 3D earbud node centered in its `AirPodsCaseSpec.budCanvasSize * unitScale` frame.
    /// Uses explicit `sign = right ? 1 : -1` coordinates (never negative scale) so PBR normals stay valid.
    private static func makeEarbudNode(
        model: AirPodsModel,
        spec: AirPodsCaseSpec,
        right: Bool,
        materials: MaterialPalette
    ) -> SCNNode {
        let sign: Float = right ? 1 : -1
        let w = Float(spec.budCanvasSize.width) * AirPods3DSceneRig.unitScale
        let h = Float(spec.budCanvasSize.height) * AirPods3DSceneRig.unitScale
        // Subtle inward yaw (+20°) so front view reveals both sculpted head contour & nozzle depth cleanly.
        let inwardSign: Float = right ? -1 : 1

        let node = SCNNode()
        switch model {
        case .airPodsGen1_2:
            buildGen1_2Earbud(into: node, w: w, h: h, sign: sign, inwardSign: inwardSign, materials: materials)
        case .airPodsGen3, .airPodsGen4:
            buildOpenFitEarbud(into: node, w: w, h: h, sign: sign, inwardSign: inwardSign, isGen4: model == .airPodsGen4, materials: materials)
        case .beatsEarbuds:
            buildBeatsEarbud(into: node, w: w, h: h, sign: sign, inwardSign: inwardSign, materials: materials)
        default:
            buildProEarbud(into: node, w: w, h: h, sign: sign, inwardSign: inwardSign, generation: model == .airPodsPro1 ? 1 : (model == .airPodsPro3 ? 3 : 2), materials: materials)
        }
        return node
    }

    /// Generates a smooth, watertight convex-bell silicone ear tip mesh along `+Y` (`y = 0` tucked
    /// inside the porcelain shell, `y = length` at the gently rolled acoustic opening) with an oval
    /// cross-section and recessed inner bore cavity so front/3-4 angles show a plump matte dome.
    private static func makeSiliconeEarTipGeometry(
        baseRadius: Float,
        length: Float,
        material: SCNMaterial
    ) -> SCNGeometry {
        // Profile rings (normalized y, normalized radius): base tucked into head -> plump flared umbrella bell -> rolled lip -> recessed inner cavity.
        let profile: [(yFrac: Float, rFrac: Float)] = [
            (0.00, 0.68),
            (0.09, 0.98),
            (0.21, 1.05),
            (0.40, 1.01),
            (0.60, 0.92),
            (0.77, 0.79),
            (0.90, 0.63),
            (0.98, 0.48),
            (1.00, 0.40),
            (0.95, 0.33),
            (0.82, 0.29)
        ]

        let radialSteps = 26
        // After ±106° Z-rotation into the inward-downward ear-tip axis, local X maps to visible
        // vertical height in front view while local Z stays front-to-back depth.
        let scaleX: Float = 1.06
        let scaleZ: Float = 0.96
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(profile.count * radialSteps + 2)

        for ring in profile {
            let y = ring.yFrac * length
            let rx = baseRadius * ring.rFrac * scaleX
            let rz = baseRadius * ring.rFrac * scaleZ
            for j in 0..<radialSteps {
                let angle = (Float(j) / Float(radialSteps)) * (2.0 * .pi)
                vertices.append(SCNVector3(rx * cos(angle), y, rz * sin(angle)))
            }
        }

        let baseCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, 0, 0))
        let boreCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, profile.last!.yFrac * length, 0))

        var indices: [Int32] = []
        let ringCount = profile.count
        for r in 0..<(ringCount - 1) {
            let row0 = r * radialSteps
            let row1 = (r + 1) * radialSteps
            for j in 0..<radialSteps {
                let nextJ = (j + 1) % radialSteps
                let a = Int32(row0 + j)
                let b = Int32(row0 + nextJ)
                let c = Int32(row1 + j)
                let d = Int32(row1 + nextJ)
                // Perimeter sweeps +X -> +Z, rings ascend +Y: (a, c, b) & (b, c, d) yield outward normals.
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }

        // Base cap (facing -Y)
        for j in 0..<radialSteps {
            let nextJ = (j + 1) % radialSteps
            indices.append(contentsOf: [baseCenterIdx, Int32(j), Int32(nextJ)])
        }

        // Inner bore floor cap (facing +Y outward through tip opening)
        let lastRow = (ringCount - 1) * radialSteps
        for j in 0..<radialSteps {
            let nextJ = (j + 1) % radialSteps
            indices.append(contentsOf: [boreCenterIdx, Int32(lastRow + nextJ), Int32(lastRow + j)])
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let vertexSource = SCNGeometrySource(vertices: vertices)
        let normalSource = SCNGeometrySource(normals: normals)
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geo = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        geo.materials = [material]
        return geo
    }

    /// Places a sleek flattened capsule/dot flush and tangent onto an ellipsoid `(rx, ry, rz)` so it
    /// hugs the glossy shell cleanly at every 360° turntable angle without floating off the silhouette.
    private static func makeFlushEllipsoidVent(
        rx: Float,
        ry: Float,
        rz: Float,
        surfaceDir: SIMD3<Float>,
        tangentHint: SIMD3<Float>,
        radius: Float,
        length: Float,
        inset: Float,
        material: SCNMaterial
    ) -> SCNNode {
        let d = simd_normalize(surfaceDir)
        let point = SIMD3<Float>(d.x * rx, d.y * ry, d.z * rz)
        let normal = simd_normalize(SIMD3<Float>(
            point.x / max(1e-5, rx * rx),
            point.y / max(1e-5, ry * ry),
            point.z / max(1e-5, rz * rz)
        ))
        let projected = tangentHint - simd_dot(tangentHint, normal) * normal
        let axisY = simd_length(projected) > 1e-5 ? simd_normalize(projected) : SIMD3<Float>(0, 1, 0)
        let axisX = simd_normalize(simd_cross(axisY, normal))
        let axisZ = normal
        let pos = point - normal * inset

        let holder = SCNNode()
        holder.simdTransform = simd_float4x4(
            SIMD4<Float>(axisX.x, axisX.y, axisX.z, 0),
            SIMD4<Float>(axisY.x, axisY.y, axisY.z, 0),
            SIMD4<Float>(axisZ.x, axisZ.y, axisZ.z, 0),
            SIMD4<Float>(pos.x, pos.y, pos.z, 1)
        )

        let ventGeo = SCNCapsule(capRadius: CGFloat(radius), height: CGFloat(max(length, radius * 2.01)))
        ventGeo.radialSegmentCount = 14
        ventGeo.capSegmentCount = 6
        ventGeo.firstMaterial = material
        let ventNode = SCNNode(geometry: ventGeo)
        // Flatten along surface normal (local Z) so inner half embeds seamlessly into the porcelain shell.
        ventNode.scale = SCNVector3(1.0, 1.0, 0.46)
        holder.addChildNode(ventNode)
        return holder
    }

    private static func buildProEarbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        generation: Int,
        materials: MaterialPalette
    ) {
        let stemRadius = CGFloat(w * 0.116)
        let stemHeight = CGFloat(h * 0.60)
        // Outer side in local coords: Left (sign = -1, inwardSign = +1) has stem at -X and tip toward +X.
        let stemX = sign * w * 0.21

        // Glossy vertical stem (cleanly hidden inside charging well when seated; emerges on lift)
        let stemGeo = SCNCapsule(capRadius: stemRadius, height: stemHeight)
        stemGeo.radialSegmentCount = 22
        stemGeo.capSegmentCount = 8
        stemGeo.firstMaterial = materials.earbudShell
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(stemX, -h * 0.18, -0.02)
        root.addChildNode(stemNode)

        // Metallic brushed-chrome charging ring at stem base
        let capGeo = SCNCylinder(radius: stemRadius * 0.96, height: CGFloat(h * 0.085))
        capGeo.radialSegmentCount = 20
        capGeo.firstMaterial = materials.hingeMetal
        let capNode = SCNNode(geometry: capGeo)
        capNode.position = SCNVector3(stemX, -h * 0.44, -0.02)
        root.addChildNode(capNode)

        // Bilaterally symmetric sculpted porcelain acoustic head (zero forward yaw skew)
        let headGroup = SCNNode()
        headGroup.position = SCNVector3(sign * w * 0.145, h * 0.18, 0.0)
        headGroup.eulerAngles = SCNVector3(0, 0, CGFloat(inwardSign * -0.22))
        root.addChildNode(headGroup)

        let headRadius = w * 0.295
        let headScale = SIMD3<Float>(1.06, 0.96, 0.94)
        let rx = headRadius * headScale.x
        let ry = headRadius * headScale.y
        let rz = headRadius * headScale.z

        let headGeo = SCNSphere(radius: CGFloat(headRadius))
        headGeo.segmentCount = 30
        headGeo.firstMaterial = materials.earbudShell
        let headNode = SCNNode(geometry: headGeo)
        headNode.scale = SCNVector3(headScale.x, headScale.y, headScale.z)
        headGroup.addChildNode(headNode)

        // Smooth porcelain neck joining lower outer head seamlessly into vertical stem
        let bridgeGeo = SCNCapsule(capRadius: stemRadius * 1.12, height: CGFloat(w * 0.30))
        bridgeGeo.radialSegmentCount = 18
        bridgeGeo.firstMaterial = materials.earbudShell
        let bridgeNode = SCNNode(geometry: bridgeGeo)
        bridgeNode.eulerAngles.z = CGFloat(inwardSign * 0.72)
        bridgeNode.position = SCNVector3(sign * w * 0.075, -h * 0.11, -0.015)
        headGroup.addChildNode(bridgeNode)

        // Flush, surface-conforming black acoustic vent on upper-front-inward dome slope
        // (tilted top-outer -> bottom-inner, matching physical AirPods Pro symmetry).
        let ventLen: Float = generation == 1 ? w * 0.215 : w * 0.182
        let ventNode = makeFlushEllipsoidVent(
            rx: rx,
            ry: ry,
            rz: rz,
            surfaceDir: SIMD3<Float>(inwardSign * 0.16, 0.40, 0.90),
            tangentHint: SIMD3<Float>(inwardSign * 0.86, -0.50, 0),
            radius: w * 0.040,
            length: ventLen,
            inset: w * 0.011,
            material: materials.acousticVent
        )
        headGroup.addChildNode(ventNode)

        // Sculpted plump silicone ear tip sloping smoothly inward and ~18° downward toward center tray
        // (headGroup Rz = inwardSign * -0.22 + tipGroup Rz = inwardSign * -1.66 -> net ±107.7° from +Y).
        let tipGroup = SCNNode()
        tipGroup.position = SCNVector3(inwardSign * w * 0.145, -h * 0.025, 0.006)
        tipGroup.eulerAngles = SCNVector3(0, 0, CGFloat(inwardSign * -1.66))
        headGroup.addChildNode(tipGroup)

        let tipBaseR = w * 0.245
        let tipLength = w * 0.385
        let tipGeo = makeSiliconeEarTipGeometry(
            baseRadius: tipBaseR,
            length: tipLength,
            material: materials.siliconeTip
        )
        tipGroup.addChildNode(SCNNode(geometry: tipGeo))

        // Recessed dark inner speaker mesh nestled inside the rolled silicone opening (never protrudes)
        let boreGeo = SCNCylinder(radius: CGFloat(tipBaseR * 0.31), height: CGFloat(w * 0.014))
        boreGeo.radialSegmentCount = 18
        boreGeo.firstMaterial = materials.acousticVent
        let boreNode = SCNNode(geometry: boreGeo)
        boreNode.scale = SCNVector3(1.06, 1.0, 0.96)
        boreNode.position = SCNVector3(0, tipLength * 0.86, 0)
        tipGroup.addChildNode(boreNode)
    }

    private struct OpenFitRing {
        let x: Float
        let y: Float
        let z: Float
        let ry: Float
        let rz: Float
    }

    private static func openFitHeadRings(w: Float, h: Float, isGen4: Bool) -> [OpenFitRing] {
        if isGen4 {
            return [
                OpenFitRing(x: -0.235 * w, y:  0.004 * h, z: 0.000, ry: 0.075 * w, rz: 0.070 * w),
                OpenFitRing(x: -0.195 * w, y:  0.010 * h, z: 0.002, ry: 0.185 * w, rz: 0.172 * w),
                OpenFitRing(x: -0.110 * w, y:  0.016 * h, z: 0.006, ry: 0.248 * w, rz: 0.230 * w),
                OpenFitRing(x:  0.000,     y:  0.012 * h, z: 0.010, ry: 0.262 * w, rz: 0.242 * w),
                OpenFitRing(x:  0.105 * w, y:  0.002 * h, z: 0.014, ry: 0.245 * w, rz: 0.222 * w),
                OpenFitRing(x:  0.180 * w, y: -0.012 * h, z: 0.018, ry: 0.212 * w, rz: 0.188 * w),
                OpenFitRing(x:  0.220 * w, y: -0.020 * h, z: 0.020, ry: 0.162 * w, rz: 0.140 * w),
                OpenFitRing(x:  0.236 * w, y: -0.024 * h, z: 0.022, ry: 0.108 * w, rz: 0.092 * w)
            ]
        } else {
            return [
                OpenFitRing(x: -0.255 * w, y:  0.005 * h, z: 0.000, ry: 0.080 * w, rz: 0.075 * w),
                OpenFitRing(x: -0.210 * w, y:  0.012 * h, z: 0.002, ry: 0.198 * w, rz: 0.184 * w),
                OpenFitRing(x: -0.115 * w, y:  0.020 * h, z: 0.006, ry: 0.268 * w, rz: 0.248 * w),
                OpenFitRing(x:  0.000,     y:  0.015 * h, z: 0.010, ry: 0.282 * w, rz: 0.260 * w),
                OpenFitRing(x:  0.115 * w, y:  0.002 * h, z: 0.014, ry: 0.262 * w, rz: 0.236 * w),
                OpenFitRing(x:  0.200 * w, y: -0.014 * h, z: 0.018, ry: 0.225 * w, rz: 0.198 * w),
                OpenFitRing(x:  0.245 * w, y: -0.024 * h, z: 0.022, ry: 0.174 * w, rz: 0.150 * w),
                OpenFitRing(x:  0.264 * w, y: -0.028 * h, z: 0.024, ry: 0.114 * w, rz: 0.098 * w)
            ]
        }
    }

    private static func sampleOpenFitHeadSurface(
        rings: [OpenFitRing],
        u: Float,
        theta: Float,
        inwardSign: Float
    ) -> (point: SIMD3<Float>, normal: SIMD3<Float>) {
        let mirrorX = inwardSign < 0
        func evalPoint(_ uVal: Float, _ th: Float) -> (pt: SIMD3<Float>, spine: SIMD3<Float>) {
            let clampedU = min(max(uVal, 0), Float(rings.count - 1))
            let idx0 = min(Int(floor(clampedU)), rings.count - 2)
            let idx1 = idx0 + 1
            let t = clampedU - Float(idx0)
            let r0 = rings[idx0]
            let r1 = rings[idx1]
            let rx = r0.x + (r1.x - r0.x) * t
            let ryCenter = r0.y + (r1.y - r0.y) * t
            let rzCenter = r0.z + (r1.z - r0.z) * t
            let ry = r0.ry + (r1.ry - r0.ry) * t
            let rz = r0.rz + (r1.rz - r0.rz) * t
            let x = mirrorX ? -rx : rx
            let y = ryCenter + ry * cos(th)
            let z = rzCenter + rz * sin(th)
            return (SIMD3<Float>(x, y, z), SIMD3<Float>(x, ryCenter, rzCenter))
        }

        let center = evalPoint(u, theta)
        let du: Float = 0.05
        let dth: Float = 0.05
        let pU0 = evalPoint(max(0, u - du), theta).pt
        let pU1 = evalPoint(min(Float(rings.count - 1), u + du), theta).pt
        let pT0 = evalPoint(u, theta - dth).pt
        let pT1 = evalPoint(u, theta + dth).pt

        var n = simd_normalize(simd_cross(pU1 - pU0, pT1 - pT0))
        if simd_dot(n, center.pt - center.spine) < 0 {
            n = -n
        }
        return (center.pt, n)
    }

    private static func makeFlushSurfaceCapsule(
        point: SIMD3<Float>,
        normal: SIMD3<Float>,
        tangentHint: SIMD3<Float>,
        radius: Float,
        length: Float,
        inset: Float,
        zSquash: Float = 0.34,
        material: SCNMaterial
    ) -> SCNNode {
        let n = simd_normalize(normal)
        var t = tangentHint - n * simd_dot(tangentHint, n)
        if simd_length_squared(t) < 1e-6 {
            t = simd_cross(n, SIMD3<Float>(0, 0, 1))
        }
        t = simd_normalize(t)
        let b = simd_normalize(simd_cross(t, n))
        let pos = point - n * inset

        let geo = SCNCapsule(capRadius: CGFloat(radius), height: CGFloat(length))
        geo.radialSegmentCount = 16
        geo.firstMaterial = material
        let inner = SCNNode(geometry: geo)
        inner.scale = SCNVector3(1.0, 1.0, zSquash)

        let holder = SCNNode()
        holder.transform = SCNMatrix4(
            m11: CGFloat(b.x), m12: CGFloat(b.y), m13: CGFloat(b.z), m14: 0,
            m21: CGFloat(t.x), m22: CGFloat(t.y), m23: CGFloat(t.z), m24: 0,
            m31: CGFloat(n.x), m32: CGFloat(n.y), m33: CGFloat(n.z), m34: 0,
            m41: CGFloat(pos.x), m42: CGFloat(pos.y), m43: CGFloat(pos.z), m44: 1
        )
        holder.addChildNode(inner)
        return holder
    }

    /// Builds a watertight, smoothly contoured open-ear glossy porcelain head (AirPods 3 / AirPods 4)
    /// with a compact rounded outer shell and broad blunt inward ear-concha face — zero conical snout or ear tip.
    private static func makeOpenFitHeadGeometry(
        w: Float,
        h: Float,
        inwardSign: Float,
        isGen4: Bool,
        material: SCNMaterial
    ) -> SCNGeometry {
        let rings = openFitHeadRings(w: w, h: h, isGen4: isGen4)

        let radialSteps = 26
        let mirrorX = inwardSign < 0
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(rings.count * radialSteps + 2)

        for ring in rings {
            let x = mirrorX ? -ring.x : ring.x
            for j in 0..<radialSteps {
                let theta = (Float(j) / Float(radialSteps)) * (2.0 * .pi)
                let y = ring.y + ring.ry * cos(theta)
                let z = ring.z + ring.rz * sin(theta)
                vertices.append(SCNVector3(x, y, z))
            }
        }

        let first = rings[0]
        let last = rings[rings.count - 1]
        let outerPoleIdx = Int32(vertices.count)
        let ox = first.x - w * 0.012
        vertices.append(SCNVector3(mirrorX ? -ox : ox, first.y, first.z))
        let innerPoleIdx = Int32(vertices.count)
        let ix = last.x + w * 0.008
        vertices.append(SCNVector3(mirrorX ? -ix : ix, last.y, last.z))

        var indices: [Int32] = []
        @inline(__always)
        func emitTri(_ i0: Int32, _ i1: Int32, _ i2: Int32) {
            if mirrorX {
                indices.append(contentsOf: [i0, i2, i1])
            } else {
                indices.append(contentsOf: [i0, i1, i2])
            }
        }

        for r in 0..<(rings.count - 1) {
            let row0 = r * radialSteps
            let row1 = (r + 1) * radialSteps
            for j in 0..<radialSteps {
                let nextJ = (j + 1) % radialSteps
                let a = Int32(row0 + j)
                let b = Int32(row0 + nextJ)
                let c = Int32(row1 + j)
                let d = Int32(row1 + nextJ)
                emitTri(a, b, c)
                emitTri(b, d, c)
            }
        }

        let lastRow = (rings.count - 1) * radialSteps
        for j in 0..<radialSteps {
            let nextJ = (j + 1) % radialSteps
            emitTri(outerPoleIdx, Int32(nextJ), Int32(j))
            emitTri(innerPoleIdx, Int32(lastRow + j), Int32(lastRow + nextJ))
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    private static func buildOpenFitEarbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        isGen4: Bool,
        materials: MaterialPalette
    ) {
        let stemRadius = CGFloat(w * (isGen4 ? 0.102 : 0.112))
        let stemHeight = CGFloat(h * (isGen4 ? 0.54 : 0.59))
        let stemX = sign * w * (isGen4 ? 0.195 : 0.205)

        let stemGeo = SCNCapsule(capRadius: stemRadius, height: stemHeight)
        stemGeo.radialSegmentCount = 20
        stemGeo.capSegmentCount = 8
        stemGeo.firstMaterial = materials.earbudShell
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(stemX, -h * (isGen4 ? 0.17 : 0.18), -0.02)
        root.addChildNode(stemNode)

        // Subtle flat force-sensor indent along the front-outer face of the Gen 3 / Gen 4 stem.
        let indentAngle: Float = sign * 0.28
        let indentRadial = Float(stemRadius) * 0.905
        let indentGeo = SCNBox(
            width: stemRadius * 0.36,
            height: stemHeight * 0.28,
            length: stemRadius * 0.20,
            chamferRadius: stemRadius * 0.09
        )
        indentGeo.firstMaterial = materials.innerDeck
        let indentNode = SCNNode(geometry: indentGeo)
        indentNode.eulerAngles.y = CGFloat(indentAngle)
        indentNode.position = SCNVector3(
            stemX + sin(indentAngle) * indentRadial,
            -h * (isGen4 ? 0.22 : 0.24),
            -0.02 + cos(indentAngle) * indentRadial
        )
        root.addChildNode(indentNode)

        let capGeo = SCNCylinder(radius: stemRadius * 0.96, height: CGFloat(h * 0.08))
        capGeo.radialSegmentCount = 18
        capGeo.firstMaterial = materials.hingeMetal
        let capNode = SCNNode(geometry: capGeo)
        capNode.position = SCNVector3(stemX, -h * (isGen4 ? 0.41 : 0.44), -0.02)
        root.addChildNode(capNode)

        let headGroup = SCNNode()
        headGroup.position = SCNVector3(sign * w * (isGen4 ? 0.105 : 0.095), h * 0.185, 0.0)
        headGroup.eulerAngles = SCNVector3(0, 0, CGFloat(inwardSign * (isGen4 ? -0.14 : -0.12)))
        root.addChildNode(headGroup)

        let headGeo = makeOpenFitHeadGeometry(
            w: w,
            h: h,
            inwardSign: inwardSign,
            isGen4: isGen4,
            material: materials.earbudShell
        )
        headGroup.addChildNode(SCNNode(geometry: headGeo))

        // Smooth porcelain neck joining lower outer head seamlessly into vertical stem (eliminates step notch on lift).
        let bridgeGeo = SCNCapsule(capRadius: stemRadius * 1.15, height: CGFloat(w * 0.30))
        bridgeGeo.radialSegmentCount = 18
        bridgeGeo.firstMaterial = materials.earbudShell
        let bridgeNode = SCNNode(geometry: bridgeGeo)
        bridgeNode.eulerAngles.z = CGFloat(inwardSign * 0.68)
        bridgeNode.position = SCNVector3(sign * w * 0.075, -h * 0.11, -0.015)
        headGroup.addChildNode(bridgeNode)

        // Flush, recessed dark oval speaker mesh inlaid well inside blunt inward concha wall (zero overhang).
        let rings = openFitHeadRings(w: w, h: h, isGen4: isGen4)
        let lastRing = rings[rings.count - 1]
        let grilleRadius = w * (isGen4 ? 0.030 : 0.032)
        let grilleLength = w * (isGen4 ? 0.105 : 0.115)
        let grilleNode = makeFlushSurfaceCapsule(
            point: SIMD3<Float>(inwardSign * (lastRing.x + w * 0.008), lastRing.y, lastRing.z),
            normal: SIMD3<Float>(inwardSign, 0, 0),
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: grilleRadius,
            length: grilleLength,
            inset: w * 0.0068,
            zSquash: 0.28,
            material: materials.acousticVent
        )
        headGroup.addChildNode(grilleNode)

        // Flush upper-front-inward acoustic vent pill sampled directly on the lofted head surface.
        let topVentSample = sampleOpenFitHeadSurface(rings: rings, u: 3.4, theta: 0.56, inwardSign: inwardSign)
        let ventNode = makeFlushSurfaceCapsule(
            point: topVentSample.point,
            normal: topVentSample.normal,
            tangentHint: SIMD3<Float>(inwardSign * 0.85, -0.52, 0),
            radius: w * 0.025,
            length: w * (isGen4 ? 0.110 : 0.145),
            inset: w * 0.0074,
            zSquash: 0.36,
            material: materials.acousticVent
        )
        headGroup.addChildNode(ventNode)

        // Subtle inner-front skin-detect sensor dot on the lower-inward curve.
        let skinSample = sampleOpenFitHeadSurface(rings: rings, u: 4.6, theta: 2.05, inwardSign: inwardSign)
        let skinSensorNode = makeFlushSurfaceCapsule(
            point: skinSample.point,
            normal: skinSample.normal,
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * 0.020,
            length: w * 0.044,
            inset: w * 0.0054,
            zSquash: 0.34,
            material: materials.acousticVent
        )
        headGroup.addChildNode(skinSensorNode)
    }

    private static func buildGen1_2Earbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        materials: MaterialPalette
    ) {
        // AirPods 1/2 physical proportions: 16.5 × 40.5 × 18.0 mm (slender long cylindrical stem).
        let stemRadius = CGFloat(w * 0.088)
        let stemHeight = CGFloat(h * 0.59)
        let stemX = inwardSign * w * 0.175
        let stemGeo = SCNCylinder(radius: stemRadius, height: stemHeight)
        stemGeo.radialSegmentCount = 20
        stemGeo.firstMaterial = materials.earbudShell
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(stemX, -h * 0.12, -0.008)
        root.addChildNode(stemNode)

        let capHeight = max(CGFloat(h * 0.12), stemRadius * 2.02)
        let capCylHalf = Float(capHeight - stemRadius * 2.0) * 0.5
        let capGeo = SCNCapsule(capRadius: stemRadius, height: capHeight)
        capGeo.radialSegmentCount = 18
        capGeo.capSegmentCount = 8
        capGeo.firstMaterial = materials.hingeMetal
        let capNode = SCNNode(geometry: capGeo)
        capNode.position = SCNVector3(stemX, -h * 0.415 - capCylHalf, -0.008)
        root.addChildNode(capNode)

        // Smooth porcelain neck fillet bridging upper inner stem cleanly into single round-oval head
        let filletGeo = SCNCapsule(capRadius: stemRadius * 1.02, height: CGFloat(w * 0.26))
        filletGeo.radialSegmentCount = 18
        filletGeo.firstMaterial = materials.earbudShell
        let filletNode = SCNNode(geometry: filletGeo)
        filletNode.position = SCNVector3(inwardSign * w * 0.120, h * 0.175, -0.002)
        filletNode.eulerAngles.z = CGFloat(sign * -0.40)
        root.addChildNode(filletNode)

        let headGroup = SCNNode()
        headGroup.position = SCNVector3(sign * w * 0.015, h * 0.245, 0.012)
        headGroup.eulerAngles = SCNVector3(0, 0, CGFloat(sign * 0.08))
        root.addChildNode(headGroup)

        // Single smooth glossy open-ear rounded oval porcelain head (zero ear-tip or side lobe protrusion)
        let domeRadius = w * 0.282
        let domeScale = SIMD3<Float>(1.04, 0.92, 0.92)
        let domeGeo = SCNSphere(radius: CGFloat(domeRadius))
        domeGeo.segmentCount = 32
        domeGeo.firstMaterial = materials.earbudShell
        let domeNode = SCNNode(geometry: domeGeo)
        domeNode.scale = SCNVector3(domeScale.x, domeScale.y, domeScale.z)
        headGroup.addChildNode(domeNode)

        // Flush oval speaker mesh inlaid cleanly onto the single curved head
        let speakerNode = makeFlushEllipsoidVent(
            rx: domeRadius * domeScale.x,
            ry: domeRadius * domeScale.y,
            rz: domeRadius * domeScale.z,
            surfaceDir: SIMD3<Float>(sign * 0.88, -0.04, 0.46),
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * 0.042,
            length: w * 0.125,
            inset: w * 0.014,
            material: materials.acousticVent
        )
        headGroup.addChildNode(speakerNode)

        // Subtle miniature optical wear-detection dot on inner-front shell + slim upper acoustic vent
        let sensorNode = makeFlushEllipsoidVent(
            rx: domeRadius * domeScale.x,
            ry: domeRadius * domeScale.y,
            rz: domeRadius * domeScale.z,
            surfaceDir: SIMD3<Float>(inwardSign * 0.16, -0.14, 0.97),
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * 0.022,
            length: w * 0.044,
            inset: w * 0.010,
            material: materials.acousticVent
        )
        headGroup.addChildNode(sensorNode)

        let crownVentNode = makeFlushEllipsoidVent(
            rx: domeRadius * domeScale.x,
            ry: domeRadius * domeScale.y,
            rz: domeRadius * domeScale.z,
            surfaceDir: SIMD3<Float>(inwardSign * 0.24, 0.74, 0.62),
            tangentHint: SIMD3<Float>(sign * 0.78, 0.62, 0),
            radius: w * 0.018,
            length: w * 0.100,
            inset: w * 0.009,
            material: materials.acousticVent
        )
        headGroup.addChildNode(crownVentNode)
    }

    /// Generates a smooth tapered elliptical tube along a 3D spine (for sleek Beats Fit Pro flexible wingtips).
    private static func makeTaperedSweptTubeGeometry(
        points: [SIMD3<Float>],
        radii: [Float],
        aspectZ: Float,
        radialSteps: Int,
        material: SCNMaterial
    ) -> SCNGeometry {
        let n = points.count
        guard n >= 2, radii.count == n else { return SCNGeometry() }
        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        vertices.reserveCapacity(n * radialSteps + 2)

        for i in 0..<n {
            let pPrev = points[max(0, i - 1)]
            let pNext = points[min(n - 1, i + 1)]
            let tangent = simd_normalize(pNext - pPrev)
            let radialRaw = SIMD3<Float>(-tangent.y, tangent.x, 0)
            let nXY = simd_length(radialRaw) > 1e-5 ? simd_normalize(radialRaw) : SIMD3<Float>(0, 1, 0)
            let binormal = simd_normalize(simd_cross(tangent, nXY))
            let r = radii[i]
            for j in 0..<radialSteps {
                let theta = (Float(j) / Float(radialSteps)) * (2.0 * .pi)
                let pt = points[i] + nXY * (cos(theta) * r) + binormal * (sin(theta) * r * aspectZ)
                vertices.append(SCNVector3(pt.x, pt.y, pt.z))
            }
        }

        let startCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(points[0].x, points[0].y, points[0].z))
        let endCenterIdx = Int32(vertices.count)
        let lastPt = points[n - 1]
        vertices.append(SCNVector3(lastPt.x, lastPt.y, lastPt.z))

        for i in 0..<(n - 1) {
            let row0 = i * radialSteps
            let row1 = (i + 1) * radialSteps
            for j in 0..<radialSteps {
                let nextJ = (j + 1) % radialSteps
                let a = Int32(row0 + j)
                let b = Int32(row0 + nextJ)
                let c = Int32(row1 + j)
                let d = Int32(row1 + nextJ)
                indices.append(contentsOf: [a, b, d, a, d, c])
            }
        }

        let lastRow = (n - 1) * radialSteps
        for j in 0..<radialSteps {
            let nextJ = (j + 1) % radialSteps
            indices.append(contentsOf: [startCenterIdx, Int32(nextJ), Int32(j)])
            indices.append(contentsOf: [endCenterIdx, Int32(lastRow + j), Int32(lastRow + nextJ)])
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    private static func buildBeatsEarbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        materials: MaterialPalette
    ) {
        // Ergonomic sculpted graphite superellipsoid body
        let bodyRx = w * 0.295
        let bodyRy = w * 0.255
        let bodyRz = w * 0.245
        let bodyGroup = SCNNode()
        bodyGroup.position = SCNVector3(sign * w * 0.08, -h * 0.01, 0.0)
        root.addChildNode(bodyGroup)

        let bodyGeo = makeSuperellipsoidGeometry(
            rx: bodyRx,
            ry: bodyRy,
            rz: bodyRz,
            e1: 0.72,
            e2: 0.78,
            latSteps: 18,
            lonSteps: 26,
            material: materials.earbudShell
        )
        bodyGroup.addChildNode(SCNNode(geometry: bodyGeo))

        // Curved, tapered flexible silicone wingtip arch hugging smoothly along upper-outer shell contour
        let wingMat = SCNMaterial()
        wingMat.lightingModel = .physicallyBased
        wingMat.diffuse.contents = NSColor(white: 0.20, alpha: 1.0)
        wingMat.roughness.contents = NSColor(white: 0.64, alpha: 1.0)
        wingMat.metalness.contents = NSColor(white: 0.02, alpha: 1.0)

        let p0 = SIMD3<Float>(inwardSign * w * 0.02, h * 0.11, -0.014)
        let c1 = SIMD3<Float>(sign * w * 0.06, h * 0.245, -0.022)
        let c2 = SIMD3<Float>(sign * w * 0.22, h * 0.245, -0.022)
        let p1 = SIMD3<Float>(sign * w * 0.30, h * 0.13, -0.014)
        let wingSteps = 16
        var wingPts: [SIMD3<Float>] = []
        var wingRadii: [Float] = []
        wingPts.reserveCapacity(wingSteps + 1)
        wingRadii.reserveCapacity(wingSteps + 1)
        for i in 0...wingSteps {
            let t = Float(i) / Float(wingSteps)
            wingPts.append(cubicBezierPoint(t: t, p0: p0, c1: c1, c2: c2, p1: p1))
            let r = w * (0.070 * (1.0 - 0.62 * pow(t, 1.25)))
            wingRadii.append(max(w * 0.024, r))
        }
        let wingGeo = makeTaperedSweptTubeGeometry(
            points: wingPts,
            radii: wingRadii,
            aspectZ: 0.72,
            radialSteps: 14,
            material: wingMat
        )
        root.addChildNode(SCNNode(geometry: wingGeo))

        // Inward-downward sculpted silicone ear tip
        let tipGroup = SCNNode()
        tipGroup.position = SCNVector3(inwardSign * w * 0.145, -h * 0.02, 0.005)
        tipGroup.eulerAngles = SCNVector3(0, 0, CGFloat(inwardSign * -1.72))
        bodyGroup.addChildNode(tipGroup)

        let tipBaseR = w * 0.220
        let tipLength = w * 0.345
        let tipGeo = makeSiliconeEarTipGeometry(
            baseRadius: tipBaseR,
            length: tipLength,
            material: materials.siliconeTip
        )
        tipGroup.addChildNode(SCNNode(geometry: tipGeo))

        let boreGeo = SCNCylinder(radius: CGFloat(tipBaseR * 0.31), height: CGFloat(w * 0.012))
        boreGeo.radialSegmentCount = 16
        boreGeo.firstMaterial = materials.acousticVent
        let boreNode = SCNNode(geometry: boreGeo)
        boreNode.scale = SCNVector3(1.06, 1.0, 0.96)
        boreNode.position = SCNVector3(0, tipLength * 0.86, 0)
        tipGroup.addChildNode(boreNode)

        // Flush satin-graphite button medallion + tiny understated deep-crimson Beats accent on front face
        let medallionMat = SCNMaterial()
        medallionMat.lightingModel = .physicallyBased
        medallionMat.diffuse.contents = NSColor(white: 0.15, alpha: 1.0)
        medallionMat.roughness.contents = NSColor(white: 0.32, alpha: 1.0)
        medallionMat.metalness.contents = NSColor(white: 0.42, alpha: 1.0)

        let medallionNode = makeFlushEllipsoidVent(
            rx: bodyRx,
            ry: bodyRy,
            rz: bodyRz,
            surfaceDir: SIMD3<Float>(sign * 0.08, 0.02, 0.99),
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * 0.112,
            length: w * 0.225,
            inset: w * 0.024,
            material: medallionMat
        )
        bodyGroup.addChildNode(medallionNode)

        let subtleRedMat = SCNMaterial()
        subtleRedMat.lightingModel = .physicallyBased
        subtleRedMat.diffuse.contents = NSColor(srgbRed: 0.76, green: 0.13, blue: 0.17, alpha: 1.0)
        subtleRedMat.roughness.contents = NSColor(white: 0.35, alpha: 1.0)
        subtleRedMat.metalness.contents = NSColor(white: 0.18, alpha: 1.0)

        let crimsonPin = makeFlushEllipsoidVent(
            rx: bodyRx,
            ry: bodyRy,
            rz: bodyRz,
            surfaceDir: SIMD3<Float>(sign * 0.08, 0.02, 0.99),
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * 0.033,
            length: w * 0.067,
            inset: w * 0.011,
            material: subtleRedMat
        )
        bodyGroup.addChildNode(crimsonPin)
    }

    // MARK: - Sculpted 3D Over-Ear Headsets (AirPods Max & Beats Studio Pro)

    private static func buildOverEarDetachedComponents(for model: AirPodsModel) -> DetachedRigComponents {
        let isMax = model == .airPodsMax
        let spec = AirPodsCaseSpec.spec(for: .airPodsPro2)
        let scene = SCNScene()
        scene.lightingEnvironment.contents = studioEnvironmentImage
        scene.lightingEnvironment.intensity = 1.08

        let rootOffsetNode = SCNNode()
        scene.rootNode.addChildNode(rootOffsetNode)

        let pivotNode = SCNNode()
        rootOffsetNode.addChildNode(pivotNode)

        // Calibrated directly to `OverEarHeadphoneGlyph`'s `28 × 26` box inside `54 × 28`.
        let scale = AirPods3DSceneRig.unitScale * AirPods3DSceneRig.perspectiveScale
        func pt(_ u: Float, _ v: Float, z: Float = 0) -> SIMD3<Float> {
            SIMD3<Float>((u - 0.5) * 28.0 * scale, (0.5 - v) * 26.0 * scale, z)
        }

        let materials = MaterialPalette.make(isDarkShell: !isMax)

        if isMax {
            buildAirPodsMaxNodes(into: pivotNode, pt: pt, materials: materials)
        } else {
            buildBeatsStudioProNodes(into: pivotNode, pt: pt, materials: materials)
        }

        installLighting(into: scene)

        let cameraNode = SCNNode()
        let cam = SCNCamera()
        cam.projectionDirection = .vertical
        cam.fieldOfView = AirPods3DSceneRig.cameraFieldOfView
        cam.zNear = 0.5
        cam.zFar = 40.0
        cameraNode.camera = cam
        cameraNode.position = SCNVector3(0, 0, AirPods3DSceneRig.cameraZ)
        scene.rootNode.addChildNode(cameraNode)

        let dummy = SCNNode()
        return DetachedRigComponents(
            model: model,
            isOverEar: true,
            spec: spec,
            scene: scene,
            rootOffsetNode: rootOffsetNode,
            pivotNode: pivotNode,
            lidPivotNode: dummy,
            budsContainerNode: dummy,
            leftBudNode: dummy,
            rightBudNode: dummy,
            ledNode: dummy,
            ledMaterial: materials.led,
            seamY: 0,
            openLidAngle: 0
        )
    }

    private static func buildAirPodsMaxNodes(
        into root: SCNNode,
        pt: (Float, Float, Float) -> SIMD3<Float>,
        materials: MaterialPalette
    ) {
        let steelMat = SCNMaterial()
        steelMat.lightingModel = .physicallyBased
        steelMat.diffuse.contents = NSColor(white: 0.90, alpha: 1.0)
        steelMat.roughness.contents = NSColor(white: 0.18, alpha: 1.0)
        steelMat.metalness.contents = NSColor(white: 0.88, alpha: 1.0)
        steelMat.clearCoat.contents = 0.45

        let aluminumMat = SCNMaterial()
        aluminumMat.lightingModel = .physicallyBased
        aluminumMat.diffuse.contents = NSColor(white: 0.89, alpha: 1.0)
        aluminumMat.roughness.contents = NSColor(white: 0.24, alpha: 1.0)
        aluminumMat.metalness.contents = NSColor(white: 0.78, alpha: 1.0)
        aluminumMat.clearCoat.contents = 0.35

        let cushionMat = SCNMaterial()
        cushionMat.lightingModel = .physicallyBased
        cushionMat.diffuse.contents = NSColor(white: 0.64, alpha: 1.0)
        cushionMat.roughness.contents = NSColor(white: 0.76, alpha: 1.0)
        cushionMat.metalness.contents = NSColor(white: 0.02, alpha: 1.0)

        let canopyMat = SCNMaterial()
        canopyMat.lightingModel = .physicallyBased
        canopyMat.diffuse.contents = NSColor(white: 0.78, alpha: 0.56)
        canopyMat.roughness.contents = NSColor(white: 0.82, alpha: 1.0)
        canopyMat.metalness.contents = NSColor(white: 0.02, alpha: 1.0)
        canopyMat.isDoubleSided = true

        let steps = 36
        let p0 = pt(0.165, 0.495, 0)
        let c1 = pt(0.135, 0.045, 0)
        let c2 = pt(0.865, 0.045, 0)
        let p1 = pt(0.835, 0.495, 0)

        var frontRail: [SIMD3<Float>] = []
        var rearRail: [SIMD3<Float>] = []
        var canopySpine: [SIMD3<Float>] = []
        frontRail.reserveCapacity(steps + 1)
        rearRail.reserveCapacity(steps + 1)
        canopySpine.reserveCapacity(steps + 1)

        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let p = cubicBezierPoint(t: t, p0: p0, c1: c1, c2: c2, p1: p1)
            let archFactor = pow(sin(t * .pi), 0.65)
            let railHalfZ: Float = 0.088 + 0.056 * archFactor
            frontRail.append(SIMD3<Float>(p.x, p.y, railHalfZ))
            rearRail.append(SIMD3<Float>(p.x, p.y, -railHalfZ))
            canopySpine.append(SIMD3<Float>(p.x, p.y - 0.010, 0))
        }

        let frontGeo = makeSweptTubeGeometry(points: frontRail, radiusInPlane: 0.038, radiusZ: 0.038, radialSteps: 16, material: steelMat)
        let rearGeo = makeSweptTubeGeometry(points: rearRail, radiusInPlane: 0.038, radiusZ: 0.038, radialSteps: 16, material: steelMat)
        root.addChildNode(SCNNode(geometry: frontGeo))
        root.addChildNode(SCNNode(geometry: rearGeo))

        let canopyGeo = makeSweptArchRibbonGeometry(points: canopySpine, halfWidthByStep: (0...steps).map { i in
            let t = Float(i) / Float(steps)
            return 0.082 + 0.052 * pow(sin(t * .pi), 0.65)
        }, thickness: 0.016, material: canopyMat)
        root.addChildNode(SCNNode(geometry: canopyGeo))

        for side in [-1.0, 1.0] {
            let s = Float(side)
            let cupCenter = pt(side < 0 ? 0.215 : 0.785, 0.725, 0)
            let yokeTop = pt(side < 0 ? 0.165 : 0.835, 0.495, 0)

            // Visible telescoping stainless steel arm + sleek sleeve collar
            let armVec = cupCenter - yokeTop
            let armLen = max(0.05, simd_length(armVec))
            let armGeo = SCNCylinder(radius: 0.034, height: CGFloat(armLen * 0.82))
            armGeo.radialSegmentCount = 16
            armGeo.firstMaterial = steelMat
            let armNode = SCNNode(geometry: armGeo)
            let midArm = (yokeTop + cupCenter) * 0.5
            armNode.position = SCNVector3(midArm.x, midArm.y + 0.04, 0)
            armNode.eulerAngles.z = CGFloat(atan2(-armVec.x, armVec.y))
            root.addChildNode(armNode)

            let collarGeo = SCNCylinder(radius: 0.054, height: 0.075)
            collarGeo.radialSegmentCount = 18
            collarGeo.firstMaterial = steelMat
            let collarNode = SCNNode(geometry: collarGeo)
            collarNode.position = SCNVector3(yokeTop.x, yokeTop.y, 0)
            collarNode.eulerAngles.z = CGFloat(s * 0.14)
            root.addChildNode(collarNode)

            // Cant earcup inward 13° matching OverEarHeadphoneGlyph
            let cupNode = SCNNode()
            cupNode.position = SCNVector3(cupCenter.x, cupCenter.y, 0)
            cupNode.eulerAngles.z = CGFloat(s * -0.227)
            root.addChildNode(cupNode)

            let shellGeo = makeSuperellipsoidGeometry(
                rx: 0.175, ry: 0.55, rz: 0.42, e1: 0.38, e2: 0.54, latSteps: 24, lonSteps: 32, material: aluminumMat
            )
            let shellNode = SCNNode(geometry: shellGeo)
            shellNode.position = SCNVector3(s * 0.055, 0, 0)
            cupNode.addChildNode(shellNode)

            let cushionGeo = makeOvalCushionTorusGeometry(
                ringRadiusY: 0.42, ringRadiusZ: 0.30, tubeRadiusX: 0.125, tubeRadiusRadial: 0.105,
                eShape: 0.50, ringSteps: 36, tubeSteps: 18, material: cushionMat
            )
            let cushionNode = SCNNode(geometry: cushionGeo)
            cushionNode.position = SCNVector3(-s * 0.132, 0, 0)
            cupNode.addChildNode(cushionNode)

            let innerPlateGeo = makeFlatOvalDiscGeometry(
                ry: 0.39, rz: 0.27, thicknessX: 0.04, eShape: 0.52, steps: 32, material: materials.acousticVent
            )
            let innerPlateNode = SCNNode(geometry: innerPlateGeo)
            innerPlateNode.position = SCNVector3(-s * 0.088, 0, 0)
            cupNode.addChildNode(innerPlateNode)

            if side > 0 {
                // Iconic Digital Crown + noise-control button on right earcup top rim
                let crownGeo = SCNCylinder(radius: 0.062, height: 0.080)
                crownGeo.radialSegmentCount = 20
                crownGeo.firstMaterial = steelMat
                let crownNode = SCNNode(geometry: crownGeo)
                crownNode.position = SCNVector3(0.045, 0.565, -0.06)
                crownNode.eulerAngles.x = 0.16
                cupNode.addChildNode(crownNode)

                let btnGeo = SCNCapsule(capRadius: 0.022, height: 0.12)
                btnGeo.radialSegmentCount = 12
                btnGeo.firstMaterial = steelMat
                let btnNode = SCNNode(geometry: btnGeo)
                btnNode.position = SCNVector3(0.045, 0.47, -0.25)
                btnNode.eulerAngles.x = .pi * 0.5 + 0.55
                cupNode.addChildNode(btnNode)
            }
        }
    }

    private static func buildBeatsStudioProNodes(
        into root: SCNNode,
        pt: (Float, Float, Float) -> SIMD3<Float>,
        materials: MaterialPalette
    ) {
        let bandMat = SCNMaterial()
        bandMat.lightingModel = .physicallyBased
        bandMat.diffuse.contents = NSColor(white: 0.24, alpha: 1.0)
        bandMat.roughness.contents = NSColor(white: 0.32, alpha: 1.0)
        bandMat.metalness.contents = NSColor(white: 0.08, alpha: 1.0)
        bandMat.clearCoat.contents = 0.28

        let padMat = SCNMaterial()
        padMat.lightingModel = .physicallyBased
        padMat.diffuse.contents = NSColor(white: 0.12, alpha: 1.0)
        padMat.roughness.contents = NSColor(white: 0.58, alpha: 1.0)
        padMat.metalness.contents = NSColor(white: 0.02, alpha: 1.0)

        let cupMat = SCNMaterial()
        cupMat.lightingModel = .physicallyBased
        cupMat.diffuse.contents = NSColor(white: 0.28, alpha: 1.0)
        cupMat.roughness.contents = NSColor(white: 0.28, alpha: 1.0)
        cupMat.metalness.contents = NSColor(white: 0.08, alpha: 1.0)
        cupMat.clearCoat.contents = 0.34

        let steps = 36
        let p0 = pt(0.165, 0.59, 0)
        let c1 = pt(0.13, 0.04, 0)
        let c2 = pt(0.87, 0.04, 0)
        let p1 = pt(0.835, 0.59, 0)

        var spine: [SIMD3<Float>] = []
        var innerPad: [SIMD3<Float>] = []
        spine.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let p = cubicBezierPoint(t: t, p0: p0, c1: c1, c2: c2, p1: p1)
            spine.append(p)
            if t >= 0.22 && t <= 0.78 {
                innerPad.append(SIMD3<Float>(p.x * 0.96, p.y - 0.075, 0))
            }
        }

        let archGeo = makeSweptTubeGeometry(points: spine, radiusInPlane: 0.088, radiusZ: 0.255, radialSteps: 20, material: bandMat)
        root.addChildNode(SCNNode(geometry: archGeo))

        if innerPad.count >= 4 {
            let padGeo = makeSweptTubeGeometry(points: innerPad, radiusInPlane: 0.056, radiusZ: 0.195, radialSteps: 16, material: padMat)
            root.addChildNode(SCNNode(geometry: padGeo))
        }

        let gunmetalMat = SCNMaterial()
        gunmetalMat.lightingModel = .physicallyBased
        gunmetalMat.diffuse.contents = NSColor(white: 0.46, alpha: 1.0)
        gunmetalMat.roughness.contents = NSColor(white: 0.28, alpha: 1.0)
        gunmetalMat.metalness.contents = NSColor(white: 0.78, alpha: 1.0)

        let capPlateMat = SCNMaterial()
        capPlateMat.lightingModel = .physicallyBased
        capPlateMat.diffuse.contents = NSColor(white: 0.19, alpha: 1.0)
        capPlateMat.roughness.contents = NSColor(white: 0.26, alpha: 1.0)
        capPlateMat.metalness.contents = NSColor(white: 0.72, alpha: 1.0)

        let bezelMat = SCNMaterial()
        bezelMat.lightingModel = .physicallyBased
        bezelMat.diffuse.contents = NSColor(white: 0.42, alpha: 1.0)
        bezelMat.roughness.contents = NSColor(white: 0.24, alpha: 1.0)
        bezelMat.metalness.contents = NSColor(white: 0.80, alpha: 1.0)

        let subtleRedMat = SCNMaterial()
        subtleRedMat.lightingModel = .physicallyBased
        subtleRedMat.diffuse.contents = NSColor(srgbRed: 0.76, green: 0.13, blue: 0.17, alpha: 1.0)
        subtleRedMat.roughness.contents = NSColor(white: 0.34, alpha: 1.0)
        subtleRedMat.metalness.contents = NSColor(white: 0.20, alpha: 1.0)

        for side in [-1.0, 1.0] {
            let s = Float(side)
            let cupCenter = pt(side < 0 ? 0.225 : 0.775, 0.72, 0)
            let hingePos = pt(side < 0 ? 0.165 : 0.835, 0.51, 0)

            // Slim dark brushed-gunmetal folding hinge collar
            let hingeGeo = SCNBox(width: 0.175, height: 0.068, length: 0.33, chamferRadius: 0.026)
            hingeGeo.firstMaterial = gunmetalMat
            let hingeNode = SCNNode(geometry: hingeGeo)
            hingeNode.position = SCNVector3(hingePos.x, hingePos.y, 0)
            hingeNode.eulerAngles.z = CGFloat(s * 0.18)
            root.addChildNode(hingeNode)

            let cupNode = SCNNode()
            cupNode.position = SCNVector3(cupCenter.x, cupCenter.y, 0)
            cupNode.eulerAngles.z = CGFloat(s * -0.244)
            root.addChildNode(cupNode)

            // Sleek sculpted oval outer earcup
            let shellGeo = makeSuperellipsoidGeometry(
                rx: 0.22, ry: 0.54, rz: 0.44, e1: 0.88, e2: 0.90, latSteps: 22, lonSteps: 32, material: cupMat
            )
            let shellNode = SCNNode(geometry: shellGeo)
            shellNode.position = SCNVector3(s * 0.055, 0, 0)
            cupNode.addChildNode(shellNode)

            // Plush oval leatherette cushion + dark inner acoustic mesh
            let cushionGeo = makeOvalCushionTorusGeometry(
                ringRadiusY: 0.42, ringRadiusZ: 0.32, tubeRadiusX: 0.13, tubeRadiusRadial: 0.11,
                eShape: 0.92, ringSteps: 36, tubeSteps: 18, material: padMat
            )
            let cushionNode = SCNNode(geometry: cushionGeo)
            cushionNode.position = SCNVector3(-s * 0.145, 0, 0)
            cupNode.addChildNode(cushionNode)

            let innerPlateGeo = makeFlatOvalDiscGeometry(
                ry: 0.38, rz: 0.28, thicknessX: 0.04, eShape: 0.92, steps: 32, material: materials.acousticVent
            )
            let innerPlateNode = SCNNode(geometry: innerPlateGeo)
            innerPlateNode.position = SCNVector3(-s * 0.095, 0, 0)
            cupNode.addChildNode(innerPlateNode)

            // Brushed dark-gunmetal outer medallion plate + chrome bezel + subtle understated crimson Beats pin
            let plateGeo = SCNCylinder(radius: 0.165, height: 0.022)
            plateGeo.radialSegmentCount = 26
            plateGeo.firstMaterial = capPlateMat
            let plateNode = SCNNode(geometry: plateGeo)
            plateNode.eulerAngles.z = .pi * 0.5
            plateNode.position = SCNVector3(s * (0.055 + 0.208), 0, 0)
            cupNode.addChildNode(plateNode)

            let bezelGeo = SCNTorus(ringRadius: 0.165, pipeRadius: 0.011)
            bezelGeo.ringSegmentCount = 28
            bezelGeo.pipeSegmentCount = 10
            bezelGeo.firstMaterial = bezelMat
            let bezelNode = SCNNode(geometry: bezelGeo)
            bezelNode.eulerAngles.z = .pi * 0.5
            bezelNode.position = SCNVector3(s * (0.055 + 0.212), 0, 0)
            cupNode.addChildNode(bezelNode)

            let pinGeo = SCNCylinder(radius: 0.044, height: 0.026)
            pinGeo.radialSegmentCount = 20
            pinGeo.firstMaterial = subtleRedMat
            let pinNode = SCNNode(geometry: pinGeo)
            pinNode.eulerAngles.z = .pi * 0.5
            pinNode.position = SCNVector3(s * (0.055 + 0.210), 0, 0)
            cupNode.addChildNode(pinNode)
        }
    }

    private static func cubicBezierPoint(t: Float, p0: SIMD3<Float>, c1: SIMD3<Float>, c2: SIMD3<Float>, p1: SIMD3<Float>) -> SIMD3<Float> {
        let u = 1.0 - t
        let tt = t * t
        let uu = u * u
        return p0 * (uu * u) + c1 * (3.0 * uu * t) + c2 * (3.0 * u * tt) + p1 * (tt * t)
    }

    private static func makeSweptTubeGeometry(
        points: [SIMD3<Float>],
        radiusInPlane: Float,
        radiusZ: Float,
        radialSteps: Int,
        material: SCNMaterial
    ) -> SCNGeometry {
        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        let n = points.count
        guard n >= 2 else { return SCNGeometry() }

        for i in 0..<n {
            let pPrev = points[max(0, i - 1)]
            let pNext = points[min(n - 1, i + 1)]
            let tangent = simd_normalize(pNext - pPrev)
            let radialRaw = SIMD3<Float>(-tangent.y, tangent.x, 0)
            let nXY = simd_length(radialRaw) > 1e-5 ? simd_normalize(radialRaw) : SIMD3<Float>(0, 1, 0)
            let binormal = simd_normalize(simd_cross(tangent, nXY))

            for j in 0..<radialSteps {
                let theta = (Float(j) / Float(radialSteps)) * (2.0 * .pi)
                let pt = points[i] + nXY * (cos(theta) * radiusInPlane) + binormal * (sin(theta) * radiusZ)
                vertices.append(SCNVector3(pt.x, pt.y, pt.z))
            }
        }

        let startCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(points[0].x, points[0].y, points[0].z))
        let endCenterIdx = Int32(vertices.count)
        let lastPt = points[n - 1]
        vertices.append(SCNVector3(lastPt.x, lastPt.y, lastPt.z))

        for i in 0..<(n - 1) {
            let row0 = i * radialSteps
            let row1 = (i + 1) * radialSteps
            for j in 0..<radialSteps {
                let nextJ = (j + 1) % radialSteps
                let a = Int32(row0 + j)
                let b = Int32(row0 + nextJ)
                let c = Int32(row1 + j)
                let d = Int32(row1 + nextJ)
                indices.append(contentsOf: [a, b, d, a, d, c])
            }
        }

        for j in 0..<radialSteps {
            let nextJ = (j + 1) % radialSteps
            indices.append(contentsOf: [startCenterIdx, Int32(nextJ), Int32(j)])
            let lastRow = (n - 1) * radialSteps
            indices.append(contentsOf: [endCenterIdx, Int32(lastRow + j), Int32(lastRow + nextJ)])
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    private static func makeSweptArchRibbonGeometry(
        points: [SIMD3<Float>],
        halfWidthByStep: [Float],
        thickness: Float,
        material: SCNMaterial
    ) -> SCNGeometry {
        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        let n = points.count
        guard n >= 2 else { return SCNGeometry() }

        let halfT = thickness * 0.5
        for i in 0..<n {
            let pPrev = points[max(0, i - 1)]
            let pNext = points[min(n - 1, i + 1)]
            let tangent = simd_normalize(pNext - pPrev)
            let nXY = simd_normalize(SIMD3<Float>(-tangent.y, tangent.x, 0))
            let hw = halfWidthByStep[i]
            let p = points[i]
            // 4 corners around ribbon cross-section: top-front, top-back, bot-back, bot-front
            let corners = [
                p + nXY * halfT + SIMD3<Float>(0, 0, hw),
                p + nXY * halfT - SIMD3<Float>(0, 0, hw),
                p - nXY * halfT - SIMD3<Float>(0, 0, hw),
                p - nXY * halfT + SIMD3<Float>(0, 0, hw)
            ]
            for c in corners {
                vertices.append(SCNVector3(c.x, c.y, c.z))
            }
        }

        for i in 0..<(n - 1) {
            let r0 = i * 4
            let r1 = (i + 1) * 4
            for j in 0..<4 {
                let nextJ = (j + 1) % 4
                let a = Int32(r0 + j)
                let b = Int32(r0 + nextJ)
                let c = Int32(r1 + j)
                let d = Int32(r1 + nextJ)
                indices.append(contentsOf: [a, d, b, a, c, d])
            }
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    private static func makeSuperellipsoidGeometry(
        rx: Float,
        ry: Float,
        rz: Float,
        e1: Float,
        e2: Float,
        latSteps: Int,
        lonSteps: Int,
        material: SCNMaterial
    ) -> SCNGeometry {
        func signedPow(_ v: Float, _ e: Float) -> Float {
            (v >= 0 ? 1 : -1) * pow(abs(v), e)
        }

        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        let rings = latSteps - 1
        for i in 0..<rings {
            let phi = -Float.pi * 0.5 + Float(i + 1) / Float(latSteps) * Float.pi
            let cPhi = signedPow(cos(phi), e1)
            let sPhi = signedPow(sin(phi), e1)
            for j in 0..<lonSteps {
                let theta = Float(j) / Float(lonSteps) * 2.0 * .pi
                let x = rx * cPhi * signedPow(cos(theta), e2)
                let y = ry * sPhi
                let z = rz * cPhi * signedPow(sin(theta), e2)
                vertices.append(SCNVector3(x, y, z))
            }
        }

        let southPoleIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, -ry, 0))
        let northPoleIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, ry, 0))

        for i in 0..<(rings - 1) {
            let r0 = i * lonSteps
            let r1 = (i + 1) * lonSteps
            for j in 0..<lonSteps {
                let nextJ = (j + 1) % lonSteps
                let a = Int32(r0 + j)
                let b = Int32(r0 + nextJ)
                let c = Int32(r1 + j)
                let d = Int32(r1 + nextJ)
                indices.append(contentsOf: [a, c, d, a, d, b])
            }
        }

        let lastRow = (rings - 1) * lonSteps
        for j in 0..<lonSteps {
            let nextJ = (j + 1) % lonSteps
            indices.append(contentsOf: [southPoleIdx, Int32(j), Int32(nextJ)])
            indices.append(contentsOf: [northPoleIdx, Int32(lastRow + nextJ), Int32(lastRow + j)])
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    private static func makeOvalCushionTorusGeometry(
        ringRadiusY: Float,
        ringRadiusZ: Float,
        tubeRadiusX: Float,
        tubeRadiusRadial: Float,
        eShape: Float,
        ringSteps: Int,
        tubeSteps: Int,
        material: SCNMaterial
    ) -> SCNGeometry {
        func signedPow(_ v: Float, _ e: Float) -> Float {
            (v >= 0 ? 1 : -1) * pow(abs(v), e)
        }

        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        for i in 0..<ringSteps {
            let u = Float(i) / Float(ringSteps) * 2.0 * .pi
            let cy = ringRadiusY * signedPow(sin(u), eShape)
            let cz = ringRadiusZ * signedPow(cos(u), eShape)
            let out2D = simd_normalize(SIMD2<Float>(cy, cz))
            for j in 0..<tubeSteps {
                let v = Float(j) / Float(tubeSteps) * 2.0 * .pi
                let dx = tubeRadiusX * cos(v)
                let dRad = tubeRadiusRadial * sin(v)
                vertices.append(SCNVector3(dx, cy + out2D.x * dRad, cz + out2D.y * dRad))
            }
        }

        for i in 0..<ringSteps {
            let nextI = (i + 1) % ringSteps
            let r0 = i * tubeSteps
            let r1 = nextI * tubeSteps
            for j in 0..<tubeSteps {
                let nextJ = (j + 1) % tubeSteps
                let a = Int32(r0 + j)
                let b = Int32(r0 + nextJ)
                let c = Int32(r1 + j)
                let d = Int32(r1 + nextJ)
                indices.append(contentsOf: [a, d, b, a, c, d])
            }
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    private static func makeFlatOvalDiscGeometry(
        ry: Float,
        rz: Float,
        thicknessX: Float,
        eShape: Float,
        steps: Int,
        material: SCNMaterial
    ) -> SCNGeometry {
        func signedPow(_ v: Float, _ e: Float) -> Float {
            (v >= 0 ? 1 : -1) * pow(abs(v), e)
        }

        let halfX = thicknessX * 0.5
        var vertices: [SCNVector3] = [
            SCNVector3(halfX, 0, 0),
            SCNVector3(-halfX, 0, 0)
        ]
        for i in 0..<steps {
            let u = Float(i) / Float(steps) * 2.0 * .pi
            let y = ry * signedPow(sin(u), eShape)
            let z = rz * signedPow(cos(u), eShape)
            vertices.append(SCNVector3(halfX, y, z))
            vertices.append(SCNVector3(-halfX, y, z))
        }

        var indices: [Int32] = []
        for i in 0..<steps {
            let next = (i + 1) % steps
            let fp0 = Int32(2 + i * 2)
            let fp1 = Int32(2 + next * 2)
            let bp0 = Int32(3 + i * 2)
            let bp1 = Int32(3 + next * 2)
            indices.append(contentsOf: [0, fp0, fp1])
            indices.append(contentsOf: [1, bp1, bp0])
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    /// Benchmark-only helper rendering a 2×2 high-DPI multi-angle sheet (front seated, 3/4 left,
    /// 3/4 right, front left-lifted or side profile for over-ear headsets).
    @MainActor
    static func renderMultiAngleVerificationSheet(for model: AirPodsModel, to url: URL) {
        let rig = buildRig(for: model)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = rig.scene
        renderer.autoenablesDefaultLighting = false

        let tileW = 352
        let tileH = 224
        let sheetW = tileW * 2
        let sheetH = tileH * 2
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sheetW,
            height: sheetH,
            bitsPerComponent: 8,
            bytesPerRow: sheetW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

        let poses: [(pitch: Float, yaw: Float, leftLift: CGFloat, col: Int, row: Int)] = [
            (0.06, 0.0, 0.0, 0, 1),     // Top-left: dead-on front
            (0.14, -0.38, 0.0, 1, 1),   // Top-right: 3/4 left
            (0.14, 0.38, 0.0, 0, 0),    // Bottom-left: 3/4 right
            model.isOverEar
                ? (0.08, Float.pi * 0.48, 0.0, 1, 0) // Bottom-right: side profile for over-ear
                : (0.0, 0.0, 1.0, 1, 0)              // Bottom-right: front left earbud lifted
        ]

        for p in poses {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            rig.pivotNode.eulerAngles = SCNVector3(p.pitch, p.yaw, 0)
            rig.applyPose(lidOpen: 1.0, leftLift: p.leftLift, rightLift: 0.0)
            SCNTransaction.commit()

            let snap = renderer.snapshot(atTime: 0, with: CGSize(width: tileW, height: tileH), antialiasingMode: .multisampling4X)
            if let cg = snap.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                ctx.draw(cg, in: CGRect(x: p.col * tileW, y: p.row * tileH, width: tileW, height: tileH))
            }
        }

        if let outImage = ctx.makeImage() {
            let rep = NSBitmapImageRep(cgImage: outImage)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: url)
            }
        }
    }
}
