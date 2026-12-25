import SwiftUI
import SaumCore

/// Architecture: composes audio notices into local glyphs and serializes per-ear AirPods case poses on the main actor.
/// Invariant: vector cases stay on the 54 × 28 point canvas, and each placement update preserves unspecified ear state.
/// Troubleshooting: if a fast return is lost, inspect queued placement order and cancellation before changing animation timing.
enum AirPodsReadout {
    case name, left, right, indicator
}

extension View {
    @ViewBuilder
    func airPodsReadout(
        _ field: AirPodsReadout,
        in namespace: Namespace.ID?,
        isSource: Bool = true
    ) -> some View {
        if let namespace {
            matchedGeometryEffect(id: field, in: namespace, properties: .position, isSource: isSource)
        } else {
            self
        }
    }
}

struct NotchAudioConnectionCard: View {
    let notice: NotchAudioNotice
    let initialPose: NotchAudioNotice.Placement?
    let placementSteps: [NotchAudioNotice.Placement]
    let title: String
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let wingWidth: CGFloat?
    let detailsRevealed: Bool
    var seamlessFromShowcase: Bool = false
    var showcaseHandoffInFlight: Bool = false
    let reduceMotion: Bool
    /// During the flight, the showcase supplies the moving 3D glyph in the same coordinate space.
    var handoffNamespace: Namespace.ID? = nil
    @State private var wiredLinked = false
    @State private var sequencer = AirPodsMotionSequencer()
    @State private var batteryRingAppeared = false

    private var effectiveSteps: [NotchAudioNotice.Placement] {
        placementSteps.isEmpty ? [notice.placement] : placementSteps
    }

