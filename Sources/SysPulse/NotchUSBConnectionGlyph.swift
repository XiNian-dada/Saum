import SwiftUI
import SysPulseCore

/// The Mac and its port stay anchored while the physical attachment moves.
struct NotchUSBConnectionGlyph: View {
    let notice: USBConnectionNotice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inserted: Bool

    init(notice: USBConnectionNotice) {
        self.notice = notice
        // Media can mount in an already seated reader. Only physical events move the plug.
        _inserted = State(initialValue: notice.isVolume || notice.kind == .disconnected)
    }

    var body: some View {
        let connected = notice.kind != .disconnected
        USBInsertionScene(storage: notice.isStorageDevice, progress: (reduceMotion ? connected : inserted) ? 1 : 0)
            .frame(width: 40, height: 20)
            .onChange(of: connected, initial: true) { _, connected in
                // The expanding silhouette clips the outer half of the ear for its first few frames.
                let motion = connected
                    ? Animation.spring(duration: 0.36, bounce: 0.18).delay(0.14)
                    : Animation.spring(duration: 0.30, bounce: 0.08).delay(0.06)
                withAnimation(reduceMotion ? nil : motion) { inserted = connected }
            }
            .accessibilityHidden(true)
    }
}

private struct USBInsertionScene: View, Animatable {
    let storage: Bool
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        // The plug first lines up, then travels the final few points straight into the port.
        let unit = min(max(progress, 0), 1)
        let aligned = min(1, max(0, progress / 0.65))
        let shoulder = 10.0 + 10 * progress
        let socketY: CGFloat = 16
        let plugY = socketY - (storage ? 2.5 : -2.0) * (1 - aligned)
        let gripWidth: CGFloat = storage ? 10 : 5.5
        let contact = min(1, max(0, (progress - 0.78) / 0.22))
        let seatImpulse = sin(contact * .pi)
        let cableWhip = sin(unit * .pi) * 1.4
        let chassisRecoil = seatImpulse * 0.85
        let screenWake = 0.16 * contact + 0.30 * seatImpulse
        ZStack(alignment: .topLeading) {
            if !storage {
                Path { lead in
                    lead.move(to: CGPoint(x: 1, y: 19))
                    lead.addCurve(to: CGPoint(x: shoulder - gripWidth + 1, y: plugY),
                                  control1: CGPoint(x: 2 + 3 * progress, y: 13 - 3 * progress + cableWhip),
                                  control2: CGPoint(x: shoulder - gripWidth - 3, y: plugY - cableWhip * 0.5))
                }
                .stroke(style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
            }

            ZStack(alignment: .trailing) {
                RoundedRectangle(cornerRadius: 0.65)
                    .fill(.white.opacity(0.70))
                    .frame(width: 3.5, height: 3)
                    .offset(x: 3.0)
                RoundedRectangle(cornerRadius: storage ? 1.9 : 1.3, style: .continuous)
                    .fill(.white)
                    .frame(width: gripWidth, height: storage ? 7 : 4.8)
                    .overlay(alignment: .leading) {
                        if storage {
                            Capsule().fill(.black).frame(width: 1.3, height: 3).padding(.leading, 1.6)
                        }
                    }
            }
            .rotationEffect(.degrees((storage ? -10 : 8) * (1 - aligned)), anchor: .trailing)
            .position(x: shoulder - gripWidth / 2, y: plugY)

            // Opaque chassis occludes the metal tip at contact; subtle tactile recoil + screen-wake pulse on seat.
            RoundedRectangle(cornerRadius: 2.1, style: .continuous)
                .fill(Color(white: screenWake))
                .overlay {
                    RoundedRectangle(cornerRadius: 2.1, style: .continuous)
                        .strokeBorder(.white, lineWidth: 1.5)
                }
                .frame(width: 17.5, height: 12.5)
                .position(x: 29.25 + chassisRecoil, y: 7.75)
            Path { base in
                base.move(to: CGPoint(x: 19.5, y: 14.75))
                base.addLine(to: CGPoint(x: 39.5, y: 14.75))
                base.addQuadCurve(to: CGPoint(x: 37, y: 17.5), control: CGPoint(x: 39.5, y: 17.5))
                base.addLine(to: CGPoint(x: 21.5, y: 17.5))
                base.addQuadCurve(to: CGPoint(x: 19.5, y: 14.75), control: CGPoint(x: 19.5, y: 17.5))
                base.closeSubpath()
            }
            .fill(.white)
            .offset(x: chassisRecoil)
        }
        .foregroundStyle(.white)
    }
}

