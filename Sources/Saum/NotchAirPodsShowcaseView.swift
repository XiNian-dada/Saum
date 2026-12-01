import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import SaumCore

/// Resolves optional user-supplied looping transparent video (`.mov`/`.mp4`) or 3D model (`.usdz`) assets
/// for AirPods / Beats case-open showcases, falling back gracefully to Saum's built-in calibrated vector hero stage.
@MainActor
enum AirPodsShowcaseAssetResolver {
    enum Asset: Equatable {
        case video(URL)
        case usdz(URL)
        case procedural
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

    static func resolve(for model: AirPodsModel) -> Asset {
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
        return .procedural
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
    var morphStartedAt: Date?

    func reset() {
        frontProgress = 0
        morphStartedAt = nil
    }
}

/// Interactive case-open AirPods Notch Island showcase.
/// Expands cleanly beneath the physical notch with a rotating 3D/video/vector hero AirPods stage
/// and three circular battery indicators (Left / Right / Case); when the user puts an earbud in
/// or audio connects, smoothly shrinks the peninsula and glides the AirPods glyph directly into
/// the top-left wing to hand off seamlessly into `NotchAudioConnectionCard`.
struct NotchAirPodsShowcaseCard: View {
    let packet: AirPodsProximityPacket
    let displayName: String
    let isPairedToThisMac: Bool
    let isMorphingToWing: Bool
    let isConnecting: Bool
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
    private static let heroGlyphScale: CGFloat = 2.85

    private var asset: AirPodsShowcaseAssetResolver.Asset {
        AirPodsShowcaseAssetResolver.resolve(for: packet.model)
    }

    private var heroPose: AirPodsCasePose {
        if isMorphingToWing {
            return AirPodsCasePose(
                lidOpen: true,
                leftLifted: packet.leftInEar || !packet.leftInCase,
                rightLifted: packet.rightInEar || !packet.rightInCase
            )
        }
        return AirPodsCasePose(
            lidOpen: lidOpened,
            leftLifted: false,
            rightLifted: false
        )
    }

    var body: some View {
        let topBarHeight = max(notchHeight, 32)
        let cardWidth = isMorphingToWing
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
        let morphOffsetX = isMorphingToWing ? (targetWingCenterX - restingHeroCenterX) : 0
        let morphOffsetY = isMorphingToWing ? (targetWingCenterY - restingHeroCenterY) : 0
        let targetGlyphScale: CGFloat = {
            let wingScale = targetWingWidth.map { min(1, max(0.60, ($0 - 10) / 54)) } ?? 0.79
            return wingScale / Self.heroGlyphScale
        }()

        ZStack(alignment: .top) {
            // Top bar flanking the hardware notch (fades swiftly during morph-to-wing)
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(red: 0.28, green: 0.88, blue: 0.48))
                        .frame(width: 5.5, height: 5.5)
                        .shadow(color: Color(red: 0.28, green: 0.88, blue: 0.48).opacity(0.65), radius: 3)
                    Text(L10n.string("notch.airpods.case_open_badge", language: language))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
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
            .opacity(isMorphingToWing ? 0 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.16), value: isMorphingToWing)

            // Central rotating Hero AirPods stage — glides into left wing while cross-morphing from 3D to 2D mid-flight.
            heroStage
                .frame(width: 176, height: 112)
                .scaleEffect(isMorphingToWing ? targetGlyphScale : (appeared ? 1.0 : 0.94))
                .offset(x: morphOffsetX, y: topBarHeight + 4 + morphOffsetY)
                .opacity(isMorphingToWing ? 1.0 : (appeared ? 1.0 : 0))
                .animation(
                    reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: AirPodsTurntableAlignment.morphFlightDuration, bounce: 0.05),
                    value: isMorphingToWing
                )

