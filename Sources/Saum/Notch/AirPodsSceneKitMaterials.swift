import AppKit
import CoreGraphics
import SceneKit

/// Architecture: owns shared SceneKit camera, studio lighting, and cached environment setup.
/// Invariant: camera framing and light coordinates stay calibrated to the 54 × 28 point glyph stage.
/// Troubleshooting: if bundled USDZ/SCN models look flat or off-center, verify the stage frame and cache lifecycle here.
@MainActor
enum AirPodsSceneKitMaterials {
    private static var cachedStudioEnvironmentImage: CGImage?

    static func releaseIdleCaches() {
        cachedStudioEnvironmentImage = nil
    }

    static func cameraNode() -> SCNNode {
        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.projectionDirection = .vertical
        camera.fieldOfView = AirPods3DSceneRig.cameraFieldOfView
        camera.zNear = 0.5
        camera.zFar = 40.0
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, AirPods3DSceneRig.cameraZ)
        return cameraNode
    }

    static func addLight(
        to scene: SCNScene,
        type: SCNLight.LightType,
        intensity: CGFloat,
        position: SCNVector3 = SCNVector3(0, 0, 0),
        color: NSColor? = nil,
        eulerAngles: SCNVector3? = nil
    ) {
        let light = SCNLight()
        light.type = type
        light.intensity = intensity
        if let color { light.color = color }
        let node = SCNNode()
        node.light = light
        node.position = position
        if let eulerAngles { node.eulerAngles = eulerAngles }
        scene.rootNode.addChildNode(node)
    }

    static func installLighting(into scene: SCNScene) {
        let lights: [(intensity: CGFloat, color: NSColor, angles: SCNVector3)] = [
            (720, NSColor(srgbRed: 1.0, green: 0.99, blue: 0.98, alpha: 1.0), SCNVector3(-0.55, 0.38, 0)),
            (460, NSColor(srgbRed: 0.86, green: 0.92, blue: 1.0, alpha: 1.0), SCNVector3(-0.22, -2.55, 0)),
            (220, NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 1.0), SCNVector3(0.18, -0.45, 0))
        ]
        for specification in lights {
            addLight(
                to: scene,
                type: .directional,
                intensity: specification.intensity,
                color: specification.color,
                eulerAngles: specification.angles
            )
        }
    }

    static func studioEnvironmentImage() -> CGImage {
        if let cachedStudioEnvironmentImage { return cachedStudioEnvironmentImage }
        let generated = makeStudioEnvironmentImage()
        cachedStudioEnvironmentImage = generated
        return generated
    }

    static func preservesDiffuseTexture(_ material: SCNMaterial) -> Bool {
        material.diffuse.contents is Data
            || material.diffuse.contents is NSImage
            || (material.diffuse.contents.map { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID } ?? false)
    }

    static func withoutImplicitActions<Result>(_ build: () -> Result) -> Result {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        SCNTransaction.animationDuration = 0
        defer { SCNTransaction.commit() }
        return build()
    }

    private static func makeStudioEnvironmentImage() -> CGImage {
        let width = 256
        let height = 128
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: NSSize(width: 2, height: 2)).cgImage(forProposedRect: nil, context: nil, hints: nil)!
        }

        let backgroundColors: [CGColor] = [
            CGColor(srgbRed: 0.92, green: 0.94, blue: 0.98, alpha: 1.0),
            CGColor(srgbRed: 0.56, green: 0.58, blue: 0.62, alpha: 1.0),
            CGColor(srgbRed: 0.20, green: 0.21, blue: 0.24, alpha: 1.0),
            CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
        ]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: backgroundColors as CFArray, locations: [0.0, 0.36, 0.62, 1.0]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        }

        let reflectorColors: [CGColor] = [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92),
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
        ]
        if let radialGradient = CGGradient(colorsSpace: colorSpace, colors: reflectorColors as CFArray, locations: [0.0, 1.0]) {
            for centerX in [CGFloat(width) * 0.22, CGFloat(width) * 0.78] {
                context.drawRadialGradient(
                    radialGradient,
                    startCenter: CGPoint(x: centerX, y: CGFloat(height) * 0.64),
                    startRadius: 2,
                    endCenter: CGPoint(x: centerX, y: CGFloat(height) * 0.64),
                    endRadius: 34,
                    options: []
                )
            }
        }
        return context.makeImage()!
    }
}