    private var detailsReveal: NotchDetailsReveal {
        NotchDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion, hiddenScale: 0.94, hiddenOffsetY: -4, fadeWhenReducedMotion: true)
    }

    private var settledGlyphScale: CGFloat {
        reduceMotion || seamlessFromShowcase || batteryRingAppeared ? 1.0 : 0.94
    }

    static let wideDetailsHeight: CGFloat = 32
    static let crowdedEarDetailsHeight: CGFloat = 58
    static let crowdedCompactDetailsHeight: CGFloat = 46

    static func wingWidth(cutout: CGRect, bar: CGRect, statusFrames: [CGRect]) -> CGFloat? {
        // Reserve outer corner clearance beyond each wing so icons & text breathe cleanly inside the curved wall.
        let available = NotchRestingLayout.sideClearance(cutout: cutout, menuBar: bar, statusFrames: statusFrames) - 10
        return available >= 44 ? min(72, available) : nil
    }

    // The showcase must land at the same scale as the connection card, including the raised lid.
    static func wingGlyphScale(wingWidth: CGFloat, notchHeight: CGFloat, hasChargingCase: Bool) -> CGFloat {
        let widthScale = min(1, max(0.60, (wingWidth - 10) / 54))
        guard hasChargingCase else { return widthScale }
        return min(widthScale, 0.92, max(0, notchHeight - 6) / 28)
    }

    var body: some View {
        // Keep one stable host in the accessibility tree across wide and compact
        // layouts. A conditional Group can distribute the identifier to branch
        // descendants, which made the live readout disappear from AX during
        // rapid preview transitions.
        ZStack {
            if let wingWidth {
                VStack(spacing: 0) {
                    NotchWingLayout(wing: wingWidth, cutout: notchWidth, height: notchHeight) {
                        glyph
                            .frame(width: 54, height: 28)
                            .scaleEffect(Self.wingGlyphScale(
                                wingWidth: wingWidth, notchHeight: notchHeight,
                                hasChargingCase: notice.kind == .airPods && resolvedModel?.hasChargingCase == true
                            ))
                    } trailing: {
                        indicator
                            .airPodsReadout(.indicator, in: handoffNamespace, isSource: handoffNamespace != nil)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        earReading(notice.battery?.leftPercent, side: "notch.audio.left_short")
                            .airPodsReadout(.left, in: handoffNamespace, isSource: handoffNamespace != nil)
                            .frame(width: wingWidth)
                        nameLabel
                            .airPodsReadout(.name, in: handoffNamespace, isSource: handoffNamespace != nil)
                            .frame(width: notchWidth)
                        earReading(notice.battery?.rightPercent, side: "notch.audio.right_short")
                            .airPodsReadout(.right, in: handoffNamespace, isSource: handoffNamespace != nil)
                            .frame(width: wingWidth)
                    }
                    .padding(.bottom, 6)
                    .frame(height: Self.wideDetailsHeight, alignment: .center)
                    .modifier(detailsReveal)
                }
            } else {
                VStack(spacing: 2) {
                    HStack(spacing: 5) {
                        glyph
                            .frame(width: 54, height: 28)
                            .scaleEffect(0.79)
                            .frame(width: 43, height: 28)
                        nameLabel
                            .airPodsReadout(.name, in: handoffNamespace, isSource: handoffNamespace != nil)
                            .frame(maxWidth: .infinity)
                            .modifier(detailsReveal)
                        indicator
                            .airPodsReadout(.indicator, in: handoffNamespace, isSource: handoffNamespace != nil)
                            .scaleEffect(0.90)
                            .frame(width: 42, alignment: .trailing)
                    }
                    .frame(height: notice.battery?.hasEarReadings == true ? 28 : 34)
                    if notice.battery?.hasEarReadings == true {
                        HStack(spacing: 0) {
                            earReading(notice.battery?.leftPercent, side: "notch.audio.left_short")
                                .airPodsReadout(.left, in: handoffNamespace, isSource: handoffNamespace != nil)
                            Spacer(minLength: 0)
                            earReading(notice.battery?.rightPercent, side: "notch.audio.right_short")
                                .airPodsReadout(.right, in: handoffNamespace, isSource: handoffNamespace != nil)
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 18, alignment: .center)
                        .modifier(detailsReveal)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .frame(width: notchWidth)
                .padding(.top, notchHeight + 2)
            }
        }
        .onAppear {
            guard !showcaseHandoffInFlight else { return }
            if !reduceMotion && !seamlessFromShowcase {
                withAnimation(SaumMotion.Notch.glyphSequence.delay(0.10)) {
                    batteryRingAppeared = true
                }
            } else {
                batteryRingAppeared = true
            }
            if notice.kind == .airPods {
                if reduceMotion {
                    sequencer.stop()
                } else {
                    sequencer.sync(
                        initialPose: initialPose ?? notice.previousPlacement,
                        steps: effectiveSteps,
                        reduceMotion: false
                    )
                }
            } else {
                let motion = SaumMotion.Notch.glyphSequence.delay(0.08)
                withAnimation(reduceMotion ? nil : motion) { wiredLinked = true }
            }
        }
        .onChange(of: effectiveSteps) { _, steps in
            guard !showcaseHandoffInFlight, notice.kind == .airPods, !reduceMotion else { return }
            sequencer.sync(
                initialPose: initialPose ?? notice.previousPlacement,
                steps: steps,
                reduceMotion: false
            )
        }
        .onChange(of: reduceMotion) { _, reduced in
            guard !showcaseHandoffInFlight, notice.kind == .airPods else { return }
            if reduced {
                sequencer.stop()
            } else {
                sequencer.sync(
                    initialPose: initialPose ?? notice.previousPlacement,
                    steps: effectiveSteps,
                    reduceMotion: false
                )
            }
        }
        .onDisappear {
            sequencer.stop()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("notch.audio.connection")
        .accessibilityLabel(Text(verbatim: accessibilityDescription))
    }

    private var nameLabel: some View {
        Text(verbatim: title)
            .font(NotchType.calloutTitle(for: language))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var resolvedModel: AirPodsModel? {
        notice.artworkModel(title: title)
    }

    private var reducedMotionPose: AirPodsCasePose {
        var result = AirPodsCasePose(placement: initialPose ?? notice.previousPlacement)
        for step in effectiveSteps {
            result = result.moving(to: step)
        }
        return result
    }

    @ViewBuilder
    private var glyph: some View {
        if showcaseHandoffInFlight {
            Color.clear.frame(width: 54, height: 28)
        } else if notice.kind == .headphones {
            WiredHeadphoneGlyph(progress: (reduceMotion || wiredLinked) ? 1 : 0)
                .accessibilityHidden(true)
        } else if let resolvedModel, !resolvedModel.hasChargingCase {
            OverEarHeadphoneGlyph(
                model: resolvedModel,
                progress: (reduceMotion || seamlessFromShowcase || batteryRingAppeared) ? 1 : 0
            )
            .accessibilityHidden(true)
        } else if let resolvedModel {
            let livePose = sequencer.pose ?? AirPodsCasePose(placement: initialPose ?? notice.previousPlacement)
            AirPodsCaseGlyph(
                model: resolvedModel,
                pose: reduceMotion ? reducedMotionPose : livePose
            )
            .accessibilityHidden(true)
        } else {
            Image(systemName: "earbuds")
                .font(NotchType.iconHero)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func earReading(_ level: Int?, side: String) -> some View {
        if let level {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(verbatim: L10n.string(side, language: language))
                    .font(NotchType.micro.weight(.medium))
                    .foregroundStyle(NotchInk.secondary)
                percentage(level)
                    .font(NotchType.micro.monospacedDigit())
            }
            .fixedSize()
            .transition(
                reduceMotion
                    ? .opacity
                    : .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(y: 2))
            )
        } else {
            Color.clear.frame(width: 0, height: 0)
        }
    }

    @ViewBuilder
    private var indicator: some View {
        let battery = notice.battery
        let main = battery?.hasEarReadings == true ? nil : battery?.mainPercent
        let model = resolvedModel
        let caseSymbol = model?.caseSymbolName ?? "earbuds.case"
        let deviceSymbol = model?.deviceSymbolName ?? "earbuds"
        let hasCase = model?.hasChargingCase ?? (notice.kind == .airPods)
        if let caseLevel = battery?.casePercent, hasCase {
            if let main {
                // Keep both rows aligned even when the narrowest wing cannot fit two full readouts.
                ViewThatFits(in: .horizontal) {
                    stackedLevels(main, caseLevel, deviceSymbol: deviceSymbol, caseSymbol: caseSymbol, showUnit: true)
                    stackedLevels(main, caseLevel, deviceSymbol: deviceSymbol, caseSymbol: caseSymbol, showUnit: false)
                }
                .padding(.horizontal, wingWidth == nil ? 0 : 4)
            } else {
                VStack(spacing: 1) {
                    Image(systemName: caseSymbol)
                        .font(NotchType.iconCompact)
                    percentage(caseLevel)
                        .font(NotchType.micro.monospacedDigit())
                }
            }
        } else if let main {
            let trimProgress = (reduceMotion || seamlessFromShowcase || batteryRingAppeared) ? CGFloat(main) / 100 : 0
            let ringColor = NotchBatteryRingView<EmptyView>.ringColor(percent: main)
            NotchBatteryRingView(
                percent: main,
                isCharging: false,
                size: NotchBatteryRingMetrics.standardSize,
                lineWidth: 2,
                trackOpacity: 0.22,
                progressOverride: trimProgress
            ) {
                Text(verbatim: String(main))
                    .font(NotchType.glyphNumeral)
                    .foregroundStyle(ringColor == SaumPalette.normal ? .white : ringColor)
            }
            .animation(reduceMotion ? nil : SaumMotion.Notch.glyphSettle, value: trimProgress)
        } else if hasCase && (notice.showsCaseReturn || notice.placement.bothInCase) {
            Image(systemName: caseSymbol)
                .font(NotchType.title.weight(.medium))
                .foregroundStyle(.white)
                .scaleEffect(settledGlyphScale)
        } else if model?.hasChargingCase == false {
            Image(systemName: deviceSymbol)
                .font(NotchType.title.weight(.medium))
                .foregroundStyle(NotchInk.primary)
                .scaleEffect(settledGlyphScale)
        } else {
            NotchUSBConfirmationGlyph(ready: true, reduceMotionOverride: reduceMotion)
        }
    }

    private func stackedLevels(_ main: Int, _ caseLevel: Int, deviceSymbol: String, caseSymbol: String, showUnit: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            compactLevel(main, symbol: deviceSymbol, showUnit: showUnit)
            compactLevel(caseLevel, symbol: caseSymbol, showUnit: showUnit)
        }
        .fixedSize()
    }

    private func compactLevel(_ level: Int, symbol: String, showUnit: Bool) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 13, height: 11)
            percentage(level, showUnit: showUnit)
        }
        .font(NotchType.micro)
    }

    private func percentage(_ level: Int, showUnit: Bool = true) -> some View {
        let tint = NotchBatteryRingView<EmptyView>.ringColor(percent: level)
        let value = showUnit ? Text(Double(level) / 100, format: .percent.precision(.fractionLength(0))) : Text(verbatim: String(level))
        return value
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(tint == SaumPalette.normal ? .white : tint)
    }

    private var accessibilityDescription: String {
        let statusKey: String
        if notice.placement.bothInCase { statusKey = "notch.audio.both_in_case" }
        else if notice.showsCaseReturn {
            statusKey = notice.previousPlacement?.left == true && notice.placement.left == false
                ? "notch.audio.left_in_case" : "notch.audio.right_in_case"
        } else { statusKey = "notch.audio.connected" }
        var parts = [title, L10n.string(statusKey, language: language)]
        if let battery = notice.battery {
            let readings = [("notch.audio.battery.left", battery.leftPercent),
                            ("notch.audio.battery.right", battery.rightPercent),
                            ("notch.audio.battery.main", battery.hasEarReadings ? nil : battery.mainPercent),
                            ("notch.audio.battery.case", battery.casePercent)]
            for (key, level) in readings {
                if let level { parts.append(L10n.format(key, language: language, level)) }
            }
        }
        return parts.joined(separator: L10n.string("notch.audio.battery.separator", language: language))
    }
}

