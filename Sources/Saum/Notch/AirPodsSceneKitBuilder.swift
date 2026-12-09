import AppKit
import CoreGraphics
import SceneKit
import SaumCore

/// Low-overhead real-time 3D PBR SceneKit rig calibrated directly to `AirPodsCaseGlyph`'s
/// `54 × 28` coordinate system (`unitScale = 0.1`, `heroGlyphScale = 3.15`, `176 × 112` stage).
/// Loads bundled `.scn` rigs for every `AirPodsModel` with synchronized hinged lid, LED, and earbud lift.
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
        self.bundledBudWidth = max(leftBounds.max.x - leftBounds.min.x, rightBounds.max.x - rightBounds.min.x)
        self.bundledBudHeight = max(leftBounds.max.y - leftBounds.min.y, rightBounds.max.y - rightBounds.min.y)
        self.bundledBudDepth = max(leftBounds.max.z - leftBounds.min.z, rightBounds.max.z - rightBounds.min.z)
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

        // Keep open/closed silhouette centered cleanly inside the 176x112 showcase stage.
        if abs(closedLidAngle) < 0.01 {
            // Authored closed (e.g. AirPods 1/2): shift gently downward as lid flips up.
            rootOffsetNode.position = SCNVector3(0, baseRootOffsetY - Float(clampedLid) * 0.22, 0)
        } else {
            // Authored open: shift gently upward when closed so the compact lower body stays centered.
            rootOffsetNode.position = SCNVector3(0, baseRootOffsetY + Float(1.0 - clampedLid) * 0.14, 0)
        }

        // Hinged lid interpolates smoothly between closed and open hinge angle.
        let lidAngle = closedLidAngle + Float(clampedLid) * (openLidAngle - closedLidAngle)
        lidPivotNode.eulerAngles.x = CGFloat(lidAngle)

        // Keep seated buds hidden while the lid is nearly closed so tips never poke through the outer shell.
        let innerVisibility = Float(min(1.0, max(0.0, (clampedLid - 0.18) / 0.20)))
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
            let idleColor = NSColor(white: spec.isDarkShell ? 0.34 : 0.36, alpha: 1.0)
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

        positionEarbud(leftBudNode, right: false, lift: clampedLeft)
        positionEarbud(rightBudNode, right: true, lift: clampedRight)
    }

    private func positionEarbud(_ node: SCNNode, right: Bool, lift: CGFloat) {
        guard usesBundledAsset else { return }
        let direction: CGFloat = right ? 1 : -1
        let clamped = min(max(lift, 0), 1)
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
    }
}

