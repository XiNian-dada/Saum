import SwiftUI
import SaumCore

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
    let reduceMotion: Bool
    @State private var wiredLinked = false
    @State private var sequencer = AirPodsMotionSequencer()
    @State private var batteryRingAppeared = false

    private var effectiveSteps: [NotchAudioNotice.Placement] {
        placementSteps.isEmpty ? [notice.placement] : placementSteps
    }

    static let wideDetailsHeight: CGFloat = 32
    static let crowdedEarDetailsHeight: CGFloat = 58
    static let crowdedCompactDetailsHeight: CGFloat = 46

    static func wingWidth(cutout: CGRect, bar: CGRect, statusFrames: [CGRect]) -> CGFloat? {
        // Reserve outer corner clearance beyond each wing so icons & text breathe cleanly inside the curved wall.
        let available = NotchRestingLayout.sideClearance(cutout: cutout, menuBar: bar, statusFrames: statusFrames) - 10
        return available >= 44 ? min(72, available) : nil
    }

    var body: some View {
        Group {
            if let wingWidth {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        glyph.scaleEffect(min(1, max(0.60, (wingWidth - 10) / 54))).frame(width: wingWidth)
                        Color.clear.frame(width: notchWidth)
                        indicator.frame(width: wingWidth)
                    }
                    .frame(height: notchHeight)
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        earReading(notice.battery?.leftPercent, side: "notch.audio.left_short")
                            .frame(width: wingWidth)
                        nameLabel.frame(width: notchWidth)
                        earReading(notice.battery?.rightPercent, side: "notch.audio.right_short")
                            .frame(width: wingWidth)
                    }
                    .padding(.bottom, 6)
                    .frame(height: Self.wideDetailsHeight, alignment: .center)
                    .modifier(AudioDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                }
            } else {
                VStack(spacing: 2) {
                    HStack(spacing: 5) {
                        glyph.scaleEffect(0.79).frame(width: 32)
                        nameLabel.frame(maxWidth: .infinity)
                        indicator.scaleEffect(0.90).frame(width: 32)
                    }
                    .frame(height: notice.battery?.hasEarReadings == true ? 28 : 34)
                    if notice.battery?.hasEarReadings == true {
                        HStack(spacing: 0) {
                            earReading(notice.battery?.leftPercent, side: "notch.audio.left_short")
                            Spacer(minLength: 0)
                            earReading(notice.battery?.rightPercent, side: "notch.audio.right_short")
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 18, alignment: .center)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .frame(width: notchWidth)
                .modifier(AudioDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                .padding(.top, notchHeight + 2)
            }
        }
        .onAppear {
            if !reduceMotion {
                withAnimation(.spring(duration: 0.58, bounce: 0.12).delay(0.10)) {
                    batteryRingAppeared = true
                }
            } else {
                batteryRingAppeared = true
            }
            if notice.kind == .airPods {
                sequencer.sync(
                    initialPose: initialPose ?? notice.previousPlacement,
                    steps: effectiveSteps,
                    reduceMotion: reduceMotion
                )
            } else {
                let motion = Animation.spring(duration: 0.50, bounce: 0.16).delay(0.08)
                withAnimation(reduceMotion ? nil : motion) { wiredLinked = true }
            }
        }
        .onChange(of: effectiveSteps) { _, steps in
            guard notice.kind == .airPods else { return }
            sequencer.sync(
                initialPose: initialPose ?? notice.previousPlacement,
                steps: steps,
                reduceMotion: reduceMotion
            )
        }
        .onChange(of: reduceMotion) { _, reduced in
            guard notice.kind == .airPods else { return }
            sequencer.sync(
                initialPose: initialPose ?? notice.previousPlacement,
                steps: effectiveSteps,
                reduceMotion: reduced
            )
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
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.87)
    }

    private var resolvedModel: AirPodsModel {
        if let explicit = notice.model {
            return explicit
        }
        if let inferred = AirPodsModel.infer(from: [notice.displayName, title]) {
            return inferred
        }
        let compact = [notice.displayName, title]
            .compactMap { $0?.lowercased().filter { $0.isLetter || $0.isNumber } }
            .first { !$0.isEmpty } ?? ""
        if compact == "airpods" {
            return .airPodsGen1_2
        }
        return .airPodsPro2
    }

    @ViewBuilder
    private var glyph: some View {
        if notice.kind == .headphones {
            WiredHeadphoneGlyph(progress: (reduceMotion || wiredLinked) ? 1 : 0)
                .accessibilityHidden(true)
        } else if resolvedModel.isOverEar {
            OverEarHeadphoneGlyph(
                model: resolvedModel,
                progress: (reduceMotion || batteryRingAppeared) ? 1 : 0
            )
            .accessibilityHidden(true)
        } else {
            let basePose = sequencer.pose ?? AirPodsCasePose(placement: initialPose ?? notice.previousPlacement)
            AirPodsCaseGlyph(
                model: resolvedModel,
                pose: reduceMotion ? basePose.moving(to: notice.placement) : basePose
            )
            .transaction {
                if reduceMotion {
                    $0.animation = nil
                    $0.disablesAnimations = true
                }
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func earReading(_ level: Int?, side: String) -> some View {
        if let level {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(verbatim: L10n.string(side, language: language))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.69))
                percentage(level)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            }
            .fixedSize()
            .transition(
                reduceMotion
                    ? .opacity
                    : .opacity.combined(with: .scale(scale: 0.88)).combined(with: .offset(y: 2))
            )
        } else {
            Color.clear.frame(width: 0, height: 0)
        }
    }

    @ViewBuilder
    private var indicator: some View {
        let battery = notice.battery
        let main = battery?.hasEarReadings == true ? nil : battery?.mainPercent
        let caseSymbol = resolvedModel.caseSymbolName
        let deviceSymbol = resolvedModel.deviceSymbolName
        if let caseLevel = battery?.casePercent, resolvedModel.hasChargingCase {
            if let main {
                VStack(alignment: .trailing, spacing: 1) {
                    compactLevel(main, symbol: deviceSymbol)
                    compactLevel(caseLevel, symbol: caseSymbol)
                }
                .fixedSize()
            } else {
                VStack(spacing: 0) {
                    Image(systemName: caseSymbol)
                        .font(.system(size: 13, weight: .medium))
                    percentage(caseLevel)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                }
            }
        } else if let main {
            let trimProgress = (reduceMotion || batteryRingAppeared) ? CGFloat(main) / 100 : 0
            ZStack {
                Circle().strokeBorder(.white.opacity(0.22), lineWidth: 2)
                Circle()
                    .inset(by: 1)
                    .trim(from: 0, to: trimProgress)
                    .stroke(main <= 10 ? Color.red : (main <= 20 ? .orange : .green),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.12), value: trimProgress)
                percentage(main)
                    .font(.system(size: main == 100 ? 8 : 9, weight: .semibold, design: .rounded))
            }
            .frame(width: 25, height: 25)
        } else if resolvedModel.hasChargingCase && (notice.showsCaseReturn || notice.placement.bothInCase) {
            Image(systemName: caseSymbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .scaleEffect((reduceMotion || batteryRingAppeared) ? 1.0 : 0.94)
        } else if resolvedModel.isOverEar {
            Image(systemName: deviceSymbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .scaleEffect((reduceMotion || batteryRingAppeared) ? 1.0 : 0.94)
        } else {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.green)
                .scaleEffect((reduceMotion || batteryRingAppeared) ? 1.0 : 0.94)
        }
    }

    private func compactLevel(_ level: Int, symbol: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 9))
            percentage(level).font(.system(size: 9, weight: .semibold, design: .rounded))
        }
    }

    private func percentage(_ level: Int) -> some View {
        Text(Double(level) / 100, format: .percent.precision(.fractionLength(0)))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(level <= 10 ? Color.red : (level <= 20 ? .orange : .white))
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

private struct AudioDetailsReveal: ViewModifier {
    let revealed: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let visible = revealed || reduceMotion
        content
            .blur(radius: visible ? 0 : 3)
            .scaleEffect(visible ? 1 : 0.94, anchor: .top)
            .offset(y: visible ? 0 : -4)
            .opacity(revealed ? 1 : 0)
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
                .font(.system(size: 16.5, weight: .medium))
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
        let earLiftMotion = Animation.spring(duration: 0.46, bounce: 0.16)
        let earSeatMotion = Animation.spring(duration: 0.38, bounce: 0.08)
        let lidOpenMotion = Animation.spring(duration: 0.36, bounce: 0.18)
        let lidCloseMotion = Animation.spring(duration: 0.34, bounce: 0.12)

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

struct AirPodsCasePose {
    var lidOpen: Bool
    var leftLifted: Bool
    var rightLifted: Bool

    init(lidOpen: Bool, leftLifted: Bool, rightLifted: Bool) {
        self.lidOpen = lidOpen
        self.leftLifted = leftLifted
        self.rightLifted = rightLifted
    }

    init(placement: NotchAudioNotice.Placement?) {
        leftLifted = placement?.left == true
        rightLifted = placement?.right == true
        lidOpen = leftLifted || rightLifted
    }

    func moving(to placement: NotchAudioNotice.Placement) -> Self {
        var pose = self
        // A missing update leaves that ear where it was last shown.
        pose.leftLifted = placement.left ?? leftLifted
        pose.rightLifted = placement.right ?? rightLifted
        let bothSeated = placement.left == false && placement.right == false
        pose.lidOpen = pose.leftLifted || pose.rightLifted || (lidOpen && !bothSeated)
        return pose
    }
}

// MARK: - Model-Proportioned Charging Case + Refined Vector Earbuds

/// Renders an Apple / Beats charging case in each model's authentic physical aspect ratio
/// with continuous hinged lid, recessed twin earbud wells, front occlusion, and model-distinct
/// hand-drawn vector earbuds driven by the magnetic lift / return sequencer.
struct AirPodsCaseGlyph: View {
    let model: AirPodsModel
    let pose: AirPodsCasePose

    private struct CaseSpec {
        let width: CGFloat
        let bodyHeight: CGFloat
        let lidHeight: CGFloat
        let cornerRadius: CGFloat
        let lidOpenScaleY: CGFloat
        let budOriginSpreadX: CGFloat
        let budSpreadX: CGFloat
        let budLiftY: CGFloat
        let budSeatedTilt: CGFloat
        let isDarkShell: Bool
        let hidesClosedLED: Bool
        let hasLanyardLoop: Bool
    }

    /// Physical millimeter ratios scaled into the `54 × 28` Dynamic Island wing stage:
    /// - AirPods 1/2: 44.3 × 53.5 mm (0.83:1 tall slender case)
    /// - AirPods 3:   54.4 × 46.4 mm (1.17:1 compact rounded case)
    /// - AirPods 4:   50.1 × 46.2 mm (1.08:1 ultra-compact square-rounded case, hidden closed LED)
    /// - AirPods Pro 1/2: 60.6 × 45.2 mm (1.34:1 wide Pro case; Pro 2 adds lanyard loop)
    /// - AirPods Pro 3:   62.2 × 47.2 mm (1.32:1 broader Pro 3 case, hidden closed LED)
    /// - Beats Fit Pro:   59.0 × 46.0 mm (1.28:1 dark satin pebble clamshell)
    private var spec: CaseSpec {
        switch model {
        case .airPodsGen1_2:
            CaseSpec(
                width: 15.8, bodyHeight: 11.4, lidHeight: 7.0, cornerRadius: 4.4,
                lidOpenScaleY: 1.38, budOriginSpreadX: 3.4, budSpreadX: 11.8, budLiftY: -10.4,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: false, hasLanyardLoop: false
            )
        case .airPodsGen3:
            CaseSpec(
                width: 19.8, bodyHeight: 10.6, lidHeight: 6.4, cornerRadius: 4.8,
                lidOpenScaleY: 1.44, budOriginSpreadX: 4.3, budSpreadX: 11.2, budLiftY: -10.2,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: false, hasLanyardLoop: false
            )
        case .airPodsGen4:
            CaseSpec(
                width: 18.2, bodyHeight: 10.6, lidHeight: 6.4, cornerRadius: 4.8,
                lidOpenScaleY: 1.44, budOriginSpreadX: 4.0, budSpreadX: 11.2, budLiftY: -10.2,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: true, hasLanyardLoop: false
            )
        case .airPodsPro1:
            CaseSpec(
                width: 22.8, bodyHeight: 10.8, lidHeight: 6.6, cornerRadius: 5.0,
                lidOpenScaleY: 1.44, budOriginSpreadX: 4.7, budSpreadX: 11.4, budLiftY: -10.4,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: false, hasLanyardLoop: false
            )
        case .airPodsPro3:
            CaseSpec(
                width: 23.4, bodyHeight: 11.2, lidHeight: 6.6, cornerRadius: 5.1,
                lidOpenScaleY: 1.44, budOriginSpreadX: 4.9, budSpreadX: 11.4, budLiftY: -10.4,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: true, hasLanyardLoop: true
            )
        case .beatsEarbuds:
            CaseSpec(
                width: 22.0, bodyHeight: 10.2, lidHeight: 6.4, cornerRadius: 6.4,
                lidOpenScaleY: 1.42, budOriginSpreadX: 4.8, budSpreadX: 11.2, budLiftY: -10.0,
                budSeatedTilt: 0.36, isDarkShell: true, hidesClosedLED: false, hasLanyardLoop: false
            )
        default:
            // AirPods Pro 2 (canonical Pro default)
            CaseSpec(
                width: 22.8, bodyHeight: 10.8, lidHeight: 6.6, cornerRadius: 5.0,
                lidOpenScaleY: 1.44, budOriginSpreadX: 4.7, budSpreadX: 11.4, budLiftY: -10.4,
                budSeatedTilt: 0, isDarkShell: false, hidesClosedLED: false, hasLanyardLoop: true
            )
        }
    }

    private var shellGradient: LinearGradient {
        if spec.isDarkShell {
            return LinearGradient(
                colors: [Color(white: 0.36), Color(white: 0.17)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color(white: 0.99), Color(white: 0.87)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var cylindricalEdgeShade: LinearGradient {
        let edgeOpacity: Double = spec.isDarkShell ? 0.28 : 0.11
        return LinearGradient(
            stops: [
                .init(color: Color.black.opacity(edgeOpacity), location: 0.0),
                .init(color: .clear, location: 0.16),
                .init(color: .clear, location: 0.84),
                .init(color: Color.black.opacity(edgeOpacity), location: 1.0)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private static let cavityGradient = LinearGradient(
        colors: [Color(white: 0.11), Color(white: 0.21)],
        startPoint: .top,
        endPoint: .bottom
    )
    private static let activeLED = Color(red: 0.20, green: 0.86, blue: 0.42)

    var body: some View {
        let g = spec
        let centerX: CGFloat = 27.0
        // Optically center the closed case in the wing; settle downward on open for lid & lifted-earbud headroom.
        let closedLiftY: CGFloat = pose.lidOpen ? 0.0 : -2.6
        let bottomEdge: CGFloat = 27.2
        let bodyTopY = bottomEdge - g.bodyHeight
        let bodyCenterY = bottomEdge - g.bodyHeight * 0.5
        let seamY = bodyTopY + 0.25
        let lidCenterY = bodyTopY - g.lidHeight * 0.5 + 0.15
        let lidBottomCorner: CGFloat = pose.lidOpen ? g.cornerRadius * 0.82 : 0.6

        ZStack {
            // Single continuous top lid contour — crisp flat bottom meeting the body when shut (no pinched waist),
            // rounding smoothly into the open clamshell silhouette when hinged upward.
            let lidShape = UnevenRoundedRectangle(
                topLeadingRadius: g.cornerRadius,
                bottomLeadingRadius: lidBottomCorner,
                bottomTrailingRadius: lidBottomCorner,
                topTrailingRadius: g.cornerRadius,
                style: .continuous
            )
            lidShape
                .fill(shellGradient)
                .overlay { lidShape.fill(cylindricalEdgeShade).opacity(pose.lidOpen ? 0 : 1) }
                .overlay {
                    ZStack {
                        lidShape.fill(Self.cavityGradient)
                        // Subtle twin recessed earbud moldings inside the open lid cavity.
                        HStack(spacing: g.width * 0.09) {
                            Ellipse()
                                .fill(Color.black.opacity(0.46))
                                .frame(width: g.width * 0.31, height: g.lidHeight * 0.62)
                            Ellipse()
                                .fill(Color.black.opacity(0.46))
                                .frame(width: g.width * 0.31, height: g.lidHeight * 0.62)
                        }
                        .offset(y: -0.2)
                    }
                    .clipShape(lidShape)
                    .opacity(pose.lidOpen ? 1 : 0)
                }
                .overlay {
                    lidShape.strokeBorder(
                        Color.white.opacity(pose.lidOpen ? 0.80 : (g.isDarkShell ? 0.34 : 0.48)),
                        lineWidth: pose.lidOpen ? 0.85 : 0.55
                    )
                }
                .frame(width: g.width, height: g.lidHeight)
                .scaleEffect(x: pose.lidOpen ? 0.94 : 1.0, y: pose.lidOpen ? g.lidOpenScaleY : 1.0, anchor: .bottom)
                .position(x: centerX, y: lidCenterY)

            // Subtle rear metallic hinge pill visible along the open tray rim.
            Capsule()
                .fill(Color(white: g.isDarkShell ? 0.46 : 0.72).opacity(pose.lidOpen ? 0.52 : 0))
                .frame(width: g.width * 0.28, height: 0.9)
                .position(x: centerX, y: seamY - 0.55)

            // Left and right vector earbuds sit behind the front lower case wall until they clear the rim.
            ZStack {
                earbud(right: false, lifted: pose.leftLifted, spec: g, centerX: centerX, seamY: seamY)
                earbud(right: true, lifted: pose.rightLifted, spec: g, centerX: centerX, seamY: seamY)
            }
            .opacity(pose.lidOpen ? 1 : 0)

            // Front lower charging case body with crisp flat upper rim matching real Apple/Beats hardware.
            let bodyShape = UnevenRoundedRectangle(
                topLeadingRadius: 0.9,
                bottomLeadingRadius: g.cornerRadius,
                bottomTrailingRadius: g.cornerRadius,
                topTrailingRadius: 0.9,
                style: .continuous
            )
            bodyShape
                .fill(shellGradient)
                .overlay { bodyShape.fill(cylindricalEdgeShade) }
                .overlay {
                    bodyShape.strokeBorder(Color.white.opacity(g.isDarkShell ? 0.30 : 0.48), lineWidth: 0.55)
                }
                .frame(width: g.width, height: g.bodyHeight)
                .position(x: centerX, y: bodyCenterY)

            // Crisp horizontal lid seam and shallow centered thumb-lip recess (softens once lid opens).
            Capsule()
                .fill(.black.opacity(g.isDarkShell ? 0.58 : 0.30))
                .frame(width: g.width - 1.2, height: 0.55)
                .position(x: centerX, y: seamY)
            Capsule()
                .fill(.black.opacity((g.isDarkShell ? 0.66 : 0.44) * (pose.lidOpen ? 0.16 : 1.0)))
                .frame(width: min(5.8, g.width * 0.28), height: 0.95)
                .position(x: centerX, y: seamY + 0.15)

            // Signature AirPods Pro 2 / Pro 3 right-side lanyard loop slot detail.
            if g.hasLanyardLoop {
                VStack(spacing: 0.7) {
                    Capsule().fill(Color.black.opacity(0.36)).frame(width: 0.7, height: 1.2)
                    Capsule().fill(Color.black.opacity(0.36)).frame(width: 0.7, height: 1.2)
                }
                .position(x: centerX + g.width * 0.5 - 0.55, y: bodyCenterY - 0.2)
            }

            // Front status LED (flush hidden on closed AirPods 4 / Pro 3; emerald glow when open).
            let closedLEDColor: Color = g.hidesClosedLED
                ? .clear
                : (g.isDarkShell ? .white.opacity(0.30) : .black.opacity(0.34))
            Circle()
                .fill(pose.lidOpen ? Self.activeLED : closedLEDColor)
                .frame(width: 1.7, height: 1.7)
                .shadow(color: pose.lidOpen ? Self.activeLED.opacity(0.85) : .clear, radius: 1.8)
                .position(x: centerX, y: bodyCenterY + 0.3)
        }
        .offset(y: closedLiftY)
        .frame(width: 54, height: 28)
    }

    private func earbud(right: Bool, lifted: Bool, spec g: CaseSpec, centerX: CGFloat, seamY: CGFloat) -> some View {
        let direction: CGFloat = right ? 1 : -1
        let startY = seamY + 2.4
        return AirPodsVectorEarbud(model: model, right: right)
            .modifier(
                AirPodsEarLift(
                    lift: lifted ? 1 : 0,
                    direction: direction,
                    spreadX: g.budSpreadX,
                    liftY: g.budLiftY,
                    seatedTilt: g.budSeatedTilt
                )
            )
            .position(x: centerX + direction * g.budOriginSpreadX, y: startY)
    }
}

private struct AirPodsEarLift: GeometryEffect {
    var lift: CGFloat
    let direction: CGFloat
    var spreadX: CGFloat = 11.4
    var liftY: CGFloat = -10.4
    var seatedTilt: CGFloat = 0

    nonisolated var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    nonisolated func effectValue(size: CGSize) -> ProjectionTransform {
        // Lead vertically to clear the front rim, then fan along a clean arc with subtle mid-flight tilt.
        let unit = min(max(lift, 0), 1)
        let arc = max(0, lift)
        let tx = direction * spreadX * arc * arc
        let ty = liftY * lift
        let angle = direction * (seatedTilt * (1 - unit) + 0.18 * sin(unit * .pi))
        let scale = 0.86 + 0.14 * unit
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        var transform = CGAffineTransform(translationX: tx + cx, y: ty + cy)
        transform = transform.rotated(by: angle)
        transform = transform.scaledBy(x: scale, y: scale)
        transform = transform.translatedBy(x: -cx, y: -cy)
        return ProjectionTransform(transform)
    }
}

// MARK: - Per-Model Hand-Drawn Vector Earbuds

/// Pure SwiftUI vector earbud silhouettes modeled after each Apple AirPods & Beats generation.
/// Left earbuds draw natively and Right earbuds mirror horizontally for exact bilateral symmetry.
/// Orientation convention:
/// - AirPods 3 / 4 / Pro 1 / Pro 2 / Pro 3 / Beats Fit Pro: Left speaker/silicone tip points RIGHT (inward);
///   Right speaker/silicone tip points LEFT (inward), matching the real front-facing charging case.
/// - AirPods 1 / 2: classic tall slender silhouette with long vertical stem & round acoustic head.
private struct AirPodsVectorEarbud: View {
    let model: AirPodsModel
    let right: Bool

    private var canvasSize: CGSize {
        switch model {
        case .airPodsGen1_2: CGSize(width: 9.6, height: 14.4)
        case .airPodsGen3: CGSize(width: 10.6, height: 13.0)
        case .airPodsGen4: CGSize(width: 10.2, height: 12.6)
        case .airPodsPro1, .airPodsPro2: CGSize(width: 11.4, height: 13.4)
        case .airPodsPro3: CGSize(width: 11.4, height: 13.6)
        case .beatsEarbuds: CGSize(width: 11.4, height: 12.6)
        default: CGSize(width: 11.4, height: 13.4)
        }
    }

    var body: some View {
        let size = canvasSize
        Canvas { context, canvasSize in
            var ctx = context
            if right {
                ctx.translateBy(x: canvasSize.width, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            switch model {
            case .airPodsGen1_2:
                drawGen1_2(in: &ctx, size: canvasSize)
            case .airPodsGen3:
                drawGen3(in: &ctx, size: canvasSize)
            case .airPodsGen4:
                drawGen4(in: &ctx, size: canvasSize)
            case .airPodsPro1:
                drawPro(in: &ctx, size: canvasSize, generation: 1)
            case .airPodsPro3:
                drawPro(in: &ctx, size: canvasSize, generation: 3)
            case .beatsEarbuds:
                drawBeatsFitPro(in: &ctx, size: canvasSize)
            default:
                drawPro(in: &ctx, size: canvasSize, generation: 2)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func porcelainFill(in size: CGSize) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: [Color(white: 0.99), Color(white: 0.87)]),
            startPoint: CGPoint(x: 0, y: 0),
            endPoint: CGPoint(x: 0, y: size.height)
        )
    }

    private func stemFill(x0: CGFloat, x1: CGFloat) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: [Color(white: 0.82), Color(white: 0.98), Color(white: 0.86)]),
            startPoint: CGPoint(x: x0, y: 0),
            endPoint: CGPoint(x: x1, y: 0)
        )
    }

    private func siliconeFill(in rect: CGRect) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: [Color(white: 0.95), Color(white: 0.80)]),
            startPoint: CGPoint(x: rect.minX, y: rect.minY),
            endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
        )
    }

    // AirPods 1 / 2: iconic long slender vertical stem + classic smooth round acoustic head + silver tip.
    private func drawGen1_2(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Long slender stem on the right side (matching classic AirPods 1/2 front pair).
        let stemRect = CGRect(x: w * 0.58, y: h * 0.24, width: w * 0.25, height: h * 0.74)
        let stemPath = Path(roundedRect: stemRect, cornerRadius: w * 0.12)
        ctx.fill(stemPath, with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))

        // Silver metallic charging cap at the very bottom of the long stem.
        let capRect = CGRect(x: stemRect.minX + 0.15, y: stemRect.maxY - 1.25, width: stemRect.width - 0.3, height: 1.25)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: 0.6), with: .color(Color(white: 0.66)))

        // Smooth classic round acoustic head.
        var head = Path()
        head.move(to: CGPoint(x: w * 0.10, y: h * 0.22))
        head.addCurve(
            to: CGPoint(x: w * 0.56, y: h * 0.04),
            control1: CGPoint(x: w * 0.12, y: h * 0.07),
            control2: CGPoint(x: w * 0.34, y: h * 0.02)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.85, y: h * 0.30),
            control1: CGPoint(x: w * 0.78, y: h * 0.06),
            control2: CGPoint(x: w * 0.87, y: h * 0.18)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.58, y: h * 0.43),
            control1: CGPoint(x: w * 0.83, y: h * 0.40),
            control2: CGPoint(x: w * 0.70, y: h * 0.44)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.10, y: h * 0.22),
            control1: CGPoint(x: w * 0.34, y: h * 0.43),
            control2: CGPoint(x: w * 0.09, y: h * 0.34)
        )
        head.closeSubpath()
        ctx.fill(head, with: porcelainFill(in: size))
        ctx.stroke(head, with: .color(.white.opacity(0.42)), lineWidth: 0.45)

        // Optical sensor dot + top curved side vent.
        let sensor = CGRect(x: w * 0.26, y: h * 0.20, width: 1.35, height: 1.35)
        ctx.fill(Path(ellipseIn: sensor), with: .color(Color(white: 0.16)))

        var ventCtx = ctx
        ventCtx.translateBy(x: w * 0.63, y: h * 0.13)
        ventCtx.rotate(by: .degrees(38))
        ventCtx.fill(
            Path(roundedRect: CGRect(x: -1.1, y: -0.4, width: 2.2, height: 0.8), cornerRadius: 0.4),
            with: .color(Color(white: 0.20))
        )
    }

    // AirPods 3: shorter stem on outer-left, fuller contoured open-fit head pointing RIGHT (inward), prominent top-left black vent.
    private func drawGen3(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Short contoured stem on outer-left.
        let stemRect = CGRect(x: w * 0.16, y: h * 0.38, width: w * 0.27, height: h * 0.59)
        ctx.fill(Path(roundedRect: stemRect, cornerRadius: w * 0.13), with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))
        let capRect = CGRect(x: stemRect.minX + 0.15, y: stemRect.maxY - 1.1, width: stemRect.width - 0.3, height: 1.1)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: 0.55), with: .color(Color(white: 0.65)))

        // Contoured open-fit acoustic head sweeping right (inward).
        var head = Path()
        head.move(to: CGPoint(x: w * 0.07, y: h * 0.30))
        head.addCurve(
            to: CGPoint(x: w * 0.45, y: h * 0.04),
            control1: CGPoint(x: w * 0.06, y: h * 0.12),
            control2: CGPoint(x: w * 0.24, y: h * 0.03)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.36),
            control1: CGPoint(x: w * 0.72, y: h * 0.05),
            control2: CGPoint(x: w * 0.95, y: h * 0.20)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.62, y: h * 0.62),
            control1: CGPoint(x: w * 0.94, y: h * 0.54),
            control2: CGPoint(x: w * 0.79, y: h * 0.64)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.07, y: h * 0.30),
            control1: CGPoint(x: w * 0.38, y: h * 0.60),
            control2: CGPoint(x: w * 0.08, y: h * 0.47)
        )
        head.closeSubpath()
        ctx.fill(head, with: porcelainFill(in: size))
        ctx.stroke(head, with: .color(.white.opacity(0.42)), lineWidth: 0.45)

        // Prominent angled outer-top black vent (signature AirPods 3 detail).
        var ventCtx = ctx
        ventCtx.translateBy(x: w * 0.34, y: h * 0.24)
        ventCtx.rotate(by: .degrees(32))
        ventCtx.fill(
            Path(roundedRect: CGRect(x: -1.7, y: -0.95, width: 3.4, height: 1.9), cornerRadius: 0.95),
            with: .color(Color(white: 0.14))
        )

        // Inward-facing dark elliptical speaker nozzle on right edge.
        var speakerCtx = ctx
        speakerCtx.translateBy(x: w * 0.80, y: h * 0.44)
        speakerCtx.rotate(by: .degrees(28))
        speakerCtx.fill(
            Path(ellipseIn: CGRect(x: -0.9, y: -1.7, width: 1.8, height: 3.4)),
            with: .color(Color(white: 0.16))
        )
    }

    // AirPods 4: ultra-compact contoured open-fit head pointing RIGHT (inward), compact front sensor pill.
    private func drawGen4(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        // Compact short stem on outer-left.
        let stemRect = CGRect(x: w * 0.20, y: h * 0.40, width: w * 0.26, height: h * 0.57)
        ctx.fill(Path(roundedRect: stemRect, cornerRadius: w * 0.13), with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))
        let capRect = CGRect(x: stemRect.minX + 0.15, y: stemRect.maxY - 1.05, width: stemRect.width - 0.3, height: 1.05)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: 0.5), with: .color(Color(white: 0.65)))

        // Slightly sleeker, more compact AirPods 4 open-fit head sweeping right (inward).
        var head = Path()
        head.move(to: CGPoint(x: w * 0.10, y: h * 0.30))
        head.addCurve(
            to: CGPoint(x: w * 0.48, y: h * 0.05),
            control1: CGPoint(x: w * 0.10, y: h * 0.13),
            control2: CGPoint(x: w * 0.28, y: h * 0.04)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.92, y: h * 0.35),
            control1: CGPoint(x: w * 0.72, y: h * 0.06),
            control2: CGPoint(x: w * 0.93, y: h * 0.20)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.60, y: h * 0.60),
            control1: CGPoint(x: w * 0.91, y: h * 0.52),
            control2: CGPoint(x: w * 0.76, y: h * 0.62)
        )
        head.addCurve(
            to: CGPoint(x: w * 0.10, y: h * 0.30),
            control1: CGPoint(x: w * 0.37, y: h * 0.59),
            control2: CGPoint(x: w * 0.11, y: h * 0.46)
        )
        head.closeSubpath()
        ctx.fill(head, with: porcelainFill(in: size))
        ctx.stroke(head, with: .color(.white.opacity(0.42)), lineWidth: 0.45)

        // Subtle upper-rim acoustic slit + compact inner-front sensor pill (AirPods 4 signature).
        var topSlit = ctx
        topSlit.translateBy(x: w * 0.34, y: h * 0.12)
        topSlit.rotate(by: .degrees(-26))
        topSlit.fill(
            Path(roundedRect: CGRect(x: -1.15, y: -0.32, width: 2.3, height: 0.64), cornerRadius: 0.32),
            with: .color(Color(white: 0.20))
        )

        var sensorCtx = ctx
        sensorCtx.translateBy(x: w * 0.45, y: h * 0.31)
        sensorCtx.rotate(by: .degrees(34))
        sensorCtx.fill(
            Path(roundedRect: CGRect(x: -1.05, y: -0.58, width: 2.1, height: 1.16), cornerRadius: 0.58),
            with: .color(Color(white: 0.15))
        )

        // Inward-facing dark speaker port on right side.
        var speakerCtx = ctx
        speakerCtx.translateBy(x: w * 0.80, y: h * 0.40)
        speakerCtx.rotate(by: .degrees(20))
        speakerCtx.fill(
            Path(ellipseIn: CGRect(x: -0.85, y: -1.7, width: 1.7, height: 3.4)),
            with: .color(Color(white: 0.14))
        )
    }

    // AirPods Pro 1 / 2 / 3: short stem on outer-left, sculpted porcelain head, conical silicone ear tip
    // pointing RIGHT (inward) — matching Pro 3's true front-facing charging case orientation across all Pro gens!
    private func drawPro(in ctx: inout GraphicsContext, size: CGSize, generation: Int) {
        let w = size.width
        let h = size.height

        // Short Pro stem on outer-left.
        let stemRect = CGRect(x: w * 0.17, y: h * 0.37, width: w * 0.24, height: h * 0.60)
        ctx.fill(Path(roundedRect: stemRect, cornerRadius: w * 0.12), with: stemFill(x0: stemRect.minX, x1: stemRect.maxX))
        let capRect = CGRect(x: stemRect.minX + 0.15, y: stemRect.maxY - 1.15, width: stemRect.width - 0.3, height: 1.15)
        ctx.fill(Path(roundedRect: capRect, cornerRadius: 0.55), with: .color(Color(white: 0.64)))

        // Sculpted porcelain main acoustic body (Pro 3 is slightly sleeker/tapered).
        let bodyRight: CGFloat = generation == 3 ? 0.72 : 0.74
        var body = Path()
        body.move(to: CGPoint(x: w * 0.06, y: h * 0.28))
        body.addCurve(
            to: CGPoint(x: w * 0.38, y: h * 0.05),
            control1: CGPoint(x: w * 0.06, y: h * 0.12),
            control2: CGPoint(x: w * 0.21, y: h * 0.04)
        )
        body.addCurve(
            to: CGPoint(x: w * bodyRight, y: h * 0.30),
            control1: CGPoint(x: w * 0.58, y: h * 0.06),
            control2: CGPoint(x: w * bodyRight, y: h * 0.16)
        )
        body.addCurve(
            to: CGPoint(x: w * 0.44, y: h * 0.56),
            control1: CGPoint(x: w * bodyRight, y: h * 0.46),
            control2: CGPoint(x: w * 0.60, y: h * 0.57)
        )
        body.addCurve(
            to: CGPoint(x: w * 0.06, y: h * 0.28),
            control1: CGPoint(x: w * 0.24, y: h * 0.55),
            control2: CGPoint(x: w * 0.06, y: h * 0.42)
        )
        body.closeSubpath()
        ctx.fill(body, with: porcelainFill(in: size))
        ctx.stroke(body, with: .color(.white.opacity(0.45)), lineWidth: 0.45)

        // Distinct conical silicone ear tip extending RIGHT (inward).
        let tipRect = CGRect(x: w * 0.54, y: h * 0.17, width: w * 0.42, height: h * 0.44)
        var tip = Path()
        tip.move(to: CGPoint(x: w * 0.62, y: h * 0.19))
        tip.addCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.37),
            control1: CGPoint(x: w * 0.78, y: h * 0.16),
            control2: CGPoint(x: w * 0.96, y: h * 0.24)
        )
        tip.addCurve(
            to: CGPoint(x: w * 0.66, y: h * 0.60),
            control1: CGPoint(x: w * 0.93, y: h * 0.51),
            control2: CGPoint(x: w * 0.80, y: h * 0.62)
        )
        tip.addCurve(
            to: CGPoint(x: w * 0.62, y: h * 0.19),
            control1: CGPoint(x: w * 0.54, y: h * 0.54),
            control2: CGPoint(x: w * 0.52, y: h * 0.28)
        )
        tip.closeSubpath()
        ctx.fill(tip, with: siliconeFill(in: tipRect))
        ctx.stroke(tip, with: .color(Color(white: 0.68).opacity(0.85)), lineWidth: 0.45)

        // Subtle curved collar seam separating silicone tip from glossy porcelain shell.
        var collar = Path()
        collar.move(to: CGPoint(x: w * 0.62, y: h * 0.20))
        collar.addQuadCurve(
            to: CGPoint(x: w * 0.64, y: h * 0.57),
            control: CGPoint(x: w * 0.54, y: h * 0.39)
        )
        ctx.stroke(collar, with: .color(Color(white: 0.55).opacity(0.60)), lineWidth: 0.55)

        // Dark recessed acoustic port on the inward tip face.
        var portCtx = ctx
        portCtx.translateBy(x: w * 0.84, y: h * 0.41)
        portCtx.rotate(by: .degrees(24))
        let portW: CGFloat = generation == 1 ? 1.55 : 1.35
        let portH: CGFloat = generation == 1 ? 2.75 : 2.55
        portCtx.fill(
            Path(ellipseIn: CGRect(x: -portW * 0.5, y: -portH * 0.5, width: portW, height: portH)),
            with: .color(Color(white: 0.34))
        )
        portCtx.fill(
            Path(ellipseIn: CGRect(x: -portW * 0.32, y: -portH * 0.34, width: portW * 0.64, height: portH * 0.68)),
            with: .color(Color(white: 0.15))
        )

        // Generation-distinct outer acoustic vent:
        // - Pro 1: longer iconic angled side grille
        // - Pro 2: compact angled vent + top pressure relief slit
        // - Pro 3: sleeker rounded compact top-outer vent
        var ventCtx = ctx
        if generation == 1 {
            ventCtx.translateBy(x: w * 0.29, y: h * 0.24)
            ventCtx.rotate(by: .degrees(36))
            ventCtx.fill(
                Path(roundedRect: CGRect(x: -1.9, y: -0.62, width: 3.8, height: 1.24), cornerRadius: 0.62),
                with: .color(Color(white: 0.14))
            )
        } else if generation == 2 {
            ventCtx.translateBy(x: w * 0.30, y: h * 0.24)
            ventCtx.rotate(by: .degrees(34))
            ventCtx.fill(
                Path(roundedRect: CGRect(x: -1.35, y: -0.62, width: 2.7, height: 1.24), cornerRadius: 0.62),
                with: .color(Color(white: 0.14))
            )
            var topVent = ctx
            topVent.translateBy(x: w * 0.42, y: h * 0.11)
            topVent.rotate(by: .degrees(-12))
            topVent.fill(
                Path(roundedRect: CGRect(x: -1.1, y: -0.38, width: 2.2, height: 0.76), cornerRadius: 0.38),
                with: .color(Color(white: 0.18))
            )
        } else {
            ventCtx.translateBy(x: w * 0.28, y: h * 0.22)
            ventCtx.rotate(by: .degrees(34))
            ventCtx.fill(
                Path(roundedRect: CGRect(x: -1.25, y: -0.78, width: 2.5, height: 1.56), cornerRadius: 0.78),
                with: .color(Color(white: 0.14))
            )
        }
    }

    // Beats Fit Pro / Studio Buds: stemless satin-graphite ergonomic shell, sweeping curved secure-fit wingtip,
    // inward-facing silicone ear tip (Left points RIGHT), and unmistakable subtle Beats crimson accent.
    private func drawBeatsFitPro(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height

        let graphiteFill: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [Color(white: 0.46), Color(white: 0.20)]),
            startPoint: CGPoint(x: 0, y: 0),
            endPoint: CGPoint(x: 0, y: h)
        )

        // Sweeping curved secure-fit wingtip arching above the shell.
        var wing = Path()
        wing.move(to: CGPoint(x: w * 0.14, y: h * 0.42))
        wing.addCurve(
            to: CGPoint(x: w * 0.54, y: h * 0.05),
            control1: CGPoint(x: w * 0.08, y: h * 0.14),
            control2: CGPoint(x: w * 0.30, y: h * 0.02)
        )
        wing.addCurve(
            to: CGPoint(x: w * 0.44, y: h * 0.20),
            control1: CGPoint(x: w * 0.62, y: h * 0.08),
            control2: CGPoint(x: w * 0.56, y: h * 0.18)
        )
        wing.addCurve(
            to: CGPoint(x: w * 0.28, y: h * 0.40),
            control1: CGPoint(x: w * 0.30, y: h * 0.20),
            control2: CGPoint(x: w * 0.24, y: h * 0.28)
        )
        wing.closeSubpath()
        ctx.fill(wing, with: .color(Color(white: 0.36)))
        ctx.stroke(wing, with: .color(.white.opacity(0.32)), lineWidth: 0.45)

        // Compact rounded stemless acoustic body.
        let bodyRect = CGRect(x: w * 0.08, y: h * 0.30, width: w * 0.60, height: h * 0.58)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: w * 0.26)
        ctx.fill(bodyPath, with: graphiteFill)
        ctx.stroke(bodyPath, with: .color(.white.opacity(0.38)), lineWidth: 0.5)

        // Inward-facing dark silicone ear tip pointing RIGHT.
        var tip = Path()
        tip.move(to: CGPoint(x: w * 0.62, y: h * 0.38))
        tip.addCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.56),
            control1: CGPoint(x: w * 0.78, y: h * 0.36),
            control2: CGPoint(x: w * 0.95, y: h * 0.45)
        )
        tip.addCurve(
            to: CGPoint(x: w * 0.64, y: h * 0.80),
            control1: CGPoint(x: w * 0.94, y: h * 0.70),
            control2: CGPoint(x: w * 0.78, y: h * 0.82)
        )
        tip.closeSubpath()
        ctx.fill(tip, with: .color(Color(white: 0.52)))
        ctx.stroke(tip, with: .color(.white.opacity(0.34)), lineWidth: 0.45)

        // Subtle signature Beats crimson acoustic medallion dot on the outer face.
        let dotRect = CGRect(x: w * 0.28, y: h * 0.52, width: 2.1, height: 2.1)
        ctx.fill(Path(ellipseIn: dotRect), with: .color(Color(red: 0.91, green: 0.18, blue: 0.24)))
    }
}

