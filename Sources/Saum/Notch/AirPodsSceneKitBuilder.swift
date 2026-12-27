import AppKit
import CoreGraphics
import SceneKit
import SaumCore
import os

/// Architecture: assembles cached bundled rigs and their live lid, LED, and earbud-pose controls.
/// Invariant: each model remains in the AirPodsCaseGlyph 54 × 28 frame and calibrated 176 × 112 camera stage.
/// Troubleshooting: for fallback models, check modelRoot, saum.pivot, and the front-facing yaw before tuning geometry.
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
    var showcaseAngles: SCNVector3 { SCNVector3(isOverEar ? 0.14 : 0, -0.28, 0) }

    private let seamY: Float
    private let closedLidAngle: Float
    private let openLidAngle: Float
    private let baseRootOffsetY: Float
    private let leftBudRestPosition: SCNVector3
    private let rightBudRestPosition: SCNVector3
    private let leftRestOrientation: simd_quatf
    private let rightRestOrientation: simd_quatf
    private let leftLiftedOrientation: simd_quatf
    private let rightLiftedOrientation: simd_quatf
    private let leftBudRestScale: SCNVector3
    private let rightBudRestScale: SCNVector3
    private let liftedOffsetY: CGFloat
    private let closedOffsetY: CGFloat
    private let leftTarget: SCNVector3
    private let rightTarget: SCNVector3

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
        if !isOverEar {
            ledNode.isHidden = spec.hidesClosedLED
            ledMaterial.emission.contents = NSColor.black
            if !ledPreservesDiffuseTexture {
                ledMaterial.diffuse.contents = NSColor(white: 0.36, alpha: 1)
            }
        }
        self.seamY = seamY
        self.closedLidAngle = closedLidAngle
        self.openLidAngle = openLidAngle
        self.baseRootOffsetY = baseRootOffsetY
        self.leftBudRestPosition = leftBudNode.position
        self.rightBudRestPosition = rightBudNode.position
        leftRestOrientation = leftBudNode.simdOrientation
        rightRestOrientation = rightBudNode.simdOrientation
        leftLiftedOrientation = Self.liftedOrientation(model, mirror: 1)
        rightLiftedOrientation = Self.liftedOrientation(model, mirror: -1)
        self.leftBudRestScale = leftBudNode.scale
        self.rightBudRestScale = rightBudNode.scale
        let unit = CGFloat(Self.unitScale)
        let camera = CGFloat(Self.cameraZ)
        func projectedUnit(at depth: CGFloat) -> CGFloat { unit * (1 - depth / camera) }
        if let body = pivotNode.childNode(withName: "caseBody", recursively: true) {
            let bounds = body.boundingBox
            let bottom = body.convertPosition(SCNVector3(0, bounds.min.y, (bounds.min.z + bounds.max.z) / 2), to: pivotNode)
            let scale = projectedUnit(at: bottom.z)
            let offset = (14 - AirPodsCaseSpec.bottomEdge) * scale - bottom.y
            liftedOffsetY = offset
            closedOffsetY = offset - AirPodsCaseSpec.closedLiftY * scale
        } else {
            liftedOffsetY = CGFloat(baseRootOffsetY)
            closedOffsetY = CGFloat(baseRootOffsetY)
        }
        let drop = liftedOffsetY
        func target(for bud: SCNNode, direction: CGFloat) -> SCNVector3 {
            guard let parent = bud.parent else { return bud.position }
            let depth = parent.convertPosition(bud.position, to: pivotNode).z
            let scale = projectedUnit(at: depth)
            let center = spec.liftedCenter
            let opticalInset: CGFloat = switch model {
            case .airPodsGen3: 1.15
            case .airPodsGen4: 0.85
            case .airPodsPro1, .airPodsPro2: 0.45
            default: 0
            }
            let point = SCNVector3(direction * (center.x + opticalInset) * scale, (14 - center.y) * scale - drop, depth)
            return parent.convertPosition(point, from: pivotNode)
        }
        leftTarget = target(for: leftBudNode, direction: -1)
        rightTarget = target(for: rightBudNode, direction: 1)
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
        let seatedY = CGFloat(baseRootOffsetY) - (abs(closedLidAngle) < 0.01 ? 0.22 : 0)
        let lift = max(clampedLeft, clampedRight)
        let openY = seatedY + (liftedOffsetY - seatedY) * lift
        rootOffsetNode.position = SCNVector3(0, closedOffsetY + (openY - closedOffsetY) * clampedLid, 0)
        rootOffsetNode.eulerAngles.x = AirPodsCaseSpec.viewingPitch * clampedLid

        // Hinged lid interpolates smoothly between closed and open hinge angle.
        let lidAngle = closedLidAngle + Float(clampedLid) * (openLidAngle - closedLidAngle)
        lidPivotNode.eulerAngles.x = CGFloat(lidAngle) + (spec.isDarkShell ? 0 : 0.10 * lift * clampedLid)

        // Keep seated buds hidden while the lid is nearly closed so tips never poke through the outer shell.
        let innerVisibility = Float(min(1.0, max(0.0, (clampedLid - 0.18) / 0.20)))
        budsContainerNode.isHidden = innerVisibility <= 0.001
        budsContainerNode.opacity = CGFloat(innerVisibility)

        positionEarbud(leftBudNode, right: false, lift: clampedLeft)
        positionEarbud(rightBudNode, right: true, lift: clampedRight)
    }

    private static func liftedOrientation(_ model: AirPodsModel, mirror: Float) -> simd_quatf {
        let up = SIMD3<Float>(0, 1, 0)
        func alignStem(_ localAxis: SIMD3<Float>, yaw: Float) -> simd_quatf {
            let axis = SIMD3(localAxis.x * mirror, localAxis.y, localAxis.z)
            return simd_quatf(angle: yaw * mirror, axis: up) * simd_quatf(from: simd_normalize(axis), to: up)
        }
        func earhook(pitch: Float, yaw: Float) -> simd_quatf {
            simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
                * simd_quatf(angle: 0.15 * mirror, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: yaw * mirror, axis: up)
        }
        switch model {
        case .airPodsGen3: return alignStem(SIMD3(-0.24056, 0.96668, -0.08751), yaw: -0.44)
        case .airPodsGen4: return alignStem(SIMD3(-0.12652, 0.98941, -0.07107), yaw: -0.45)
        case .airPodsPro1: return alignStem(SIMD3(-0.13958, 0.86626, -0.47970), yaw: -0.52)
        case .airPodsPro2: return alignStem(SIMD3(-0.13836, 0.84645, -0.51417), yaw: -0.53)
        case .airPodsPro3: return alignStem(SIMD3(-0.27834, 0.89370, -0.35189), yaw: -0.47)
        case .powerbeatsPro2: return earhook(pitch: -0.48, yaw: -0.25)
        case .powerbeatsFit: return earhook(pitch: 1.1, yaw: -0.45)
        case .beatsSoloBuds, .beatsEarbuds, .beatsStudioBudsPlus: return earhook(pitch: 0.94, yaw: -0.45)
        default: return simd_quatf(angle: 0, axis: up)
        }
    }

    private func positionEarbud(_ node: SCNNode, right: Bool, lift: CGFloat) {
        guard usesBundledAsset else { return }
        let clamped = min(max(lift, 0), 1)
        let rest = right ? rightBudRestPosition : leftBudRestPosition
        let restOrientation = right ? rightRestOrientation : leftRestOrientation
        let restScale = right ? rightBudRestScale : leftBudRestScale
        if clamped <= 0.0001 {
            node.position = rest
            node.simdOrientation = restOrientation
            node.scale = restScale
            return
        }
        let target = right ? rightTarget : leftTarget
        let arc = sin(clamped * .pi)
        let spread = clamped * clamped
        let clearance: CGFloat = spec.isDarkShell ? 1.1 : 1.55
        let rise = clamped + clearance * clamped * (1 - clamped)
        let turn = 1 - pow(1 - clamped, 3)
        node.position = SCNVector3(
            rest.x + (target.x - rest.x) * spread,
            rest.y + (target.y - rest.y) * rise,
            rest.z + 0.08 * arc
        )
        let orientation = right ? rightLiftedOrientation : leftLiftedOrientation
        node.simdOrientation = simd_slerp(restOrientation, orientation, Float(turn))
        let scale = 1 + (spec.isDarkShell ? 0.18 : 0.04) * clamped
        node.scale = SCNVector3(restScale.x * scale, restScale.y * scale, restScale.z * scale)
    }
}