private struct WiredHeadphoneGlyph: View, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static let barrelGradient = LinearGradient(
        colors: [Color(white: 0.99), Color(white: 0.85)],
        startPoint: .top,
        endPoint: .bottom
    )
    private static let tipGradient = LinearGradient(
        colors: [Color(white: 0.82), Color(white: 0.58)],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        let unit = min(max(progress, 0), 1)
        let portX: CGFloat = 46.5
        let plugCenterX = 31.0 + 12.4 * progress
        let flex = sin(unit * .pi)
        let seated = min(1, max(0, (progress - 0.78) / 0.22))
        let pulse = sin(seated * .pi)
        let cableEndX = plugCenterX - 6.0

        ZStack {
            // Subtle acoustic wave emitted from the headphone cup as the 3.5mm jack seats.
            if seated > 0.02 {
                Circle()
                    .stroke(.white.opacity(0.45 * (1 - seated)), lineWidth: 1.0)
                    .frame(width: 14 + 10 * seated, height: 14 + 10 * seated)
                    .position(x: 12.5, y: 11.5)
            }

            Image(systemName: "headphones")
                .font(NotchType.title.weight(.medium))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color(white: 0.99), Color(white: 0.84)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .scaleEffect(1.0 + 0.07 * pulse)
                .position(x: 12.5, y: 11.5)

            // Mask the right edge at the port slot so the metallic 3.5mm tip slides cleanly into the jack.
            ZStack {
                Path { cable in
                    cable.move(to: CGPoint(x: 17.0, y: 18.0))
                    cable.addCurve(
                        to: CGPoint(x: cableEndX, y: 13.5),
                        control1: CGPoint(x: 19.0, y: 22.0 + 1.0 * flex),
                        control2: CGPoint(x: cableEndX - 4.0, y: 13.5 + 3.0 * (1 - unit) - 1.2 * flex)
                    )
                }
                .stroke(.white.opacity(0.78), style: StrokeStyle(lineWidth: 1.45, lineCap: .round))

                // Proportioned 3.5mm TRS audio plug matching the USB peripheral language
                HStack(spacing: -0.3) {
                    RoundedRectangle(cornerRadius: 1.6, style: .continuous)
                        .fill(Self.barrelGradient)
                        .overlay {
                            RoundedRectangle(cornerRadius: 1.6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.5), lineWidth: 0.45)
                        }
                        .frame(width: 7.5, height: 4.6)

                    Capsule(style: .continuous)
                        .fill(Self.tipGradient)
                        .frame(width: 6.2, height: 2.0)
                        .overlay {
                            HStack(spacing: 1.5) {
                                Rectangle().fill(.black.opacity(0.85)).frame(width: 0.8, height: 2.0)
                                Rectangle().fill(.black.opacity(0.85)).frame(width: 0.8, height: 2.0)
                            }
                            .offset(x: 0.5)
                        }
                }
                .position(x: plugCenterX, y: 13.5)
            }
            .mask(
                Rectangle()
                    .frame(width: portX + 0.5, height: 25)
                    .frame(maxWidth: .infinity, alignment: .leading)
            )

            // Shared vertical hardware port slot (unified with USB flash drive & USB-C cable)
            NotchHardwarePortSlot(activeGlow: pulse * 0.90)
                .position(x: portX, y: 13.5)
        }
        .foregroundStyle(.white)
        .frame(width: 54, height: 25)
        // Fit the seated 45 pt silhouette to 38 pt as one unit, including the cable mask.
        // Its optical center is 1 pt left of the canvas midpoint.
        .scaleEffect(0.84)
        .offset(x: 1)
    }
}

