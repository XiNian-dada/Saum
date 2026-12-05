import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import SaumCore

/// Resolves real-time 3D or optional user-supplied looping transparent video (`.mov`/`.mp4`) / 3D model (`.usdz`) assets
/// for AirPods / Beats case-open showcases, defaulting to Saum's calibrated real-time PBR SceneKit rig.
@MainActor
enum AirPodsShowcaseAssetResolver {
    enum Asset: Equatable {
        case video(URL)
        case usdz(URL)
        case live3D
    }

    private struct CacheEntry {
        let asset: Asset
        let expiresAt: ContinuousClock.Instant
    }

    private static var cache: [AirPodsModel: CacheEntry] = [:]

    static var userAssetsDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Saum", isDirectory: true)
            .appendingPathComponent("AirPodsAssets", isDirectory: true)
    }

    static func openUserAssetsFolder() {
        cache.removeAll()
        let dir = userAssetsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    static func resolve(for model: AirPodsModel, useCustomAssets: Bool = false) -> Asset {
        guard useCustomAssets else { return .live3D }
        let now = ContinuousClock.now
        if let entry = cache[model], now < entry.expiresAt {
            return entry.asset
        }
        let resolved = lookupAsset(for: model)
        cache[model] = CacheEntry(asset: resolved, expiresAt: now.advanced(by: .seconds(15)))
        return resolved
    }

    private static func lookupAsset(for model: AirPodsModel) -> Asset {
        let candidates = candidateNames(for: model)
        var searchDirs: [URL] = [userAssetsDirectory]
        if let bundleAssets = Bundle.main.resourceURL?.appendingPathComponent("AirPodsAssets", isDirectory: true) {
            searchDirs.append(bundleAssets)
        }
        let fm = FileManager.default
        for dir in searchDirs where fm.fileExists(atPath: dir.path) {
            for stem in candidates {
                for ext in ["mov", "mp4"] {
                    let url = dir.appendingPathComponent("\(stem).\(ext)")
                    if fm.fileExists(atPath: url.path) {
                        return .video(url)
                    }
                }
                let usdz = dir.appendingPathComponent("\(stem).usdz")
                if fm.fileExists(atPath: usdz.path) {
                    return .usdz(usdz)
                }
            }
        }
        return .live3D
    }

    private static func candidateNames(for model: AirPodsModel) -> [String] {
        switch model {
        case .airPodsPro3: ["airpods-pro-3", "airpods_pro_3", "airpods-pro", "airpods"]
        case .airPodsPro2: ["airpods-pro-2", "airpods_pro_2", "airpods-pro", "airpods"]
        case .airPodsPro1: ["airpods-pro-1", "airpods_pro_1", "airpods-pro", "airpods"]
        case .airPodsGen4: ["airpods-4", "airpods_4", "airpods"]
        case .airPodsGen3: ["airpods-3", "airpods_3", "airpods"]
        case .airPodsGen1_2: ["airpods-2", "airpods-1", "airpods_1_2", "airpods"]
        case .airPodsMax: ["airpods-max", "airpods_max"]
        case .powerbeatsPro2: ["powerbeats-pro-2", "powerbeats_pro_2", "beats"]
        case .powerbeatsFit: ["powerbeats-fit", "powerbeats_fit", "beats-fit-pro", "beats"]
        case .beatsSoloBuds: ["beats-solo-buds", "beats_solo_buds", "beats"]
        case .beatsStudioBudsPlus: ["beats-studio-buds-plus", "beats_studio_buds_plus", "beats"]
        case .beatsStudioPro: ["beats-studio-pro", "beats_studio_pro", "beats-headphones", "beats"]
        case .beatsSolo4: ["beats-solo-4", "beats_solo_4", "beats-headphones", "beats"]
        case .beatsFlex: ["beats-flex", "beats_flex", "beats"]
        case .beatsPill: ["beats-pill", "beats_pill", "beats"]
        case .beatsEarbuds: ["beats-fit-pro", "beats-earbuds", "beats"]
        case .beatsHeadphones: ["beats-headphones", "beats"]
        }
    }
}

