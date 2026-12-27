import AppKit
import AVFoundation
import Metal
import SceneKit
import SwiftUI
import SaumCore

/// Architecture: hosts a cached SceneKit rig while its main-actor coordinator owns pose, alignment, and load generations.
/// Invariant: the pivot stays at the showcase turntable origin. Front alignment settles to yaw zero before live pose updates.
/// Troubleshooting: for an empty stage, inspect template generation, cancellation, and required modelRoot node names first.
struct AirPodsLive3DStageView: NSViewRepresentable {
    @MainActor private static let sharedMetalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()

    let model: AirPodsModel
    let targetPose: AirPodsCasePose
    let reduceMotion: Bool
    let alignToFront: Bool
    let progressStore: AirPodsMorphProgressStore
    let onAlignedToFront: () -> Void

    @MainActor
    final class Coordinator {
        var currentModel: AirPodsModel?
        var pendingModel: AirPodsModel?
        var rig: AirPods3DSceneRig?
        weak var sceneView: SCNView?
        weak var progressStore: AirPodsMorphProgressStore?
        var onAlignedToFront: (() -> Void)?
        var latestTargetPose = AirPodsCasePose(lidOpen: false, leftLifted: false, rightLifted: false)
        var latestReduceMotion = false
        var latestAlignToFront = false
        var loadGeneration = 0
        var loadTask: Task<Void, Never>?

        var poseTimer: Timer?
        var alignTimer: Timer?

        var displayedLidOpen: CGFloat = 0
        var displayedLeftLift: CGFloat = 0
        var displayedRightLift: CGFloat = 0

        var startLidOpen: CGFloat = 0
        var startLeftLift: CGFloat = 0
        var startRightLift: CGFloat = 0

        var goalLidOpen: CGFloat = 0
        var goalLeftLift: CGFloat = 0
        var goalRightLift: CGFloat = 0

        var poseStartInstant: ContinuousClock.Instant?
        var poseDuration: Double = 0.52

        var isAligningToFront = false
        var hasAlignedToFront = false
        var alignmentToken = UUID()
        var turnComplete = false
        var poseComplete = false
        var isOpening = false
        var hasStartedLift = false
        var hasMidFlightPoseRetarget = false
        var retargetStartInstant: ContinuousClock.Instant?
        var retargetDuration: Double = 0.36

        private func interpolatePose(progress: Double) {
            let lerp = { (a: CGFloat, b: CGFloat) -> CGFloat in a + (b - a) * CGFloat(progress) }
            displayedLidOpen = lerp(startLidOpen, goalLidOpen)
            displayedLeftLift = lerp(startLeftLift, goalLeftLift)
            displayedRightLift = lerp(startRightLift, goalRightLift)
        }

        func stopTimers() {
            poseTimer?.invalidate()
            poseTimer = nil
            alignTimer?.invalidate()
            alignTimer = nil
        }

        func invalidateAlignment() {
            alignmentToken = UUID()
            isAligningToFront = false
            alignTimer?.invalidate()
            alignTimer = nil
        }

        func finishAlignment(token: UUID? = nil, generation: Int? = nil) {
            guard (token == nil || token == alignmentToken),
                  (generation == nil || generation == loadGeneration),
                  latestAlignToFront,
                  !hasAlignedToFront else { return }

            stopTimers()
            turnComplete = true
            poseComplete = true
            isAligningToFront = false
            hasAlignedToFront = true
            applyImmediatePose(
                lidOpen: goalLidOpen, leftLift: goalLeftLift, rightLift: goalRightLift,
                pivotAngles: SCNVector3Zero
            )
            progressStore?.frontProgress = 1.0
            progressStore?.poseProgress = 1.0
            sceneView?.isPlaying = false
            onAlignedToFront?()
        }

        private func applyImmediatePose(
            lidOpen: CGFloat, leftLift: CGFloat, rightLift: CGFloat, pivotAngles: SCNVector3? = nil
        ) {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            if let pivotAngles { rig?.pivotNode.eulerAngles = pivotAngles }
            rig?.applyPose(lidOpen: lidOpen, leftLift: leftLift, rightLift: rightLift)
            SCNTransaction.commit()
        }