enum AirPodsSceneKitBuilder {
    private static let templateByteLimit = 32 * 1024 * 1024
    private static let templateCountLimit = 1
    private static let stageLoader = DispatchQueue(label: "Saum.AirPodsStageLoader", qos: .utility)
    @MainActor private static var templates: [(model: AirPodsModel, rig: DetachedRigComponents, bytes: Int)] = []
    @MainActor private static var activeStages: Set<ObjectIdentifier> = []
    @MainActor private static var idleRelease: Task<Void, Never>?

    struct PreparedUSDZStage {
        let scene: SCNScene
        let pivot: SCNNode
        let camera: SCNNode
    }

    static func prepareUSDZStage(at url: URL) async -> sending PreparedUSDZStage? {
        await prepareStage { makeUSDZStage(at: url) }
    }

    @MainActor
    static func prepareTemplate(for model: AirPodsModel) async -> DetachedRigComponents? {
        guard !Task.isCancelled else { return nil }
        scheduleIdleCacheRelease()
        let environment = AirPodsSceneKitMaterials.studioEnvironmentImage()
        return await prepareStage { buildDetachedComponents(for: model, environment: environment) }
    }

    private static func prepareStage<Stage>(_ prepare: @escaping @Sendable () -> Stage?) async -> sending Stage? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let stage: Stage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                stageLoader.async {
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let stage = autoreleasepool(invoking: prepare)
                    continuation.resume(returning: cancelled.withLock { $0 } ? nil : stage)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled ? nil : stage
    }

