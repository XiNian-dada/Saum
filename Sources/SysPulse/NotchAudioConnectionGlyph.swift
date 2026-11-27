import SwiftUI
import SysPulseCore

struct NotchAudioConnectionCard: View {
    let notice: NotchAudioNotice
    let title: String
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let wingWidth: CGFloat?
    let detailsRevealed: Bool
    let reduceMotion: Bool
    @State private var wiredLinked = false
    @State private var airPodsPose: AirPodsCasePose?
    @State private var earLiftAt: ContinuousClock.Instant?
    @State private var lidCloseAt: ContinuousClock.Instant?
    @State private var batteryRingAppeared = false

    static func wingWidth(cutout: CGRect, bar: CGRect, statusFrames: [CGRect]) -> CGFloat? {
        // Leave space for the outer corner beyond each content slot.
        let available = NotchRestingLayout.sideClearance(cutout: cutout, menuBar: bar, statusFrames: statusFrames) - 10
        return available >= 44 ? min(58, available) : nil
    }

    var body: some View {
        Group {
            if let wingWidth {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        glyph.scaleEffect(min(1, wingWidth / 54)).frame(width: wingWidth)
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
                    .frame(height: 20, alignment: .top)
                    .modifier(AudioDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                }
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        glyph.scaleEffect(0.79).frame(width: 32)
                        nameLabel.frame(maxWidth: .infinity)
                        indicator.scaleEffect(0.90).frame(width: 32)
                    }
                    .frame(height: notice.battery?.hasEarReadings == true ? 29 : 36)
                    if notice.battery?.hasEarReadings == true {
                        HStack(spacing: 0) {
                            earReading(notice.battery?.leftPercent, side: "notch.audio.left_short")
                            Spacer(minLength: 0)
                            earReading(notice.battery?.rightPercent, side: "notch.audio.right_short")
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 19, alignment: .top)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: notchWidth)
                .modifier(AudioDetailsReveal(revealed: detailsRevealed, reduceMotion: reduceMotion))
                .padding(.top, notchHeight)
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
            guard notice.kind == .headphones else { return }
            let motion = Animation.spring(duration: 0.34, bounce: 0.18).delay(0.08)
            withAnimation(reduceMotion ? nil : motion) { wiredLinked = true }
        }
        .task(id: AirPodsMotionTarget(placement: notice.placement, reduceMotion: reduceMotion)) {
            guard notice.kind == .airPods else { return }
            await updateAirPodsPose()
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
            let pose = airPodsPose ?? AirPodsCasePose(placement: notice.previousPlacement)
            AirPodsCaseGlyph(pose: reduceMotion ? pose.moving(to: notice.placement) : pose)
                .transaction {
                    if reduceMotion {
                        $0.animation = nil
                        $0.disablesAnimations = true
                    }
                }
                .accessibilityHidden(true)
        }
    }

