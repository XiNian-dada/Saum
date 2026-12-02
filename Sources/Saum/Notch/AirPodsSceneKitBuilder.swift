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
    static let unitScale: Float = 0.1
    static let heroGlyphScale: Double = 3.15
    /// Vertical perspective FOV calibrated so `28pt * heroGlyphScale` maps to `2.8` SCN units inside `112pt` height.
    static let cameraFieldOfView: CGFloat = 24.0
    static let cameraZ: Float = {
        let visibleHeight: Double = 2.8 * (112.0 / (28.0 * heroGlyphScale))
        let halfFovRad = (Double(cameraFieldOfView) * 0.5) * .pi / 180.0
        return Float(visibleHeight / (2.0 * tan(halfFovRad)))
    }()

    let model: AirPodsModel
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
        applyPose(lidOpen: 0, leftLift: 0, rightLift: 0)
    }

    func applyPose(lidOpen: CGFloat, leftLift: CGFloat, rightLift: CGFloat) {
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
        let innerVisibility = Float(min(1.0, max(0.0, (clampedLid - 0.10) / 0.18)))
        budsContainerNode.isHidden = innerVisibility <= 0.001
        budsContainerNode.opacity = CGFloat(innerVisibility)

        // Emerald status LED illuminates on lid open; flush-hidden when closed on AirPods 4 / Pro 3.
        if spec.hidesClosedLED {
            ledNode.opacity = clampedLid > 0.02 ? CGFloat(min(1.0, clampedLid * 3.0)) : 0.0
        } else {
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
        let openFactor = min(1.0, max(0.0, (clampedLid - 0.12) / 0.55))
        let m = AirPodsEarLift.metrics(lift: lift, direction: direction, spec: spec)
        let seamPt = (27.2 - spec.bodyHeight) + 0.25
        // Over half the sculpted earbud (full head, outer vent & silicone tip) sits visibly above
        // the open charging rim while docked; converges smoothly to 0 at lift = 1 for exact 2D parity.
        let seatedRaisePt: CGFloat = (model == .airPodsGen1_2 ? 2.75 : 3.25) * openFactor * pow(1.0 - clamped, 2.0)
        let gx = 27.0 + direction * spec.budOriginSpreadX + m.tx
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

@MainActor
enum AirPodsSceneKitBuilder {
    /// Cached procedural studio softbox HDRI reflection map (~128 KB).
    private static let studioEnvironmentImage: CGImage = makeStudioEnvironmentImage()

    static func buildRig(for model: AirPodsModel) -> AirPods3DSceneRig {
        let spec = AirPodsCaseSpec.spec(for: model)
        let scene = SCNScene()
        scene.lightingEnvironment.contents = studioEnvironmentImage
        scene.lightingEnvironment.intensity = 1.05

        // Perspective-compensated front silhouette matching `AirPodsCaseGlyph` within ~1 px.
        let pScale: Float = 0.965
        let caseW = Float(spec.width) * AirPods3DSceneRig.unitScale * pScale
        let bodyH = Float(spec.bodyHeight) * AirPods3DSceneRig.unitScale * pScale
        let lidH = Float(spec.lidHeight) * AirPods3DSceneRig.unitScale * pScale
        let caseD = Float(spec.caseDepth) * AirPods3DSceneRig.unitScale * pScale
        let cornerR = Float(spec.cornerRadius) * AirPods3DSceneRig.unitScale * pScale
        let halfD = caseD * 0.5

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
            budOriginSpreadX: Float(spec.budOriginSpreadX) * AirPods3DSceneRig.unitScale,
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
        let ledGeo = SCNCylinder(radius: 0.032, height: 0.008)
        ledGeo.radialSegmentCount = 20
        ledGeo.firstMaterial = materials.led
        let ledNode = SCNNode(geometry: ledGeo)
        ledNode.eulerAngles.x = .pi * 0.5
        ledNode.position = SCNVector3(0, seamY - bodyH * 0.44, halfD + 0.002)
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

        return AirPods3DSceneRig(
            model: model,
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
            deck.diffuse.contents = NSColor(white: isDarkShell ? 0.14 : 0.90, alpha: 1.0)
            deck.roughness.contents = NSColor(white: isDarkShell ? 0.42 : 0.24, alpha: 1.0)
            deck.metalness.contents = NSColor(white: 0.03, alpha: 1.0)

            let well = SCNMaterial()
            well.lightingModel = .physicallyBased
            well.diffuse.contents = NSColor(white: isDarkShell ? 0.07 : 0.36, alpha: 1.0)
            well.roughness.contents = NSColor(white: 0.55, alpha: 1.0)
            well.metalness.contents = NSColor(white: 0.05, alpha: 1.0)

            let tip = SCNMaterial()
            tip.lightingModel = .physicallyBased
            tip.diffuse.contents = NSColor(white: isDarkShell ? 0.38 : 0.90, alpha: 1.0)
            tip.roughness.contents = NSColor(white: 0.52, alpha: 1.0)
            tip.metalness.contents = NSColor(white: 0.0, alpha: 1.0)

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
            lidMold.diffuse.contents = NSColor(white: isDarkShell ? 0.12 : 0.81, alpha: 1.0)
            lidMold.roughness.contents = NSColor(white: isDarkShell ? 0.48 : 0.30, alpha: 1.0)
            lidMold.metalness.contents = NSColor(white: 0.02, alpha: 1.0)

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

        // Subtle twin oval earbud moldings recessed inside the open lid interior.
        for side in [-1.0 as Float, 1.0 as Float] {
            let moldGeo = SCNCylinder(radius: CGFloat(width * 0.145), height: 0.005)
            moldGeo.radialSegmentCount = 24
            moldGeo.firstMaterial = materials.lidMold
            let moldNode = SCNNode(geometry: moldGeo)
            moldNode.position = SCNVector3(side * width * 0.21, -0.002, 0.02)
            moldNode.scale = SCNVector3(1.0, 1.0, CGFloat((depth * 0.32) / max(0.05, width * 0.145)))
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
        vertices.reserveCapacity(rings.count * perimSteps + 2)

        for ring in rings {
            let pts = roundedRectPerimeter(hx: ring.hx, hz: ring.hz, r: ring.rc, count: perimSteps)
            for p in pts {
                vertices.append(SCNVector3(p.x, ring.y, p.y))
            }
        }
        // Rim center (sealing inner side inside deck) + Dome apex center
        let rimCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, 0, 0))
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

        // Close seam flat base inward so shell is watertight
        for j in 0..<perimSteps {
            let nextJ = (j + 1) % perimSteps
            let a = Int32(j)
            let b = Int32(nextJ)
            if isUpperLid {
                indices.append(contentsOf: [a, b, rimCenterIdx])
            } else {
                indices.append(contentsOf: [a, rimCenterIdx, b])
            }
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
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

    private static func buildProEarbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        generation: Int,
        materials: MaterialPalette
    ) {
        let stemRadius = CGFloat(w * 0.118)
        let stemHeight = CGFloat(h * 0.62)
        // Outer side in local coords: Left bud outer = -X, Right bud outer = +X -> x = sign * (-0.21 * w) -> Wait:
        // For Left (right=false, sign=-1, inwardSign=+1): outer side is -X (sign * 0.21 * w), inward tip is +X (inwardSign * ...).
        let stemX = sign * w * 0.21

        // Glossy vertical stem
        let stemGeo = SCNCapsule(capRadius: stemRadius, height: stemHeight)
        stemGeo.radialSegmentCount = 22
        stemGeo.capSegmentCount = 8
        stemGeo.firstMaterial = materials.earbudShell
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(stemX, -h * 0.17, -0.02)
        root.addChildNode(stemNode)

        // Metallic brushed-chrome charging ring at stem base
        let capGeo = SCNCylinder(radius: stemRadius * 0.97, height: CGFloat(h * 0.085))
        capGeo.radialSegmentCount = 20
        capGeo.firstMaterial = materials.hingeMetal
        let capNode = SCNNode(geometry: capGeo)
        capNode.position = SCNVector3(stemX, -h * 0.44, -0.02)
        root.addChildNode(capNode)

        // Sculpted porcelain main acoustic housing
        let headGroup = SCNNode()
        headGroup.position = SCNVector3(sign * w * 0.10, h * 0.19, 0.0)
        headGroup.eulerAngles = SCNVector3(0, sign * 0.22, inwardSign * -0.16)
        root.addChildNode(headGroup)

        let headGeo = SCNSphere(radius: CGFloat(w * 0.28))
        headGeo.segmentCount = 26
        headGeo.firstMaterial = materials.earbudShell
        let headNode = SCNNode(geometry: headGeo)
        headNode.scale = SCNVector3(1.10, 0.92, 0.96)
        headGroup.addChildNode(headNode)

        // Smooth neck bridge joining head seamlessly into stem
        let bridgeGeo = SCNCapsule(capRadius: stemRadius * 1.15, height: CGFloat(w * 0.34))
        bridgeGeo.radialSegmentCount = 18
        bridgeGeo.firstMaterial = materials.earbudShell
        let bridgeNode = SCNNode(geometry: bridgeGeo)
        bridgeNode.eulerAngles.z = CGFloat(inwardSign * 0.85)
        bridgeNode.position = SCNVector3(sign * w * 0.10, -h * 0.08, -0.01)
        headGroup.addChildNode(bridgeNode)

        // Angled dark outer acoustic vent (distinct per generation)
        let ventLen = CGFloat(generation == 1 ? w * 0.24 : w * 0.19)
        let ventGeo = SCNCapsule(capRadius: CGFloat(w * 0.036), height: ventLen)
        ventGeo.radialSegmentCount = 12
        ventGeo.firstMaterial = materials.acousticVent
        let ventNode = SCNNode(geometry: ventGeo)
        ventNode.eulerAngles = SCNVector3(0, 0, sign * -0.58)
        ventNode.position = SCNVector3(sign * w * 0.13, h * 0.04, Float(w * 0.23))
        headGroup.addChildNode(ventNode)

        // Conical matte-silicone ear tip extending inward
        let tipGroup = SCNNode()
        tipGroup.position = SCNVector3(inwardSign * w * 0.26, -h * 0.04, 0.05)
        tipGroup.eulerAngles = SCNVector3(0, sign * 0.24, inwardSign * -1.04)
        headGroup.addChildNode(tipGroup)

        let tipFlange = SCNCylinder(radius: CGFloat(w * 0.172), height: CGFloat(w * 0.036))
        tipFlange.radialSegmentCount = 22
        tipFlange.firstMaterial = materials.innerDeck
        let flangeNode = SCNNode(geometry: tipFlange)
        flangeNode.position = SCNVector3(0, -w * 0.045, 0)
        tipGroup.addChildNode(flangeNode)

        let coneGeo = SCNCone(
            topRadius: CGFloat(w * 0.110),
            bottomRadius: CGFloat(w * 0.180),
            height: CGFloat(w * 0.20)
        )
        coneGeo.radialSegmentCount = 24
        coneGeo.firstMaterial = materials.siliconeTip
        let coneNode = SCNNode(geometry: coneGeo)
        coneNode.scale = SCNVector3(0.92, 1.0, 1.06)
        coneNode.position = SCNVector3(0, w * 0.055, 0)
        tipGroup.addChildNode(coneNode)

        let domeCapGeo = SCNSphere(radius: CGFloat(w * 0.114))
        domeCapGeo.segmentCount = 18
        domeCapGeo.firstMaterial = materials.siliconeTip
        let domeCap = SCNNode(geometry: domeCapGeo)
        domeCap.scale = SCNVector3(0.92, 0.42, 1.06)
        domeCap.position = SCNVector3(0, w * 0.15, 0)
        tipGroup.addChildNode(domeCap)

        // Recessed dark inner speaker mesh
        let boreGeo = SCNCylinder(radius: CGFloat(w * 0.082), height: CGFloat(w * 0.028))
        boreGeo.radialSegmentCount = 18
        boreGeo.firstMaterial = materials.acousticVent
        let boreNode = SCNNode(geometry: boreGeo)
        boreNode.scale = SCNVector3(0.86, 1.0, 1.08)
        boreNode.position = SCNVector3(0, w * 0.182, 0)
        tipGroup.addChildNode(boreNode)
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
        let stemRadius = CGFloat(w * (isGen4 ? 0.12 : 0.126))
        let stemX = sign * w * 0.20

        let stemGeo = SCNCapsule(capRadius: stemRadius, height: CGFloat(h * 0.60))
        stemGeo.radialSegmentCount = 20
        stemGeo.firstMaterial = materials.earbudShell
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(stemX, -h * 0.18, -0.02)
        root.addChildNode(stemNode)

        let capGeo = SCNCylinder(radius: stemRadius * 0.96, height: CGFloat(h * 0.08))
        capGeo.radialSegmentCount = 18
        capGeo.firstMaterial = materials.hingeMetal
        let capNode = SCNNode(geometry: capGeo)
        capNode.position = SCNVector3(stemX, -h * 0.44, -0.02)
        root.addChildNode(capNode)

        let headGroup = SCNNode()
        headGroup.position = SCNVector3(sign * w * 0.08, h * 0.18, 0.02)
        headGroup.eulerAngles = SCNVector3(0, sign * 0.30, inwardSign * -0.14)
        root.addChildNode(headGroup)

        let headGeo = SCNSphere(radius: CGFloat(w * 0.29))
        headGeo.segmentCount = 24
        headGeo.firstMaterial = materials.earbudShell
        let headNode = SCNNode(geometry: headGeo)
        headNode.scale = SCNVector3(1.16, 0.90, 0.92)
        headGroup.addChildNode(headNode)

        // Inward contoured acoustic nozzle + dark speaker grill
        let nozzleGeo = SCNSphere(radius: CGFloat(w * 0.19))
        nozzleGeo.segmentCount = 20
        nozzleGeo.firstMaterial = materials.earbudShell
        let nozzleNode = SCNNode(geometry: nozzleGeo)
        nozzleNode.position = SCNVector3(inwardSign * w * 0.18, -h * 0.04, 0.04)
        nozzleNode.scale = SCNVector3(1.15, 0.92, 0.85)
        headGroup.addChildNode(nozzleNode)

        let grilleGeo = SCNCylinder(radius: CGFloat(w * 0.115), height: 0.025)
        grilleGeo.radialSegmentCount = 18
        grilleGeo.firstMaterial = materials.acousticVent
        let grilleNode = SCNNode(geometry: grilleGeo)
        grilleNode.eulerAngles.z = CGFloat(inwardSign) * -(.pi * 0.5)
        grilleNode.position = SCNVector3(inwardSign * w * 0.34, -h * 0.04, 0.05)
        grilleNode.scale = SCNVector3(0.75, 1.0, 1.15)
        headGroup.addChildNode(grilleNode)

        // Outer black optical sensor / vent pill
        let ventGeo = SCNCapsule(capRadius: CGFloat(w * 0.044), height: CGFloat(w * 0.18))
        ventGeo.radialSegmentCount = 12
        ventGeo.firstMaterial = materials.acousticVent
        let ventNode = SCNNode(geometry: ventGeo)
        ventNode.eulerAngles.z = CGFloat(sign * -0.52)
        ventNode.position = SCNVector3(sign * w * 0.15, h * 0.04, Float(w * 0.22))
        headGroup.addChildNode(ventNode)
    }

    private static func buildGen1_2Earbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        materials: MaterialPalette
    ) {
        let stemRadius = CGFloat(w * 0.125)
        let stemX = inwardSign * w * 0.20
        let stemGeo = SCNCapsule(capRadius: stemRadius, height: CGFloat(h * 0.74))
        stemGeo.radialSegmentCount = 20
        stemGeo.firstMaterial = materials.earbudShell
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(stemX, -h * 0.11, -0.01)
        root.addChildNode(stemNode)

        let capGeo = SCNCylinder(radius: stemRadius * 0.96, height: CGFloat(h * 0.085))
        capGeo.radialSegmentCount = 18
        capGeo.firstMaterial = materials.hingeMetal
        let capNode = SCNNode(geometry: capGeo)
        capNode.position = SCNVector3(stemX, -h * 0.45, -0.01)
        root.addChildNode(capNode)

        let headGeo = SCNSphere(radius: CGFloat(w * 0.285))
        headGeo.segmentCount = 24
        headGeo.firstMaterial = materials.earbudShell
        let headNode = SCNNode(geometry: headGeo)
        headNode.scale = SCNVector3(1.18, 0.88, 0.90)
        headNode.position = SCNVector3(sign * w * 0.04, h * 0.24, 0.03)
        root.addChildNode(headNode)

        let sensorGeo = SCNCylinder(radius: CGFloat(w * 0.068), height: 0.022)
        sensorGeo.radialSegmentCount = 14
        sensorGeo.firstMaterial = materials.acousticVent
        let sensorNode = SCNNode(geometry: sensorGeo)
        sensorNode.eulerAngles.x = .pi * 0.5
        sensorNode.position = SCNVector3(sign * w * 0.16, h * 0.25, Float(w * 0.23))
        root.addChildNode(sensorNode)

        let speakerGeo = SCNCylinder(radius: CGFloat(w * 0.105), height: 0.022)
        speakerGeo.radialSegmentCount = 16
        speakerGeo.firstMaterial = materials.acousticVent
        let speakerNode = SCNNode(geometry: speakerGeo)
        speakerNode.eulerAngles.z = CGFloat(inwardSign) * -(.pi * 0.5)
        speakerNode.position = SCNVector3(inwardSign * w * 0.28, h * 0.23, 0.04)
        root.addChildNode(speakerNode)
    }

    private static func buildBeatsEarbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        materials: MaterialPalette
    ) {
        // Stemless graphite ergonomic pebble body
        let bodyGeo = SCNSphere(radius: CGFloat(w * 0.28))
        bodyGeo.segmentCount = 24
        bodyGeo.firstMaterial = materials.earbudShell
        let bodyNode = SCNNode(geometry: bodyGeo)
        bodyNode.scale = SCNVector3(1.06, 0.96, 0.86)
        bodyNode.position = SCNVector3(sign * w * 0.10, -h * 0.06, 0.0)
        root.addChildNode(bodyNode)

        // Sweeping curved secure-fit wingtip
        let wingGeo = SCNCapsule(capRadius: CGFloat(w * 0.078), height: CGFloat(h * 0.46))
        wingGeo.radialSegmentCount = 16
        wingGeo.firstMaterial = materials.earbudShell
        let wingNode = SCNNode(geometry: wingGeo)
        wingNode.eulerAngles = SCNVector3(0, 0, sign * 0.44)
        wingNode.position = SCNVector3(sign * w * 0.06, h * 0.22, -0.02)
        root.addChildNode(wingNode)

        // Inward silicone ear tip
        let tipGeo = SCNCone(
            topRadius: CGFloat(w * 0.105),
            bottomRadius: CGFloat(w * 0.175),
            height: CGFloat(w * 0.24)
        )
        tipGeo.radialSegmentCount = 22
        tipGeo.firstMaterial = materials.siliconeTip
        let tipNode = SCNNode(geometry: tipGeo)
        tipNode.eulerAngles = SCNVector3(0, sign * 0.24, inwardSign * -1.04)
        tipNode.position = SCNVector3(inwardSign * w * 0.24, -h * 0.08, 0.05)
        root.addChildNode(tipNode)

        // Signature crimson medallion dot on outer face
        let dotGeo = SCNCylinder(radius: CGFloat(w * 0.082), height: 0.02)
        dotGeo.radialSegmentCount = 16
        dotGeo.firstMaterial = materials.beatsAccent
        let dotNode = SCNNode(geometry: dotGeo)
        dotNode.eulerAngles.x = .pi * 0.5
        dotNode.position = SCNVector3(sign * w * 0.11, -h * 0.06, Float(w * 0.22))
        root.addChildNode(dotNode)
    }
}
