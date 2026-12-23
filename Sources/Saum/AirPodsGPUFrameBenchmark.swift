import AppKit
import Metal
import SceneKit
import SaumCore

/// Offscreen Metal GPU timing for the production AirPods SceneKit rig.
/// Invoke only from the isolated SaumBench executable with --gpu-bench.
@MainActor
enum AirPodsGPUFrameBenchmark {
    private enum BenchmarkError: Error, CustomStringConvertible {
        case invalid(String)
        var description: String { if case let .invalid(message) = self { message } else { "Unknown benchmark error" } }
    }

    private struct Sample: Codable {
        let model: String
        let msaa: Int
        let round: Int
        let pose: String
        let frame: Int
        let gpuMS: Double
        let cpuEncodeMS: Double
        let wallMS: Double
    }

    private struct Statistics: Codable {
        let count: Int
        let meanMS: Double
        let p50MS: Double
        let p95MS: Double
        let p99MS: Double
        let maxMS: Double

        init(_ input: [Double]) {
            let values = input.sorted()
            precondition(!values.isEmpty)
            func percentile(_ p: Double) -> Double {
                values[max(0, Int(ceil(Double(values.count) * p)) - 1)]
            }
            count = values.count
            meanMS = values.reduce(0, +) / Double(values.count)
            p50MS = percentile(0.50)
            p95MS = percentile(0.95)
            p99MS = percentile(0.99)
            maxMS = values.last!
        }
    }

    private struct Summary: Codable {
        let model: String
        let msaa: Int
        let pose: String
        let gpu: Statistics
        let cpuEncode: Statistics
        let wall: Statistics
        let over60FPSBudget: Int
        let over30FPSBudget: Int
    }

    private struct Report: Codable {
        let date: String
        let device: String
        let os: String
        let resolutionPixels: String
        let framesPerPosePerRound: Int
        let rounds: Int
        let warmupFramesPerConfiguration: Int
        let thermalStateAtStart: String
        let thermalStateAtEnd: String
        let lowPowerMode: Bool
        let sampleCount: Int
        let method: String
        let limitations: String
        let summaries: [Summary]
    }

    private struct Timing {
        let gpuMS: Double
        let cpuEncodeMS: Double
        let wallMS: Double
    }

    private static let models: [AirPodsModel] = [
        .airPodsGen1_2, .airPodsGen3, .airPodsGen4, .airPodsPro1, .airPodsPro2,
        .airPodsPro3, .airPodsMax, .powerbeatsPro2, .powerbeatsFit, .beatsSoloBuds,
        .beatsStudioBudsPlus, .beatsStudioPro, .beatsSolo4, .beatsFlex, .beatsPill
    ]
    private static let poses = ["closed", "open", "lifted"]
    private static let width = 352
    private static let height = 224
    private static let warmupFrames = 32