    private static func makeUSDZStage(at url: URL) -> PreparedUSDZStage? {
        guard let loaded = try? SCNScene(url: url, options: [.checkConsistency: false]) else { return nil }
        let container = SCNNode()
        for child in loaded.rootNode.childNodes { container.addChildNode(child) }
        let (minV, maxV) = container.boundingBox
        let maxDim = max(0.001, max(maxV.x - minV.x, maxV.y - minV.y, maxV.z - minV.z))
        let scale = CGFloat(2.1 / maxDim)
        container.position = SCNVector3(-(minV.x + maxV.x) * 0.5, -(minV.y + maxV.y) * 0.5, -(minV.z + maxV.z) * 0.5)
        let pivot = SCNNode()
        pivot.scale = SCNVector3(scale, scale, scale)
        pivot.eulerAngles = SCNVector3(0.14, -0.35, 0)
        pivot.addChildNode(container)
        let scene = SCNScene()
        scene.rootNode.addChildNode(pivot)
        AirPodsSceneKitMaterials.addLight(to: scene, type: .omni, intensity: 1100, position: SCNVector3(2.8, 3.2, 4.2))
        AirPodsSceneKitMaterials.addLight(
            to: scene, type: .omni, intensity: 650, position: SCNVector3(-3.0, 2.0, -2.5),
            color: NSColor(srgbRed: 0.86, green: 0.92, blue: 1.0, alpha: 1)
        )
        AirPodsSceneKitMaterials.addLight(to: scene, type: .ambient, intensity: 340)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 34
        camera.position = SCNVector3(0, 0.12, 4.6)
        scene.rootNode.addChildNode(camera)
        return PreparedUSDZStage(scene: scene, pivot: pivot, camera: camera)
    }

    struct DetachedRigComponents {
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