/// Left-wing glyph for logical eject, unsafe removal and external displays.
/// Delayed ~0.10s so each physical gesture plays visibly after the Notch Island reveals the wings.
struct NotchUSBEventGlyph: View {
    let kind: USBConnectionNotice.Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        Group {
            switch kind {
            case .ejected:
                Image(systemName: "externaldrive")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .offset(y: (!reduceMotion && settled) ? -2.0 : 1.5)
                    .frame(width: 32, height: 18)

            case .unsafeRemoval:
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .symbolRenderingMode(.palette)
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Color.orange, Color.white.opacity(0.92))
                    .modifier(ErrorShakeEffect(progress: (!reduceMotion && settled) ? 1 : 0, amplitude: 4.5))
                    .frame(width: 32, height: 18)

            case .displayConnected:
                ZStack {
                    if !reduceMotion {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 13.5, height: 8.5)
                            .offset(y: -2.0)
                            .opacity(settled ? 0.16 : 0.0)
                            .scaleEffect(settled ? 1.0 : 0.65)
                    }
                    Image(systemName: "display")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.96))
                }
                .scaleEffect((reduceMotion || settled) ? 1.0 : 0.86)
                .frame(width: 32, height: 18)

            case .displayDisconnected:
                ZStack {
                    if !reduceMotion {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 13.5, height: 8.5)
                            .offset(y: -2.0)
                            .opacity(settled ? 0.0 : 0.28)
                    }
                    Image(systemName: "display")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(settled ? 0.50 : 0.90))
                }
                .scaleEffect((!reduceMotion && settled) ? 0.90 : 1.0)
                .frame(width: 32, height: 18)

            case .accessory, .storageConnected, .volumeReady, .disconnected:
                EmptyView()
            }
        }
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            let anim: Animation = switch kind {
            case .unsafeRemoval:
                // Linear driver lets ErrorShakeEffect's analytical exponential decay supply the exact physics.
                .linear(duration: 0.44).delay(0.11)
            case .displayConnected:
                .spring(duration: 0.42, bounce: 0.28).delay(0.09)
            case .ejected:
                .spring(duration: 0.40, bounce: 0.26).delay(0.09)
            case .displayDisconnected:
                .spring(duration: 0.36, bounce: 0.10).delay(0.10)
            default:
                .spring(duration: 0.34, bounce: 0.18).delay(0.09)
            }
            withAnimation(anim) {
                settled = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Right-wing Face ID-inspired semantic geometric confirmation glyph.
/// Unified 15×15 geometry with 1.8pt rounded strokes:
/// 1. Pending: seamless 360° GPU orbital comet arc expresses active mounting.
/// 2. Confirmed: the exact same ring contracts lightly ("聚拢"), seals continuously in Apple green
///    with a whisper-subtle interior tint, and draws a matching emerald checkmark path inside.
struct NotchUSBConfirmationGlyph: View {
    let ready: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private static let appleGreen = Color(red: 0.19, green: 0.82, blue: 0.35)
    private static let checkGreen = Color(red: 0.28, green: 0.92, blue: 0.45)

    var body: some View {
        // A card inserted into an already-connected reader can arrive directly as a mount.
        let entering = !appeared && !reduceMotion
        let confirmed = ready && !entering
        let sealSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.20)
        let gatherMotion: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.40)
        let checkSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.14).delay(confirmed ? 0.05 : 0)

        ZStack {
            // Subtle green interior tint blooming cleanly once sealed.
            Circle()
                .inset(by: 1.5)
                .fill(Self.appleGreen.opacity(0.15))
                .scaleEffect(confirmed ? 1.0 : 0.78)
                .opacity(confirmed ? 1.0 : 0.0)
                .animation(sealSpring, value: confirmed)

            // Persistent circular track anchoring visual continuity from pending -> confirmed.
            Circle()
                .inset(by: 0.9)
                .stroke(Color.white.opacity(confirmed ? 0.0 : 0.18), lineWidth: 1.75)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: confirmed)

            // Live GPU orbital sweep strictly while mounting; torn down immediately upon confirmation.
            if !confirmed {
                PendingOrbitalArc(reduceMotion: reduceMotion)
                    .transition(.opacity)
            }

            // Continuous Apple green ring sweep sealing 0 -> 360° along the exact same circle geometry.
            Circle()
                .inset(by: 0.9)
                .trim(from: 0, to: confirmed ? 1 : 0)
                .stroke(
                    Self.appleGreen,
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(sealSpring, value: confirmed)

            // Matching 1.8pt rounded checkmark drawn continuously along its vector path.
            USBConfirmationMark(progress: confirmed ? 1 : 0)
                .stroke(
                    Self.checkGreen,
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )
                .opacity(confirmed ? 1.0 : 0.0)
                .animation(checkSpring, value: confirmed)
        }
        .frame(width: 15, height: 15)
        .modifier(ConfirmGatherBloom(progress: (confirmed && !reduceMotion) ? 1 : 0, contract: 0.09, bloom: 0.07))
        .animation(gatherMotion, value: confirmed)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(sealSpring) {
                    appeared = true
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Seamless 360° GPU-composited orbital comet sweep shown strictly while a storage volume is mounting.
private struct PendingOrbitalArc: View {
    let reduceMotion: Bool
    @State private var orbiting = false

    var body: some View {
        Circle()
            .inset(by: 0.9)
            .trim(from: 0.0, to: reduceMotion ? 0.68 : 0.42)
            .stroke(
                AngularGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.0), location: 0.0),
                        .init(color: Color.white.opacity(0.32), location: 0.18),
                        .init(color: Color.white.opacity(0.96), location: reduceMotion ? 0.68 : 0.42)
                    ],
                    center: .center
                ),
                style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
            )
            // Exact 360° loop (-90 -> 270) so there is zero frame jump on revolution wrap.
            .rotationEffect(.degrees(orbiting ? 270 : -90))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                    orbiting = true
                }
            }
    }
}

