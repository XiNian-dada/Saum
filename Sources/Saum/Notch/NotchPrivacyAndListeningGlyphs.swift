import SwiftUI
import SaumCore

// MARK: - Camera, Microphone, and AirPods Privacy Glyphs

struct PrivacyStatusDot: View {
    let tint: Color
    let isActive: Bool
    let reduceMotion: Bool
    @State private var pulseProgress: CGFloat = 0

    var body: some View {
        ZStack {
            if isActive && !reduceMotion {
                TwinSonarRipples(progress: pulseProgress, tint: tint, maxDiameter: 14)
            }
            Circle()
                .fill(isActive ? tint : Color.white.opacity(0.32))
                .frame(width: 6, height: 6)
                .shadow(color: isActive ? tint.opacity(0.55) : .clear, radius: 2.5, x: 0, y: 0)
        }
        .frame(width: 12, height: 12)
        .onAppear {
            guard isActive, !reduceMotion else { return }
            withAnimation(.linear(duration: 0.65).delay(0.10)) {
                pulseProgress = 1.0
            }
        }
    }
}

struct NotchPrivacySensorGlyph: View {
    let notice: PrivacySensorNotice
    let compact: Bool
    let reduceMotion: Bool
    @State private var settled = false
    @State private var cadenceProgress: CGFloat = 0

    var activeTint: Color {
        switch notice.kind {
        case .camera: SaumPalette.cameraInUse
        case .microphone: SaumPalette.microphoneInUse
        case .screenRecording: SaumPalette.screenRecordingInUse
        }
    }

    var body: some View {
        let active = settled || reduceMotion
        let symbol: String = switch (notice.kind, notice.isActive) {
        case (.camera, true): "video.fill"
        case (.camera, false): "video.slash.fill"
        case (.microphone, true): "mic.fill"
        case (.microphone, false): "mic.slash.fill"
        case (.screenRecording, true): "record.circle.fill"
        case (.screenRecording, false): "record.circle"
        }

        ZStack {
            if notice.isActive && (notice.kind == .camera || notice.kind == .screenRecording) && !reduceMotion {
                TwinSonarRipples(progress: cadenceProgress, tint: activeTint, maxDiameter: 21)
            }

            if notice.isActive && notice.kind == .microphone && !compact {
                PrivacyMicCadenceBars(
                    progress: reduceMotion ? 1.0 : cadenceProgress,
                    tint: activeTint
                )
            }

            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: compact ? 13 : 15, weight: .semibold))
                .foregroundStyle(notice.isActive ? activeTint : Color.white.opacity(0.46))
        }
        .frame(width: compact ? 24 : 42, height: 22)
        .scaleEffect(active ? 1.0 : 0.94)
        .opacity(active ? 1.0 : 0.56)
        .onAppear {
            guard !reduceMotion else {
                settled = true
                cadenceProgress = 1.0
                return
            }
            withAnimation(.spring(duration: 0.38, bounce: 0.16).delay(0.08)) {
                settled = true
            }
            if notice.isActive {
                withAnimation(.linear(duration: notice.kind == .microphone ? 0.78 : 0.66).delay(0.10)) {
                    cadenceProgress = 1.0
                }
            }
        }
    }
}

/// Finite single-shot acoustic vocal bars flanking the live microphone silhouette (zero timers, 0% idle CPU).
struct PrivacyMicCadenceBars: View, Animatable {
    var progress: CGFloat
    let tint: Color

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func barHeight(offsetPhase: Double, resting: CGFloat) -> CGFloat {
        let p = Double(min(max(progress, 0), 1))
        let envelope = exp(-p * 2.4) * (1.0 - p)
        let wave = abs(sin((p * 2.5 + offsetPhase) * .pi))
        return resting + CGFloat(wave * envelope) * 7.5
    }

    var body: some View {
        let p = Double(min(max(progress, 0), 1))
        let alpha = 0.35 + 0.45 * min(1.0, p * 3.0)
        HStack(spacing: 2.2) {
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha * 0.72))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.15, resting: 4.5))
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.45, resting: 7.5))
            Spacer().frame(width: 16)
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.70, resting: 7.5))
            Capsule(style: .continuous)
                .fill(tint.opacity(alpha * 0.72))
                .frame(width: 1.8, height: barHeight(offsetPhase: 0.95, resting: 4.5))
        }
        .frame(width: 34, height: 18)
        .allowsHitTesting(false)
    }
}