    private static func makeComponents(
        model: AirPodsModel,
        isOverEar: Bool,
        usesBundledAsset: Bool,
        spec: AirPodsCaseSpec,
        scene: SCNScene,
        rootOffsetNode: SCNNode,
        pivotNode: SCNNode,
        lidPivotNode: SCNNode? = nil,
        budsContainerNode: SCNNode? = nil,
        leftBudNode: SCNNode? = nil,
        rightBudNode: SCNNode? = nil,
        ledNode: SCNNode? = nil,
        ledMaterial: SCNMaterial? = nil,
        ledPreservesDiffuseTexture: Bool = false,
        seamY: Float = 0,
        closedLidAngle: Float = 0,
        openLidAngle: Float = 0,
        baseRootOffsetY: Float = 0,
        placeholderNode: SCNNode? = nil
    ) -> DetachedRigComponents {
        let placeholder = placeholderNode ?? SCNNode()
        return DetachedRigComponents(
            model: model,
            isOverEar: isOverEar,
            usesBundledAsset: usesBundledAsset,
            spec: spec,
            scene: scene,
            rootOffsetNode: rootOffsetNode,
            pivotNode: pivotNode,
            lidPivotNode: lidPivotNode ?? placeholder,
            budsContainerNode: budsContainerNode ?? placeholder,
            leftBudNode: leftBudNode ?? placeholder,
            rightBudNode: rightBudNode ?? placeholder,
            ledNode: ledNode ?? placeholder,
            ledMaterial: ledMaterial ?? SCNMaterial(),
            ledPreservesDiffuseTexture: ledPreservesDiffuseTexture,
            seamY: seamY,
            closedLidAngle: closedLidAngle,
            openLidAngle: openLidAngle,
            baseRootOffsetY: baseRootOffsetY
        )
    }

    private struct BundledModelConfig {
        let assetName: String
        var closedLidAngle: Float = 0
        var openLidAngle: Float = 0
        var scale: Float = 1
        var offset = SCNVector3(0, 0, 0)
        var baseRootOffsetY: Float = 0
    }

    private static func bundledConfig(for model: AirPodsModel) -> BundledModelConfig {
        switch model {
        case .airPodsGen1_2:
            .init(assetName: "airpods_1_2", openLidAngle: -1.85, baseRootOffsetY: 0.08)
        case .airPodsGen3:
            .init(assetName: "airpods_3", closedLidAngle: 1.9024, offset: SCNVector3(0, -0.04, 0.15))
        case .airPodsGen4:
            .init(assetName: "airpods_4", closedLidAngle: 2.0246, offset: SCNVector3(0, -0.04, 0.15))
        case .airPodsPro1:
            .init(assetName: "airpods_pro_1", closedLidAngle: 2.0071, offset: SCNVector3(0, -0.04, 0.12))
        case .airPodsPro2:
            .init(assetName: "airpods_pro_2", closedLidAngle: 1.9897, offset: SCNVector3(0, -0.04, 0.15))
        case .airPodsPro3:
            .init(assetName: "airpods_pro_3", closedLidAngle: 2.0071, offset: SCNVector3(0, -0.04, 0.16))
        case .airPodsMax:
            .init(assetName: "airpods_max")
        case .powerbeatsPro2:
            .init(assetName: "powerbeats_pro_2", closedLidAngle: 1.8064, scale: 0.90, offset: SCNVector3(0, -0.08, 0.20))
        case .powerbeatsFit:
            .init(assetName: "powerbeats_fit", closedLidAngle: 1.7628, scale: 0.92, offset: SCNVector3(0, -0.08, 0.18))
        case .beatsSoloBuds, .beatsEarbuds:
            .init(assetName: "beats_solo_buds", closedLidAngle: 2.0508, scale: 1.08, offset: SCNVector3(0, -0.02, 0.16))
        case .beatsStudioBudsPlus:
            .init(assetName: "beats_studio_buds_plus", closedLidAngle: 2.0246, scale: 1.04, offset: SCNVector3(0, -0.02, 0.18))
        case .beatsStudioPro, .beatsHeadphones:
            .init(assetName: "beats_studio_pro")
        case .beatsSolo4:
            .init(assetName: "beats_solo_4")
        case .beatsFlex:
            .init(assetName: "beats_flex")
        case .beatsPill:
            .init(assetName: "beats_pill")
        }
    }

    private static func bundledSceneURL(named assetName: String) -> URL? {
        if let url = Bundle.module.url(forResource: assetName, withExtension: "scn", subdirectory: "AirPodsModels") {
            return url
        }
        return Bundle.main.url(forResource: assetName, withExtension: "scn", subdirectory: "AirPodsModels")
    }

    @MainActor
    static func mountStage(_ view: NSView) {
        idleRelease?.cancel()
        idleRelease = nil
        activeStages.insert(ObjectIdentifier(view))
    }

    @MainActor
    static func unmountStage(_ view: NSView) {
        guard activeStages.remove(ObjectIdentifier(view)) != nil else { return }
        scheduleIdleCacheRelease()
    }

