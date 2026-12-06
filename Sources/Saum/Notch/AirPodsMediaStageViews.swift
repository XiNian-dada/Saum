import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import SaumCore

struct AirPodsAlphaVideoView: NSViewRepresentable {
    let url: URL
    let paused: Bool
    let alignToFront: Bool
    let progressStore: AirPodsMorphProgressStore
    let onAlignedToFront: () -> Void

    @MainActor
    static let posterCache: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        cache.countLimit = 2
        cache.totalCostLimit = 6 * 1024 * 1024
        return cache
    }()

    final class PlayerHostView: NSView {
        let posterLayer = CALayer()
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.isOpaque = false

            posterLayer.contentsGravity = .resizeAspect
            posterLayer.backgroundColor = NSColor.clear.cgColor
            posterLayer.isOpaque = false
            layer?.addSublayer(posterLayer)

            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = NSColor.clear.cgColor
            playerLayer.isOpaque = false
            layer?.addSublayer(playerLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            posterLayer.frame = bounds
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }

    @MainActor
    final class Coordinator {
        var queuePlayer: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var currentURL: URL?
        var readyObservation: NSKeyValueObservation?
        var posterTask: Task<Void, Never>?
        var durationTask: Task<Void, Never>?
        var assetDuration: Double = 4.0
        var alignTimer: Timer?
        var alignLastTime: Double = 0
        var alignTraveled: Double = 0
        var isAligningToFront = false
        var hasAlignedToFront = false
        weak var progressStore: AirPodsMorphProgressStore?
        var onAlignedToFront: (() -> Void)?

        func resetAlignment() {
            alignTimer?.invalidate()
            alignTimer = nil
            alignLastTime = 0
            alignTraveled = 0
            isAligningToFront = false
            hasAlignedToFront = false
        }

        func beginFrontAlignment() {
            guard !isAligningToFront, !hasAlignedToFront else { return }
            guard let player = queuePlayer else {
                progressStore?.frontProgress = 1.0
                hasAlignedToFront = true
                onAlignedToFront?()
                return
            }

            isAligningToFront = true
            let itemDuration = player.currentItem?.duration.seconds
            let dur = itemDuration.flatMap { ($0.isFinite && $0 > 0.2) ? $0 : nil } ?? assetDuration
            let startTime = player.currentTime().seconds
            guard startTime.isFinite else {
                player.pause()
                progressStore?.frontProgress = 1.0
                isAligningToFront = false
                hasAlignedToFront = true
                onAlignedToFront?()
                return
            }

            let frontTime = AirPodsTurntableAlignment.defaultFrontFraction * dur
            let delta = AirPodsTurntableAlignment.signedTimeDelta(from: startTime, duration: dur)
            if abs(delta) <= 0.016 {
                player.pause()
                progressStore?.frontProgress = 1.0
                isAligningToFront = false
                hasAlignedToFront = true
                onAlignedToFront?()
                return
            }

            let direction: Double = delta >= 0 ? 1.0 : -1.0
            let totalDistance = abs(delta)
            let plannedDuration = AirPodsTurntableAlignment.turnDuration(forNormalizedDistance: totalDistance / dur)
            let startInstant = ContinuousClock.now
            alignLastTime = startTime
            alignTraveled = 0

            let initialRate = AirPodsTurntableAlignment.easedPlaybackRate(
                remainingDistance: totalDistance,
                totalDistance: totalDistance,
                elapsed: 0,
                plannedDuration: plannedDuration,
                direction: direction
            )
            player.rate = Float(initialRate)

            let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isAligningToFront, let player = self.queuePlayer else {
                        self?.alignTimer?.invalidate()
                        self?.alignTimer = nil
                        return
                    }
                    let nowTime = player.currentTime().seconds
                    guard nowTime.isFinite else { return }
                    var dt = nowTime - self.alignLastTime
                    if dt < -dur * 0.5 {
                        dt += dur
                    } else if dt > dur * 0.5 {
                        dt -= dur
                    }
                    self.alignLastTime = nowTime
                    self.alignTraveled += dt * direction
                    let remaining = totalDistance - self.alignTraveled
                    self.progressStore?.frontProgress = min(1.0, max(0.0, self.alignTraveled / max(0.001, totalDistance)))
                    let elapsedDur = startInstant.duration(to: .now)
                    let elapsed = Double(elapsedDur.components.seconds)
                        + Double(elapsedDur.components.attoseconds) / 1e18

                    let nextRate = AirPodsTurntableAlignment.easedPlaybackRate(
                        remainingDistance: remaining,
                        totalDistance: totalDistance,
                        elapsed: elapsed,
                        plannedDuration: plannedDuration,
                        direction: direction
                    )

                    if nextRate == 0 {
                        self.alignTimer?.invalidate()
                        self.alignTimer = nil
                        player.pause()
                        self.progressStore?.frontProgress = 1.0
                        self.isAligningToFront = false
                        self.hasAlignedToFront = true
                        let residual = AirPodsTurntableAlignment.signedTimeDelta(from: nowTime, duration: dur)
                        if abs(residual) > 0.025 {
                            let targetCMTime = CMTime(seconds: frontTime, preferredTimescale: 600)
                            player.seek(to: targetCMTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                                Task { @MainActor [weak self] in
                                    self?.onAlignedToFront?()
                                }
                            }
                        } else {
                            self.onAlignedToFront?()
                        }
                    } else if abs(Float(nextRate) - player.rate) > 0.04 {
                        player.rate = Float(nextRate)
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            alignTimer = timer
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PlayerHostView {
        let host = PlayerHostView(frame: .zero)
        context.coordinator.progressStore = progressStore
        context.coordinator.onAlignedToFront = onAlignedToFront
        configure(host: host, coordinator: context.coordinator)
        return host
    }

    func updateNSView(_ nsView: PlayerHostView, context: Context) {
        context.coordinator.progressStore = progressStore
        context.coordinator.onAlignedToFront = onAlignedToFront
        if context.coordinator.currentURL != url {
            configure(host: nsView, coordinator: context.coordinator)
        }
        if paused {
            context.coordinator.resetAlignment()
            context.coordinator.queuePlayer?.pause()
        } else if alignToFront {
            if !context.coordinator.isAligningToFront && !context.coordinator.hasAlignedToFront {
                context.coordinator.beginFrontAlignment()
            }
        } else {
            if context.coordinator.isAligningToFront || context.coordinator.hasAlignedToFront {
                context.coordinator.resetAlignment()
                context.coordinator.queuePlayer?.rate = 1.0
                context.coordinator.queuePlayer?.play()
            } else if context.coordinator.queuePlayer?.rate == 0 {
                context.coordinator.queuePlayer?.play()
            }
        }
    }

    static func dismantleNSView(_ nsView: PlayerHostView, coordinator: Coordinator) {
        coordinator.resetAlignment()
        coordinator.onAlignedToFront = nil
        coordinator.readyObservation?.invalidate()
        coordinator.readyObservation = nil
        coordinator.posterTask?.cancel()
        coordinator.posterTask = nil
        coordinator.durationTask?.cancel()
        coordinator.durationTask = nil
        coordinator.queuePlayer?.pause()
        coordinator.looper?.disableLooping()
        coordinator.looper = nil
        coordinator.queuePlayer?.removeAllItems()
        coordinator.queuePlayer = nil
        coordinator.currentURL = nil
        nsView.posterLayer.contents = nil
        nsView.posterLayer.removeFromSuperlayer()
        nsView.playerLayer.player = nil
        nsView.playerLayer.removeFromSuperlayer()
    }

    func configure(host: PlayerHostView, coordinator: Coordinator) {
        coordinator.resetAlignment()
        coordinator.readyObservation?.invalidate()
        coordinator.readyObservation = nil
        coordinator.posterTask?.cancel()
        coordinator.posterTask = nil
        coordinator.durationTask?.cancel()
        coordinator.durationTask = nil
        coordinator.assetDuration = 4.0
        coordinator.queuePlayer?.pause()
        coordinator.looper?.disableLooping()
        coordinator.queuePlayer?.removeAllItems()

        host.posterLayer.isHidden = false
        let targetURL = url
        if let cached = Self.posterCache.object(forKey: targetURL as NSURL) {
            host.posterLayer.contents = cached
        } else {
            host.posterLayer.contents = nil
            coordinator.posterTask = Task { @MainActor [weak host] in
                let asset = AVURLAsset(url: targetURL)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 720, height: 540)
                guard let image = try? await generator.image(at: .zero).image,
                      !Task.isCancelled else { return }
                let cost = image.bytesPerRow * image.height
                Self.posterCache.setObject(image, forKey: targetURL as NSURL, cost: cost)
                guard let host else { return }
                host.posterLayer.contents = image
                host.posterLayer.isHidden = host.playerLayer.isReadyForDisplay
            }
        }

        coordinator.durationTask = Task { @MainActor in
            let asset = AVURLAsset(url: targetURL)
            if let duration = try? await asset.load(.duration),
               !Task.isCancelled,
               duration.seconds.isFinite,
               duration.seconds > 0.2 {
                coordinator.assetDuration = duration.seconds
            }
        }

        let item = AVPlayerItem(url: url)
        let queue = AVQueuePlayer(playerItem: item)
        queue.isMuted = true
        queue.actionAtItemEnd = .none
        queue.preventsDisplaySleepDuringVideoPlayback = false
        let looper = AVPlayerLooper(player: queue, templateItem: item)

        coordinator.readyObservation = host.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
            let signaledReady = change.newValue ?? false
            Task { @MainActor [weak host] in
                guard let host else { return }
                host.posterLayer.isHidden = host.playerLayer.isReadyForDisplay || signaledReady
            }
        }

        host.playerLayer.player = queue
        coordinator.queuePlayer = queue
        coordinator.looper = looper
        coordinator.currentURL = url
        if !paused && !alignToFront {
            queue.play()
        }
    }
}

/// Optional native `SceneKit` `.usdz` 3D turntable host for user-supplied Apple/CC AirPods `.usdz` models.
/// Smoothly rotates to `yaw == 0°` when `alignToFront` activates, and tears down its scene on dismantle.
struct AirPodsUSDZStageView: NSViewRepresentable {
    let url: URL
    let reduceMotion: Bool
    let alignToFront: Bool
    let progressStore: AirPodsMorphProgressStore
    let onAlignedToFront: () -> Void

    @MainActor
    final class Coordinator {
        var currentURL: URL?
        var pivotNode: SCNNode?
        var isAligningToFront = false
        var hasAlignedToFront = false
        weak var progressStore: AirPodsMorphProgressStore?
        var onAlignedToFront: (() -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = .clear
        view.allowsCameraControl = false
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        context.coordinator.progressStore = progressStore
        context.coordinator.onAlignedToFront = onAlignedToFront
        loadModel(into: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        let coord = context.coordinator
        coord.progressStore = progressStore
        coord.onAlignedToFront = onAlignedToFront
        if coord.currentURL != url {
            loadModel(into: nsView, coordinator: coord)
        }
        nsView.isPlaying = !reduceMotion
        if reduceMotion {
            coord.isAligningToFront = false
            coord.hasAlignedToFront = false
            coord.pivotNode?.removeAllActions()
            return
        }
        if alignToFront {
            guard !coord.isAligningToFront && !coord.hasAlignedToFront else { return }
            coord.isAligningToFront = true
            guard let pivot = coord.pivotNode else {
                coord.progressStore?.frontProgress = 1.0
                coord.isAligningToFront = false
                coord.hasAlignedToFront = true
                onAlignedToFront()
                return
            }
            let liveYaw = Double(pivot.presentation.eulerAngles.y)
            pivot.removeAction(forKey: "turntable")
            pivot.removeAction(forKey: "alignToFront")
            pivot.eulerAngles.y = CGFloat(liveYaw)
            let delta = AirPodsTurntableAlignment.signedYawDelta(from: liveYaw)
            if abs(delta) <= 0.015 {
                pivot.eulerAngles.y = 0
                coord.progressStore?.frontProgress = 1.0
                coord.isAligningToFront = false
                coord.hasAlignedToFront = true
                onAlignedToFront()
            } else {
                let turnDuration = AirPodsTurntableAlignment.turnDuration(forNormalizedDistance: abs(delta) / (2.0 * .pi))
                let rotate = SCNAction.rotateBy(x: 0, y: CGFloat(delta), z: 0, duration: turnDuration)
                rotate.timingMode = .easeOut
                let track = SCNAction.customAction(duration: turnDuration) { _, elapsedTime in
                    let u = min(1.0, max(0.0, Double(elapsedTime) / max(0.001, turnDuration)))
                    let p = 1.0 - pow(1.0 - u, 2.2)
                    Task { @MainActor [weak coord] in
                        coord?.progressStore?.frontProgress = p
                    }
                }
                pivot.runAction(SCNAction.group([rotate, track]), forKey: "alignToFront") {
                    Task { @MainActor [weak coord] in
                        guard let coord, coord.isAligningToFront else { return }
                        coord.pivotNode?.eulerAngles.y = 0
                        coord.progressStore?.frontProgress = 1.0
                        coord.isAligningToFront = false
                        coord.hasAlignedToFront = true
                        coord.onAlignedToFront?()
                    }
                }
            }
        } else {
            if coord.isAligningToFront || coord.hasAlignedToFront {
                coord.isAligningToFront = false
                coord.hasAlignedToFront = false
                coord.pivotNode?.removeAction(forKey: "alignToFront")
            }
            if coord.pivotNode?.action(forKey: "turntable") == nil {
                let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 7.5))
                coord.pivotNode?.runAction(spin, forKey: "turntable")
            }
        }
    }

    static func dismantleNSView(_ nsView: SCNView, coordinator: Coordinator) {
        coordinator.isAligningToFront = false
        coordinator.hasAlignedToFront = false
        coordinator.onAlignedToFront = nil
        coordinator.pivotNode?.removeAllActions()
        coordinator.pivotNode = nil
        coordinator.currentURL = nil
        nsView.stop(nil)
        nsView.scene = nil
    }

    func loadModel(into view: SCNView, coordinator: Coordinator) {
        let scene = SCNScene()
        coordinator.currentURL = url

        guard let loaded = try? SCNScene(url: url, options: [.checkConsistency: false]) else {
            view.scene = nil
            return
        }

        let modelContainer = SCNNode()
        for child in loaded.rootNode.childNodes {
            modelContainer.addChildNode(child)
        }

        // Normalize bounding sphere into a predictable studio stage frame.
        let (minV, maxV) = modelContainer.boundingBox
        let cx = (minV.x + maxV.x) * 0.5
        let cy = (minV.y + maxV.y) * 0.5
        let cz = (minV.z + maxV.z) * 0.5
        let maxDim = max(0.001, max(maxV.x - minV.x, max(maxV.y - minV.y, maxV.z - minV.z)))
        let scale = CGFloat(2.1 / maxDim)
        modelContainer.position = SCNVector3(-cx, -cy, -cz)

        let pivot = SCNNode()
        pivot.scale = SCNVector3(scale, scale, scale)
        pivot.eulerAngles = SCNVector3(0.14, -0.35, 0)
        pivot.addChildNode(modelContainer)
        scene.rootNode.addChildNode(pivot)
        coordinator.pivotNode = pivot

        // Soft three-point studio lighting tailored for pure-black Notch Island contrast.
        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .omni
        keyLight.light?.intensity = 1100
        keyLight.position = SCNVector3(2.8, 3.2, 4.2)
        scene.rootNode.addChildNode(keyLight)

        let rimLight = SCNNode()
        rimLight.light = SCNLight()
        rimLight.light?.type = .omni
        rimLight.light?.intensity = 650
        rimLight.light?.color = NSColor(srgbRed: 0.86, green: 0.92, blue: 1.0, alpha: 1)
        rimLight.position = SCNVector3(-3.0, 2.0, -2.5)
        scene.rootNode.addChildNode(rimLight)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 340
        scene.rootNode.addChildNode(ambient)

        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 34
        cameraNode.position = SCNVector3(0, 0.12, 4.6)
        scene.rootNode.addChildNode(cameraNode)
        view.pointOfView = cameraNode

        if !reduceMotion {
            let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 7.5))
            pivot.runAction(spin, forKey: "turntable")
        }

        view.scene = scene
        view.isPlaying = !reduceMotion
    }
}