        func snapPose(lidOpen: CGFloat, leftLift: CGFloat, rightLift: CGFloat) {
            displayedLidOpen = lidOpen
            displayedLeftLift = leftLift
            displayedRightLift = rightLift
            startLidOpen = lidOpen
            startLeftLift = leftLift
            startRightLift = rightLift
            goalLidOpen = lidOpen
            goalLeftLift = leftLift
            goalRightLift = rightLift
            applyImmediatePose(lidOpen: lidOpen, leftLift: leftLift, rightLift: rightLift)
        }

        func animateOpenPose(to goal: AirPodsCasePose, duration: Double) {
            let nextLid: CGFloat = goal.lidOpen ? 1 : 0
            let nextLeft: CGFloat = goal.leftLifted ? 1 : 0
            let nextRight: CGFloat = goal.rightLifted ? 1 : 0
            if poseTimer != nil,
               abs(goalLidOpen - nextLid) < 0.001,
               abs(goalLeftLift - nextLeft) < 0.001,
               abs(goalRightLift - nextRight) < 0.001 {
                return
            }
            if poseTimer == nil,
               abs(displayedLidOpen - nextLid) < 0.001,
               abs(displayedLeftLift - nextLeft) < 0.001,
               abs(displayedRightLift - nextRight) < 0.001 {
                return
            }

            startLidOpen = displayedLidOpen
            startLeftLift = displayedLeftLift
            startRightLift = displayedRightLift
            goalLidOpen = nextLid
            goalLeftLift = nextLeft
            goalRightLift = nextRight
            poseStartInstant = .now
            poseDuration = duration

            guard poseTimer == nil else { return }
            sceneView?.isPlaying = true
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let start = self.poseStartInstant else { return }
                    let dur = start.duration(to: .now)
                    let elapsed = Double(dur.components.seconds) + Double(dur.components.attoseconds) / 1e18
                    let u = min(1.0, max(0.0, elapsed / max(0.05, self.poseDuration)))
                    let ease = 1.0 - pow(1.0 - u, 3.0)
                    self.interpolatePose(progress: ease)

                    self.applyImmediatePose(
                        lidOpen: self.displayedLidOpen, leftLift: self.displayedLeftLift, rightLift: self.displayedRightLift
                    )

                    if u >= 1.0 {
                        self.poseTimer?.invalidate()
                        self.poseTimer = nil
                        if self.hasAlignedToFront {
                            self.sceneView?.isPlaying = false
                        }
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            poseTimer = timer
        }

        func updateTargetPoseMidFlight(_ goal: AirPodsCasePose) {
            let nextLid: CGFloat = goal.lidOpen ? 1 : 0
            let nextLeft: CGFloat = goal.leftLifted ? 1 : 0
            let nextRight: CGFloat = goal.rightLifted ? 1 : 0
            guard abs(goalLidOpen - nextLid) > 0.001
                || abs(goalLeftLift - nextLeft) > 0.001
                || abs(goalRightLift - nextRight) > 0.001 else {
                return
            }
            goalLidOpen = nextLid
            goalLeftLift = nextLeft
            goalRightLift = nextRight
            if hasStartedLift {
                startLidOpen = displayedLidOpen
                startLeftLift = displayedLeftLift
                startRightLift = displayedRightLift
                hasMidFlightPoseRetarget = true
                retargetStartInstant = .now
                retargetDuration = 0.36
                poseComplete = false
                progressStore?.poseProgress = 0
            }
        }

        func beginFrontAlignment(with goal: AirPodsCasePose) {
            guard !isAligningToFront, !hasAlignedToFront else { return }
            poseTimer?.invalidate()
            poseTimer = nil
            alignTimer?.invalidate()
            alignTimer = nil

            isAligningToFront = true
            alignmentToken = UUID()
            let token = alignmentToken
            let alignmentGeneration = loadGeneration
            turnComplete = false
            poseComplete = false
            hasStartedLift = false
            hasMidFlightPoseRetarget = false
            retargetStartInstant = nil

            guard let pivot = rig?.pivotNode else {
                progressStore?.frontProgress = 1.0
                progressStore?.poseProgress = 1.0
                finishAlignment(token: token, generation: alignmentGeneration)
                return
            }

            let liveYaw = Double(pivot.presentation.eulerAngles.y)
            let livePitch = Double(pivot.presentation.eulerAngles.x)
            pivot.removeAction(forKey: "turntable")
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            pivot.eulerAngles = SCNVector3(Float(livePitch), Float(liveYaw), 0)
            SCNTransaction.commit()

            let yawDelta = AirPodsTurntableAlignment.signedYawDelta(from: liveYaw)
            let turnDuration = abs(yawDelta) <= 0.015 && abs(livePitch) <= 0.015
                ? 0.0
                : AirPodsTurntableAlignment.turnDuration(forNormalizedDistance: abs(yawDelta) / (2.0 * .pi))

            startLidOpen = displayedLidOpen
            startLeftLift = displayedLeftLift
            startRightLift = displayedRightLift
            goalLidOpen = goal.lidOpen ? 1 : 0
            goalLeftLift = goal.leftLifted ? 1 : 0
            goalRightLift = goal.rightLifted ? 1 : 0
            let poseAlreadySettled = (rig?.isOverEar == true)
                || (abs(startLidOpen - goalLidOpen) < 0.001
                    && abs(startLeftLift - goalLeftLift) < 0.001
                    && abs(startRightLift - goalRightLift) < 0.001)
            let liftDuration = poseAlreadySettled ? 0.0 : AirPodsTurntableAlignment.earbudLiftDuration
            let settleBeat = AirPodsTurntableAlignment.postLiftSettleBeat

            if turnDuration == 0 && poseAlreadySettled {
                applyImmediatePose(
                    lidOpen: goalLidOpen, leftLift: goalLeftLift, rightLift: goalRightLift,
                    pivotAngles: SCNVector3Zero
                )
                progressStore?.frontProgress = 1.0
                progressStore?.poseProgress = 1.0
                finishAlignment(token: token, generation: alignmentGeneration)
                return
            }

            let alignStart = ContinuousClock.now
            sceneView?.isPlaying = true
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard self.isAligningToFront, let rig = self.rig,
                          self.alignmentToken == token,
                          self.loadGeneration == alignmentGeneration else {
                        if self.alignmentToken == token {
                            self.alignTimer?.invalidate()
                            self.alignTimer = nil
                        }
                        return
                    }
                    let now = ContinuousClock.now
                    let elapsedDur = alignStart.duration(to: now)
                    let elapsed = Double(elapsedDur.components.seconds) + Double(elapsedDur.components.attoseconds) / 1e18

                    // Stage 1: Turn case back to dead-on front while earbuds stay cleanly docked.
                    // Stage 2: Smoothly lift worn earbud(s) out once aligned, then pause briefly before shrink.
                    let seq = AirPodsTurntableAlignment.sequentialPrepareProgress(
                        elapsed: elapsed,
                        turnDuration: turnDuration,
                        liftDuration: liftDuration,
                        settleBeat: settleBeat
                    )
                    let easeTurn = 1.0 - pow(1.0 - seq.turnProgress, 2.6)

                    if seq.liftProgress > 0 && !self.hasStartedLift {
                        self.hasStartedLift = true
                        self.startLidOpen = self.displayedLidOpen
                        self.startLeftLift = self.displayedLeftLift
                        self.startRightLift = self.displayedRightLift
                    }

                    let poseUnit: Double
                    if self.hasMidFlightPoseRetarget, let retargetStart = self.retargetStartInstant {
                        let rDur = retargetStart.duration(to: now)
                        let rElapsed = Double(rDur.components.seconds) + Double(rDur.components.attoseconds) / 1e18
                        poseUnit = min(1.0, max(0.0, rElapsed / max(0.05, self.retargetDuration)))
                    } else {
                        poseUnit = seq.liftProgress
                    }
                    let easePose = poseUnit * poseUnit * (3 - 2 * poseUnit)

                    if self.hasStartedLift || self.hasMidFlightPoseRetarget {
                        self.interpolatePose(progress: easePose)
                    } else {
                        // Finish opening the hinged lid cleanly if handoff began mid-open, while keeping buds docked.
                        let lidEase = min(1.0, self.displayedLidOpen + 0.08)
                        self.displayedLidOpen = self.goalLidOpen > 0.5 ? lidEase : self.displayedLidOpen
                    }

                    SCNTransaction.begin()
                    SCNTransaction.animationDuration = 0
                    if seq.turnProgress >= 1.0 {
                        rig.pivotNode.eulerAngles = SCNVector3Zero
                    } else {
                        rig.pivotNode.eulerAngles = SCNVector3(
                            Float(livePitch * (1.0 - easeTurn)),
                            Float(liveYaw + yawDelta * easeTurn),
                            0
                        )
                    }
                    rig.applyPose(
                        lidOpen: self.displayedLidOpen,
                        leftLift: self.displayedLeftLift,
                        rightLift: self.displayedRightLift
                    )
                    SCNTransaction.commit()

                    self.progressStore?.frontProgress = seq.turnProgress >= 1.0 ? 1.0 : easeTurn
                    self.progressStore?.poseProgress = poseUnit >= 1.0 ? 1.0 : easePose

                    let retargetDone = !self.hasMidFlightPoseRetarget || poseUnit >= 1.0
                    if seq.readyForWingShrink && seq.turnProgress >= 1.0 && seq.liftProgress >= 1.0 && retargetDone {
                        self.finishAlignment(token: token, generation: alignmentGeneration)
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            alignTimer = timer
        }

        func startTurntableIfNeeded(on pivot: SCNNode) {
            guard pivot.action(forKey: "turntable") == nil else { return }
            let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 7.2))
            pivot.runAction(spin, forKey: "turntable")
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let options: [String: Any]? = Self.sharedMetalDevice.map {
            [
                SCNView.Option.preferredDevice.rawValue: $0,
                SCNView.Option.preferredRenderingAPI.rawValue: NSNumber(value: SCNRenderingAPI.metal.rawValue)
            ]
        }
        let view = SCNView(frame: .zero, options: options)
        AirPodsSceneKitBuilder.mountStage(view)
        view.backgroundColor = .clear
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.allowsCameraControl = false
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.preferredFramesPerSecond = 30

        let coord = context.coordinator
        coord.sceneView = view
        coord.progressStore = progressStore
        coord.onAlignedToFront = onAlignedToFront
        coord.latestTargetPose = targetPose
        coord.latestReduceMotion = reduceMotion
        coord.latestAlignToFront = alignToFront
        requestRigLoad(into: view, coordinator: coord)
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        let coord = context.coordinator
        coord.sceneView = nsView
        coord.progressStore = progressStore
        coord.onAlignedToFront = onAlignedToFront
        coord.latestTargetPose = targetPose
        coord.latestReduceMotion = reduceMotion
        coord.latestAlignToFront = alignToFront

        if coord.currentModel != model, coord.pendingModel != model {
            requestRigLoad(into: nsView, coordinator: coord)
        }
        guard coord.rig != nil else {
            nsView.isPlaying = false
            return
        }

        if reduceMotion {
            coord.stopTimers()
            coord.invalidateAlignment()
            coord.rig?.pivotNode.removeAllActions()
            if let rig = coord.rig { rig.pivotNode.eulerAngles = alignToFront ? SCNVector3Zero : rig.showcaseAngles }
            coord.snapPose(
                lidOpen: targetPose.lidOpen ? 1 : 0,
                leftLift: targetPose.leftLifted ? 1 : 0,
                rightLift: targetPose.rightLifted ? 1 : 0
            )
            nsView.isPlaying = false
            if alignToFront {
                coord.finishAlignment()
            } else {
                coord.hasAlignedToFront = false
            }
            return
        }

        if alignToFront {
            if !coord.isAligningToFront && !coord.hasAlignedToFront {
                coord.beginFrontAlignment(with: targetPose)
            } else if coord.isAligningToFront {
                coord.updateTargetPoseMidFlight(targetPose)
            } else if coord.hasAlignedToFront {
                coord.animateOpenPose(to: targetPose, duration: 0.34)
            }
        } else {
            if coord.isAligningToFront || coord.hasAlignedToFront {
                coord.stopTimers()
                coord.invalidateAlignment()
                coord.hasAlignedToFront = false
                if let rig = coord.rig { rig.pivotNode.eulerAngles = rig.showcaseAngles }
            }
            nsView.isPlaying = true
            if let pivot = coord.rig?.pivotNode {
                coord.startTurntableIfNeeded(on: pivot)
            }
            if coord.rig?.isOverEar == true {
                coord.snapPose(lidOpen: 1, leftLift: 0, rightLift: 0)
            } else {
                coord.isOpening = true
                coord.animateOpenPose(
                    to: AirPodsCasePose(lidOpen: true, leftLifted: false, rightLifted: false),
                    duration: 0.52
                )
            }
        }
    }