    private func updateAirPodsPose() async {
        guard !Task.isCancelled else { return }
        var pose = airPodsPose ?? AirPodsCasePose(placement: notice.previousPlacement)
        let target = pose.moving(to: notice.placement)
        if reduceMotion {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { airPodsPose = target }
            earLiftAt = nil
            lidCloseAt = nil
            return
        }

        if airPodsPose == nil { airPodsPose = pose }
        // Calibrated magnetic AirPods case springs: buoyant lift out of the cavity, crisp seated dock,
        // and tactile magnetic lid flip / snap — settled well within real-time & benchmark windows.
        let earLiftMotion = Animation.spring(duration: 0.28, bounce: 0.22)
        let earSeatMotion = Animation.spring(duration: 0.22, bounce: 0.08)
        let lidOpenMotion = Animation.spring(duration: 0.23, bounce: 0.24)
        let lidCloseMotion = Animation.spring(duration: 0.19, bounce: 0.14)
        if (pose.leftLifted && !target.leftLifted) || (pose.rightLifted && !target.rightLifted) {
            pose.leftLifted = pose.leftLifted && target.leftLifted
            pose.rightLifted = pose.rightLifted && target.rightLifted
            lidCloseAt = .now.advanced(by: .milliseconds(210))
            withAnimation(earSeatMotion) { airPodsPose = pose }
        }

        if target.leftLifted || target.rightLifted {
            if !pose.lidOpen {
                pose.lidOpen = true
                earLiftAt = .now.advanced(by: .milliseconds(115))
                withAnimation(lidOpenMotion) { airPodsPose = pose }
            }
            if let earLiftAt, earLiftAt > .now {
                try? await Task.sleep(until: earLiftAt, clock: .continuous)
                guard !Task.isCancelled else { return }
            }
            withAnimation(earLiftMotion) { airPodsPose = target }
        } else if pose.lidOpen && !target.lidOpen {
            if let lidCloseAt, lidCloseAt > .now {
                try? await Task.sleep(until: lidCloseAt, clock: .continuous)
                guard !Task.isCancelled else { return }
            }
            withAnimation(lidCloseMotion) { airPodsPose = target }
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

    var body: some View {
        let clamped = min(max(progress, 0), 1.15)
        let tip = 34 + 11 * progress
        let flex = sin(min(max(clamped, 0), 1) * .pi)
        let seated = min(1, max(0, (progress - 0.78) / 0.22))
        let pulse = sin(seated * .pi)
        ZStack {
            // Subtle acoustic micro-ring emitted from the headphone cup as the plug seats.
            if seated > 0.02 {
                Circle()
                    .stroke(.white.opacity(0.45 * (1 - seated)), lineWidth: 1.0)
                    .frame(width: 14 + 10 * seated, height: 14 + 10 * seated)
                    .position(x: 10, y: 11)
            }

            Image(systemName: "headphones")
                .font(.system(size: 17, weight: .medium))
                .scaleEffect(1.0 + 0.08 * pulse)
                .position(x: 10, y: 11)

            Path { cable in
                cable.move(to: CGPoint(x: 15, y: 18))
                cable.addQuadCurve(to: CGPoint(x: 22, y: 22 + 1.1 * flex), control: CGPoint(x: 16, y: 22 + 0.8 * flex))
                cable.addQuadCurve(to: CGPoint(x: tip - 9, y: 14), control: CGPoint(x: tip - 11, y: 22 - 1.2 * flex))
            }
            .stroke(.white.opacity(0.70), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))

            Capsule().fill(.white.opacity(0.75))
                .frame(width: 6, height: 2)
                .overlay { Rectangle().fill(.black).frame(width: 1, height: 2) }
                .position(x: tip - 3, y: 14)
            Capsule().fill(.white)
                .frame(width: 7, height: 4.5)
                .position(x: tip - 8, y: 14)

            RoundedRectangle(cornerRadius: 2)
                .fill(.black)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.64 + 0.26 * pulse), lineWidth: 1) }
                .frame(width: 7, height: 11)
                .position(x: 48 + 0.6 * pulse, y: 14)
            Circle().fill(.white.opacity(0.45 + 0.45 * min(1, max(0, progress))))
                .frame(width: 2, height: 2)
                .position(x: 48 + 0.6 * pulse, y: 14)
        }
        .foregroundStyle(.white)
        .frame(width: 54, height: 25)
    }
}

private struct AirPodsMotionTarget: Equatable {
    let placement: NotchAudioNotice.Placement
    let reduceMotion: Bool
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

    var body: some View {
        ZStack {
            let lid = RoundedRectangle(cornerRadius: 3.9)
            lid.fill(Color(white: 0.90))
                .overlay { lid.fill(Color(white: 0.18)).opacity(pose.lidOpen ? 1 : 0) }
                .overlay { lid.strokeBorder(.white.opacity(0.8), lineWidth: 0.85) }
                .frame(width: 25, height: 6.6)
                // Scale around the rear edge so the hinge stays fixed above the case.
                .scaleEffect(x: pose.lidOpen ? 0.94 : 1, y: pose.lidOpen ? 1.60 : 1, anchor: .bottom)
                .position(x: 27, y: 12.7)

            ZStack {
                earbud(right: false, lifted: pose.leftLifted)
                earbud(right: true, lifted: pose.rightLifted)
            }
            .opacity(pose.lidOpen ? 1 : 0)

            // The body sits in front of the stems until each ear clears the opening.
            RoundedRectangle(cornerRadius: 3.9)
                .fill(Color(white: 0.92))
                .frame(width: 25, height: 9.2)
                .position(x: 27, y: 19.8)
            Capsule()
                .fill(.black.opacity(0.56))
                .frame(width: 21, height: 0.65)
                .position(x: 27, y: 15.3)
            Circle()
                .fill(pose.lidOpen ? Color(red: 0.20, green: 0.86, blue: 0.42) : .black.opacity(0.53))
                .frame(width: 1.5, height: 1.5)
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
