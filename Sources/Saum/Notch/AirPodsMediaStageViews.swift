import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import SaumCore

/// Architecture: isolates alpha-video and optional USDZ renderers behind dismantle-safe AppKit stage hosts.
/// Invariant: video front alignment is callback-driven. USDZ turntable yaw zero is the handoff-facing orientation.
/// Troubleshooting: for a missing frame or stalled turn, check media readiness, stage teardown, and the active action key.
struct AirPodsAlphaVideoView: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    let url: URL
    let paused: Bool
    var reduceMotion = false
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
        var showsStaticPoster = false

        func updateLayerVisibility() {
            playerLayer.isHidden = showsStaticPoster
            posterLayer.isHidden = !showsStaticPoster && playerLayer.isReadyForDisplay
        }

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
        var alignmentToken = UUID()
        weak var progressStore: AirPodsMorphProgressStore?
        var onAlignedToFront: (() -> Void)?

        func finishFrontAlignment() {
            guard !hasAlignedToFront else { return }
            alignTimer?.invalidate()
            alignTimer = nil
            progressStore?.frontProgress = 1.0
            isAligningToFront = false
            hasAlignedToFront = true
            let token = alignmentToken
            Task { @MainActor [weak self] in
                guard let self, self.alignmentToken == token else { return }
                self.onAlignedToFront?()
            }
        }

        func resetAlignment() {
            alignmentToken = UUID()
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
                finishFrontAlignment()
                return
            }

            isAligningToFront = true
            let itemDuration = player.currentItem?.duration.seconds
            let dur = itemDuration.flatMap { ($0.isFinite && $0 > 0.2) ? $0 : nil } ?? assetDuration
            let startTime = player.currentTime().seconds
            guard startTime.isFinite else {
                player.pause()
                finishFrontAlignment()
                return
            }

            let frontTime = AirPodsTurntableAlignment.defaultFrontFraction * dur
            let delta = AirPodsTurntableAlignment.signedTimeDelta(from: startTime, duration: dur)
            if abs(delta) <= 0.016 {
                player.pause()
                finishFrontAlignment()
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

            let token = alignmentToken
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.alignmentToken == token, self.isAligningToFront, let player = self.queuePlayer else { return }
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
                        let residual = AirPodsTurntableAlignment.signedTimeDelta(from: nowTime, duration: dur)
                        if abs(residual) > 0.025 {
                            let targetCMTime = CMTime(seconds: frontTime, preferredTimescale: 600)
                            player.seek(to: targetCMTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                                Task { @MainActor [weak self] in
                                    guard let self, self.alignmentToken == token else { return }
                                    self.finishFrontAlignment()
                                }
                            }
                        } else {
                            self.finishFrontAlignment()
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
        AirPodsSceneKitBuilder.mountStage(host)
        updateNSView(host, context: context)
        return host
    }

    func updateNSView(_ nsView: PlayerHostView, context: Context) {
        let coordinator = context.coordinator
        coordinator.progressStore = progressStore
        coordinator.onAlignedToFront = onAlignedToFront
        nsView.showsStaticPoster = reduceMotion || accessibilityReduceMotion
        if coordinator.currentURL != url {
            configure(host: nsView, coordinator: coordinator)
        }
        nsView.updateLayerVisibility()
        if nsView.showsStaticPoster {
            coordinator.queuePlayer?.pause()
            if alignToFront || coordinator.isAligningToFront {
                coordinator.finishFrontAlignment()
            }
        } else if paused {
            coordinator.resetAlignment()
            coordinator.queuePlayer?.pause()
        } else if alignToFront {
            coordinator.beginFrontAlignment()
        } else {
            if coordinator.isAligningToFront || coordinator.hasAlignedToFront {
                coordinator.resetAlignment()
                coordinator.queuePlayer?.play()
            } else if coordinator.queuePlayer?.rate == 0 {
                coordinator.queuePlayer?.play()
            }
        }
    }

    static func dismantleNSView(_ nsView: PlayerHostView, coordinator: Coordinator) {
        AirPodsSceneKitBuilder.unmountStage(nsView)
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

        let targetURL = url
        if let cached = Self.posterCache.object(forKey: targetURL as NSURL) {
            host.posterLayer.contents = cached
        } else {
            host.posterLayer.contents = nil
            coordinator.posterTask = Task { @MainActor [weak host, weak coordinator] in
                let asset = AVURLAsset(url: targetURL)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 720, height: 540)
                guard let image = try? await generator.image(at: .zero).image,
                      !Task.isCancelled, coordinator?.currentURL == targetURL, let host else { return }
                let cost = image.bytesPerRow * image.height
                Self.posterCache.setObject(image, forKey: targetURL as NSURL, cost: cost)
                host.posterLayer.contents = image
                host.updateLayerVisibility()
            }
        }

        coordinator.durationTask = Task { @MainActor [weak coordinator] in
            let asset = AVURLAsset(url: targetURL)
            if let duration = try? await asset.load(.duration),
               !Task.isCancelled,
               duration.seconds.isFinite,
               duration.seconds > 0.2 {
                coordinator?.assetDuration = duration.seconds
            }
        }

        let item = AVPlayerItem(url: url)
        let queue = AVQueuePlayer(playerItem: item)
        queue.isMuted = true
        queue.actionAtItemEnd = .none
        queue.preventsDisplaySleepDuringVideoPlayback = false
        let looper = AVPlayerLooper(player: queue, templateItem: item)

        coordinator.readyObservation = host.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, _ in
            Task { @MainActor [weak host, weak coordinator] in
                guard coordinator?.currentURL == targetURL else { return }
                host?.updateLayerVisibility()
            }
        }

        host.playerLayer.player = queue
        coordinator.queuePlayer = queue
        coordinator.looper = looper
        coordinator.currentURL = url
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
        var loadGeneration = UUID()
        var loadTask: Task<Void, Never>?
        var pivotNode: SCNNode?
        var reduceMotion = false
        var alignToFront = false
        var alignmentToken: UUID?
        private(set) var hasAlignedToFront = false
        weak var progressStore: AirPodsMorphProgressStore?
        var onAlignedToFront: (() -> Void)?

        func updatePlayback(in view: SCNView, finishPendingAlignment: Bool = false) {
            if reduceMotion {
                let needsFrontFrame = view.isPlaying || (pivotNode?.eulerAngles.y ?? 0) != 0
                pivotNode?.removeAllActions()
                pivotNode?.eulerAngles.y = 0
                view.isPlaying = false
                if needsFrontFrame { view.needsDisplay = true }
                // The parent also clears alignToFront when Reduce Motion turns on.
                if alignToFront || alignmentToken != nil || finishPendingAlignment { finishFrontAlignment(in: view) }
            } else if alignToFront {
                guard alignmentToken == nil, !hasAlignedToFront, loadTask == nil else { return }
                beginFrontAlignment(in: view)
            } else {
                alignmentToken = nil
                hasAlignedToFront = false
                guard let pivot = pivotNode else { return }
                pivot.removeAction(forKey: "alignToFront")
                view.isPlaying = true
                if pivot.action(forKey: "turntable") == nil {
                    let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 7.5))
                    pivot.runAction(spin, forKey: "turntable")
                }
            }
        }

        private func beginFrontAlignment(in view: SCNView) {
            guard let pivot = pivotNode else {
                finishFrontAlignment(in: view)
                return
            }
            let liveYaw = Double(view.isPlaying ? pivot.presentation.eulerAngles.y : pivot.eulerAngles.y)
            pivot.removeAction(forKey: "turntable")
            pivot.eulerAngles.y = CGFloat(liveYaw)
            let delta = AirPodsTurntableAlignment.signedYawDelta(from: liveYaw)
            guard abs(delta) > 0.015 else {
                finishFrontAlignment(in: view)
                return
            }
            let token = UUID()
            alignmentToken = token
            progressStore?.frontProgress = 0
            view.isPlaying = true
            let duration = AirPodsTurntableAlignment.turnDuration(forNormalizedDistance: abs(delta) / (2.0 * .pi))
            let rotate = SCNAction.rotateBy(x: 0, y: CGFloat(delta), z: 0, duration: duration)
            rotate.timingMode = .easeOut
            let track = SCNAction.customAction(duration: duration) { [weak self] _, elapsedTime in
                let fraction = min(1.0, max(0.0, Double(elapsedTime) / max(0.001, duration)))
                let progress = 1.0 - pow(1.0 - fraction, 2.2)
                Task { @MainActor [weak self] in
                    guard let self, self.alignmentToken == token else { return }
                    self.progressStore?.frontProgress = progress
                }
            }
            pivot.runAction(SCNAction.group([rotate, track]), forKey: "alignToFront") { [weak self, weak view] in
                Task { @MainActor [weak self, weak view] in
                    guard let self, let view, self.alignmentToken == token else { return }
                    self.finishFrontAlignment(in: view)
                }
            }
        }

        private func finishFrontAlignment(in view: SCNView) {
            guard !hasAlignedToFront else { return }
            alignmentToken = nil
            hasAlignedToFront = true
            pivotNode?.removeAction(forKey: "alignToFront")
            pivotNode?.eulerAngles.y = 0
            progressStore?.frontProgress = 1.0
            view.isPlaying = false
            view.needsDisplay = true
            let generation = loadGeneration
            Task { @MainActor [weak self] in
                // Resuming the turntable can rearm alignment before this completed turn is delivered.
                guard let self, self.loadGeneration == generation else { return }
                self.onAlignedToFront?()
            }
        }

        func resetStage(in view: SCNView) {
            loadGeneration = UUID()
            loadTask?.cancel()
            loadTask = nil
            alignmentToken = nil
            hasAlignedToFront = false
            pivotNode?.removeAllActions()
            pivotNode = nil
            currentURL = nil
            view.isPlaying = false
            view.pointOfView = nil
            view.scene = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        AirPodsSceneKitBuilder.mountStage(view)
        view.backgroundColor = .clear
        view.allowsCameraControl = false
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.preferredFramesPerSecond = 60
        view.rendersContinuously = false
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        coordinator.progressStore = progressStore
        coordinator.onAlignedToFront = onAlignedToFront
        let finishPendingAlignment = reduceMotion && coordinator.alignToFront && !coordinator.hasAlignedToFront
        coordinator.reduceMotion = reduceMotion
        coordinator.alignToFront = alignToFront
        if coordinator.currentURL != url {
            loadModel(into: view, coordinator: coordinator)
        }
        coordinator.updatePlayback(in: view, finishPendingAlignment: finishPendingAlignment)
    }

    static func dismantleNSView(_ view: SCNView, coordinator: Coordinator) {
        coordinator.onAlignedToFront = nil
        coordinator.resetStage(in: view)
        AirPodsSceneKitBuilder.unmountStage(view)
    }

    private func loadModel(into view: SCNView, coordinator: Coordinator) {
        coordinator.resetStage(in: view)
        let targetURL = url
        let generation = coordinator.loadGeneration
        coordinator.currentURL = targetURL
        coordinator.loadTask = Task { @MainActor [weak coordinator, weak view] in
            let stage = await AirPodsSceneKitBuilder.prepareUSDZStage(at: targetURL)
            guard !Task.isCancelled, let coordinator, let view,
                  coordinator.loadGeneration == generation, coordinator.currentURL == targetURL else { return }
            coordinator.loadTask = nil
            if let stage {
                // The worker transfers a detached graph before it reaches SCNView.
                view.scene = stage.scene
                view.pointOfView = stage.camera
                coordinator.pivotNode = stage.pivot
            }
            coordinator.updatePlayback(in: view)
        }
    }
}