    static func dismantleNSView(_ nsView: SCNView, coordinator: Coordinator) {
        AirPodsSceneKitBuilder.unmountStage(nsView)
        coordinator.stopTimers()
        coordinator.invalidateAlignment()
        coordinator.isAligningToFront = false
        coordinator.hasAlignedToFront = false
        coordinator.onAlignedToFront = nil
        coordinator.loadGeneration &+= 1
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
        coordinator.pendingModel = nil
        coordinator.rig?.pivotNode.removeAllActions()
        coordinator.rig = nil
        coordinator.currentModel = nil
        coordinator.sceneView = nil
        nsView.isPlaying = false
        nsView.stop(nil)
        nsView.scene = nil
    }

    func installRig(into view: SCNView, coordinator: Coordinator) {
        coordinator.stopTimers()
        coordinator.invalidateAlignment()
        coordinator.isAligningToFront = false
        coordinator.hasAlignedToFront = false
        coordinator.isOpening = false

        guard let model = coordinator.pendingModel ?? coordinator.currentModel else { return }
        let rig = AirPodsSceneKitBuilder.buildRig(for: model)
        coordinator.currentModel = model
        coordinator.pendingModel = nil
        coordinator.rig = rig

        if coordinator.latestReduceMotion {
            rig.pivotNode.eulerAngles = coordinator.latestAlignToFront ? SCNVector3Zero : rig.showcaseAngles
            coordinator.snapPose(
                lidOpen: coordinator.latestTargetPose.lidOpen ? 1 : 0,
                leftLift: coordinator.latestTargetPose.leftLifted ? 1 : 0,
                rightLift: coordinator.latestTargetPose.rightLifted ? 1 : 0
            )
            view.scene = rig.scene
            view.isPlaying = false
        } else {
            rig.pivotNode.eulerAngles = rig.showcaseAngles
            if rig.isOverEar {
                coordinator.snapPose(lidOpen: 1, leftLift: 0, rightLift: 0)
                view.scene = rig.scene
                view.isPlaying = true
                coordinator.startTurntableIfNeeded(on: rig.pivotNode)
            } else {
                coordinator.snapPose(lidOpen: 0, leftLift: 0, rightLift: 0)
                view.scene = rig.scene
                view.isPlaying = true
                coordinator.startTurntableIfNeeded(on: rig.pivotNode)
                coordinator.isOpening = true
                coordinator.animateOpenPose(
                    to: AirPodsCasePose(lidOpen: true, leftLifted: false, rightLifted: false),
                    duration: 0.52
                )
            }
        }
        if coordinator.latestAlignToFront && !coordinator.latestReduceMotion {
            coordinator.beginFrontAlignment(with: coordinator.latestTargetPose)
        } else if coordinator.latestAlignToFront {
            coordinator.finishAlignment()
        }
    }