            // Bottom device name, L/R/Case battery rings, and optional Connect action.
            VStack(spacing: 7) {
                Text(verbatim: displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 14) {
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
            .opacity(isMorphingToWing ? 0 : (appeared ? 1.0 : 0))
            .offset(y: isMorphingToWing ? -8 : (appeared ? 0 : 6))
            .animation(reduceMotion ? .easeOut(duration: 0.14) : .easeOut(duration: 0.18), value: isMorphingToWing)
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
        .onChange(of: isMorphingToWing) { _, morphing in
            if !morphing {
                morphStore.reset()
            } else {
                morphStore.morphStartedAt = Date()
                if reduceMotion {
                    morphStore.frontProgress = 1.0
                    onFrontAlignedForHandoff()
                } else {
                    morphStore.frontProgress = 0.0
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch.airpods.showcase")
    }

    private func handleHeroAlignedToFront() {
        guard isMorphingToWing else { return }
        morphStore.frontProgress = 1.0
        onFrontAlignedForHandoff()
    }

    private func morphBlend(at date: Date) -> Double {
        guard isMorphingToWing else { return 0 }
        if reduceMotion { return 1.0 }
        let elapsed = morphStore.morphStartedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0
        let flightProgress = min(1.0, elapsed / AirPodsTurntableAlignment.morphFlightDuration)
        return AirPodsTurntableAlignment.morph2DBlend(
            flightProgress: flightProgress,
            frontAlignmentProgress: morphStore.frontProgress
        )
    }

    @ViewBuilder
    private func midFlightMorphedStage<Content: View>(@ViewBuilder _ stage3D: () -> Content) -> some View {
        let morphTimelineActive = isMorphingToWing && !reduceMotion
        let view3D = stage3D()
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !morphTimelineActive)) { timeline in
            let blend = morphBlend(at: timeline.date)
            let op = AirPodsTurntableAlignment.videoAndVectorOpacities(for: blend)
            ZStack {
                view3D
                    .scaleEffect(1.0 - 0.08 * blend)
                    .opacity(op.video)
                AirPodsCaseGlyph(model: packet.model, pose: heroPose)
                    .frame(width: 54, height: 28)
                    .scaleEffect(Self.heroGlyphScale * (0.92 + 0.08 * blend))
                    .opacity(op.vector)
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.14) : nil, value: isMorphingToWing)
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
                        alignToFront: isMorphingToWing && !reduceMotion,
                        progressStore: morphStore,
                        onAlignedToFront: handleHeroAlignedToFront
                    )
                }
            case .usdz(let url):
                midFlightMorphedStage {
                    AirPodsUSDZStageView(
                        url: url,
                        reduceMotion: reduceMotion,
                        alignToFront: isMorphingToWing && !reduceMotion,
                        progressStore: morphStore,
                        onAlignedToFront: handleHeroAlignedToFront
                    )
                }
            case .procedural:
                ZStack {
                    RadialGradient(
                        colors: [
                            Color.white.opacity(isMorphingToWing ? 0.0 : 0.11),
                            Color.white.opacity(isMorphingToWing ? 0.0 : 0.03),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 4,
                        endRadius: 56
                    )
                    .frame(width: 140, height: 92)
                    AirPodsProceduralHeroView(
                        model: packet.model,
                        pose: heroPose,
                        glyphScale: Self.heroGlyphScale,
                        animateTurntable: !reduceMotion && !isMorphingToWing,
                        alignToFront: isMorphingToWing && !reduceMotion,
                        onAlignedToFront: handleHeroAlignedToFront
                    )
                }
            }
        }
    }

    private func batteryBadge(label: String, percent: Int, charging: Bool, isCase: Bool = false) -> some View {
        let clamped = min(100, max(0, percent))
        let tint: Color = clamped <= 20
            ? Color(red: 1.0, green: 0.28, blue: 0.24)
            : (clamped <= 35 ? Color(red: 1.0, green: 0.68, blue: 0.18) : Color(red: 0.24, green: 0.88, blue: 0.45))

        return HStack(spacing: 5) {
            ZStack {
                Circle()
                    .inset(by: 1.0)
                    .stroke(.white.opacity(0.15), lineWidth: 2.0)
                Circle()
                    .inset(by: 1.0)
                    .trim(from: 0, to: CGFloat(clamped) / 100.0)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if isCase {
                    Image(systemName: packet.model.caseSymbolName)
                        .font(.system(size: 8.0, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.84))
                } else {
                    Text(verbatim: label)
                        .font(.system(size: 7.8, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.90))
                }
            }
            .frame(width: 20, height: 20)

            HStack(spacing: 2) {
                Text(verbatim: "\(clamped)%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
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

/// Built-in zero-dependency hero AirPods stage using our calibrated per-model vector charging case + earbuds
/// with gentle Apple 3D-perspective turntable sway that glides smoothly back to 0° when aligned for wing handoff.
private struct AirPodsProceduralHeroView: View {
    let model: AirPodsModel
    let pose: AirPodsCasePose
    let glyphScale: CGFloat
    let animateTurntable: Bool
    let alignToFront: Bool
    let onAlignedToFront: () -> Void

    @State private var settleBlend: Double = 1.0

    var body: some View {
        let running = animateTurntable || (alignToFront && settleBlend > 0.001)
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !running)) { timeline in
            let t = running ? timeline.date.timeIntervalSinceReferenceDate : 0
            let blend = alignToFront ? settleBlend : (animateTurntable ? 1.0 : 0.0)
            let yaw = running ? sin(t * 1.15) * 14.0 * blend : 0.0
            let pitch = running ? cos(t * 0.85) * 3.5 * blend : 0.0
            let floatY = running ? sin(t * 1.4) * 1.6 * blend : 0.0

            AirPodsCaseGlyph(model: model, pose: pose)
                .frame(width: 54, height: 28)
                .scaleEffect(glyphScale)
                .rotation3DEffect(.degrees(yaw), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                .rotation3DEffect(.degrees(pitch), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
                .offset(y: floatY)
                .shadow(color: .black.opacity(0.45), radius: 10, x: 0, y: 8)
        }
        .onChange(of: alignToFront) { _, aligning in
            if aligning {
                withAnimation(.spring(duration: 0.42, bounce: 0.08)) {
                    settleBlend = 0.0
                }
            } else {
                settleBlend = 1.0
            }
        }
        .task(id: alignToFront) {
            guard alignToFront else { return }
            try? await Task.sleep(for: .milliseconds(340), clock: .continuous)
            guard !Task.isCancelled else { return }
            onAlignedToFront()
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