/// Lightweight non-observable store updated at 60 Hz while `AirPodsAlphaVideoView` / `AirPodsUSDZStageView`
/// turns back toward front-facing; sampled strictly inside `TimelineView` so outer card bodies never thrash.
@MainActor
private final class AirPodsMorphProgressStore {
    var frontProgress: Double = 0
    var poseProgress: Double = 0
    var morphStartedAt: Date?

    func reset() {
        frontProgress = 0
        poseProgress = 0
        morphStartedAt = nil
    }
}

/// Interactive case-open AirPods Notch Island showcase.
/// Expands cleanly beneath the physical notch with a rotating real-time 3D AirPods stage
/// and three circular battery indicators (Left / Right / Case); when the user puts an earbud in
/// or audio connects, smoothly turns front, lifts the matching earbud out, shrinks the peninsula,
/// and cross-morphs pixel-accurately into the left-wing `NotchAudioConnectionCard`.
struct NotchAirPodsShowcaseCard: View {
    let packet: AirPodsProximityPacket
    let displayName: String
    let isPairedToThisMac: Bool
    let handoffStage: AirPodsShowcaseHandoffStage
    let isConnecting: Bool
    let handoffPlacement: NotchAudioNotice.Placement?
    let useCustomAssets: Bool
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let earRadius: CGFloat
    let targetWingWidth: CGFloat?
    let reduceMotion: Bool
    let onConnect: () -> Void
    let onDismiss: () -> Void
    let onFrontAlignedForHandoff: () -> Void

    @State private var lidOpened = false
    @State private var appeared = false
    @State private var morphStore = AirPodsMorphProgressStore()

    static let expandedWidth: CGFloat = 324
    static let bodyHeight: CGFloat = 194
    private static let heroGlyphScale: CGFloat = CGFloat(AirPods3DSceneRig.heroGlyphScale)

    private var isPreparingOrShrinking: Bool { handoffStage != .idle }
    private var isShrinkingToWing: Bool { handoffStage == .shrinkingToWing }

    private var asset: AirPodsShowcaseAssetResolver.Asset {
        AirPodsShowcaseAssetResolver.resolve(for: packet.model, useCustomAssets: useCustomAssets)
    }

    private var heroPose: AirPodsCasePose {
        if isPreparingOrShrinking {
            return AirPodsCasePose(placement: handoffPlacement ?? packet.audioPlacement)
        }
        return AirPodsCasePose(
            lidOpen: lidOpened,
            leftLifted: false,
            rightLifted: false
        )
    }

    var body: some View {
        let topBarHeight = max(notchHeight, 32)
        let cardWidth = isShrinkingToWing
            ? (targetWingWidth.map { notchWidth + $0 * 2 } ?? notchWidth)
            : max(Self.expandedWidth, notchWidth + 112)
        let targetWingCenterX: CGFloat = {
            if let wing = targetWingWidth {
                return wing * 0.5
            }
            return 28
        }()
        let targetWingCenterY: CGFloat = targetWingWidth != nil ? (notchHeight * 0.5) : (notchHeight + 16)
        let restingHeroCenterX = cardWidth * 0.5
        let restingHeroCenterY = topBarHeight + 60
        let morphOffsetX = isShrinkingToWing ? (targetWingCenterX - restingHeroCenterX) : 0
        let morphOffsetY = isShrinkingToWing ? (targetWingCenterY - restingHeroCenterY) : 0
        let targetGlyphScale: CGFloat = {
            let wingScale = targetWingWidth.map { min(1, max(0.60, ($0 - 10) / 54)) } ?? 0.79
            return wingScale / Self.heroGlyphScale
        }()

        ZStack(alignment: .top) {
            // Top bar flanking the hardware notch (fades swiftly during Stage 3 wing shrink)
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(red: 0.28, green: 0.88, blue: 0.48))
                        .frame(width: 5.5, height: 5.5)
                        .shadow(color: Color(red: 0.28, green: 0.88, blue: 0.48).opacity(0.65), radius: 3)
                    Text(L10n.string(!packet.model.hasChargingCase ? "notch.airpods.over_ear_badge" : "notch.airpods.case_open_badge", language: language))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.leading, max(16, earRadius + 10))
                .frame(maxWidth: .infinity, alignment: .leading)