    private func requestRigLoad(into view: SCNView, coordinator: Coordinator) {
        coordinator.loadGeneration &+= 1
        coordinator.invalidateAlignment()
        let generation = coordinator.loadGeneration
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
        coordinator.pendingModel = model
        coordinator.rig?.pivotNode.removeAllActions()
        coordinator.stopTimers()
        coordinator.rig = nil
        coordinator.currentModel = nil

        let model = self.model
        if AirPodsSceneKitBuilder.hasCachedTemplate(for: model) {
            installRig(into: view, coordinator: coordinator)
            return
        }
        view.scene = nil
        coordinator.loadTask = Task { @MainActor [weak coordinator, weak view] in
            await Task.yield()
            guard !Task.isCancelled,
                  let coordinator,
                  let view,
                  coordinator.loadGeneration == generation,
                  coordinator.pendingModel == model else { return }
            guard let template = await AirPodsSceneKitBuilder.prepareTemplate(for: model) else { return }
            guard !Task.isCancelled,
                  coordinator.loadGeneration == generation,
                  coordinator.pendingModel == model else { return }
            AirPodsSceneKitBuilder.cacheTemplate(template, for: model)
            self.installRig(into: view, coordinator: coordinator)
            coordinator.loadTask = nil
        }
    }
}

/// Hardware-accelerated muted looping `AVPlayerLayer` host for optional HEVC-with-Alpha `.mov`/`.mp4` showcase clips.
/// Shows an isolated frame-0 `posterLayer` until `AVPlayerLayer.isReadyForDisplay` becomes true (hiding the poster immediately
/// to prevent ghosting behind transparent rotating frames), smoothly rotates to the front-facing frame when `alignToFront` triggers,
/// and tears down decoder buffers immediately on dismantle.