// MARK: - AirPods Listening Mode Animated Emblem (Noise Cancellation / Transparency / Adaptive / Off)

/// Sculpted Apple Control Center acoustic mode emblem with smooth in-place spring morphs across
/// Noise Cancellation (inward protective shield), Transparency (open outward ambient waves),
/// Adaptive (iridescent cyan-violet harmonic dual arcs), and Off (minimal quiet ring). Zero timers.
struct NotchAirPodsListeningModeGlyph: View {
    let mode: AirPodsListeningMode
    let compact: Bool
    let reduceMotion: Bool

    @State private var pulseProgress: CGFloat = 0

    var accentColor: Color {
        switch mode {
        case .noiseCancellation: Color(red: 0.38, green: 0.56, blue: 1.0)
        case .transparency: Color(red: 0.24, green: 0.86, blue: 0.98)
        case .adaptive: Color(red: 0.48, green: 0.72, blue: 1.0)
        case .off: Color.white.opacity(0.56)
        }
    }

    var body: some View {
        Color.clear
            .frame(width: compact ? 24 : 42, height: 22)
            .overlay {
                ZStack {
                    if mode != .off {
                        Circle()
                            .fill(accentColor.opacity(0.24))
                            .frame(width: 16, height: 16)
                            .blur(radius: 3.5)
                            .frame(width: 22, height: 22)
                            .clipShape(Circle())
                            .animation(reduceMotion ? nil : SaumMotion.Notch.content, value: mode)
                    }

                    AirPodsListeningModeCanvas(
                        mode: mode,
                        pulse: reduceMotion ? 1.0 : pulseProgress
                    )
                    .frame(width: compact ? 24 : 28, height: 26)
                }
                .frame(width: compact ? 24 : 42, height: 26)
                .clipped()
            }
            .onAppear { triggerPulse() }
            .onChange(of: mode) { _, _ in triggerPulse() }
    }

    func triggerPulse() {
        guard !reduceMotion else {
            pulseProgress = 1.0
            return
        }
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            pulseProgress = 0.0
        }
        DispatchQueue.main.async {
            withAnimation(SaumMotion.Notch.emphasis) {
                pulseProgress = 1.0
            }
        }
    }
}

struct AirPodsListeningModeCanvas: View, Animatable {
    let mode: AirPodsListeningMode
    var pulse: CGFloat

    nonisolated var animatableData: CGFloat {
        get { pulse }
        set { pulse = newValue }
    }