                Color.clear.frame(width: notchWidth)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(width: 21, height: 21)
                            .background(Circle().fill(.white.opacity(0.11)))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("notch.dismiss", language: language))
                }
                .padding(.trailing, max(14, earRadius + 8))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)
            .opacity(isShrinkingToWing ? 0 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.16), value: isShrinkingToWing)

            // Central rotating Hero AirPods stage: Stage 1 turns front, Stage 2 lifts worn bud(s),
            // Stage 3 smoothly shrinks into left wing while cross-dissolving from 3D to 2D.
            heroStage
                .frame(width: 176, height: 112)
                .scaleEffect(isShrinkingToWing ? targetGlyphScale : (appeared ? 1.0 : 0.94))
                .offset(x: morphOffsetX, y: topBarHeight + 4 + morphOffsetY)
                .opacity(isShrinkingToWing ? 1.0 : (appeared ? 1.0 : 0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: AirPodsTurntableAlignment.morphFlightDuration, bounce: 0.04),
                    value: isShrinkingToWing
                )

            // Bottom device name, L/R/Case battery rings, and optional Connect action.
            VStack(spacing: 7) {
                Text(verbatim: displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 14) {
                    if !packet.model.hasChargingCase {
                        if let mainPct = packet.leftPercent ?? packet.rightPercent ?? packet.casePercent {
                            batteryBadge(
                                label: L10n.string("notch.airpods.headset_short", language: language),
                                percent: mainPct,
                                charging: packet.leftCharging || packet.rightCharging,
                                isHeadset: true
                            )
                        }
                    } else {
                        if let left = packet.leftPercent {
                            batteryBadge(
                                label: L10n.string("notch.audio.left_short", language: language),
                                percent: left,
                                charging: packet.leftCharging
                            )
                        }
                        if let right = packet.rightPercent {
                            batteryBadge(
                                label: L10n.string("notch.audio.right_short", language: language),
                                percent: right,
                                charging: packet.rightCharging
                            )
                        }
                        if let casePct = packet.casePercent {
                            batteryBadge(
                                label: L10n.string("notch.airpods.case_short", language: language),
                                percent: casePct,
                                charging: packet.caseCharging,
                                isCase: true
                            )
                        }
                    }
                }

                if isPairedToThisMac {
                    Button(action: onConnect) {
                        HStack(spacing: 5) {
                            Image(systemName: isConnecting ? "waveform" : packet.model.deviceSymbolName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(L10n.string(isConnecting ? "notch.airpods.connecting" : "notch.airpods.connect", language: language))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.94))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(.white.opacity(isConnecting ? 0.22 : 0.14))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(.white.opacity(0.16), lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isConnecting)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, topBarHeight + 112)
            .opacity(isShrinkingToWing ? 0 : (appeared ? 1.0 : 0))
            .offset(y: isShrinkingToWing ? -8 : (appeared ? 0 : 6))
            .animation(reduceMotion ? .easeOut(duration: 0.14) : .easeOut(duration: 0.18), value: isShrinkingToWing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if reduceMotion {
                appeared = true
                lidOpened = true
            } else {
                withAnimation(.spring(duration: 0.44, bounce: 0.14)) {
                    appeared = true
                }
                withAnimation(.spring(duration: 0.62, bounce: 0.18).delay(0.08)) {
                    lidOpened = true
                }
            }
        }
        .onChange(of: handoffStage) { _, stage in
            switch stage {
            case .idle:
                morphStore.reset()
            case .preparingHero:
                morphStore.morphStartedAt = nil
                if reduceMotion {
                    morphStore.frontProgress = 1.0
                    morphStore.poseProgress = 1.0
                    onFrontAlignedForHandoff()
                } else {
                    morphStore.frontProgress = 0.0
                    morphStore.poseProgress = 0.0
                }
            case .shrinkingToWing:
                morphStore.morphStartedAt = Date()
                morphStore.frontProgress = 1.0
                morphStore.poseProgress = 1.0
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch.airpods.showcase")
    }

    private func handleHeroAlignedToFront() {
        guard isPreparingOrShrinking else { return }
        morphStore.frontProgress = 1.0
        morphStore.poseProgress = 1.0
        onFrontAlignedForHandoff()
    }

    private func morphBlend(at date: Date) -> Double {
        guard isShrinkingToWing else { return 0 }
        if reduceMotion { return 1.0 }
        let elapsed = morphStore.morphStartedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0
        let flightProgress = min(1.0, elapsed / AirPodsTurntableAlignment.morphFlightDuration)
        let poseProgress: Double = if case .live3D = asset { morphStore.poseProgress } else { 1.0 }
        return AirPodsTurntableAlignment.morph2DBlend(
            flightProgress: flightProgress,
            frontAlignmentProgress: morphStore.frontProgress,
            poseProgress: poseProgress
        )
    }

    @ViewBuilder
    private func midFlightMorphedStage<Content: View>(
        isLive3D: Bool = false,
        @ViewBuilder _ stage3D: () -> Content
    ) -> some View {
        let morphTimelineActive = isShrinkingToWing && !reduceMotion
        let view3D = stage3D()
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !morphTimelineActive)) { timeline in
            let blend = morphBlend(at: timeline.date)
            let op = AirPodsTurntableAlignment.videoAndVectorOpacities(for: blend)
            ZStack {
                view3D
                    .scaleEffect(isLive3D ? 1.0 : (1.0 - 0.08 * blend))
                    .opacity(op.video)
                Group {
                    if !packet.model.hasChargingCase {
                        OverEarHeadphoneGlyph(model: packet.model, progress: 1.0)
                    } else {
                        AirPodsCaseGlyph(model: packet.model, pose: heroPose)
                    }
                }
                .frame(width: 54, height: 28)
                .scaleEffect(isLive3D ? Self.heroGlyphScale : Self.heroGlyphScale * (0.92 + 0.08 * blend))
                .opacity(op.vector)
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.14) : nil, value: isShrinkingToWing)
        }
    }

    @ViewBuilder
    private var heroStage: some View {
        ZStack {
            switch asset {
            case .video(let url):
                midFlightMorphedStage {
                    AirPodsAlphaVideoView(
                        url: url,
                        paused: reduceMotion,
                        alignToFront: isPreparingOrShrinking && !reduceMotion,
                        progressStore: morphStore,
                        onAlignedToFront: handleHeroAlignedToFront
                    )
                }
            case .usdz(let url):
                midFlightMorphedStage {
                    AirPodsUSDZStageView(
                        url: url,
                        reduceMotion: reduceMotion,
                        alignToFront: isPreparingOrShrinking && !reduceMotion,
                        progressStore: morphStore,
                        onAlignedToFront: handleHeroAlignedToFront
                    )
                }
            case .live3D:
                midFlightMorphedStage(isLive3D: true) {
                    AirPodsLive3DStageView(
                        model: packet.model,
                        targetPose: heroPose,
                        reduceMotion: reduceMotion,
                        alignToFront: isPreparingOrShrinking && !reduceMotion,
                        progressStore: morphStore,
                        onAlignedToFront: handleHeroAlignedToFront
                    )
                }
            }
        }
    }

    private func batteryBadge(
        label: String,
        percent: Int,
        charging: Bool,
        isCase: Bool = false,
        isHeadset: Bool = false
    ) -> some View {
        let clamped = min(100, max(0, percent))
        let tint = NotchBatteryRingView<EmptyView>.ringColor(percent: clamped, isCharging: charging)

        return HStack(spacing: 5) {
            NotchBatteryRingView(
                percent: clamped,
                isCharging: charging,
                size: 20,
                lineWidth: 2.0,
                trackOpacity: 0.15
            ) {
                if isHeadset {
                    Image(systemName: packet.model.deviceSymbolName)
                        .font(.system(size: 8.0, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.84))
                } else if isCase {
                    Image(systemName: packet.model.caseSymbolName)
                        .font(.system(size: 8.0, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.84))
                } else {
                    Text(verbatim: label)
                        .font(.system(size: 7.8, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.90))
                }
            }

            HStack(spacing: 2) {
                Text(verbatim: "\(clamped)%")
                    .font(NotchType.caption)
                    .foregroundStyle(.white.opacity(0.90))
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(tint)
                }
            }
        }
    }
}

