import AppKit
import CoreGraphics
import ImageIO
import SceneKit

/// Architecture: owns shared SceneKit camera, studio lighting, and cached environment setup.
/// Invariant: camera framing and light coordinates stay calibrated to the 54 × 28 point glyph stage.
/// Troubleshooting: if bundled USDZ/SCN models look flat or off-center, verify the stage frame and cache lifecycle here.
@MainActor
enum AirPodsSceneKitMaterials {
    private static let environmentCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 1
        cache.totalCostLimit = 256 * 1024
        return cache
    }()

    static func releaseIdleCaches() {
        environmentCache.removeAllObjects()
    }

    nonisolated static func cameraNode() -> SCNNode {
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

    nonisolated static func addLight(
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

    nonisolated static func installLighting(into scene: SCNScene) {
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
        let key: NSString = "studio"
        if let cached = environmentCache.object(forKey: key) { return cached }
        let generated = makeStudioEnvironmentImage()
        let bytes = generated.bytesPerRow * generated.height
        if bytes <= environmentCache.totalCostLimit {
            environmentCache.setObject(generated, forKey: key, cost: bytes)
        }
        return generated
    }

    static func estimatedTemplateBytes(_ scene: SCNScene, limit: Int) -> Int {
        var bytes = 0
        var geometries: Set<ObjectIdentifier> = []
        var materials: Set<ObjectIdentifier> = []
        scene.rootNode.enumerateChildNodes { node, stop in
            bytes += 1024
            if let geometry = node.geometry, geometries.insert(ObjectIdentifier(geometry)).inserted {
                bytes += geometry.sources.reduce(0) { $0 + $1.data.count }
                bytes += geometry.elements.reduce(0) { $0 + $1.data.count }
                for material in geometry.materials where materials.insert(ObjectIdentifier(material)).inserted {
                    bytes += 1024
                    let maps = [material.diffuse, material.normal, material.roughness, material.metalness, material.ambientOcclusion,
                                material.emission, material.specular, material.transparent, material.reflective, material.multiply,
                                material.displacement, material.ambient, material.selfIllumination]
                    for map in maps { bytes += estimatedTextureBytes(map.contents) }
                }
            }
            if bytes > limit { stop.pointee = true }
        }
        return bytes
    }

    private static func estimatedTextureBytes(_ contents: Any?) -> Int {
        if let data = contents as? Data {
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
               let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
               let height = properties[kCGImagePropertyPixelHeight as String] as? Int {
                return data.count + rgbaBytes(width: width, height: height)
            }
            return data.count
        }
        if let image = contents as? NSImage {
            return image.representations.reduce(0) { bytes, rep in
                bytes + rgbaBytes(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
        }
        if let contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
            let image = contents as! CGImage
            return image.bytesPerRow * image.height
        }
        return 0
    }

    private static func rgbaBytes(width: Int, height: Int) -> Int {
        // Allow for four channels and conservatively cap metadata dimensions before multiplying.
        min(max(width, 0), 32_768) * min(max(height, 0), 32_768) * 4
    }

    nonisolated static func preservesDiffuseTexture(_ material: SCNMaterial) -> Bool {
        material.diffuse.contents is Data
            || material.diffuse.contents is NSImage
            || (material.diffuse.contents.map { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID } ?? false)
    }

    nonisolated static func withoutImplicitActions<Result>(_ build: () -> Result) -> Result {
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
