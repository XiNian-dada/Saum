import SwiftUI
import SysPulseCore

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
                withAnimation(.spring(duration: 0.46, bounce: 0.14).delay(0.10)) {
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
                let motion = Animation.spring(duration: 0.34, bounce: 0.18).delay(0.08)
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

    @ViewBuilder
    private var glyph: some View {
        if notice.kind == .headphones {
            WiredHeadphoneGlyph(progress: (reduceMotion || wiredLinked) ? 1 : 0)
                .accessibilityHidden(true)
        } else {
            let basePose = sequencer.pose ?? AirPodsCasePose(placement: initialPose ?? notice.previousPlacement)
            AirPodsCaseGlyph(pose: reduceMotion ? basePose.moving(to: notice.placement) : basePose)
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
        if let caseLevel = battery?.casePercent {
            if let main {
                VStack(alignment: .trailing, spacing: 1) {
                    compactLevel(main, symbol: "headphones")
                    compactLevel(caseLevel, symbol: "airpodspro.chargingcase.wireless")
                }
                .fixedSize()
            } else {
                VStack(spacing: 0) {
                    Image(systemName: "airpodspro.chargingcase.wireless")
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
        } else if notice.showsCaseReturn || notice.placement.bothInCase {
            Image(systemName: "airpodspro.chargingcase.wireless")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .scaleEffect((reduceMotion || batteryRingAppeared) ? 1.0 : 0.86)
        } else {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.green)
                .scaleEffect((reduceMotion || batteryRingAppeared) ? 1.0 : 0.80)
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

        // Calibrated magnetic AirPods case springs: buoyant lift out of the cavity, crisp seated dock,
        // and tactile magnetic lid flip / snap — sequenced continuously without interrupting in-flight ears.
        let earLiftMotion = Animation.spring(duration: 0.28, bounce: 0.22)
        let earSeatMotion = Animation.spring(duration: 0.22, bounce: 0.08)
        let lidOpenMotion = Animation.spring(duration: 0.23, bounce: 0.24)
        let lidCloseMotion = Animation.spring(duration: 0.19, bounce: 0.14)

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
                lidCloseAt = now.advanced(by: .milliseconds(195))
                nextStepEarliest = now.advanced(by: .milliseconds(200))
                hasAnimatedAtLeastOnce = true
                withAnimation(earSeatMotion) { pose = current }
            }

            if liftsLeft || liftsRight {
                if !current.lidOpen {
                    current.lidOpen = true
                    earLiftAt = ContinuousClock.now.advanced(by: .milliseconds(115))
                    withAnimation(lidOpenMotion) { pose = current }
                }
                if let earLiftAt, earLiftAt > .now {
                    try? await Task.sleep(until: earLiftAt, clock: .continuous)
                    guard !Task.isCancelled else { return }
                }
                current.leftLifted = target.leftLifted
                current.rightLifted = target.rightLifted
                let now = ContinuousClock.now
                nextStepEarliest = now.advanced(by: .milliseconds(190))
                hasAnimatedAtLeastOnce = true
                withAnimation(earLiftMotion) { pose = current }
            }

            if !seatsLeft && !seatsRight && !liftsLeft && !liftsRight {
                hasAnimatedAtLeastOnce = true
            }
        }
    }
}

private struct AirPodsCasePose {
    var lidOpen: Bool
    var leftLifted: Bool
    var rightLifted: Bool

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

private struct AirPodsCaseGlyph: View {
    let pose: AirPodsCasePose

    private static let shellGradient = LinearGradient(
        colors: [Color(white: 0.99), Color(white: 0.86)],
        startPoint: .top,
        endPoint: .bottom
    )
    private static let cavityGradient = LinearGradient(
        colors: [Color(white: 0.11), Color(white: 0.22)],
        startPoint: .top,
        endPoint: .bottom
    )
    private static let activeLED = Color(red: 0.20, green: 0.86, blue: 0.42)

    var body: some View {
        ZStack {
            let lid = RoundedRectangle(cornerRadius: 4.0, style: .continuous)
            lid.fill(Self.shellGradient)
                .overlay { lid.fill(Self.cavityGradient).opacity(pose.lidOpen ? 1 : 0) }
                .overlay { lid.strokeBorder(.white.opacity(pose.lidOpen ? 0.78 : 0.45), lineWidth: 0.85) }
                .frame(width: 25, height: 6.6)
                // Scale around the rear edge so the hinge stays fixed above the case.
                .scaleEffect(x: pose.lidOpen ? 0.94 : 1, y: pose.lidOpen ? 1.60 : 1, anchor: .bottom)
                .position(x: 27, y: 12.7)

            ZStack {
                earbud(right: false, lifted: pose.leftLifted)
                earbud(right: true, lifted: pose.rightLifted)
            }
            .opacity(pose.lidOpen ? 1 : 0)

            // The pearlescent body sits in front of the stems until each ear clears the opening.
            RoundedRectangle(cornerRadius: 4.0, style: .continuous)
                .fill(Self.shellGradient)
                .overlay {
                    RoundedRectangle(cornerRadius: 4.0, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.42), lineWidth: 0.5)
                }
                .frame(width: 25, height: 9.2)
                .position(x: 27, y: 19.8)
            // Subtle lid seam + centered thumb-lip notch
            Capsule()
                .fill(.black.opacity(0.42))
                .frame(width: 21, height: 0.6)
                .position(x: 27, y: 15.35)
            Capsule()
                .fill(.black.opacity(0.55))
                .frame(width: 5.5, height: 1.0)
                .position(x: 27, y: 15.5)
            Circle()
                .fill(pose.lidOpen ? Self.activeLED : .black.opacity(0.42))
                .frame(width: 1.6, height: 1.6)
                .shadow(color: pose.lidOpen ? Self.activeLED.opacity(0.85) : .clear, radius: 1.8)
                .position(x: 27, y: 20.15)
        }
        .frame(width: 54, height: 25)
    }

    private func earbud(right: Bool, lifted: Bool) -> some View {
        let direction: CGFloat = right ? 1 : -1
        return AirPodsEarbud()
            .scaleEffect(x: right ? -1 : 1, y: 1)
            .modifier(AirPodsEarLift(lift: lifted ? 1 : 0, direction: direction))
            .position(x: 27 + direction * 4.6, y: 16.7)
    }
}

private struct AirPodsEarLift: GeometryEffect {
    var lift: CGFloat
    let direction: CGFloat

    nonisolated var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    nonisolated func effectValue(size: CGSize) -> ProjectionTransform {
        // Lead with vertical lift to clear the rim, spread along a curved arc with gentle mid-flight
        // outward tilt and scale bloom, settling cleanly at the exact target geometry when lift == 1.
        let unit = min(max(lift, 0), 1)
        let arc = max(0, lift)
        let tx = direction * 9 * arc * arc
        let ty = -10.4 * lift
        let angle = direction * 0.21 * sin(unit * .pi)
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

private struct AirPodsEarbud: View {
    var body: some View {
        var bud = Path()
        bud.move(to: CGPoint(x: -3.5, y: 3.1))
        bud.addCurve(to: CGPoint(x: 1.0, y: 0.3),
                     control1: CGPoint(x: -3.4, y: 0.9), control2: CGPoint(x: -1.1, y: -0.1))
        bud.addCurve(to: CGPoint(x: 3.1, y: 3.0),
                     control1: CGPoint(x: 2.6, y: 0.6), control2: CGPoint(x: 3.5, y: 1.7))
        bud.addLine(to: CGPoint(x: 2.15, y: 9.9))
        bud.addQuadCurve(to: CGPoint(x: 0, y: 9.7), control: CGPoint(x: 0.85, y: 11.1))
        bud.addLine(to: CGPoint(x: 0.4, y: 5.3))
        bud.addCurve(to: CGPoint(x: -3.5, y: 3.1),
                     control1: CGPoint(x: -1.9, y: 5.7), control2: CGPoint(x: -3.6, y: 4.5))
        bud.closeSubpath()
        return ZStack(alignment: .topLeading) {
            bud.applying(CGAffineTransform(translationX: 4, y: 0)).fill(.white)
            Capsule()
                .fill(.black.opacity(0.72))
                .frame(width: 2.6, height: 1.2)
                .offset(x: 1.2, y: 2.1)
        }
        .frame(width: 8, height: 11)
    }
}