/// Built-in real-time low-overhead Metal/SceneKit 3D AirPods stage synchronized directly with
/// `AirPods3DSceneRig` and `AirPodsCaseGlyph` geometry. Opens smoothly with earbuds seated
/// inside the charging tray, orbits calmly in studio lighting, and on handoff turns back to
/// dead-on front (`yaw = 0°, pitch = 0°`) while lifting only the worn earbud(s) out of the case.
private struct AirPodsLive3DStageView: NSViewRepresentable {
    let model: AirPodsModel
    let targetPose: AirPodsCasePose
    let reduceMotion: Bool
    let alignToFront: Bool
    let progressStore: AirPodsMorphProgressStore
    let onAlignedToFront: () -> Void

    @MainActor
    final class Coordinator {
        var currentModel: AirPodsModel?
        var rig: AirPods3DSceneRig?
        weak var sceneView: SCNView?
        weak var progressStore: AirPodsMorphProgressStore?
        var onAlignedToFront: (() -> Void)?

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
        var turnComplete = false
        var poseComplete = false
        var isOpening = false
        var hasStartedLift = false
        var hasMidFlightPoseRetarget = false
        var retargetStartInstant: ContinuousClock.Instant?
        var retargetDuration: Double = 0.36

        func stopTimers() {
            poseTimer?.invalidate()
            poseTimer = nil
            alignTimer?.invalidate()
            alignTimer = nil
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
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            rig?.applyPose(lidOpen: lidOpen, leftLift: leftLift, rightLift: rightLift)
            SCNTransaction.commit()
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
                    let lerp = { (a: CGFloat, b: CGFloat) -> CGFloat in a + (b - a) * CGFloat(ease) }
                    self.displayedLidOpen = lerp(self.startLidOpen, self.goalLidOpen)
                    self.displayedLeftLift = lerp(self.startLeftLift, self.goalLeftLift)
                    self.displayedRightLift = lerp(self.startRightLift, self.goalRightLift)

                    SCNTransaction.begin()
                    SCNTransaction.animationDuration = 0
                    self.rig?.applyPose(
                        lidOpen: self.displayedLidOpen,
                        leftLift: self.displayedLeftLift,
                        rightLift: self.displayedRightLift
                    )
                    SCNTransaction.commit()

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
            turnComplete = false
            poseComplete = false
            hasStartedLift = false
            hasMidFlightPoseRetarget = false
            retargetStartInstant = nil

            guard let pivot = rig?.pivotNode else {
                progressStore?.frontProgress = 1.0
                progressStore?.poseProgress = 1.0
                isAligningToFront = false
                hasAlignedToFront = true
                onAlignedToFront?()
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
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0
                pivot.eulerAngles = SCNVector3Zero
                rig?.applyPose(lidOpen: goalLidOpen, leftLift: goalLeftLift, rightLift: goalRightLift)
                SCNTransaction.commit()
                progressStore?.frontProgress = 1.0
                progressStore?.poseProgress = 1.0
                isAligningToFront = false
                hasAlignedToFront = true
                sceneView?.isPlaying = false
                onAlignedToFront?()
                return
            }

            let alignStart = ContinuousClock.now
            sceneView?.isPlaying = true
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isAligningToFront, let rig = self.rig else {
                        self?.alignTimer?.invalidate()
                        self?.alignTimer = nil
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
                    let easePose = 1.0 - pow(1.0 - poseUnit, 2.8)

                    if self.hasStartedLift || self.hasMidFlightPoseRetarget {
                        let lerp = { (a: CGFloat, b: CGFloat) -> CGFloat in a + (b - a) * CGFloat(easePose) }
                        self.displayedLidOpen = lerp(self.startLidOpen, self.goalLidOpen)
                        self.displayedLeftLift = lerp(self.startLeftLift, self.goalLeftLift)
                        self.displayedRightLift = lerp(self.startRightLift, self.goalRightLift)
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
                        self.alignTimer?.invalidate()
                        self.alignTimer = nil
                        self.turnComplete = true
                        self.poseComplete = true
                        self.isAligningToFront = false
                        self.hasAlignedToFront = true
                        SCNTransaction.begin()
                        SCNTransaction.animationDuration = 0
                        rig.pivotNode.eulerAngles = SCNVector3Zero
                        rig.applyPose(
                            lidOpen: self.goalLidOpen,
                            leftLift: self.goalLeftLift,
                            rightLift: self.goalRightLift
                        )
                        SCNTransaction.commit()
                        self.progressStore?.frontProgress = 1.0
                        self.progressStore?.poseProgress = 1.0
                        self.sceneView?.isPlaying = false
                        self.onAlignedToFront?()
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
        let view = SCNView(frame: .zero)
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
        installRig(into: view, coordinator: coord)
        if !reduceMotion && alignToFront {
            coord.beginFrontAlignment(with: targetPose)
        }
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        let coord = context.coordinator
        coord.sceneView = nsView
        coord.progressStore = progressStore
        coord.onAlignedToFront = onAlignedToFront

        if coord.currentModel != model {
            installRig(into: nsView, coordinator: coord)
        }

        if reduceMotion {
            coord.stopTimers()
            coord.isAligningToFront = false
            coord.hasAlignedToFront = false
            coord.rig?.pivotNode.removeAllActions()
            coord.rig?.pivotNode.eulerAngles = alignToFront ? SCNVector3Zero : SCNVector3(0.14, -0.28, 0)
            coord.snapPose(
                lidOpen: targetPose.lidOpen ? 1 : 0,
                leftLift: targetPose.leftLifted ? 1 : 0,
                rightLift: targetPose.rightLifted ? 1 : 0
            )
            nsView.isPlaying = false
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
                coord.isAligningToFront = false
                coord.hasAlignedToFront = false
                coord.rig?.pivotNode.eulerAngles = SCNVector3(0.14, -0.28, 0)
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
        coordinator.stopTimers()
        coordinator.isAligningToFront = false
        coordinator.hasAlignedToFront = false
        coordinator.onAlignedToFront = nil
        coordinator.rig?.pivotNode.removeAllActions()
        coordinator.rig = nil
        coordinator.currentModel = nil
        coordinator.sceneView = nil
        nsView.isPlaying = false
        nsView.stop(nil)
        nsView.scene = nil
    }

    private func installRig(into view: SCNView, coordinator: Coordinator) {
        coordinator.stopTimers()
        coordinator.isAligningToFront = false
        coordinator.hasAlignedToFront = false
        coordinator.isOpening = false

        let rig = AirPodsSceneKitBuilder.buildRig(for: model)
        coordinator.currentModel = model
        coordinator.rig = rig

        if reduceMotion {
            rig.pivotNode.eulerAngles = alignToFront ? SCNVector3Zero : SCNVector3(0.14, -0.28, 0)
            coordinator.snapPose(
                lidOpen: targetPose.lidOpen ? 1 : 0,
                leftLift: targetPose.leftLifted ? 1 : 0,
                rightLift: targetPose.rightLifted ? 1 : 0
            )
            view.scene = rig.scene
            view.isPlaying = false
        } else {
            rig.pivotNode.eulerAngles = SCNVector3(0.14, -0.28, 0)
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
    }
}

/// Hardware-accelerated muted looping `AVPlayerLayer` host for optional HEVC-with-Alpha `.mov`/`.mp4` showcase clips.
/// Shows an isolated frame-0 `posterLayer` until `AVPlayerLayer.isReadyForDisplay` becomes true (hiding the poster immediately
/// to prevent ghosting behind transparent rotating frames), smoothly rotates to the front-facing frame when `alignToFront` triggers,
/// and tears down decoder buffers immediately on dismantle.
private struct AirPodsAlphaVideoView: NSViewRepresentable {
    let url: URL
    let paused: Bool
    let alignToFront: Bool
    let progressStore: AirPodsMorphProgressStore
    let onAlignedToFront: () -> Void

    @MainActor
    private static let posterCache: NSCache<NSURL, CGImage> = {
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

    private func configure(host: PlayerHostView, coordinator: Coordinator) {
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
private struct AirPodsUSDZStageView: NSViewRepresentable {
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

    private func loadModel(into view: SCNView, coordinator: Coordinator) {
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
