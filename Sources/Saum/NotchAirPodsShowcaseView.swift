import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import SaumCore

/// Architecture: resolves opt-in video/USDZ assets and coordinates the live 3D fallback and showcase handoff.
/// Invariant: custom assets must finish front alignment before control returns to the live stage without a pose jump.
/// Troubleshooting: if media stays blank, verify URL selection, readiness callbacks, and teardown before changing stage timing.
/// Resolves real-time 3D or optional user-supplied looping transparent video (`.mov`/`.mp4`) / 3D model (`.usdz`) assets
/// for AirPods / Beats case-open showcases, defaulting to Saum's calibrated real-time PBR SceneKit rig.
@MainActor
enum AirPodsShowcaseAssetResolver {
    enum Asset: Equatable {
        case video(URL)
        case usdz(URL)
        case live3D
    }

    struct CacheEntry {
        let asset: Asset
        let expiresAt: ContinuousClock.Instant
    }

    static var cache: [AirPodsModel: CacheEntry] = [:]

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

    static func lookupAsset(for model: AirPodsModel) -> Asset {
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

    static func candidateNames(for model: AirPodsModel) -> [String] {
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
        case .beatsEarbuds: ["beats-earbuds", "beats"]
        case .beatsHeadphones: ["beats-headphones", "beats"]
        }
    }
}

/// Lightweight non-observable store updated at 60 Hz while the AirPods stage turns back toward front-facing.
/// Sampling stays inside `TimelineView` so outer card bodies never thrash.
@MainActor
final class AirPodsMorphProgressStore {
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
/// and three circular battery indicators for left, right, and case levels. When the user puts an earbud in
/// or audio connects, smoothly turns front, lifts the matching earbud out, shrinks the peninsula,
/// and cross-morphs pixel-accurately into the left-wing `NotchAudioConnectionCard`.
struct NotchAirPodsShowcaseCard: View {
    let packet: AirPodsProximityPacket
    let displayName: String
    let isPairedToThisMac: Bool
    let handoffStage: AirPodsShowcaseHandoffStage
    let isConnecting: Bool
    let handoffNotice: NotchAudioNotice?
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

    @Namespace private var readoutNamespace
    @State private var lidOpened = false
    @State private var appeared = false
    @State private var morphStore = AirPodsMorphProgressStore()

    static let expandedWidth: CGFloat = 324
    static let bodyHeight: CGFloat = 200
    static let heroGlyphScale: CGFloat = CGFloat(AirPods3DSceneRig.heroGlyphScale)

    var isPreparingOrShrinking: Bool { handoffStage != .idle }
    var isShrinkingToWing: Bool { handoffStage == .shrinkingToWing }

    private var readout: Namespace.ID? { reduceMotion ? nil : readoutNamespace }

    var asset: AirPodsShowcaseAssetResolver.Asset {
        AirPodsShowcaseAssetResolver.resolve(for: packet.model, useCustomAssets: useCustomAssets)
    }

    var heroPose: AirPodsCasePose {
        if isPreparingOrShrinking {
            return AirPodsCasePose(placement: handoffNotice?.placement ?? packet.audioPlacement)
        }
        return AirPodsCasePose(
            lidOpen: lidOpened,
            leftLifted: false,
            rightLifted: false
        )
    }

    var body: some View {
        let topBarHeight = max(notchHeight, 32)
        let headerInset = earRadius + NotchLayout.compactCardInset
        let cardWidth = isShrinkingToWing
            ? (targetWingWidth.map { notchWidth + $0 * 2 } ?? notchWidth)
            : max(Self.expandedWidth, notchWidth + 112)
        let targetWingCenterX: CGFloat = {
            if let wing = targetWingWidth {
                return wing * 0.5
            }
            return 33.5
        }()
        let belowNotchY: CGFloat = handoffNotice?.battery?.hasEarReadings == true ? 16 : 19
        let targetWingCenterY: CGFloat = targetWingWidth != nil ? (notchHeight * 0.5) : (notchHeight + belowNotchY)
        let restingHeroCenterX = cardWidth * 0.5
        let restingHeroCenterY = topBarHeight + 56
        let morphOffsetX = isShrinkingToWing ? (targetWingCenterX - restingHeroCenterX) : 0
        let morphOffsetY = isShrinkingToWing ? (targetWingCenterY - restingHeroCenterY) : 0
        let targetGlyphScale: CGFloat = {
            let wingScale = targetWingWidth.map {
                NotchAudioConnectionCard.wingGlyphScale(
                    wingWidth: $0, notchHeight: notchHeight, hasChargingCase: packet.model.hasChargingCase
                )
            } ?? 0.79
            return wingScale / Self.heroGlyphScale
        }()

        ZStack(alignment: .top) {
            // Top bar flanking the hardware notch (fades swiftly during Stage 3 wing shrink)
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(SaumPalette.normal)
                        .frame(width: 4, height: 4)
                        .accessibilityHidden(true)
                    let fullLabel = L10n.string(packet.model.hasChargingCase ? "notch.airpods.case_open_badge" : "notch.airpods.over_ear_badge", language: language)
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: fullLabel).fixedSize()
                        if packet.model.hasChargingCase {
                            Text(verbatim: L10n.string("notch.airpods.open_short", language: language)).fixedSize()
                        }
                        Image(systemName: packet.model.hasChargingCase ? packet.model.caseSymbolName : packet.model.deviceSymbolName)
                    }
                    .font(NotchType.micro.weight(.medium))
                    .foregroundStyle(NotchInk.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityLabel(Text(verbatim: fullLabel))
                }
                .padding(.leading, headerInset)
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, alignment: .leading)