    @MainActor
    private static func scheduleIdleCacheRelease() {
        guard activeStages.isEmpty, idleRelease == nil else { return }
        // A preview and the live island can overlap or swap renderers during a handoff.
        idleRelease = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            idleRelease = nil
            releaseIdleCaches()
        }
    }

    @MainActor
    static func releaseIdleCaches() {
        guard activeStages.isEmpty else { return }
        idleRelease?.cancel()
        idleRelease = nil
        templates.removeAll(keepingCapacity: false)
        AirPodsSceneKitMaterials.releaseIdleCaches()
        AirPodsAlphaVideoView.posterCache.removeAllObjects()
    }

    @MainActor
    static func hasCachedTemplate(for model: AirPodsModel) -> Bool {
        templates.contains { $0.model == model }
    }

    @MainActor
    static func buildRig(for model: AirPodsModel) -> AirPods3DSceneRig {
        if let template = templates.first(where: { $0.model == model })?.rig {
            return makeRig(from: cloneTemplate(template))
        }
        return makeRig(from: buildDetachedComponents(for: model))
    }

    @MainActor
    static func loadTemplate(for model: AirPodsModel) -> DetachedRigComponents {
        buildDetachedComponents(for: model)
    }

    @MainActor
    static func cacheTemplate(_ template: DetachedRigComponents, for model: AirPodsModel) {
        let bytes = AirPodsSceneKitMaterials.estimatedTemplateBytes(template.scene, limit: templateByteLimit)
        templates.removeAll { $0.model == model }
        guard bytes <= templateByteLimit else { return }
        templates.append((model, template, bytes))
        scheduleIdleCacheRelease()
        while templates.count > templateCountLimit || templates.reduce(0, { $0 + $1.bytes }) > templateByteLimit {
            templates.removeFirst()
        }
    }