/// Smooth capacity bar inside the USB notch card that fills fluidly from 0 -> fraction.
struct NotchUSBUsageMeter: View {
    let text: String
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animatedFraction: Double = 0

    private var clampedFraction: Double {
        min(max(fraction, 0.02), 1.0)
    }

    private var barTint: Color {
        clampedFraction >= 0.88 ? Color.orange : Color.white.opacity(0.84)
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.bottom, 6)
            .overlay(alignment: .bottom) {
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                    Rectangle()
                        .fill(barTint)
                        .scaleEffect(x: reduceMotion ? clampedFraction : animatedFraction, y: 1.0, anchor: .leading)
                        .clipShape(Capsule())
                }
                .frame(height: 3)
                .clipShape(Capsule())
                .accessibilityHidden(true)
            }
            .onAppear {
                if reduceMotion {
                    animatedFraction = clampedFraction
                } else {
                    animatedFraction = 0
                    withAnimation(.spring(duration: 0.48, bounce: 0.08).delay(0.08)) {
                        animatedFraction = clampedFraction
                    }
                }
            }
            .onChange(of: clampedFraction) { _, newValue in
                if reduceMotion {
                    animatedFraction = newValue
                } else {
                    withAnimation(.spring(duration: 0.36, bounce: 0.06)) {
                        animatedFraction = newValue
                    }
                }
            }
    }
}

private struct USBConfirmationMark: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress > 0.002 else { return Path() }
        var check = Path()
        check.move(to: CGPoint(x: rect.width * 0.28, y: rect.height * 0.53))
        check.addLine(to: CGPoint(x: rect.width * 0.44, y: rect.height * 0.68))
        check.addLine(to: CGPoint(x: rect.width * 0.73, y: rect.height * 0.36))
        return check.trimmedPath(from: 0, to: min(1, progress))
    }
}

/// Restrained gather-and-bloom scale curve on confirmation (zero timers).
private struct ConfirmGatherBloom: ViewModifier, Animatable {
    var progress: CGFloat
    let contract: CGFloat
    let bloom: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let clamped = min(max(progress, 0), 1)
        let wave = sin(clamped * .pi * 2)
        let delta: CGFloat = wave >= 0
            ? -contract * wave
            : bloom * (-wave)
        return content.scaleEffect(1.0 + delta)
    }
}