                Color.clear.frame(width: notchWidth)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    NotchCircleIconButton(
                        systemName: "xmark",
                        fontSize: 10,
                        fontWeight: .semibold,
                        hitSize: 24,
                        helpText: L10n.string("notch.dismiss", language: language),
                        action: onDismiss
                    )
                }
                // The 22 pt circle already sits 1 pt inside its 24 pt hit target.
                .padding(.trailing, headerInset - 1)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)
            .opacity(isShrinkingToWing ? 0 : 1)
            .allowsHitTesting(!isShrinkingToWing)
            .accessibilityHidden(isShrinkingToWing)
            .animation(reduceMotion ? SaumMotion.Notch.reducedFade : SaumMotion.quickFade, value: isShrinkingToWing)

            // Central rotating Hero AirPods stage: Stage 1 turns front, Stage 2 lifts worn bud(s),
            // Stage 3 smoothly shrinks into left wing while cross-dissolving from 3D to 2D.
            heroStage
                .frame(width: 176, height: 112)
                .scaleEffect(isShrinkingToWing ? targetGlyphScale : (appeared || reduceMotion ? 1.0 : 0.96))
                .offset(x: morphOffsetX, y: topBarHeight + morphOffsetY)
                .opacity(isShrinkingToWing ? 1.0 : (appeared ? 1.0 : 0))
                .animation(
                    reduceMotion ? nil : .spring(duration: AirPodsTurntableAlignment.morphFlightDuration, bounce: 0.04),
                    value: isShrinkingToWing
                )

            if isShrinkingToWing, let handoffNotice {
                NotchAudioConnectionCard(
                    notice: handoffNotice,
                    initialPose: handoffNotice.placement,
                    placementSteps: [],
                    title: handoffNotice.displayName ?? displayName,
                    language: language,
                    notchWidth: notchWidth,
                    notchHeight: notchHeight,
                    wingWidth: targetWingWidth,
                    detailsRevealed: true,
                    seamlessFromShowcase: true,
                    showcaseHandoffInFlight: true,
                    reduceMotion: reduceMotion,
                    handoffNamespace: readout
                )
                // The wing card becomes the sole source for each shared readout as it enters.
                .transition(.identity)
            }

            expandedReadout
                .padding(.top, topBarHeight + 108)
                .opacity(appeared && !isShrinkingToWing ? 1 : 0)
                .offset(y: reduceMotion || appeared ? 0 : 4)
                .animation(reduceMotion ? nil : SaumMotion.Notch.exit, value: isShrinkingToWing)
                .allowsHitTesting(appeared && !isPreparingOrShrinking)
                .accessibilityHidden(!appeared || isShrinkingToWing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if reduceMotion {
                appeared = true
                lidOpened = true
            } else {
                withAnimation(.spring(duration: 0.28, bounce: 0.04)) {
                    appeared = true
                }
                withAnimation(.spring(duration: 0.30, bounce: 0.06)) {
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

    private var expandedReadout: some View {
        VStack(spacing: 6) {
            Text(verbatim: displayName)
                .font(NotchType.headline(for: language))
                .foregroundStyle(NotchInk.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .airPodsReadout(.name, in: readout, isSource: !isShrinkingToWing)

            HStack(spacing: 14) {
                if !packet.model.hasChargingCase {
                    if let mainPct = packet.leftPercent ?? packet.rightPercent ?? packet.casePercent {
                        batteryBadge(
                            label: L10n.string("notch.airpods.headset_short", language: language),
                            percent: mainPct,
                            charging: packet.leftCharging || packet.rightCharging,
                            isHeadset: true
                        )
                        .airPodsReadout(.indicator, in: readout, isSource: !isShrinkingToWing)
                    }
                } else {
                    if let left = packet.leftPercent {
                        batteryBadge(
                            label: L10n.string("notch.audio.left_short", language: language),
                            percent: left,
                            charging: packet.leftCharging
                        )
                        .airPodsReadout(.left, in: readout, isSource: !isShrinkingToWing)
                    }
                    if let right = packet.rightPercent {
                        batteryBadge(
                            label: L10n.string("notch.audio.right_short", language: language),
                            percent: right,
                            charging: packet.rightCharging
                        )
                        .airPodsReadout(.right, in: readout, isSource: !isShrinkingToWing)
                    }
                    if let casePct = packet.casePercent {
                        batteryBadge(
                            label: L10n.string("notch.airpods.case_short", language: language),
                            percent: casePct,
                            charging: packet.caseCharging,
                            isCase: true
                        )
                        .airPodsReadout(.indicator, in: readout, isSource: !isShrinkingToWing)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            if isPairedToThisMac {
                Button(action: onConnect) {
                    HStack(spacing: 5) {
                        Image(systemName: isConnecting ? "waveform" : packet.model.deviceSymbolName)
                            .font(NotchType.micro)
                            .frame(width: 14)
                        Text(L10n.string(isConnecting ? "notch.airpods.connecting" : "notch.airpods.connect", language: language))
                            .font(NotchType.iconCompact)
                    }
                    .foregroundStyle(isConnecting ? NotchInk.tertiary : NotchInk.primary)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 104, minHeight: 26)
                    .contentShape(Capsule())
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [.white.opacity(0.16), .white.opacity(0.09)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .frame(minWidth: 24, minHeight: 24)
                .disabled(isConnecting)
            }
        }
        .padding(.horizontal, max(24, earRadius + 16))
    }

    func handleHeroAlignedToFront() {
        guard isPreparingOrShrinking else { return }
        morphStore.frontProgress = 1.0
        morphStore.poseProgress = 1.0
        onFrontAlignedForHandoff()
    }

    func morphBlend(at date: Date) -> Double {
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
    func midFlightMorphedStage<Content: View>(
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
            .animation(reduceMotion ? SaumMotion.Notch.reducedFade : nil, value: isShrinkingToWing)
        }
    }

    @ViewBuilder
    var heroStage: some View {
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

    func batteryBadge(
        label: String,
        percent: Int,
        charging: Bool,
        isCase: Bool = false,
        isHeadset: Bool = false
    ) -> some View {
        let clamped = min(100, max(0, percent))
        let tint = NotchBatteryRingView<EmptyView>.ringColor(percent: clamped, isCharging: charging)

        return HStack(spacing: 6) {
            NotchBatteryRingView(
                percent: clamped,
                isCharging: charging,
                size: 18,
                lineWidth: 1.75,
                trackOpacity: 0.12
            ) {
                if isHeadset {
                    Image(systemName: packet.model.deviceSymbolName)
                        .font(NotchType.glyphNumeral.weight(.medium))
                        .foregroundStyle(NotchInk.secondary)
                } else if isCase {
                    Image(systemName: packet.model.caseSymbolName)
                        .font(NotchType.glyphNumeral.weight(.medium))
                        .foregroundStyle(NotchInk.secondary)
                } else {
                    Text(verbatim: label)
                        .font(NotchType.glyphNumeral)
                        .foregroundStyle(NotchInk.secondary)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(verbatim: "\(clamped)")
                    .font(NotchType.calloutMedium)
                    .monospacedDigit()
                    .foregroundStyle(NotchInk.secondary)
                Text(verbatim: "%")
                    .font(NotchType.micro.weight(.regular))
                    .foregroundStyle(NotchInk.tertiary)
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(NotchType.micro)
                        .foregroundStyle(tint)
                        .padding(.leading, 2)
                }
            }
        }
        .frame(height: 20)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }
}

/// Built-in real-time low-overhead Metal/SceneKit 3D AirPods stage synchronized directly with
/// `AirPods3DSceneRig` and `AirPodsCaseGlyph` geometry. Opens smoothly with earbuds seated
/// inside the charging tray, orbits calmly in studio lighting, and on handoff turns back to
/// dead-on front (`yaw = 0°, pitch = 0°`) while lifting only the worn earbud(s) out of the case.