    @MainActor
    private static func cloneTemplate(_ template: DetachedRigComponents) -> DetachedRigComponents {
        guard template.usesBundledAsset else { return buildEmptyFallbackComponents(for: template.model) }

        return AirPodsSceneKitMaterials.withoutImplicitActions {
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
            // SCNNode.clone shares geometry. A new case should not recolor an existing scene's LED.
            if let geometry = ledNode.geometry?.copy() as? SCNGeometry {
                geometry.materials = [ledMaterial]
                ledNode.geometry = geometry
            }
            return makeComponents(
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
                ledPreservesDiffuseTexture: AirPodsSceneKitMaterials.preservesDiffuseTexture(ledMaterial),
                seamY: template.seamY,
                closedLidAngle: template.closedLidAngle,
                openLidAngle: template.openLidAngle,
                baseRootOffsetY: template.baseRootOffsetY,
                placeholderNode: dummy
            )
        }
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

    @MainActor
    static func buildDetachedComponents(for model: AirPodsModel) -> DetachedRigComponents {
        scheduleIdleCacheRelease()
        return buildDetachedComponents(for: model, environment: AirPodsSceneKitMaterials.studioEnvironmentImage())
    }

    private static func buildDetachedComponents(for model: AirPodsModel, environment: CGImage) -> DetachedRigComponents {
        if let bundled = buildBundledDetachedComponents(for: model, environment: environment) {
            return bundled
        }
        return buildEmptyFallbackComponents(for: model)
    }

    private static func buildEmptyFallbackComponents(for model: AirPodsModel) -> DetachedRigComponents {
        return AirPodsSceneKitMaterials.withoutImplicitActions {
            let isSingleUnit = !model.hasChargingCase
            let scene = SCNScene()
            let rootOffsetNode = SCNNode()
            rootOffsetNode.name = "saum.rootOffset"
            let pivotNode = SCNNode()
            pivotNode.name = "saum.pivot"
            rootOffsetNode.addChildNode(pivotNode)
            scene.rootNode.addChildNode(rootOffsetNode)
            scene.rootNode.addChildNode(AirPodsSceneKitMaterials.cameraNode())
            let dummy = SCNNode()
            return makeComponents(
                model: model,
                isOverEar: isSingleUnit,
                usesBundledAsset: false,
                spec: AirPodsCaseSpec.spec(for: isSingleUnit ? .airPodsPro2 : model),
                scene: scene,
                rootOffsetNode: rootOffsetNode,
                pivotNode: pivotNode,
                ledMaterial: SCNMaterial(),
                placeholderNode: dummy
            )
        }
    }

    private static func buildBundledDetachedComponents(for model: AirPodsModel, environment: CGImage) -> DetachedRigComponents? {
        return AirPodsSceneKitMaterials.withoutImplicitActions {
            let cfg = bundledConfig(for: model)
            guard let url = bundledSceneURL(named: cfg.assetName),
                  let loadedScene = autoreleasepool(invoking: { try? SCNScene(url: url, options: nil) }),
                  let modelRoot = loadedScene.rootNode.childNode(withName: "modelRoot", recursively: true) else {
                return nil
            }

            let isSingleUnit = !model.hasChargingCase
            let spec = AirPodsCaseSpec.spec(for: isSingleUnit ? .airPodsPro2 : model)
            let scene = SCNScene()
            scene.lightingEnvironment.contents = environment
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
            AirPodsSceneKitMaterials.installLighting(into: scene)

            AirPodsSceneKitMaterials.addLight(
                to: scene,
                type: .ambient,
                intensity: 130,
                color: NSColor(white: 0.96, alpha: 1.0)
            )
            scene.rootNode.addChildNode(AirPodsSceneKitMaterials.cameraNode())

            let dummy = SCNNode()
            if isSingleUnit {
                return makeComponents(
                    model: model,
                    isOverEar: true,
                    usesBundledAsset: true,
                    spec: spec,
                    scene: scene,
                    rootOffsetNode: rootOffsetNode,
                    pivotNode: pivotNode,
                    ledMaterial: SCNMaterial(),
                    baseRootOffsetY: cfg.baseRootOffsetY,
                    placeholderNode: dummy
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
                  rightBudNode !== dummy else { return nil }

            let ledMaterial = ledNode.geometry?.firstMaterial ?? SCNMaterial()
            if ledNode.geometry?.firstMaterial == nil {
                ledMaterial.lightingModel = .physicallyBased
                ledNode.geometry?.materials = [ledMaterial]
            }
            return makeComponents(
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
                ledPreservesDiffuseTexture: AirPodsSceneKitMaterials.preservesDiffuseTexture(ledMaterial),
                closedLidAngle: cfg.closedLidAngle,
                openLidAngle: cfg.openLidAngle,
                baseRootOffsetY: cfg.baseRootOffsetY,
                placeholderNode: dummy
            )
        }
    }

    /// Benchmark-only helper rendering a 3×2 high-DPI multi-angle sheet (front seated, 3/4 left,
    /// 3/4 right, front left-lifted or side profile for over-ear headsets, top-down, side).
    @MainActor
    static func renderMultiAngleVerificationSheet(for model: AirPodsModel, to url: URL) {
        autoreleasepool {
            let rig = buildRig(for: model)
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = rig.scene
            renderer.autoenablesDefaultLighting = false

            let tileW = 352
            let tileH = 224
            let sheetW = tileW * (model.hasChargingCase ? 4 : 3)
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

            var poses: [(pitch: Float, yaw: Float, leftLift: CGFloat, col: Int, row: Int)] = [
                (0.06, 0.0, 0.0, 0, 1),     // Front, seated
                (0.14, -0.38, 0.0, 1, 1),   // 3/4 left, seated
                (0.14, 0.38, 0.0, 0, 0),    // 3/4 right, seated
                model.isOverEar
                    ? (0.08, Float.pi * 0.48, 0.0, 1, 0) // Side profile for over-ear headsets
                    : (0.0, 0.0, 1.0, 1, 0),             // Front, left earbud lifted
                (Float.pi * 0.5, 0.0, 0.0, 2, 1),        // Top-down, both buds seated
                (0.08, Float.pi * 0.5, 0.0, 2, 0)        // Side profile, both buds seated
            ]

            if model.hasChargingCase {
                poses.append((0, 0, 0, 3, 1))
                poses.append((0, 0, 1, 3, 0))
            }
            for p in poses {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0
                let pitch = model.hasChargingCase && p.col < 2 ? 0 : p.pitch
                rig.pivotNode.eulerAngles = SCNVector3(pitch, p.yaw, 0)
                rig.applyPose(lidOpen: 1.0, leftLift: p.leftLift, rightLift: p.col == 3 ? 1 : 0)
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
}