enum AirPodsSceneKitBuilder {
    @MainActor private static var templateByModel: [AirPodsModel: DetachedRigComponents] = [:]
    @MainActor private static var templateOrder: [AirPodsModel] = []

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
        if let template = templateByModel[model] {
            return makeRig(from: cloneTemplate(template))
        }
        return makeRig(from: buildDetachedComponents(for: model))
    }

    nonisolated static func loadTemplate(for model: AirPodsModel) -> DetachedRigComponents {
        buildDetachedComponents(for: model)
    }

    @MainActor
    static func cacheTemplate(_ template: DetachedRigComponents, for model: AirPodsModel) {
        templateByModel[model] = template
        templateOrder.removeAll { $0 == model }
        templateOrder.append(model)
        while templateOrder.count > 4 {
            templateByModel[templateOrder.removeFirst()] = nil
        }
    }

    @MainActor
    private static func cloneTemplate(_ template: DetachedRigComponents) -> DetachedRigComponents {
        guard template.usesBundledAsset else { return buildEmptyFallbackComponents(for: template.model) }

        let scene = SCNScene()
        scene.lightingEnvironment.contents = template.scene.lightingEnvironment.contents
        scene.lightingEnvironment.intensity = template.scene.lightingEnvironment.intensity
        let root = template.scene.rootNode.clone()
        scene.rootNode.addChildNode(root)
        guard let rootOffsetNode = root.childNode(withName: "saum.rootOffset", recursively: true),
              let pivotNode = root.childNode(withName: "saum.pivot", recursively: true),
              let modelRoot = root.childNode(withName: "modelRoot", recursively: true) else {
            return buildEmptyFallbackComponents(for: template.model)
        }

        let dummy = SCNNode()
        let lidPivotNode = modelRoot.childNode(withName: "lidPivot", recursively: true) ?? dummy
        let budsContainerNode = modelRoot.childNode(withName: "budsContainer", recursively: true) ?? dummy
        let leftBudNode = modelRoot.childNode(withName: "leftBud", recursively: true) ?? dummy
        let rightBudNode = modelRoot.childNode(withName: "rightBud", recursively: true) ?? dummy
        let ledNode = modelRoot.childNode(withName: "led", recursively: true) ?? dummy
        let ledMaterial = (template.ledMaterial.copy() as? SCNMaterial) ?? SCNMaterial()
        ledNode.geometry?.materials = [ledMaterial]
        let ledPreservesDiffuseTexture = ledMaterial.diffuse.contents is Data
            || ledMaterial.diffuse.contents is NSImage
            || (ledMaterial.diffuse.contents.map { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID } ?? false)
        return DetachedRigComponents(
            model: template.model,
            isOverEar: template.isOverEar,
            usesBundledAsset: true,
            spec: template.spec,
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
            seamY: template.seamY,
            closedLidAngle: template.closedLidAngle,
            openLidAngle: template.openLidAngle,
            baseRootOffsetY: template.baseRootOffsetY
        )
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
        return buildEmptyFallbackComponents(for: model)
    }

    private static func makeCameraNode() -> SCNNode {
        let cameraNode = SCNNode()
        let cam = SCNCamera()
        cam.projectionDirection = .vertical
        cam.fieldOfView = AirPods3DSceneRig.cameraFieldOfView
        cam.zNear = 0.5
        cam.zFar = 40.0
        cameraNode.camera = cam
        cameraNode.position = SCNVector3(0, 0, AirPods3DSceneRig.cameraZ)
        return cameraNode
    }

    private static func buildEmptyFallbackComponents(for model: AirPodsModel) -> DetachedRigComponents {
        let isSingleUnit = !model.hasChargingCase
        let scene = SCNScene()
        let rootOffsetNode = SCNNode()
        rootOffsetNode.name = "saum.rootOffset"
        let pivotNode = SCNNode()
        pivotNode.name = "saum.pivot"
        rootOffsetNode.addChildNode(pivotNode)
        scene.rootNode.addChildNode(rootOffsetNode)
        scene.rootNode.addChildNode(makeCameraNode())
        let dummy = SCNNode()
        return DetachedRigComponents(
            model: model,
            isOverEar: isSingleUnit,
            usesBundledAsset: false,
            spec: AirPodsCaseSpec.spec(for: isSingleUnit ? .airPodsPro2 : model),
            scene: scene,
            rootOffsetNode: rootOffsetNode,
            pivotNode: pivotNode,
            lidPivotNode: dummy,
            budsContainerNode: dummy,
            leftBudNode: dummy,
            rightBudNode: dummy,
            ledNode: dummy,
            ledMaterial: SCNMaterial(),
            ledPreservesDiffuseTexture: false,
            seamY: 0,
            closedLidAngle: 0,
            openLidAngle: 0,
            baseRootOffsetY: 0
        )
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
        rootOffsetNode.name = "saum.rootOffset"
        scene.rootNode.addChildNode(rootOffsetNode)

        let pivotNode = SCNNode()
        pivotNode.name = "saum.pivot"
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
        scene.rootNode.addChildNode(makeCameraNode())

        let dummy = SCNNode()
        if isSingleUnit {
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
                ledMaterial: SCNMaterial(),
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

    // MARK: - Studio Lighting & Environment

    private static func installLighting(into scene: SCNScene) {
        let lights: [(intensity: CGFloat, color: NSColor, angles: SCNVector3)] = [
            (720, NSColor(srgbRed: 1.0, green: 0.99, blue: 0.98, alpha: 1.0), SCNVector3(-0.55, 0.38, 0)),
            (460, NSColor(srgbRed: 0.86, green: 0.92, blue: 1.0, alpha: 1.0), SCNVector3(-0.22, -2.55, 0)),
            (220, NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 1.0), SCNVector3(0.18, -0.45, 0))
        ]
        for spec in lights {
            let node = SCNNode()
            let light = SCNLight()
            light.type = .directional
            light.intensity = spec.intensity
            light.color = spec.color
            node.light = light
            node.eulerAngles = spec.angles
            scene.rootNode.addChildNode(node)
        }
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

    /// Benchmark-only helper rendering a 3×2 high-DPI multi-angle sheet (front seated, 3/4 left,
    /// 3/4 right, front left-lifted or side profile for over-ear headsets, top-down, side).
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