// MARK: - Refined Vector Over-Ear Headsets (AirPods Max & Beats Over-Ear)

/// Pure SwiftUI vector over-ear headphones in Saum's crisp luminous peripheral language (no charging case).
/// - AirPods Max: open knit-mesh canopy headband + brushed aluminum earcups + Digital Crown nub.
/// - Beats Over-Ear: continuous satin-graphite arch headband + folding hinge collars + oval cushions + crimson accent.
private struct OverEarHeadphoneGlyph: View, Animatable {
    let model: AirPodsModel
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let unit = min(max(progress, 0), 1)
        let sweepPulse = sin(unit * .pi)
        let isMax = model == .airPodsMax
        let yawDegrees: Double = (isMax ? -22.0 : 20.0) * (1.0 - unit)
        let settleY: CGFloat = -2.2 * (1.0 - unit)
        let scale: CGFloat = 0.94 + 0.06 * unit

        ZStack {
            // Subtle studio halo pulse on magnetic arrival.
            if sweepPulse > 0.03 {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.18 * sweepPulse), .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: 15
                        )
                    )
                    .frame(width: 30, height: 26)
            }

            OverEarHeadphoneCanvas(isAirPodsMax: isMax)
                .frame(width: 28, height: 26)
                .overlay {
                    if sweepPulse > 0.03 {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [.clear, Color.white.opacity(0.45 * sweepPulse), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: 8, height: 30)
                            .rotationEffect(.degrees(20))
                            .offset(x: -16 + 32 * unit)
                            .mask {
                                OverEarHeadphoneCanvas(isAirPodsMax: isMax)
                                    .frame(width: 28, height: 26)
                            }
                    }
                }
                .rotation3DEffect(.degrees(yawDegrees), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                .offset(y: settleY)
        }
        .frame(width: 54, height: 28)
        .scaleEffect(scale)
        .opacity(0.76 + 0.24 * unit)
    }
}