    var body: some View {
        let p = min(max(pulse, 0), 1)
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.5
            let center = CGPoint(x: cx, y: cy)

            // Center listener / acoustic core silhouette (Apple Control Center person-head + shoulders silhouette)
            let headR: CGFloat = 2.7
            let headCenter = CGPoint(x: cx, y: cy - 2.3)
            let coreColor: Color = (mode == .off) ? Color.white.opacity(0.64) : Color.white.opacity(0.96)
            ctx.fill(
                Path(ellipseIn: CGRect(x: headCenter.x - headR, y: headCenter.y - headR, width: headR * 2, height: headR * 2)),
                with: .color(coreColor)
            )
            var shoulders = Path()
            shoulders.addArc(
                center: CGPoint(x: cx, y: cy + 5.8),
                radius: 4.5,
                startAngle: .degrees(202),
                endAngle: .degrees(338),
                clockwise: false
            )
            shoulders.closeSubpath()
            ctx.fill(shoulders, with: .color(coreColor))

            switch mode {
            case .noiseCancellation:
                // Protective indigo acoustic shield contracting inward around the listener
                let tint = Color(red: 0.40, green: 0.58, blue: 1.0)
                let innerR: CGFloat = 7.2 + (1.0 - p) * 1.4
                let outerR: CGFloat = 9.4 + (1.0 - p) * 1.4
                for side in [-1.0, 1.0] {
                    let startA = side > 0 ? -52.0 : 128.0
                    let endA = side > 0 ? 52.0 : 232.0
                    var inner = Path()
                    inner.addArc(center: center, radius: innerR, startAngle: .degrees(startA), endAngle: .degrees(endA), clockwise: false)
                    ctx.stroke(inner, with: .color(tint.opacity(0.94)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

                    var outer = Path()
                    outer.addArc(center: center, radius: outerR, startAngle: .degrees(startA + 10), endAngle: .degrees(endA - 10), clockwise: false)
                    ctx.stroke(outer, with: .color(tint.opacity(0.42 + 0.22 * Double(p))), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
                }

            case .transparency:
                // Open sky-cyan ambient waves radiating smoothly outward through clear air
                let tint = Color(red: 0.24, green: 0.86, blue: 0.98)
                let ring1: CGFloat = 6.2 + p * 1.4
                let ring2: CGFloat = 8.4 + p * 2.0
                for side in [-1.0, 1.0] {
                    let startA = side > 0 ? -42.0 : 138.0
                    let endA = side > 0 ? 42.0 : 222.0
                    var r1 = Path()
                    r1.addArc(center: center, radius: ring1, startAngle: .degrees(startA), endAngle: .degrees(endA), clockwise: false)
                    ctx.stroke(r1, with: .color(tint.opacity(0.95)), style: StrokeStyle(lineWidth: 1.45, lineCap: .round))

                    var r2 = Path()
                    r2.addArc(center: center, radius: ring2, startAngle: .degrees(startA - 6), endAngle: .degrees(endA + 6), clockwise: false)
                    ctx.stroke(r2, with: .color(tint.opacity(0.54 * Double(p))), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [2.2, 2.0]))
                }

            case .adaptive:
                // Iridescent cyan -> indigo -> violet harmonic dual arcs balancing shield + pass-through
                let grad = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [
                        Color(red: 0.24, green: 0.88, blue: 0.98),
                        Color(red: 0.44, green: 0.62, blue: 1.0),
                        Color(red: 0.72, green: 0.52, blue: 1.0)
                    ]),
                    startPoint: CGPoint(x: cx - 11, y: cy - 8),
                    endPoint: CGPoint(x: cx + 11, y: cy + 8)
                )
                let sweep = Double(p) * 18.0
                var leftArc = Path()
                leftArc.addArc(center: center, radius: 7.4 + (1 - p) * 1.2, startAngle: .degrees(132 - sweep * 0.4), endAngle: .degrees(228 + sweep * 0.4), clockwise: false)
                ctx.stroke(leftArc, with: grad, style: StrokeStyle(lineWidth: 1.65, lineCap: .round))

                var rightArc = Path()
                rightArc.addArc(center: center, radius: 7.4 + (1 - p) * 1.2, startAngle: .degrees(-48 - sweep * 0.4), endAngle: .degrees(48 + sweep * 0.4), clockwise: false)
                ctx.stroke(rightArc, with: grad, style: StrokeStyle(lineWidth: 1.65, lineCap: .round))

                var halo = Path()
                halo.addArc(center: center, radius: 9.8, startAngle: .degrees(-35 + sweep), endAngle: .degrees(35 + sweep), clockwise: false)
                ctx.stroke(halo, with: grad, style: StrokeStyle(lineWidth: 1.15, lineCap: .round, dash: [2.4, 2.2]))

                var haloL = Path()
                haloL.addArc(center: center, radius: 9.8, startAngle: .degrees(145 + sweep), endAngle: .degrees(215 + sweep), clockwise: false)
                ctx.stroke(haloL, with: grad, style: StrokeStyle(lineWidth: 1.15, lineCap: .round, dash: [2.4, 2.2]))

            case .off:
                // Quiet muted outer ring signifying neutral passive audio
                let ring = Path(ellipseIn: CGRect(x: cx - 8.2, y: cy - 8.2, width: 16.4, height: 16.4))
                ctx.stroke(
                    ring,
                    with: .color(Color.white.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [2.2, 2.8])
                )
            }
        }
    }
}