/// Plays per-ear AirPods case movements in arrival order without cancelling an in-flight
/// ear return when the second ear arrives rapidly, closing the lid only after all steps settle.
@MainActor
@Observable
private final class AirPodsMotionSequencer {
    var pose: AirPodsCasePose?

    private var queuedSteps: [NotchAudioNotice.Placement] = []
    private var syncedStepCount = 0
    private var runnerTask: Task<Void, Never>?
    private var earLiftAt: ContinuousClock.Instant?
    private var lidCloseAt: ContinuousClock.Instant?
    private var nextStepEarliest: ContinuousClock.Instant?
    private var hasAnimatedAtLeastOnce = false

    func sync(
        initialPose: NotchAudioNotice.Placement?,
        steps: [NotchAudioNotice.Placement],
        reduceMotion: Bool
    ) {
        if pose == nil {
            pose = AirPodsCasePose(placement: initialPose)
        }
        guard !steps.isEmpty else { return }

        if reduceMotion {
            runnerTask?.cancel()
            runnerTask = nil
            queuedSteps.removeAll(keepingCapacity: false)
            earLiftAt = nil
            lidCloseAt = nil
            nextStepEarliest = nil
            syncedStepCount = steps.count
            var finalPose = pose ?? AirPodsCasePose(placement: initialPose)
            for step in steps {
                finalPose = finalPose.moving(to: step)
            }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pose = finalPose
            }
            hasAnimatedAtLeastOnce = true
            return
        }

