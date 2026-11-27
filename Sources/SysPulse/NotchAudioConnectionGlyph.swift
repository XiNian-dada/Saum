import SwiftUI
import SysPulseCore

struct NotchAudioConnectionCard: View {
    let kind: NotchAudioNotice.Kind
    let title: String
    let connected: String
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let wingWidth: CGFloat?
    let reduceMotion: Bool
    @State private var linked = false

    static func wingWidth(cutout: CGRect, bar: CGRect, statusFrames: [CGRect]) -> CGFloat? {
        let preferred: CGFloat = 82
        let clearance: CGFloat = 4
        guard cutout.minX - bar.minX >= preferred + clearance,
              bar.maxX - cutout.maxX >= preferred + clearance else { return nil }
        let leftWing = CGRect(x: cutout.minX - preferred - clearance, y: bar.minY, width: preferred + clearance, height: bar.height)
        let rightWing = CGRect(x: cutout.maxX, y: bar.minY, width: preferred + clearance, height: bar.height)
        let occupied = statusFrames.contains { frame in
            (14...48).contains(frame.height) && frame.width <= bar.width
                && (frame.intersects(leftWing) || frame.intersects(rightWing))
        }
        return occupied ? nil : preferred
    }

    var body: some View {
        Group {
            if let wingWidth {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        glyph.frame(width: wingWidth)
                        Color.clear.frame(width: notchWidth)
                        status.frame(width: wingWidth)
                    }
                    .frame(height: notchHeight)
                    titleLabel.frame(height: 21)
                }
            } else {
                HStack(spacing: 12) {
                    glyph
                    VStack(alignment: .leading, spacing: 3) {
                        titleLabel
                        status
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .padding(.top, notchHeight)
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.timingCurve(0.24, 0, 0.25, 1, duration: 0.26).delay(0.13)) {
                linked = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(connected))
    }

    private var glyph: some View {
        AudioConnectionGlyph(kind: kind, progress: (reduceMotion || linked) ? 1 : 0)
            .accessibilityHidden(true)
    }

    private var titleLabel: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
    }

    private var status: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Color(red: 0.44, green: 0.87, blue: 0.62))
            Text(connected)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
        }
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
                wireless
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

    private var wireless: some View {
        ZStack {
            Image(systemName: "airpods")
                .font(.system(size: 23, weight: .medium))
                .position(x: 18, y: 12.5)

            ForEach(0..<2) { index in
                let radius: CGFloat = 5 + CGFloat(index) * 5
                let opacity = min(1, max(0, progress * 2 - CGFloat(index)))
                Path { wave in
                    wave.addArc(
                        center: CGPoint(x: 35, y: 12.5), radius: radius,
                        startAngle: .degrees(-47), endAngle: .degrees(47), clockwise: false
                    )
                }
                .stroke(.white.opacity(0.68), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                .opacity(opacity)
                .offset(x: -2 * (1 - opacity))
            }
        }
    }
}
