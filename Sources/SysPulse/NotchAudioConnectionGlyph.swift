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
    @State private var linked = false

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
                    nameLabel
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: 20, alignment: .top)
                }
            } else {
                HStack(spacing: 4) {
                    glyph.scaleEffect(0.79).frame(width: 32)
                    nameLabel.frame(maxWidth: .infinity)
                    indicator.scaleEffect(0.90).frame(width: 32)
                }
                .padding(.horizontal, 12)
                .frame(width: notchWidth, height: 36)
                .padding(.top, notchHeight)
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            let motion: Animation = notice.kind == .airPods
                ? .linear(duration: 0.48).delay(0.10)
                : .timingCurve(0.24, 0, 0.25, 1, duration: 0.26).delay(0.08)
            withAnimation(motion) { linked = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: accessibilityStatus))
    }

    private var nameLabel: some View {
        Text(verbatim: title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.87)
            .opacity(detailsRevealed ? 1 : 0)
            .offset(y: detailsRevealed || reduceMotion ? 0 : -3)
    }

    private var glyph: some View {
        AudioConnectionGlyph(kind: notice.kind, progress: (reduceMotion || linked) ? 1 : 0)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var indicator: some View {
        if let level = notice.battery?.headphonesPercent {
            ZStack {
                Circle().strokeBorder(.white.opacity(0.22), lineWidth: 2)
                Circle()
                    .inset(by: 1)
                    .trim(from: 0, to: CGFloat(level) / 100)
                    .stroke(level <= 10 ? Color.red : (level <= 20 ? .orange : .green),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(Double(level) / 100, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: level == 100 ? 8 : 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(width: 25, height: 25)
        } else if let level = notice.battery?.casePercent {
            VStack(spacing: 0) {
                Image(systemName: "airpodspro.chargingcase.wireless")
                    .font(.system(size: 11, weight: .medium))
                Text(Double(level) / 100, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        } else {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.green)
        }
    }

    private var accessibilityStatus: String {
        let connected = L10n.string("notch.audio.connected", language: language)
        if let level = notice.battery?.headphonesPercent {
            return L10n.format("notch.audio.connected_battery", language: language, level)
        }
        if let level = notice.battery?.casePercent {
            return L10n.format("notch.audio.connected_case_battery", language: language, level)
        }
        return connected
    }
}

private struct AudioConnectionGlyph: View, Animatable {
    let kind: NotchAudioNotice.Kind
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        ZStack {
            if kind == .headphones {
                wired
            } else {
                AirPodsCaseGlyph(progress: progress)
            }
        }
        .foregroundStyle(.white)
        .frame(width: 54, height: 25)
    }

    private var wired: some View {
        let tip = 34 + 11 * progress
        return ZStack {
            Image(systemName: "headphones")
                .font(.system(size: 17, weight: .medium))
                .position(x: 10, y: 11)

            Path { cable in
                cable.move(to: CGPoint(x: 15, y: 18))
                cable.addQuadCurve(to: CGPoint(x: 22, y: 22), control: CGPoint(x: 16, y: 22))
                cable.addQuadCurve(to: CGPoint(x: tip - 9, y: 14), control: CGPoint(x: tip - 11, y: 22))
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
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.64), lineWidth: 1) }
                .frame(width: 7, height: 11)
                .position(x: 48, y: 14)
            Circle().fill(.white.opacity(0.45 + 0.4 * progress))
                .frame(width: 2, height: 2)
                .position(x: 48, y: 14)
        }
    }
}

private struct AirPodsCaseGlyph: View {
    let progress: CGFloat

    var body: some View {
        let opening = easedProgress(from: 0, to: 0.43)
        let lifting = easedProgress(from: 0.36, to: 1)
        let reveal = easedProgress(from: 0.18, to: 0.43)

        Canvas { context, size in
            let midX = size.width / 2
            let hingeY: CGFloat = 15.2
            let lidWidth = 25 - 1.4 * opening
            let lidHeight = 5.8 + 4 * opening

            // Hinge stays aligned with the rear edge while the dark inside of the lid rolls into view.
            let cap = Path(roundedRect: CGRect(
                x: midX - lidWidth / 2, y: hingeY - lidHeight,
                width: lidWidth, height: lidHeight + 0.8
            ), cornerRadius: 3.8 + opening)
            context.fill(cap, with: .color(Color(white: 0.90 - 0.72 * opening)))
            context.stroke(cap, with: .color(.white.opacity(0.8)), lineWidth: 0.85)

            let spacing = 4.6 + 1.15 * lifting
            let budTop = 11.2 - 10.4 * lifting
            drawEarbud(in: context, x: midX - spacing, y: budTop, mirrored: false, opacity: reveal)
            drawEarbud(in: context, x: midX + spacing, y: budTop, mirrored: true, opacity: reveal)

            // The body masks both stems until they clear the mouth, giving the lift a physical depth cue.
            let body = Path(roundedRect: CGRect(
                x: midX - 12.5, y: hingeY, width: 25, height: 9.2
            ), cornerRadius: 3.9)
            context.fill(body, with: .color(Color(white: 0.92)))
            var seam = Path()
            seam.move(to: CGPoint(x: midX - 10.5, y: hingeY + 0.1))
            seam.addLine(to: CGPoint(x: midX + 10.5, y: hingeY + 0.1))
            context.stroke(seam, with: .color(.black.opacity(0.56)), lineWidth: 0.65)
            let led = Path(ellipseIn: CGRect(x: midX - 0.65, y: 19.5, width: 1.3, height: 1.3))
            context.fill(led, with: .color(.black.opacity(0.53)))
        }
    }

    private func easedProgress(from start: CGFloat, to end: CGFloat) -> CGFloat {
        let position = min(1, max(0, (progress - start) / (end - start)))
        return position * position * (3 - 2 * position)
    }

    private func drawEarbud(
        in context: GraphicsContext,
        x: CGFloat,
        y: CGFloat,
        mirrored: Bool,
        opacity: Double
    ) {
        let direction: CGFloat = mirrored ? -1 : 1
        let outline = CGAffineTransform(a: direction, b: 0, c: 0, d: 1, tx: x, ty: y)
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
        context.fill(bud.applying(outline), with: .color(.white.opacity(opacity)))
        let vent = Path(roundedRect: CGRect(x: -2.8, y: 2.1, width: 2.6, height: 1.2), cornerRadius: 0.6)
        context.fill(vent.applying(outline), with: .color(.black.opacity(0.72 * opacity)))
    }
}
