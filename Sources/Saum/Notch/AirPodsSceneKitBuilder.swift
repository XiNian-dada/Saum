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
    let usesBundledAsset: Bool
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
    let ledPreservesDiffuseTexture: Bool

    private let seamY: Float
    private let closedLidAngle: Float
    private let openLidAngle: Float
    private let baseRootOffsetY: Float
    private let leftBudRestPosition: SCNVector3
    private let rightBudRestPosition: SCNVector3
    private let leftBudRestEulerAngles: SCNVector3
    private let rightBudRestEulerAngles: SCNVector3
    private let leftBudRestScale: SCNVector3
    private let rightBudRestScale: SCNVector3
    private let bundledBudWidth: CGFloat
    private let bundledBudHeight: CGFloat
    private let bundledBudDepth: CGFloat
    private let leftBudLocalMaxY: CGFloat
    private let rightBudLocalMaxY: CGFloat
    private let bundledModelScale: CGFloat
    private let bundledModelOffsetY: CGFloat
    private var currentLidOpen: CGFloat = 0
    private var currentLeftLift: CGFloat = 0
    private var currentRightLift: CGFloat = 0

    init(
        model: AirPodsModel,
        isOverEar: Bool = false,
        usesBundledAsset: Bool = false,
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
        ledPreservesDiffuseTexture: Bool = false,
        seamY: Float,
        closedLidAngle: Float = 0,
        openLidAngle: Float,
        baseRootOffsetY: Float = 0
    ) {
        self.model = model
        self.isOverEar = isOverEar
        self.usesBundledAsset = usesBundledAsset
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
        self.ledPreservesDiffuseTexture = ledPreservesDiffuseTexture
        self.seamY = seamY
        self.closedLidAngle = closedLidAngle
        self.openLidAngle = openLidAngle
        self.baseRootOffsetY = baseRootOffsetY
        self.leftBudRestPosition = leftBudNode.position
        self.rightBudRestPosition = rightBudNode.position
        self.leftBudRestEulerAngles = leftBudNode.eulerAngles
        self.rightBudRestEulerAngles = rightBudNode.eulerAngles
        self.leftBudRestScale = leftBudNode.scale
        self.rightBudRestScale = rightBudNode.scale
        let leftBounds = leftBudNode.boundingBox
        let rightBounds = rightBudNode.boundingBox
        self.bundledBudWidth = max(
            leftBounds.max.x - leftBounds.min.x,
            rightBounds.max.x - rightBounds.min.x
        )
        self.bundledBudHeight = max(
            leftBounds.max.y - leftBounds.min.y,
            rightBounds.max.y - rightBounds.min.y
        )
        self.bundledBudDepth = max(
            leftBounds.max.z - leftBounds.min.z,
            rightBounds.max.z - rightBounds.min.z
        )
        self.leftBudLocalMaxY = leftBounds.max.y
        self.rightBudLocalMaxY = rightBounds.max.y
        let modelRootNode = pivotNode.childNode(withName: "modelRoot", recursively: false)
        self.bundledModelScale = modelRootNode?.scale.y ?? 1.0
        self.bundledModelOffsetY = modelRootNode?.position.y ?? 0.0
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

        if usesBundledAsset {
            // Keep open/closed silhouette centered cleanly inside the 176x112 showcase stage.
            if abs(closedLidAngle) < 0.01 {
                // Authored closed (e.g. AirPods 1/2): shift gently downward as lid flips up.
                rootOffsetNode.position = SCNVector3(0, baseRootOffsetY - Float(clampedLid) * 0.22, 0)
            } else {
                // Authored open: shift gently upward when closed so the compact lower body stays centered.
                rootOffsetNode.position = SCNVector3(0, baseRootOffsetY + Float(1.0 - clampedLid) * 0.14, 0)
            }
        } else {
            // Match `AirPodsCaseGlyph`'s closed vertical centering shift (-2.6 pt in SwiftUI = +0.26 SCN).
            rootOffsetNode.position = SCNVector3(0, Float(1.0 - clampedLid) * 2.6 * Self.unitScale, 0)
        }

        // Hinged lid interpolates smoothly between closed and open hinge angle.
        let lidAngle = closedLidAngle + Float(clampedLid) * (openLidAngle - closedLidAngle)
        lidPivotNode.eulerAngles.x = CGFloat(lidAngle)

        // Keep seated buds hidden while the lid is nearly closed so tips never poke through the outer shell.
        let revealThreshold = usesBundledAsset ? 0.18 : 0.26
        let innerVisibility = Float(min(1.0, max(0.0, (clampedLid - revealThreshold) / 0.20)))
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
        let ledBlend = CGFloat(min(1.0, clampedLid * 2.2))
        if ledPreservesDiffuseTexture {
            ledMaterial.emission.contents = NSColor(
                srgbRed: 0.10 * ledBlend,
                green: 0.68 * ledBlend,
                blue: 0.30 * ledBlend,
                alpha: 1.0
            )
        } else {
            let activeEmissive = NSColor(srgbRed: 0.14, green: 0.92, blue: 0.44, alpha: 1.0)
            let idleColor = spec.isDarkShell
                ? NSColor(white: 0.34, alpha: 1.0)
                : NSColor(white: 0.36, alpha: 1.0)
            ledMaterial.diffuse.contents = ledBlend > 0.08
                ? activeEmissive.blended(withFraction: 1.0 - ledBlend, of: idleColor) ?? activeEmissive
                : idleColor
            ledMaterial.emission.contents = NSColor(
                srgbRed: 0.16 * ledBlend,
                green: 0.90 * ledBlend,
                blue: 0.44 * ledBlend,
                alpha: 1.0
            )
        }

        positionEarbud(leftBudNode, right: false, lift: clampedLeft, lidOpen: clampedLid)
        positionEarbud(rightBudNode, right: true, lift: clampedRight, lidOpen: clampedLid)
    }

    private func positionEarbud(_ node: SCNNode, right: Bool, lift: CGFloat, lidOpen: CGFloat) {
        let direction: CGFloat = right ? 1 : -1
        let clamped = min(max(lift, 0), 1)
        if usesBundledAsset {
            let rest = right ? rightBudRestPosition : leftBudRestPosition
            let restEulerAngles = right ? rightBudRestEulerAngles : leftBudRestEulerAngles
            let restScale = right ? rightBudRestScale : leftBudRestScale
            if clamped <= 0.0001 {
                node.position = rest
                node.eulerAngles = restEulerAngles
                node.scale = restScale
                return
            }
            let ease = clamped * clamped * (3.0 - 2.0 * clamped)
            // Lift high enough to clear the stem cleanly from the case rim while preserving
            // comfortable headroom inside the 176×112 showcase stage (visible half-height ~1.78 SCN).
            let openRootOffsetY: CGFloat = abs(closedLidAngle) < 0.01
                ? CGFloat(baseRootOffsetY - 0.22)
                : CGFloat(baseRootOffsetY)
            let localBudTop = rest.y + (right ? rightBudLocalMaxY : leftBudLocalMaxY) * 1.06
            let maxHeadroomLift = max(
                0.32,
                (1.56 - openRootOffsetY - bundledModelOffsetY) / max(0.1, bundledModelScale) - localBudTop
            )
            let desiredLift = max(0.24, bundledBudHeight * 0.80)
            let liftY = min(desiredLift, maxHeadroomLift) * ease
            let spreadX = direction * max(0.05, bundledBudWidth * 0.18) * ease
            let depth = max(0.1, bundledBudDepth)
            let arcZ = depth * (0.14 * sin(clamped * .pi) + 0.06 * ease)
            node.position = SCNVector3(rest.x + spreadX, rest.y + liftY, rest.z + arcZ)
            node.eulerAngles = SCNVector3(
                restEulerAngles.x,
                restEulerAngles.y,
                restEulerAngles.z + CGFloat(-direction * 0.12 * ease)
            )
            let s = CGFloat(1.0 + 0.06 * ease)
            node.scale = SCNVector3(restScale.x * s, restScale.y * s, restScale.z * s)
            return
        }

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
        case .beatsEarbuds, .powerbeatsPro2, .powerbeatsFit, .beatsSoloBuds, .beatsStudioBudsPlus:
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
        let usesBundledAsset: Bool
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
        let ledPreservesDiffuseTexture: Bool
        let seamY: Float
        let closedLidAngle: Float
        let openLidAngle: Float
        let baseRootOffsetY: Float
    }

    private struct BundledModelConfig {
        let assetName: String
        let closedLidAngle: Float
        let openLidAngle: Float
        let scale: Float
        let offset: SCNVector3
        let baseRootOffsetY: Float
    }

    private static func bundledConfig(for model: AirPodsModel) -> BundledModelConfig {
        switch model {
        case .airPodsGen1_2:
            BundledModelConfig(assetName: "airpods_1_2", closedLidAngle: 0.0, openLidAngle: -1.85, scale: 1.0, offset: SCNVector3(0, 0, 0), baseRootOffsetY: 0.08)
        case .airPodsGen3:
            BundledModelConfig(assetName: "airpods_3", closedLidAngle: 1.9024, openLidAngle: 0.0, scale: 1.0, offset: SCNVector3(0, -0.04, 0.15), baseRootOffsetY: 0)
        case .airPodsGen4:
            BundledModelConfig(assetName: "airpods_4", closedLidAngle: 2.0246, openLidAngle: 0.0, scale: 1.0, offset: SCNVector3(0, -0.04, 0.15), baseRootOffsetY: 0)
        case .airPodsPro1:
            BundledModelConfig(assetName: "airpods_pro_1", closedLidAngle: 2.0071, openLidAngle: 0.0, scale: 1.0, offset: SCNVector3(0, -0.04, 0.12), baseRootOffsetY: 0)
        case .airPodsPro2:
            BundledModelConfig(assetName: "airpods_pro_2", closedLidAngle: 1.9897, openLidAngle: 0.0, scale: 1.0, offset: SCNVector3(0, -0.04, 0.15), baseRootOffsetY: 0)
        case .airPodsPro3:
            BundledModelConfig(assetName: "airpods_pro_3", closedLidAngle: 2.0071, openLidAngle: 0.0, scale: 1.0, offset: SCNVector3(0, -0.04, 0.16), baseRootOffsetY: 0)
        case .airPodsMax:
            BundledModelConfig(assetName: "airpods_max", closedLidAngle: 0, openLidAngle: 0, scale: 1.0, offset: SCNVector3Zero, baseRootOffsetY: 0)
        case .powerbeatsPro2:
            BundledModelConfig(assetName: "powerbeats_pro_2", closedLidAngle: 1.8064, openLidAngle: 0.0, scale: 0.90, offset: SCNVector3(0, -0.08, 0.20), baseRootOffsetY: 0)
        case .powerbeatsFit, .beatsEarbuds:
            BundledModelConfig(assetName: "powerbeats_fit", closedLidAngle: 1.7628, openLidAngle: 0.0, scale: 0.92, offset: SCNVector3(0, -0.08, 0.18), baseRootOffsetY: 0)
        case .beatsSoloBuds:
            BundledModelConfig(assetName: "beats_solo_buds", closedLidAngle: 2.0508, openLidAngle: 0.0, scale: 1.08, offset: SCNVector3(0, -0.02, 0.16), baseRootOffsetY: 0)
        case .beatsStudioBudsPlus:
            BundledModelConfig(assetName: "beats_studio_buds_plus", closedLidAngle: 2.0246, openLidAngle: 0.0, scale: 1.04, offset: SCNVector3(0, -0.02, 0.18), baseRootOffsetY: 0)
        case .beatsStudioPro, .beatsHeadphones:
            BundledModelConfig(assetName: "beats_studio_pro", closedLidAngle: 0, openLidAngle: 0, scale: 1.0, offset: SCNVector3Zero, baseRootOffsetY: 0)
        case .beatsSolo4:
            BundledModelConfig(assetName: "beats_solo_4", closedLidAngle: 0, openLidAngle: 0, scale: 1.0, offset: SCNVector3Zero, baseRootOffsetY: 0)
        case .beatsFlex:
            BundledModelConfig(assetName: "beats_flex", closedLidAngle: 0, openLidAngle: 0, scale: 1.0, offset: SCNVector3Zero, baseRootOffsetY: 0)
        case .beatsPill:
            BundledModelConfig(assetName: "beats_pill", closedLidAngle: 0, openLidAngle: 0, scale: 1.0, offset: SCNVector3Zero, baseRootOffsetY: 0)
        }
    }

    private static func bundledSceneURL(named assetName: String) -> URL? {
        if let url = Bundle.module.url(forResource: assetName, withExtension: "scn", subdirectory: "AirPodsModels") {
            return url
        }
        return Bundle.main.url(forResource: assetName, withExtension: "scn", subdirectory: "AirPodsModels")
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
            usesBundledAsset: components.usesBundledAsset,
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
            ledPreservesDiffuseTexture: components.ledPreservesDiffuseTexture,
            seamY: components.seamY,
            closedLidAngle: components.closedLidAngle,
            openLidAngle: components.openLidAngle,
            baseRootOffsetY: components.baseRootOffsetY
        )
    }

    static func buildDetachedComponents(for model: AirPodsModel) -> DetachedRigComponents {
        if let bundled = buildBundledDetachedComponents(for: model) {
            return bundled
        }
        if !model.hasChargingCase {
            return buildOverEarDetachedComponents(for: model)
        }
        let spec = AirPodsCaseSpec.spec(for: model)
        let scene = SCNScene()
        scene.lightingEnvironment.contents = studioEnvironmentImage
        scene.lightingEnvironment.intensity = 1.05
        return buildProceduralCaseDetachedComponents(for: model, spec: spec, scene: scene)
    }

    private static func buildBundledDetachedComponents(for model: AirPodsModel) -> DetachedRigComponents? {
        let cfg = bundledConfig(for: model)
        guard let url = bundledSceneURL(named: cfg.assetName),
              let loadedScene = try? SCNScene(url: url, options: nil),
              let modelRoot = loadedScene.rootNode.childNode(withName: "modelRoot", recursively: true) else {
            return nil
        }

        let isSingleUnit = !model.hasChargingCase
        let spec = AirPodsCaseSpec.spec(for: isSingleUnit ? .airPodsPro2 : model)
        let scene = SCNScene()
        scene.lightingEnvironment.contents = studioEnvironmentImage
        scene.lightingEnvironment.intensity = 1.08

        let rootOffsetNode = SCNNode()
        scene.rootNode.addChildNode(rootOffsetNode)

        let pivotNode = SCNNode()
        rootOffsetNode.addChildNode(pivotNode)

        modelRoot.removeFromParentNode()
        modelRoot.scale = SCNVector3(cfg.scale, cfg.scale, cfg.scale)
        modelRoot.position = cfg.offset
        pivotNode.addChildNode(modelRoot)

        installLighting(into: scene)
        let ambientNode = SCNNode()
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 130
        ambient.color = NSColor(white: 0.96, alpha: 1.0)
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)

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
        if isSingleUnit {
            let fallbackMat = SCNMaterial()
            return DetachedRigComponents(
                model: model,
                isOverEar: true,
                usesBundledAsset: true,
                spec: spec,
                scene: scene,
                rootOffsetNode: rootOffsetNode,
                pivotNode: pivotNode,
                lidPivotNode: dummy,
                budsContainerNode: dummy,
                leftBudNode: dummy,
                rightBudNode: dummy,
                ledNode: dummy,
                ledMaterial: fallbackMat,
                ledPreservesDiffuseTexture: false,
                seamY: 0,
                closedLidAngle: 0,
                openLidAngle: 0,
                baseRootOffsetY: cfg.baseRootOffsetY
            )
        }

        let lidPivotNode = modelRoot.childNode(withName: "lidPivot", recursively: true) ?? dummy
        let budsContainerNode = modelRoot.childNode(withName: "budsContainer", recursively: true) ?? dummy
        let leftBudNode = modelRoot.childNode(withName: "leftBud", recursively: true) ?? dummy
        let rightBudNode = modelRoot.childNode(withName: "rightBud", recursively: true) ?? dummy
        let ledNode = modelRoot.childNode(withName: "led", recursively: true) ?? dummy

        guard lidPivotNode !== dummy,
              budsContainerNode !== dummy,
              leftBudNode !== dummy,
              rightBudNode !== dummy else {
            return nil
        }

        let ledMaterial: SCNMaterial
        let ledPreservesDiffuseTexture: Bool
        if let existing = ledNode.geometry?.firstMaterial {
            ledMaterial = existing
            ledPreservesDiffuseTexture = existing.diffuse.contents is Data
                || existing.diffuse.contents is NSImage
                || (existing.diffuse.contents.map { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID } ?? false)
        } else {
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            ledNode.geometry?.materials = [mat]
            ledMaterial = mat
            ledPreservesDiffuseTexture = false
        }

        return DetachedRigComponents(
            model: model,
            isOverEar: false,
            usesBundledAsset: true,
            spec: spec,
            scene: scene,
            rootOffsetNode: rootOffsetNode,
            pivotNode: pivotNode,
            lidPivotNode: lidPivotNode,
            budsContainerNode: budsContainerNode,
            leftBudNode: leftBudNode,
            rightBudNode: rightBudNode,
            ledNode: ledNode,
            ledMaterial: ledMaterial,
            ledPreservesDiffuseTexture: ledPreservesDiffuseTexture,
            seamY: 0,
            closedLidAngle: cfg.closedLidAngle,
            openLidAngle: cfg.openLidAngle,
            baseRootOffsetY: cfg.baseRootOffsetY
        )
    }

    private static func buildProceduralCaseDetachedComponents(
        for model: AirPodsModel,
        spec: AirPodsCaseSpec,
        scene: SCNScene
    ) -> DetachedRigComponents {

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
            usesBundledAsset: false,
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
            ledPreservesDiffuseTexture: false,
            seamY: seamY,
            closedLidAngle: 0,
            openLidAngle: -1.62,
            baseRootOffsetY: 0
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

        // Inner tray deck recessed cleanly below outer porcelain rim (0.014 separation prevents Z-fighting).
        let inset: Float = 0.085
        let deckGeo = makeFlatStadiumCap(
            width: max(0.2, width - inset),
            depth: max(0.2, depth - inset),
            cornerRadius: max(0.06, cornerRadius - inset * 0.5),
            normalY: 1,
            material: materials.innerDeck
        )
        let deckNode = SCNNode(geometry: deckGeo)
        deckNode.position = SCNVector3(0, 0.014, 0)
        root.addChildNode(deckNode)

        // Sculpted twin dark charging wells framing left & right earbud sockets.
        for side in [-1.0 as Float, 1.0 as Float] {
            let wellGeo = SCNCylinder(radius: CGFloat(min(width * 0.16, 0.24)), height: 0.010)
            wellGeo.radialSegmentCount = 24
            wellGeo.firstMaterial = materials.deepWell
            let wellNode = SCNNode(geometry: wellGeo)
            wellNode.position = SCNVector3(side * budOriginSpreadX, 0.025, 0.0)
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

        // Inner concave tray floor facing downward when shut / forward (+Z) when open (0.016 separation from lid rim).
        let inset: Float = 0.09
        let cavityGeo = makeFlatStadiumCap(
            width: max(0.2, width - inset),
            depth: max(0.2, depth - inset),
            cornerRadius: max(0.06, cornerRadius - inset * 0.5),
            normalY: -1,
            material: materials.innerDeck
        )
        let cavityNode = SCNNode(geometry: cavityGeo)
        cavityNode.position = SCNVector3(0, -0.016, 0)
        root.addChildNode(cavityNode)

        // Subtle twin sculpted white-on-white earbud recesses inside the open lid interior (0.016 below cavity floor).
        for side in [-1.0 as Float, 1.0 as Float] {
            let moldGeo = SCNCylinder(radius: CGFloat(width * 0.162), height: 0.006)
            moldGeo.radialSegmentCount = 28
            moldGeo.firstMaterial = materials.lidMold
            let moldNode = SCNNode(geometry: moldGeo)
            moldNode.position = SCNVector3(side * budOriginSpreadX, -0.032, 0.015)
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
            // AirPods 4 (30.2 H × 18.3 W × 18.1 D mm): noticeably sleeker, trimmer, lower-profile sculpted head
            // with slimmer Z depth and tighter tapered contour toward the oval nozzle.
            return [
                OpenFitRing(x: -0.220 * w, y:  0.002 * h, z: 0.000, ry: 0.068 * w, rz: 0.062 * w),
                OpenFitRing(x: -0.180 * w, y:  0.008 * h, z: 0.002, ry: 0.168 * w, rz: 0.150 * w),
                OpenFitRing(x: -0.100 * w, y:  0.012 * h, z: 0.005, ry: 0.224 * w, rz: 0.194 * w),
                OpenFitRing(x:  0.000,     y:  0.008 * h, z: 0.008, ry: 0.236 * w, rz: 0.204 * w),
                OpenFitRing(x:  0.098 * w, y:  0.000 * h, z: 0.012, ry: 0.218 * w, rz: 0.186 * w),
                OpenFitRing(x:  0.172 * w, y: -0.012 * h, z: 0.016, ry: 0.186 * w, rz: 0.156 * w),
                OpenFitRing(x:  0.214 * w, y: -0.020 * h, z: 0.020, ry: 0.142 * w, rz: 0.118 * w),
                OpenFitRing(x:  0.232 * w, y: -0.024 * h, z: 0.022, ry: 0.096 * w, rz: 0.078 * w)
            ]
        } else {
            // AirPods 3 (30.79 H × 18.26 W × 19.21 D mm): fuller, deeper bulbous acoustic head with wider dome profile.
            return [
                OpenFitRing(x: -0.258 * w, y:  0.006 * h, z: 0.000, ry: 0.082 * w, rz: 0.080 * w),
                OpenFitRing(x: -0.212 * w, y:  0.016 * h, z: 0.003, ry: 0.208 * w, rz: 0.200 * w),
                OpenFitRing(x: -0.115 * w, y:  0.026 * h, z: 0.008, ry: 0.282 * w, rz: 0.272 * w),
                OpenFitRing(x:  0.000,     y:  0.020 * h, z: 0.014, ry: 0.298 * w, rz: 0.288 * w),
                OpenFitRing(x:  0.115 * w, y:  0.006 * h, z: 0.018, ry: 0.276 * w, rz: 0.260 * w),
                OpenFitRing(x:  0.202 * w, y: -0.012 * h, z: 0.022, ry: 0.236 * w, rz: 0.218 * w),
                OpenFitRing(x:  0.248 * w, y: -0.022 * h, z: 0.026, ry: 0.182 * w, rz: 0.166 * w),
                OpenFitRing(x:  0.268 * w, y: -0.028 * h, z: 0.028, ry: 0.120 * w, rz: 0.106 * w)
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
        // Ergonomic canted stem: slight inward & forward tilt instead of rigid vertical stick.
        // Gen 3: slightly longer/thicker stem (30.79 mm bud); Gen 4: trimmer sleeker stem (30.2 mm bud).
        let stemBaseR = w * (isGen4 ? 0.104 : 0.116)
        let stemTipR = w * (isGen4 ? 0.088 : 0.100)
        let stemTopY = h * (isGen4 ? 0.075 : 0.085)
        let stemBotY = -h * (isGen4 ? 0.425 : 0.455)
        let stemTopX = sign * w * (isGen4 ? 0.178 : 0.186)
        let stemBotX = sign * w * (isGen4 ? 0.214 : 0.228)
        let stemTopZ: Float = -0.008
        let stemBotZ: Float = -0.028

        // Tapered ergonomic stem + continuous flared shoulder loft up into the open-fit head.
        let stemPoints = [
            SIMD3<Float>(stemBotX, stemBotY, stemBotZ),
            SIMD3<Float>(stemBotX * 0.65 + stemTopX * 0.35, stemBotY * 0.65 + stemTopY * 0.35, stemBotZ * 0.65 + stemTopZ * 0.35),
            SIMD3<Float>(stemTopX, stemTopY, stemTopZ),
            SIMD3<Float>(sign * w * (isGen4 ? 0.138 : 0.140), h * (isGen4 ? 0.145 : 0.155), 0.000),
            SIMD3<Float>(sign * w * (isGen4 ? 0.088 : 0.082), h * (isGen4 ? 0.175 : 0.180), 0.004)
        ]
        let stemRadii = [
            stemTipR,
            (stemTipR + stemBaseR) * 0.5,
            stemBaseR,
            stemBaseR * 1.24,
            stemBaseR * 1.46
        ]
        let stemGeo = makeTaperedSweptTubeGeometry(
            points: stemPoints,
            radii: stemRadii,
            aspectZ: 0.94,
            radialSteps: 22,
            material: materials.earbudShell
        )
        root.addChildNode(SCNNode(geometry: stemGeo))

        // Subtle flat force-sensor pinch facet along the outer-front face of the canted stem.
        let stemMidPos = SIMD3<Float>(
            (stemBotX + stemTopX) * 0.5,
            (stemBotY + stemTopY) * 0.5 - h * 0.04,
            (stemBotZ + stemTopZ) * 0.5
        )
        let stemAxis = simd_normalize(SIMD3<Float>(stemTopX - stemBotX, stemTopY - stemBotY, stemTopZ - stemBotZ))
        let indentAngleY: Float = sign * 0.28
        let indentRadial = stemTipR * 0.88
        let indentGeo = SCNBox(
            width: CGFloat(stemBaseR * 0.34),
            height: CGFloat(h * (isGen4 ? 0.15 : 0.17)),
            length: CGFloat(stemBaseR * 0.18),
            chamferRadius: CGFloat(stemBaseR * 0.08)
        )
        indentGeo.firstMaterial = materials.innerDeck
        let indentNode = SCNNode(geometry: indentGeo)
        indentNode.eulerAngles = SCNVector3(
            CGFloat(-stemAxis.z),
            CGFloat(indentAngleY),
            CGFloat(atan2(-stemAxis.x, stemAxis.y))
        )
        indentNode.position = SCNVector3(
            stemMidPos.x + sin(indentAngleY) * indentRadial,
            stemMidPos.y,
            stemMidPos.z + cos(indentAngleY) * indentRadial
        )
        root.addChildNode(indentNode)

        // Metallic brushed-chrome charging contact ring + rounded bottom cap
        let capGeo = SCNCylinder(radius: CGFloat(stemTipR * 0.99), height: CGFloat(h * 0.055))
        capGeo.radialSegmentCount = 20
        capGeo.firstMaterial = materials.hingeMetal
        let capNode = SCNNode(geometry: capGeo)
        capNode.eulerAngles = SCNVector3(CGFloat(-stemAxis.z * 0.5), 0, CGFloat(atan2(-stemAxis.x, stemAxis.y)))
        capNode.position = SCNVector3(stemBotX, stemBotY + h * 0.025, stemBotZ)
        root.addChildNode(capNode)

        let headGroup = SCNNode()
        headGroup.position = SCNVector3(sign * w * (isGen4 ? 0.100 : 0.092), h * 0.185, 0.004)
        headGroup.eulerAngles = SCNVector3(0, 0, CGFloat(inwardSign * (isGen4 ? -0.15 : -0.12)))
        root.addChildNode(headGroup)

        let headGeo = makeOpenFitHeadGeometry(
            w: w,
            h: h,
            inwardSign: inwardSign,
            isGen4: isGen4,
            material: materials.earbudShell
        )
        headGroup.addChildNode(SCNNode(geometry: headGeo))

        // Flush, recessed dark oval speaker mesh inlaid well inside blunt inward concha wall (zero overhang).
        let rings = openFitHeadRings(w: w, h: h, isGen4: isGen4)
        let lastRing = rings[rings.count - 1]
        let grilleRadius = w * (isGen4 ? 0.028 : 0.034)
        let grilleLength = w * (isGen4 ? 0.098 : 0.122)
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
        // Gen 3 has a prominent wide dark mesh vent; Gen 4 has a subtler, sleeker flush vent.
        let topVentSample = sampleOpenFitHeadSurface(rings: rings, u: 3.4, theta: 0.56, inwardSign: inwardSign)
        let ventNode = makeFlushSurfaceCapsule(
            point: topVentSample.point,
            normal: topVentSample.normal,
            tangentHint: SIMD3<Float>(inwardSign * 0.85, -0.52, 0),
            radius: w * (isGen4 ? 0.020 : 0.029),
            length: w * (isGen4 ? 0.095 : 0.158),
            inset: w * (isGen4 ? 0.0068 : 0.0076),
            zSquash: 0.34,
            material: materials.acousticVent
        )
        headGroup.addChildNode(ventNode)

        // Subtle inner-front skin-detect sensor dot on the lower-inward curve.
        let skinSample = sampleOpenFitHeadSurface(rings: rings, u: 4.6, theta: 2.05, inwardSign: inwardSign)
        let skinSensorNode = makeFlushSurfaceCapsule(
            point: skinSample.point,
            normal: skinSample.normal,
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * (isGen4 ? 0.017 : 0.022),
            length: w * (isGen4 ? 0.036 : 0.048),
            inset: w * 0.0054,
            zSquash: 0.34,
            material: materials.acousticVent
        )
        headGroup.addChildNode(skinSensorNode)
    }

    // MARK: - Lofted Gen 1/2 Classic EarPods/AirPods Head + Neck

    private struct Gen1_2Ring {
        let x: Float
        let y: Float
        let z: Float
        let ry: Float
        let rz: Float
        let superPower: Float
    }

    /// Classic AirPods 1/2 sculpted acoustic head:
    /// - Smooth rounded outer/back dome (`-X` for left, `+X` for right when `outwardSign` is applied)
    ///   sweeping upward & outward into an asymmetric oval ear-facing acoustic nozzle.
    /// - Uses `x` along the outward-ear axis (`+x` = outward toward ear, matching `sign`).
    private static func gen1_2HeadRings(w: Float, h: Float) -> [Gen1_2Ring] {
        // Total head width ~0.60*w, height ~0.34*h, depth ~0.46*w.
        // At x = -0.24*w (inner stem-side dome) -> swells to main body -> tapers into oval ear nozzle at x = +0.34*w.
        return [
            Gen1_2Ring(x: -0.255 * w, y: -0.025 * h, z: -0.008 * w, ry: 0.082 * w, rz: 0.076 * w, superPower: 2.0),
            Gen1_2Ring(x: -0.215 * w, y: -0.012 * h, z: -0.004 * w, ry: 0.175 * w, rz: 0.162 * w, superPower: 2.1),
            Gen1_2Ring(x: -0.130 * w, y:  0.004 * h, z:  0.002 * w, ry: 0.242 * w, rz: 0.222 * w, superPower: 2.2),
            Gen1_2Ring(x: -0.015 * w, y:  0.014 * h, z:  0.010 * w, ry: 0.264 * w, rz: 0.236 * w, superPower: 2.25),
            Gen1_2Ring(x:  0.115 * w, y:  0.012 * h, z:  0.018 * w, ry: 0.248 * w, rz: 0.214 * w, superPower: 2.3),
            Gen1_2Ring(x:  0.225 * w, y:  0.000 * h, z:  0.028 * w, ry: 0.214 * w, rz: 0.176 * w, superPower: 2.35),
            Gen1_2Ring(x:  0.295 * w, y: -0.012 * h, z:  0.036 * w, ry: 0.174 * w, rz: 0.136 * w, superPower: 2.4),
            Gen1_2Ring(x:  0.332 * w, y: -0.020 * h, z:  0.042 * w, ry: 0.122 * w, rz: 0.094 * w, superPower: 2.3)
        ]
    }

    private static func sampleGen1_2HeadSurface(
        rings: [Gen1_2Ring],
        u: Float,
        theta: Float,
        outwardSign: Float
    ) -> (point: SIMD3<Float>, normal: SIMD3<Float>) {
        let mirrorX = outwardSign < 0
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
            let p = r0.superPower + (r1.superPower - r0.superPower) * t
            let exp = 2.0 / max(1.5, p)
            let c = cos(th)
            let s = sin(th)
            let yOff = (c >= 0 ? 1 : -1) * pow(abs(c), exp) * ry
            let zOff = (s >= 0 ? 1 : -1) * pow(abs(s), exp) * rz
            let x = mirrorX ? -rx : rx
            return (SIMD3<Float>(x, ryCenter + yOff, rzCenter + zOff), SIMD3<Float>(x, ryCenter, rzCenter))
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

    private static func makeGen1_2HeadGeometry(
        w: Float,
        h: Float,
        outwardSign: Float,
        material: SCNMaterial
    ) -> SCNGeometry {
        let rings = gen1_2HeadRings(w: w, h: h)
        let radialSteps = 28
        let mirrorX = outwardSign < 0
        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(rings.count * radialSteps + 2)

        for ring in rings {
            let x = mirrorX ? -ring.x : ring.x
            let exp = 2.0 / max(1.5, ring.superPower)
            for j in 0..<radialSteps {
                let theta = (Float(j) / Float(radialSteps)) * (2.0 * .pi)
                let c = cos(theta)
                let s = sin(theta)
                let y = ring.y + (c >= 0 ? 1 : -1) * pow(abs(c), exp) * ring.ry
                let z = ring.z + (s >= 0 ? 1 : -1) * pow(abs(s), exp) * ring.rz
                vertices.append(SCNVector3(x, y, z))
            }
        }

        let first = rings[0]
        let last = rings[rings.count - 1]
        let innerPoleIdx = Int32(vertices.count)
        let ix = first.x - w * 0.018
        vertices.append(SCNVector3(mirrorX ? -ix : ix, first.y, first.z))
        let nozzlePoleIdx = Int32(vertices.count)
        let nx = last.x + w * 0.014
        vertices.append(SCNVector3(mirrorX ? -nx : nx, last.y, last.z))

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
            emitTri(innerPoleIdx, Int32(nextJ), Int32(j))
            emitTri(nozzlePoleIdx, Int32(lastRow + j), Int32(lastRow + nextJ))
        }

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    /// Generates a smooth continuous curved-loft neck/shoulder transition from `startCenter` (radius `rStart`)
    /// to `endCenter` (radius `rEnd`) along a cubic curve so stem-to-head joints have zero lollipop step.
    private static func makeCurvedNeckLoftGeometry(
        p0: SIMD3<Float>,
        c1: SIMD3<Float>,
        c2: SIMD3<Float>,
        p1: SIMD3<Float>,
        rStart: Float,
        rEnd: Float,
        steps: Int = 12,
        radialSteps: Int = 20,
        material: SCNMaterial
    ) -> SCNGeometry {
        var pts: [SIMD3<Float>] = []
        var radii: [Float] = []
        pts.reserveCapacity(steps + 1)
        radii.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = Float(i) / Float(steps)
            pts.append(cubicBezierPoint(t: t, p0: p0, c1: c1, c2: c2, p1: p1))
            let smoothT = t * t * (3.0 - 2.0 * t)
            radii.append(rStart + (rEnd - rStart) * smoothT)
        }
        return makeTaperedSweptTubeGeometry(
            points: pts,
            radii: radii,
            aspectZ: 0.96,
            radialSteps: radialSteps,
            material: material
        )
    }

    private static func buildGen1_2Earbud(
        into root: SCNNode,
        w: Float,
        h: Float,
        sign: Float,
        inwardSign: Float,
        materials: MaterialPalette
    ) {
        // AirPods 1/2 physical proportions: 16.5 W × 40.5 H × 18.0 D mm (slender tall stem + sculpted EarPods head).
        let stemRadius = w * 0.088
        let stemHeight = h * 0.56
        let stemX = inwardSign * w * 0.175
        let stemZ: Float = -0.008

        // Main slender cylindrical stem
        let stemGeo = SCNCylinder(radius: CGFloat(stemRadius), height: CGFloat(stemHeight))
        stemGeo.radialSegmentCount = 22
        stemGeo.firstMaterial = materials.earbudShell
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(stemX, -h * 0.13, stemZ)
        root.addChildNode(stemNode)

        // Polished silver charging contact ring + rounded bottom tip + subtle mic slit
        let ringGeo = SCNCylinder(radius: CGFloat(stemRadius * 1.005), height: CGFloat(h * 0.036))
        ringGeo.radialSegmentCount = 22
        ringGeo.firstMaterial = materials.hingeMetal
        let ringNode = SCNNode(geometry: ringGeo)
        ringNode.position = SCNVector3(stemX, -h * 0.415, stemZ)
        root.addChildNode(ringNode)

        let tipCapGeo = SCNSphere(radius: CGFloat(stemRadius * 0.99))
        tipCapGeo.segmentCount = 20
        tipCapGeo.firstMaterial = materials.hingeMetal
        let tipCapNode = SCNNode(geometry: tipCapGeo)
        tipCapNode.scale = SCNVector3(1.0, 0.85, 1.0)
        tipCapNode.position = SCNVector3(stemX, -h * 0.432, stemZ)
        root.addChildNode(tipCapNode)

        let micSlitGeo = SCNCapsule(capRadius: CGFloat(stemRadius * 0.16), height: CGFloat(stemRadius * 0.85))
        micSlitGeo.radialSegmentCount = 10
        micSlitGeo.firstMaterial = materials.acousticVent
        let micSlitNode = SCNNode(geometry: micSlitGeo)
        micSlitNode.eulerAngles.z = .pi * 0.5
        micSlitNode.position = SCNVector3(stemX, -h * 0.486, stemZ + stemRadius * 0.25)
        root.addChildNode(micSlitNode)

        // Smooth continuous curved neck/shoulder loft from top of stem up into sculpted acoustic head
        let neckStart = SIMD3<Float>(stemX, h * 0.125, stemZ)
        let neckC1 = SIMD3<Float>(stemX, h * 0.195, stemZ + 0.002)
        let neckC2 = SIMD3<Float>(inwardSign * w * 0.125, h * 0.235, 0.004)
        let neckEnd = SIMD3<Float>(sign * w * 0.005, h * 0.250, 0.008)
        let neckGeo = makeCurvedNeckLoftGeometry(
            p0: neckStart,
            c1: neckC1,
            c2: neckC2,
            p1: neckEnd,
            rStart: stemRadius * 0.99,
            rEnd: stemRadius * 1.48,
            steps: 10,
            radialSteps: 20,
            material: materials.earbudShell
        )
        root.addChildNode(SCNNode(geometry: neckGeo))

        // Sculpted asymmetric classic EarPods/AirPods 1/2 acoustic head
        let headGroup = SCNNode()
        headGroup.position = SCNVector3(sign * w * 0.030, h * 0.258, 0.010)
        headGroup.eulerAngles = SCNVector3(0, 0, CGFloat(sign * -0.06))
        root.addChildNode(headGroup)

        let headGeo = makeGen1_2HeadGeometry(
            w: w,
            h: h,
            outwardSign: sign,
            material: materials.earbudShell
        )
        headGroup.addChildNode(SCNNode(geometry: headGeo))

        let rings = gen1_2HeadRings(w: w, h: h)

        // Recessed oval main speaker grille mesh on the outward ear-facing nozzle
        let lastRing = rings[rings.count - 1]
        let speakerNode = makeFlushSurfaceCapsule(
            point: SIMD3<Float>(sign * (lastRing.x + w * 0.012), lastRing.y, lastRing.z),
            normal: SIMD3<Float>(sign, 0, 0),
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * 0.044,
            length: w * 0.145,
            inset: w * 0.006,
            zSquash: 0.28,
            material: materials.acousticVent
        )
        headGroup.addChildNode(speakerNode)

        // Small circular black optical proximity sensor on the inner-front side of the head
        let sensorSample = sampleGen1_2HeadSurface(rings: rings, u: 2.3, theta: 1.52, outwardSign: sign)
        let sensorNode = makeFlushSurfaceCapsule(
            point: sensorSample.point,
            normal: sensorSample.normal,
            tangentHint: SIMD3<Float>(0, 1, 0),
            radius: w * 0.025,
            length: w * 0.052,
            inset: w * 0.0055,
            zSquash: 0.34,
            material: materials.acousticVent
        )
        headGroup.addChildNode(sensorNode)

        // Slim pressure-equalizing acoustic slot on the upper-back/crown curve
        let ventSample = sampleGen1_2HeadSurface(rings: rings, u: 3.4, theta: 0.35, outwardSign: sign)
        let crownVentNode = makeFlushSurfaceCapsule(
            point: ventSample.point,
            normal: ventSample.normal,
            tangentHint: SIMD3<Float>(sign * 0.85, 0.52, 0),
            radius: w * 0.017,
            length: w * 0.105,
            inset: w * 0.005,
            zSquash: 0.32,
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
            usesBundledAsset: false,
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
            ledPreservesDiffuseTexture: false,
            seamY: 0,
            closedLidAngle: 0,
            openLidAngle: 0,
            baseRootOffsetY: 0
        )
    }

    private static func buildAirPodsMaxNodes(
        into root: SCNNode,
        pt: (Float, Float, Float) -> SIMD3<Float>,
        materials: MaterialPalette
    ) {
        let steelMat = SCNMaterial()
        steelMat.lightingModel = .physicallyBased
        steelMat.diffuse.contents = NSColor(white: 0.92, alpha: 1.0)
        steelMat.roughness.contents = NSColor(white: 0.14, alpha: 1.0)
        steelMat.metalness.contents = NSColor(white: 0.94, alpha: 1.0)
        steelMat.clearCoat.contents = 0.55

        let aluminumMat = SCNMaterial()
        aluminumMat.lightingModel = .physicallyBased
        aluminumMat.diffuse.contents = NSColor(white: 0.89, alpha: 1.0)
        aluminumMat.roughness.contents = NSColor(white: 0.22, alpha: 1.0)
        aluminumMat.metalness.contents = NSColor(white: 0.82, alpha: 1.0)
        aluminumMat.clearCoat.contents = 0.30

        let cushionMat = SCNMaterial()
        cushionMat.lightingModel = .physicallyBased
        cushionMat.diffuse.contents = NSColor(white: 0.58, alpha: 1.0)
        cushionMat.roughness.contents = NSColor(white: 0.80, alpha: 1.0)
        cushionMat.metalness.contents = NSColor(white: 0.02, alpha: 1.0)

        let canopyMat = SCNMaterial()
        canopyMat.lightingModel = .physicallyBased
        canopyMat.diffuse.contents = NSColor(white: 0.78, alpha: 0.58)
        canopyMat.roughness.contents = NSColor(white: 0.84, alpha: 1.0)
        canopyMat.metalness.contents = NSColor(white: 0.02, alpha: 1.0)
        canopyMat.isDoubleSided = true

        // True AirPods Max proportions: 187.3 H × 168.6 W × 83.4 D mm (W:H = 0.900, D:H = 0.445)
        // Calibrated to the 28×26 glyph stage (height ~2.45 SCN, width ~2.20 SCN).
        let steps = 40
        let p0 = pt(0.162, 0.470, 0)
        let c1 = pt(0.132, 0.045, 0)
        let c2 = pt(0.868, 0.045, 0)
        let p1 = pt(0.838, 0.470, 0)

        var frontRail: [SIMD3<Float>] = []
        var rearRail: [SIMD3<Float>] = []
        var canopySpine: [SIMD3<Float>] = []
        var canopyHalfWidths: [Float] = []
        frontRail.reserveCapacity(steps + 1)
        rearRail.reserveCapacity(steps + 1)
        canopySpine.reserveCapacity(steps + 1)
        canopyHalfWidths.reserveCapacity(steps + 1)

        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let p = cubicBezierPoint(t: t, p0: p0, c1: c1, c2: c2, p1: p1)
            // Smoothly converge front & rear stainless-steel rails from ±0.138 at crown down to ±0.012 inside the cylindrical collars.
            let converge = pow(sin(t * .pi), 0.72)
            let railHalfZ: Float = 0.012 + 0.126 * converge
            frontRail.append(SIMD3<Float>(p.x, p.y, railHalfZ))
            rearRail.append(SIMD3<Float>(p.x, p.y, -railHalfZ))
            // Gentle taut concave/arched canopy contour nestled inside the rails
            canopySpine.append(SIMD3<Float>(p.x, p.y - 0.008 * converge, 0))
            canopyHalfWidths.append(max(0.006, railHalfZ - 0.006))
        }

        let frontGeo = makeSweptTubeGeometry(points: frontRail, radiusInPlane: 0.036, radiusZ: 0.036, radialSteps: 18, material: steelMat)
        let rearGeo = makeSweptTubeGeometry(points: rearRail, radiusInPlane: 0.036, radiusZ: 0.036, radialSteps: 18, material: steelMat)
        root.addChildNode(SCNNode(geometry: frontGeo))
        root.addChildNode(SCNNode(geometry: rearGeo))

        let canopyGeo = makeSweptArchRibbonGeometry(
            points: canopySpine,
            halfWidthByStep: canopyHalfWidths,
            thickness: 0.016,
            material: canopyMat
        )
        root.addChildNode(SCNNode(geometry: canopyGeo))

        for side in [-1.0, 1.0] {
            let s = Float(side)
            let collarPos = side < 0 ? p0 : p1
            // Tangent along arch at the collar end pointing downward toward the earcup
            let archTangent = side < 0
                ? simd_normalize(p0 - c1)
                : simd_normalize(p1 - c2)
            let cupCenter = pt(side < 0 ? 0.228 : 0.772, 0.728, 0)
            // Upper-outer swivel hinge boss position on the earcup rim
            let cupLocalHinge = SIMD3<Float>(s * 0.085, 0.365, 0)
            let cupTilt = s * -0.227 // ~13 deg inward cant
            let cosT = cos(cupTilt)
            let sinT = sin(cupTilt)
            let worldHinge = cupCenter + SIMD3<Float>(
                cupLocalHinge.x * cosT - cupLocalHinge.y * sinT,
                cupLocalHinge.x * sinT + cupLocalHinge.y * cosT,
                0
            )

            // Cylindrical telescoping sleeve collar aligned strictly tangent to the arch rail end
            let collarGeo = SCNCylinder(radius: 0.052, height: 0.082)
            collarGeo.radialSegmentCount = 20
            collarGeo.firstMaterial = steelMat
            let collarNode = SCNNode(geometry: collarGeo)
            collarNode.position = SCNVector3(collarPos.x, collarPos.y, 0)
            collarNode.eulerAngles.z = CGFloat(atan2(-archTangent.x, archTangent.y))
            root.addChildNode(collarNode)

            // Clearly visible polished stainless-steel telescoping arm connecting collar -> swivel hinge boss
            let armVec = worldHinge - collarPos
            let armLen = max(0.06, simd_length(armVec))
            let armMid = (collarPos + worldHinge) * 0.5
            let armGeo = SCNCylinder(radius: 0.032, height: CGFloat(armLen + 0.02))
            armGeo.radialSegmentCount = 18
            armGeo.firstMaterial = steelMat
            let armNode = SCNNode(geometry: armGeo)
            armNode.position = SCNVector3(armMid.x, armMid.y, 0)
            armNode.eulerAngles.z = CGFloat(atan2(-armVec.x, armVec.y))
            root.addChildNode(armNode)

            // Cant earcup inward 13° matching OverEarHeadphoneGlyph
            let cupNode = SCNNode()
            cupNode.position = SCNVector3(cupCenter.x, cupCenter.y, 0)
            cupNode.eulerAngles.z = CGFloat(cupTilt)
            root.addChildNode(cupNode)

            // Circular anodized/chrome swivel hinge boss mounted on the upper-outer earcup rim
            let bossGeo = SCNCylinder(radius: 0.056, height: 0.044)
            bossGeo.radialSegmentCount = 20
            bossGeo.firstMaterial = steelMat
            let bossNode = SCNNode(geometry: bossGeo)
            bossNode.eulerAngles.z = .pi * 0.5
            bossNode.position = SCNVector3(cupLocalHinge.x, cupLocalHinge.y, 0)
            cupNode.addChildNode(bossNode)

            // Sleek anodized aluminum earcup shell (smooth stadium-oval profile, zero pole pinching)
            let shellGeo = makeAirPodsMaxCupGeometry(
                ry: 0.535,
                rz: 0.415,
                depthX: 0.145,
                bevelRadius: 0.068,
                crownHeight: 0.014,
                pExponent: 2.6,
                outwardSign: s,
                material: aluminumMat
            )
            let shellNode = SCNNode(geometry: shellGeo)
            shellNode.position = SCNVector3(s * 0.008, 0, 0)
            cupNode.addChildNode(shellNode)

            // Plush oval memory-foam ear cushion with exact analytical outward 2D curve normals (uniform wall thickness)
            let cushionGeo = makeOvalCushionTorusGeometry(
                ringRadiusY: 0.425,
                ringRadiusZ: 0.305,
                tubeRadiusX: 0.102,
                tubeRadiusRadial: 0.096,
                eShape: 0.769, // p = 2/0.769 = 2.60 matching the aluminum shell
                ringSteps: 44,
                tubeSteps: 20,
                material: cushionMat
            )
            let cushionNode = SCNNode(geometry: cushionGeo)
            // Positioned inward with a crisp hairline seam against the aluminum shell's inner flange
            cushionNode.position = SCNVector3(-s * 0.104, 0, 0)
            cupNode.addChildNode(cushionNode)

            // Inner acoustic driver scrim disc with verified outward-wound front & back faces
            let innerPlateGeo = makeFlatOvalDiscGeometry(
                ry: 0.375,
                rz: 0.255,
                thicknessX: 0.036,
                eShape: 0.769,
                steps: 36,
                material: materials.acousticVent
            )
            let innerPlateNode = SCNNode(geometry: innerPlateGeo)
            innerPlateNode.position = SCNVector3(-s * 0.042, 0, 0)
            cupNode.addChildNode(innerPlateNode)

            if side > 0 {
                // Iconic Digital Crown (stem collar + machined cap) & pill Noise Control button on right earcup top-rear rim
                let crownStemGeo = SCNCylinder(radius: 0.040, height: 0.036)
                crownStemGeo.radialSegmentCount = 18
                crownStemGeo.firstMaterial = steelMat
                let crownStemNode = SCNNode(geometry: crownStemGeo)
                crownStemNode.position = SCNVector3(0.068, 0.525, -0.055)
                crownStemNode.eulerAngles.x = 0.14
                cupNode.addChildNode(crownStemNode)

                let crownCapGeo = SCNCylinder(radius: 0.054, height: 0.044)
                crownCapGeo.radialSegmentCount = 22
                crownCapGeo.firstMaterial = steelMat
                let crownCapNode = SCNNode(geometry: crownCapGeo)
                crownCapNode.position = SCNVector3(0.068, 0.556, -0.060)
                crownCapNode.eulerAngles.x = 0.14
                cupNode.addChildNode(crownCapNode)

                let btnGeo = SCNCapsule(capRadius: 0.018, height: 0.095)
                btnGeo.radialSegmentCount = 14
                btnGeo.firstMaterial = steelMat
                let btnNode = SCNNode(geometry: btnGeo)
                btnNode.position = SCNVector3(0.068, 0.452, -0.235)
                btnNode.eulerAngles.x = .pi * 0.5 + 0.52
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

        // Cap both ends of the ribbon so no open edges appear near the telescoping collars
        indices.append(contentsOf: [0, 1, 2, 0, 2, 3])
        let lastBase = Int32((n - 1) * 4)
        indices.append(contentsOf: [lastBase, lastBase + 2, lastBase + 1, lastBase, lastBase + 3, lastBase + 2])

        let normals = computeSmoothNormals(vertices: vertices, indices: indices)
        let geo = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geo.materials = [material]
        return geo
    }

    /// Smooth anodized-aluminum AirPods Max earcup shell:
    /// - Stadium/superellipse perimeter (`|y/ry|^p + |z/rz|^p = 1`, `p ≈ 2.6`)
    /// - Lofted profile from inner magnetic flange (`x = 0`) -> generous perimeter bevel -> gently crowned outer face (`x = outwardSign * (depthX + crownHeight)`)
    /// - Closed with concentric outer dome rings (zero pinched superellipsoid pole crease) and flat inner flange cap.
    private static func makeAirPodsMaxCupGeometry(
        ry: Float,
        rz: Float,
        depthX: Float,
        bevelRadius: Float,
        crownHeight: Float,
        pExponent: Float,
        outwardSign: Float,
        material: SCNMaterial
    ) -> SCNGeometry {
        let perimSteps = 48
        let exp = 2.0 / max(1.5, pExponent)
        func superellipsePt(_ theta: Float) -> SIMD2<Float> {
            let c = cos(theta)
            let s = sin(theta)
            let y = (c >= 0 ? 1 : -1) * pow(abs(c), exp) * ry
            let z = (s >= 0 ? 1 : -1) * pow(abs(s), exp) * rz
            return SIMD2<Float>(y, z)
        }

        struct CupRing {
            let x: Float
            let scale: Float
        }

        var rings: [CupRing] = []
        let straightX = max(0.01, depthX - bevelRadius)
        // Slight inner rim chamfer
        rings.append(CupRing(x: 0.0, scale: 0.965))
        rings.append(CupRing(x: outwardSign * 0.014, scale: 1.0))
        rings.append(CupRing(x: outwardSign * straightX, scale: 1.0))

        // Quarter-ellipse bevel rounding smoothly into the outer face
        let bevelSteps = 7
        let bevelScaleShrink = min(0.18, bevelRadius / max(0.1, rz))
        for k in 1...bevelSteps {
            let a = (Float(k) / Float(bevelSteps)) * (.pi * 0.5)
            let x = outwardSign * (straightX + bevelRadius * sin(a))
            let scale = 1.0 - bevelScaleShrink * (1.0 - cos(a))
            rings.append(CupRing(x: x, scale: scale))
        }

        // Concentric gently crowned outer face rings (avoids large flat-fan shading artifacts)
        let crownFracs: [(rFrac: Float, xFrac: Float)] = [
            (0.76, 0.38),
            (0.50, 0.72),
            (0.24, 0.94)
        ]
        let outerBaseScale = 1.0 - bevelScaleShrink
        for cf in crownFracs {
            rings.append(CupRing(
                x: outwardSign * (depthX + crownHeight * cf.xFrac),
                scale: outerBaseScale * cf.rFrac
            ))
        }

        var vertices: [SCNVector3] = []
        vertices.reserveCapacity(rings.count * perimSteps + 2 + perimSteps)

        for ring in rings {
            for j in 0..<perimSteps {
                let theta = (Float(j) / Float(perimSteps)) * (2.0 * .pi)
                let p = superellipsePt(theta)
                vertices.append(SCNVector3(ring.x, p.x * ring.scale, p.y * ring.scale))
            }
        }

        let outerCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(outwardSign * (depthX + crownHeight), 0, 0))

        var indices: [Int32] = []
        let mirrorX = outwardSign < 0
        @inline(__always)
        func emitTri(_ i0: Int32, _ i1: Int32, _ i2: Int32) {
            if mirrorX {
                indices.append(contentsOf: [i0, i2, i1])
            } else {
                indices.append(contentsOf: [i0, i1, i2])
            }
        }

        // Side & bevel quads: theta sweeps +Y -> +Z, rings advance +X (when outwardSign > 0)
        for r in 0..<(rings.count - 1) {
            let row0 = r * perimSteps
            let row1 = (r + 1) * perimSteps
            for j in 0..<perimSteps {
                let nextJ = (j + 1) % perimSteps
                let a = Int32(row0 + j)
                let b = Int32(row0 + nextJ)
                let c = Int32(row1 + j)
                let d = Int32(row1 + nextJ)
                emitTri(a, b, c)
                emitTri(b, d, c)
            }
        }

        // Outer dome center fan
        let lastRow = (rings.count - 1) * perimSteps
        for j in 0..<perimSteps {
            let nextJ = (j + 1) % perimSteps
            emitTri(outerCenterIdx, Int32(lastRow + j), Int32(lastRow + nextJ))
        }

        // Compute smooth normals on the outer shell first so the inner flat flange cap doesn't crease the rim
        var normals = computeSmoothNormals(vertices: vertices, indices: indices)

        // Separate inner flange cap with exact inward normal (-outwardSign, 0, 0)
        let innerCapStart = Int32(vertices.count)
        let innerNormal = SCNVector3(-outwardSign, 0, 0)
        for j in 0..<perimSteps {
            vertices.append(vertices[j])
            normals.append(innerNormal)
        }
        let innerCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(0, 0, 0))
        normals.append(innerNormal)

        for j in 0..<perimSteps {
            let nextJ = (j + 1) % perimSteps
            emitTri(innerCenterIdx, innerCapStart + Int32(nextJ), innerCapStart + Int32(j))
        }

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

        // Sample the superellipse perimeter first, then compute the exact analytical tangent & outward
        // 2D unit normal at every station so cushion wall thickness is 100% uniform around all corners.
        var ringCenters: [SIMD2<Float>] = []
        ringCenters.reserveCapacity(ringSteps)
        for i in 0..<ringSteps {
            let u = Float(i) / Float(ringSteps) * 2.0 * .pi
            let cy = ringRadiusY * signedPow(sin(u), eShape)
            let cz = ringRadiusZ * signedPow(cos(u), eShape)
            ringCenters.append(SIMD2<Float>(cy, cz))
        }

        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        vertices.reserveCapacity(ringSteps * tubeSteps)

        for i in 0..<ringSteps {
            let prev = ringCenters[(i - 1 + ringSteps) % ringSteps]
            let next = ringCenters[(i + 1) % ringSteps]
            let tang = next - prev
            // ringCenters sweeps u = 0 -> 2π: at u = 0 (0, rz), tang ≈ (+1, 0), so outward normal is (-tang.y, tang.x) = (0, +1) -> Wait:
            // Let's check: tang = (dY, dZ). At u=0: Y=0, Z=+rz; dY>0, dZ=0 => tang=(+1, 0).
            // Outward normal at (0, +rz) must be (0, +1) = (-tang.y, tang.x)? No! (-0, +1) = (0, +1)!
            // At u=π/2: Y=+ry, Z=0; dY=0, dZ<0 => tang=(0, -1). (-tang.y, tang.x) = (+1, 0) which is outward (+Y)!
            let rawOut = SIMD2<Float>(-tang.y, tang.x)
            let out2D = simd_length(rawOut) > 1e-6
                ? simd_normalize(rawOut)
                : simd_normalize(ringCenters[i])
            let cy = ringCenters[i].x
            let cz = ringCenters[i].y

            for j in 0..<tubeSteps {
                let v = Float(j) / Float(tubeSteps) * 2.0 * .pi
                // Soft rounded-D / memory-foam cushion cross-section
                let cv = cos(v)
                let sv = sin(v)
                let dx = tubeRadiusX * signedPow(cv, 0.85)
                let dRad = tubeRadiusRadial * signedPow(sv, 0.85)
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
        // Separate vertex sets for +X face, -X face, and perimeter rim so normals stay crisp and outward-facing.
        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var indices: [Int32] = []

        var perimYZ: [SIMD2<Float>] = []
        perimYZ.reserveCapacity(steps)
        for i in 0..<steps {
            let u = Float(i) / Float(steps) * 2.0 * .pi
            let y = ry * signedPow(sin(u), eShape)
            let z = rz * signedPow(cos(u), eShape)
            perimYZ.append(SIMD2<Float>(y, z))
        }

        // +X face (center index 0): u sweeps (+Z) -> (+Y), so CCW viewed from +X is [0, pNext, pCurr]
        let frontCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(halfX, 0, 0))
        normals.append(SCNVector3(1, 0, 0))
        let frontRingStart = Int32(vertices.count)
        for p in perimYZ {
            vertices.append(SCNVector3(halfX, p.x, p.y))
            normals.append(SCNVector3(1, 0, 0))
        }
        for i in 0..<steps {
            let next = (i + 1) % steps
            indices.append(contentsOf: [frontCenterIdx, frontRingStart + Int32(next), frontRingStart + Int32(i)])
        }

        // -X face (center index backCenterIdx): CCW viewed from -X is [backCenterIdx, pCurr, pNext]
        let backCenterIdx = Int32(vertices.count)
        vertices.append(SCNVector3(-halfX, 0, 0))
        normals.append(SCNVector3(-1, 0, 0))
        let backRingStart = Int32(vertices.count)
        for p in perimYZ {
            vertices.append(SCNVector3(-halfX, p.x, p.y))
            normals.append(SCNVector3(-1, 0, 0))
        }
        for i in 0..<steps {
            let next = (i + 1) % steps
            indices.append(contentsOf: [backCenterIdx, backRingStart + Int32(i), backRingStart + Int32(next)])
        }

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
        let sheetW = tileW * 3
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
            (0.06, 0.0, 0.0, 0, 1),     // Front, seated
            (0.14, -0.38, 0.0, 1, 1),   // 3/4 left, seated
            (0.14, 0.38, 0.0, 0, 0),    // 3/4 right, seated
            model.isOverEar
                ? (0.08, Float.pi * 0.48, 0.0, 1, 0) // Side profile for over-ear headsets
                : (0.0, 0.0, 1.0, 1, 0),             // Front, left earbud lifted
            (Float.pi * 0.5, 0.0, 0.0, 2, 1),        // Top-down, both buds seated
            (0.08, Float.pi * 0.5, 0.0, 2, 0)        // Side profile, both buds seated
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