private struct OverEarHeadphoneCanvas: View {
    let isAirPodsMax: Bool

    var body: some View {
        Canvas { ctx, size in
            if isAirPodsMax {
                drawAirPodsMax(in: ctx, size: size)
            } else {
                drawBeatsOverEar(in: ctx, size: size)
            }
        }
    }

    private func drawAirPodsMax(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let cx = w * 0.5

        // Translucent knit-mesh canopy inside the arched stainless frame.
        var canopy = Path()
        canopy.move(to: CGPoint(x: w * 0.16, y: h * 0.54))
        canopy.addCurve(
            to: CGPoint(x: w * 0.84, y: h * 0.54),
            control1: CGPoint(x: w * 0.15, y: h * 0.05),
            control2: CGPoint(x: w * 0.85, y: h * 0.05)
        )
        canopy.addLine(to: CGPoint(x: w * 0.78, y: h * 0.54))
        canopy.addCurve(
            to: CGPoint(x: w * 0.22, y: h * 0.54),
            control1: CGPoint(x: w * 0.78, y: h * 0.16),
            control2: CGPoint(x: w * 0.22, y: h * 0.16)
        )
        canopy.closeSubpath()
        ctx.fill(canopy, with: .color(Color.white.opacity(0.24)))

        // Outer stainless-steel arch rails + telescoping earcup stems.
        var outerBand = Path()
        outerBand.move(to: CGPoint(x: w * 0.15, y: h * 0.57))
        outerBand.addCurve(
            to: CGPoint(x: w * 0.85, y: h * 0.57),
            control1: CGPoint(x: w * 0.13, y: h * 0.04),
            control2: CGPoint(x: w * 0.87, y: h * 0.04)
        )
        ctx.stroke(
            outerBand,
            with: .linearGradient(
                Gradient(colors: [Color(white: 0.96), Color(white: 0.74)]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: h * 0.55)
            ),
            style: StrokeStyle(lineWidth: 1.55, lineCap: .round)
        )

        // Crisp inner arch border emphasizing AirPods Max's open knit canopy.
        var innerBand = Path()
        innerBand.move(to: CGPoint(x: w * 0.22, y: h * 0.48))
        innerBand.addCurve(
            to: CGPoint(x: w * 0.78, y: h * 0.48),
            control1: CGPoint(x: w * 0.24, y: h * 0.16),
            control2: CGPoint(x: w * 0.76, y: h * 0.16)
        )
        ctx.stroke(innerBand, with: .color(Color.white.opacity(0.55)), style: StrokeStyle(lineWidth: 0.75, lineCap: .round))

        // Brushed aluminum anodized earcups + soft inward memory-foam cushions.
        let aluminumFill: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [Color(white: 0.98), Color(white: 0.76)]),
            startPoint: CGPoint(x: 0, y: -6),
            endPoint: CGPoint(x: 0, y: 6)
        )
        for sign in [-1.0, 1.0] {
            var cupCtx = ctx
            cupCtx.translateBy(x: cx + CGFloat(sign) * w * 0.285, y: h * 0.72)
            cupCtx.rotate(by: .degrees(sign * -13))

            // Memory-foam inner cushion (facing inward toward center).
            let cushionRect = CGRect(x: sign < 0 ? 0.6 : -4.4, y: -5.4, width: 3.8, height: 10.8)
            cupCtx.fill(Path(roundedRect: cushionRect, cornerRadius: 1.9), with: .color(Color(white: 0.52)))
            let cushionInner = CGRect(x: sign < 0 ? 1.8 : -3.4, y: -4.4, width: 1.6, height: 8.8)
            cupCtx.fill(Path(roundedRect: cushionInner, cornerRadius: 0.8), with: .color(Color(white: 0.30)))

            // Rounded-rectangular anodized aluminum shell.
            let shellRect = CGRect(x: sign < 0 ? -3.4 : -1.0, y: -5.7, width: 4.4, height: 11.4)
            let shellPath = Path(roundedRect: shellRect, cornerRadius: 2.1)
            cupCtx.fill(shellPath, with: aluminumFill)
            cupCtx.stroke(shellPath, with: .color(.white.opacity(0.60)), lineWidth: 0.5)

            // Signature Digital Crown nub at top of right earcup.
            if sign > 0 {
                let crown = CGRect(x: 0.4, y: -6.7, width: 1.7, height: 1.35)
                cupCtx.fill(Path(roundedRect: crown, cornerRadius: 0.45), with: .color(Color(white: 0.90)))
            }
        }
    }

    private func drawBeatsOverEar(in ctx: GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let cx = w * 0.5

        // Continuous sculpted matte-graphite arch headband.
        var band = Path()
        band.move(to: CGPoint(x: w * 0.16, y: h * 0.60))
        band.addCurve(
            to: CGPoint(x: w * 0.84, y: h * 0.60),
            control1: CGPoint(x: w * 0.13, y: h * 0.04),
            control2: CGPoint(x: w * 0.87, y: h * 0.04)
        )
        ctx.stroke(
            band,
            with: .linearGradient(
                Gradient(colors: [Color(white: 0.48), Color(white: 0.26)]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: h * 0.60)
            ),
            style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
        )
        ctx.stroke(
            band,
            with: .color(.white.opacity(0.28)),
            style: StrokeStyle(lineWidth: 0.65, lineCap: .round)
        )

        // Metallic folding hinge collars.
        for sign in [-1.0, 1.0] {
            let hx = cx + CGFloat(sign) * w * 0.34
            ctx.fill(
                Path(roundedRect: CGRect(x: hx - 1.3, y: h * 0.49, width: 2.6, height: 1.15), cornerRadius: 0.4),
                with: .color(Color(white: 0.74))
            )
        }

        // Sculpted oval leatherette earcups + subtle crimson Beats medallion dot.
        let cupFill: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [Color(white: 0.46), Color(white: 0.22)]),
            startPoint: CGPoint(x: 0, y: -5.5),
            endPoint: CGPoint(x: 0, y: 5.5)
        )
        for sign in [-1.0, 1.0] {
            var cupCtx = ctx
            cupCtx.translateBy(x: cx + CGFloat(sign) * w * 0.275, y: h * 0.72)
            cupCtx.rotate(by: .degrees(sign * -14))

            // Padded oval inner leatherette cushion.
            let padRect = CGRect(x: sign < 0 ? 0.4 : -4.2, y: -5.2, width: 3.8, height: 10.4)
            cupCtx.fill(Path(ellipseIn: padRect), with: .color(Color(white: 0.18)))
            cupCtx.stroke(Path(ellipseIn: padRect), with: .color(.white.opacity(0.22)), lineWidth: 0.45)

            // Outer oval shell.
            let shellRect = CGRect(x: sign < 0 ? -3.3 : -1.1, y: -5.4, width: 4.4, height: 10.8)
            cupCtx.fill(Path(ellipseIn: shellRect), with: cupFill)
            cupCtx.stroke(Path(ellipseIn: shellRect), with: .color(.white.opacity(0.40)), lineWidth: 0.5)

            // Subtle Beats crimson medallion dot on the outer curve.
            let dotX: CGFloat = sign < 0 ? -2.2 : 0.6
            cupCtx.fill(
                Path(ellipseIn: CGRect(x: dotX, y: -0.9, width: 1.6, height: 1.8)),
                with: .color(Color(red: 0.91, green: 0.18, blue: 0.24))
            )
        }
    }
}