    static func run(arguments: [String]) -> Never {
        do {
            try execute(arguments: arguments)
            exit(EXIT_SUCCESS)
        } catch {
            FileHandle.standardError.write(Data("GPU benchmark failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func execute(arguments: [String]) throws {
        func option(_ name: String) -> String? {
            arguments.first { $0.hasPrefix("--\(name)=") }
                .map { String($0.dropFirst(name.count + 3)) }
        }
        let frames = Int(option("gpu-frames-per-pose") ?? "60") ?? 0
        let rounds = Int(option("gpu-rounds") ?? "2") ?? 0
        guard (12...2_000).contains(frames), (1...10).contains(rounds) else {
            throw BenchmarkError.invalid("Use --gpu-frames-per-pose=12...2000 and --gpu-rounds=1...10")
        }
        let selected = models.filter { model in
            option("gpu-model").map { $0 == model.rawValue } ?? true
        }
        guard !selected.isEmpty else { throw BenchmarkError.invalid("Unknown --gpu-model") }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw BenchmarkError.invalid("Metal device or command queue unavailable")
        }
        for count in [2, 4] where !device.supportsTextureSampleCount(count) {
            throw BenchmarkError.invalid("Device does not support \(count)× MSAA")
        }
        let output = URL(fileURLWithPath: option("gpu-output") ?? "/tmp/saum-gpu-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw BenchmarkError.invalid("Output path already exists: \(output.path)")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let thermalStart = ProcessInfo.processInfo.thermalState
        var samples: [Sample] = []
        print("GPU=\(device.name) pixels=\(width)x\(height) frames/pose=\(frames) rounds=\(rounds) out=\(output.path)")

        for round in 0..<rounds {
            let orderedModels = round.isMultiple(of: 2) ? selected : Array(selected.reversed())
            for model in orderedModels {
                let modelIndex = models.firstIndex(of: model) ?? 0
                let qualityOrder = (round + modelIndex).isMultiple(of: 2) ? [2, 4] : [4, 2]
                for msaa in qualityOrder {
                    try autoreleasepool {
                        let measureStartup = round == 0 && msaa == qualityOrder[0]
                        let loadStart = CACurrentMediaTime()
                        if measureStartup {
                            let template = AirPodsSceneKitBuilder.loadTemplate(for: model)
                            AirPodsSceneKitBuilder.cacheTemplate(template, for: model)
                        }
                        let cloneStart = CACurrentMediaTime()
                        let rig = AirPodsSceneKitBuilder.buildRig(for: model)
                        let cloneEnd = CACurrentMediaTime()
                        guard rig.usesBundledAsset else {
                            throw BenchmarkError.invalid("Model did not load bundled production asset: \(model.rawValue)")
                        }
                        let renderer = SCNRenderer(device: device, options: nil)
                        renderer.scene = rig.scene
                        renderer.autoenablesDefaultLighting = false
                        renderer.pointOfView = rig.scene.rootNode.childNodes(passingTest: { node, _ in node.camera != nil }).first
                        guard renderer.pointOfView != nil else { throw BenchmarkError.invalid("Missing production camera for \(model.rawValue)") }

                        let resolvedDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false
                        )
                        resolvedDescriptor.usage = [.renderTarget, .shaderRead]
                        resolvedDescriptor.storageMode = .shared
                        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false
                        )
                        colorDescriptor.textureType = .type2DMultisample
                        colorDescriptor.sampleCount = msaa
                        colorDescriptor.usage = .renderTarget
                        colorDescriptor.storageMode = .private
                        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: .depth32Float_stencil8, width: width, height: height, mipmapped: false
                        )
                        depthDescriptor.textureType = .type2DMultisample
                        depthDescriptor.sampleCount = msaa
                        depthDescriptor.usage = .renderTarget
                        depthDescriptor.storageMode = .private
                        guard let resolved = device.makeTexture(descriptor: resolvedDescriptor),
                              let color = device.makeTexture(descriptor: colorDescriptor),
                              let depth = device.makeTexture(descriptor: depthDescriptor) else {
                            throw BenchmarkError.invalid("Metal render-texture allocation failed")
                        }
                        let pass = MTLRenderPassDescriptor()
                        pass.colorAttachments[0].texture = color
                        pass.colorAttachments[0].resolveTexture = resolved
                        pass.colorAttachments[0].loadAction = .clear
                        pass.colorAttachments[0].storeAction = .multisampleResolve
                        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
                        pass.depthAttachment.texture = depth
                        pass.depthAttachment.loadAction = .clear
                        pass.depthAttachment.storeAction = .dontCare
                        pass.depthAttachment.clearDepth = 1
                        pass.stencilAttachment.texture = depth
                        pass.stencilAttachment.loadAction = .clear
                        pass.stencilAttachment.storeAction = .dontCare

                        var sceneTime = 0.0
                        @MainActor func render(pose: Int, index: Int, count: Int) throws -> Timing {
                            let started = CACurrentMediaTime()
                            SCNTransaction.begin()
                            SCNTransaction.animationDuration = 0
                            rig.applyPose(lidOpen: pose == 0 ? 0 : 1, leftLift: pose == 2 ? 1 : 0, rightLift: 0)
                            rig.pivotNode.eulerAngles = SCNVector3(0.14, -0.28 + Double(index) / Double(count) * .pi * 2, 0)
                            SCNTransaction.commit()
                            sceneTime += 7.2 / Double(count)
                            guard let commandBuffer = queue.makeCommandBuffer() else {
                                throw BenchmarkError.invalid("Could not create Metal command buffer")
                            }
                            commandBuffer.label = "\(model.rawValue)-\(msaa)x-\(poses[pose])-\(index)"
                            renderer.render(
                                atTime: sceneTime,
                                viewport: CGRect(x: 0, y: 0, width: width, height: height),
                                commandBuffer: commandBuffer,
                                passDescriptor: pass
                            )
                            let encoded = CACurrentMediaTime()
                            commandBuffer.commit()
                            commandBuffer.waitUntilCompleted()
                            let finished = CACurrentMediaTime()
                            let completed = commandBuffer.status == .completed
                            let statusCode = commandBuffer.status.rawValue
                            let commandError = commandBuffer.error?.localizedDescription
                            let gpuStart = commandBuffer.gpuStartTime
                            let gpuEnd = commandBuffer.gpuEndTime
                            guard completed, commandError == nil, gpuStart > 0, gpuEnd > gpuStart else {
                                throw BenchmarkError.invalid("Invalid GPU timestamp or failed command buffer: \(commandError ?? "status \(statusCode)")")
                            }
                            return Timing(
                                gpuMS: (gpuEnd - gpuStart) * 1_000,
                                cpuEncodeMS: (encoded - started) * 1_000,
                                wallMS: (finished - started) * 1_000
                            )
                        }

                        for index in 0..<warmupFrames {
                            let timing = try render(pose: index % poses.count, index: index, count: warmupFrames)
                            if measureStartup && index == 0 {
                                print(String(
                                    format: "STARTUP %@ msaa=%dx template=%.2fms clone=%.2fms firstEncode=%.2fms firstGPU=%.2fms firstWall=%.2fms",
                                    model.rawValue, msaa, (cloneStart - loadStart) * 1_000, (cloneEnd - cloneStart) * 1_000,
                                    timing.cpuEncodeMS, timing.gpuMS, timing.wallMS
                                ))
                            }
                        }
                        for pose in poses.indices {
                            for frame in 0..<frames {
                                let timing = try render(pose: pose, index: frame, count: frames)
                                samples.append(Sample(
                                    model: model.rawValue, msaa: msaa, round: round, pose: poses[pose], frame: frame,
                                    gpuMS: timing.gpuMS, cpuEncodeMS: timing.cpuEncodeMS, wallMS: timing.wallMS
                                ))
                                if round == 0 && msaa == qualityOrder[0] && frame == 0 {
                                    try verifyNonemptyRender(resolved, named: "\(model.rawValue)-\(poses[pose])", in: output)
                                }
                            }
                        }
                        renderer.scene = nil
                    }
                }
                let recent = samples.filter { $0.model == model.rawValue && $0.round == round }
                print(
                    "round=\(round + 1) model=\(model.rawValue) frames=\(recent.count) " +
                        "GPU-p95=\(String(format: "%.3f", Statistics(recent.map(\.gpuMS)).p95MS))ms " +
                        "thermal=\(ProcessInfo.processInfo.thermalState)"
                )
                fflush(stdout)
            }
        }

        let expected = selected.count * 2 * rounds * poses.count * frames
        guard samples.count == expected else {
            throw BenchmarkError.invalid("Incomplete run: expected \(expected) samples, got \(samples.count)")
        }
        let summaries = selected.flatMap { model in
            [2, 4].flatMap { msaa in
                poses.map { pose in
                    let group = samples.filter { $0.model == model.rawValue && $0.msaa == msaa && $0.pose == pose }
                    return Summary(
                        model: model.rawValue, msaa: msaa, pose: pose,
                        gpu: Statistics(group.map(\.gpuMS)),
                        cpuEncode: Statistics(group.map(\.cpuEncodeMS)),
                        wall: Statistics(group.map(\.wallMS)),
                        over60FPSBudget: group.filter { $0.gpuMS > 1_000.0 / 60 }.count,
                        over30FPSBudget: group.filter { $0.gpuMS > 1_000.0 / 30 }.count
                    )
                }
            }
        }
        let report = Report(
            date: ISO8601DateFormatter().string(from: Date()), device: device.name,
            os: ProcessInfo.processInfo.operatingSystemVersionString,
            resolutionPixels: "\(width)x\(height)", framesPerPosePerRound: frames, rounds: rounds,
            warmupFramesPerConfiguration: warmupFrames,
            thermalStateAtStart: String(describing: thermalStart),
            thermalStateAtEnd: String(describing: ProcessInfo.processInfo.thermalState),
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, sampleCount: samples.count,
            method: "Production SceneKit rig and bundled asset; closed/open/lifted poses; " +
                "360-degree yaw sweep; 2x and 4x MSAA; reused color/depth/resolve textures; " +
                "alternating model and MSAA order; GPU time is MTLCommandBuffer.gpuEndTime - " +
                "gpuStartTime after completion. Percentiles use nearest-rank.",
            limitations: "Offscreen and unpaced at 352x224 BGRA8 sRGB. Excludes SCNView/CAMetalLayer, " +
                "SwiftUI, WindowServer, presentation and display scheduling. Samples exclude asset load, " +
                "texture allocation and warmup. GPU timestamps are command-buffer execution elapsed " +
                "time, not active-cycle counters; may include queue scheduling/contention. Does not " +
                "establish watts, whole-system GPU utilization or displayed FPS. FPS cap changes work " +
                "per second, not per-frame execution time. Single-unit models do not have physically " +
                "distinct case-open poses.",
            summaries: summaries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("summary.json"))
        var csv = "model,msaa,round,pose,frame,gpu_ms,cpu_encode_ms,wall_ms\n"
        for sample in samples {
            csv += "\(sample.model),\(sample.msaa),\(sample.round),\(sample.pose),\(sample.frame),\(sample.gpuMS),\(sample.cpuEncodeMS),\(sample.wallMS)\n"
        }
        try csv.write(to: output.appendingPathComponent("samples.csv"), atomically: true, encoding: .utf8)
        print("COMPLETE samples=\(samples.count) path=\(output.path)")
    }

    private static func verifyNonemptyRender(_ texture: MTLTexture, named name: String, in directory: URL) throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            texture.getBytes(
                buffer.baseAddress!, bytesPerRow: width * 4,
                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0
            )
        }
        let nonzeroAlphaPixels = stride(from: 3, to: bytes.count, by: 4).filter { bytes[$0] > 16 }.count
        guard nonzeroAlphaPixels > 100 else {
            throw BenchmarkError.invalid("Rendered output is blank for \(name)")
        }
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw BenchmarkError.invalid("Could not encode verification image for \(name)")
        }
        try png.write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