        if steps.count > syncedStepCount {
            let newSteps = steps[syncedStepCount...]
            syncedStepCount = steps.count
            for step in newSteps where queuedSteps.last != step {
                queuedSteps.append(step)
            }
        }

        if runnerTask == nil && !queuedSteps.isEmpty {
            runnerTask = Task { [weak self] in
                await self?.drainQueue()
            }
        }
    }

    func stop() {
        runnerTask?.cancel()
        runnerTask = nil
    }

    private func drainQueue() async {
        defer { runnerTask = nil }

        // Weighted, unhurried magnetic AirPods case springs: deliberate lid flip, smooth arc lift-out,
        // tactile return descent, and gentle magnetic snap shut — sequenced without interrupting in-flight ears.
        let earLiftMotion = SaumMotion.Notch.glyphSequence
        let earSeatMotion = SaumMotion.Notch.glyphSettle
        let lidOpenMotion = SaumMotion.Notch.glyphEmphasis
        let lidCloseMotion = SaumMotion.Notch.glyphEmphasis

        while !Task.isCancelled {
            guard !queuedSteps.isEmpty else {
                // Close the magnetic lid only after all queued ear motions finish and both ears are seated.
                if let current = pose, current.lidOpen, !current.leftLifted, !current.rightLifted {
                    if let lidCloseAt, lidCloseAt > .now {
                        try? await Task.sleep(until: lidCloseAt, clock: .continuous)
                        guard !Task.isCancelled else { return }
                    }
                    guard queuedSteps.isEmpty else { continue }
                    if var closing = pose, closing.lidOpen, !closing.leftLifted, !closing.rightLifted {
                        closing.lidOpen = false
                        withAnimation(lidCloseMotion) { pose = closing }
                    }
                }
                return
            }

            if let nextStepEarliest, nextStepEarliest > .now {
                try? await Task.sleep(until: nextStepEarliest, clock: .continuous)
                guard !Task.isCancelled else { return }
            }

            let step = queuedSteps.removeFirst()
            var current = pose ?? AirPodsCasePose(placement: nil)
            let target = current.moving(to: step)

            let seatsLeft = current.leftLifted && !target.leftLifted
            let seatsRight = current.rightLifted && !target.rightLifted
            let liftsLeft = !current.leftLifted && target.leftLifted
            let liftsRight = !current.rightLifted && target.rightLifted

            if seatsLeft || seatsRight {
                // On a freshly opened case-return card, allow a brief beat for the notch wing to clear
                // the camera cutout so the first ear's descent is clearly visible before the second begins.
                if !hasAnimatedAtLeastOnce && current.lidOpen {
                    try? await Task.sleep(for: .milliseconds(75), clock: .continuous)
                    guard !Task.isCancelled else { return }
                }
                current.leftLifted = current.leftLifted && target.leftLifted
                current.rightLifted = current.rightLifted && target.rightLifted
                let now = ContinuousClock.now
                lidCloseAt = now.advanced(by: .milliseconds(310))
                nextStepEarliest = now.advanced(by: .milliseconds(320))
                hasAnimatedAtLeastOnce = true
                withAnimation(earSeatMotion) { pose = current }
            }

            if liftsLeft || liftsRight {
                if !current.lidOpen {
                    current.lidOpen = true
                    earLiftAt = ContinuousClock.now.advanced(by: .milliseconds(165))
                    withAnimation(lidOpenMotion) { pose = current }
                }
                if let earLiftAt, earLiftAt > .now {
                    try? await Task.sleep(until: earLiftAt, clock: .continuous)
                    guard !Task.isCancelled else { return }
                }
                current.leftLifted = target.leftLifted
                current.rightLifted = target.rightLifted
                let now = ContinuousClock.now
                nextStepEarliest = now.advanced(by: .milliseconds(300))
                hasAnimatedAtLeastOnce = true
                withAnimation(earLiftMotion) { pose = current }
            }

            if !seatsLeft && !seatsRight && !liftsLeft && !liftsRight {
                hasAnimatedAtLeastOnce = true
            }
        }
    }
}
