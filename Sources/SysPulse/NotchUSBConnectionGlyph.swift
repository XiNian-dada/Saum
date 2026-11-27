import SwiftUI
import SysPulseCore

/// Left-wing USB hardware glyph. Keeps its exact 32×18 optical frame and rock-solid clarity
/// across physical insertion (`storageConnected`) and mounted confirmation (`volumeReady`).
struct NotchUSBConnectionGlyph: View {
    let storage: Bool
    let ready: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var seated = false

    var body: some View {
        let isSeated = seated || ready || reduceMotion
        ZStack(alignment: .leading) {
            if storage {
                Image(systemName: "externaldrive")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .offset(x: 10)
            } else {
                USBSocketOutline()
                    .stroke(style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(isSeated ? Color.white.opacity(0.92) : Color.white.opacity(0.62))
            }

            Image(systemName: "cable.connector.horizontal")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: storage ? 13 : 19, height: 10)
                .foregroundStyle(.white)
                .offset(x: (storage ? -1 : 5) - (isSeated ? 0 : 8), y: storage ? 3.5 : 0)
        }
        .frame(width: 32, height: 18, alignment: .leading)
        .onAppear {
            guard !reduceMotion && !ready else {
                seated = true
                return
            }
            withAnimation(.spring(duration: 0.32, bounce: 0.14)) {
                seated = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Left-wing glyph for USB departures (ejected, disconnected, unsafe removal) and external displays.
/// Simple, restrained physical language: retreat for disconnect, lift for eject, subtle shake for unsafe removal.
struct NotchUSBEventGlyph: View {
    let kind: USBConnectionNotice.Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        Group {
            switch kind {
            case .disconnected:
                ZStack(alignment: .leading) {
                    USBSocketOutline()
                        .stroke(style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(Color.white.opacity(0.42))
                    Image(systemName: "cable.connector.horizontal")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 19, height: 10)
                        .foregroundStyle(.white)
                        .opacity(settled ? 0.58 : 0.90)
                        .offset(x: settled ? 0 : 5)
                }
                .frame(width: 32, height: 18, alignment: .leading)

            case .ejected:
                Image(systemName: "externaldrive")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .offset(y: (!reduceMotion && settled) ? -1.0 : 0.5)
                    .frame(width: 32, height: 18)

            case .unsafeRemoval:
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .symbolRenderingMode(.palette)
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Color.orange, Color.white.opacity(0.92))
                    .modifier(ErrorShakeEffect(progress: (!reduceMotion && settled) ? 1 : 0, amplitude: 2.6))
                    .frame(width: 32, height: 18)

            case .displayConnected:
                ZStack {
                    // Subtle single-beat screen wake highlight inside the display bezel.
                    if !reduceMotion {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 13.5, height: 8.5)
                            .offset(y: -2.0)
                            .modifier(ScreenWakeFlash(progress: settled ? 1 : 0))
                    }
                    Image(systemName: "display")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.95))
                }
                .scaleEffect((reduceMotion || settled) ? 1.0 : 0.91)
                .frame(width: 32, height: 18)

            case .displayDisconnected:
                Image(systemName: "display")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(settled ? 0.52 : 0.88))
                    .scaleEffect((!reduceMotion && settled) ? 0.94 : 1.0)
                    .frame(width: 32, height: 18)

            case .accessory, .storageConnected, .volumeReady:
                EmptyView()
            }
        }
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            let anim: Animation = (kind == .unsafeRemoval)
                ? .easeOut(duration: 0.38)
                : .spring(duration: 0.32, bounce: 0.14)
            withAnimation(anim) {
                settled = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Right-wing Face ID-inspired semantic geometric confirmation glyph.
/// Simple, restrained, zero-clutter 15×15 geometry with unified 1.8pt rounded strokes:
/// 1. Pending: clean orbital comet arc expresses active mounting.
/// 2. Confirmed: the exact same ring seals smoothly in Apple green with a whisper-subtle
///    interior tint, gathers lightly, and sweeps a matching checkmark stroke inside.
struct NotchUSBConfirmationGlyph: View {
    let ready: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private static let appleGreen = Color(red: 0.19, green: 0.82, blue: 0.35)
    private static let checkGreen = Color(red: 0.28, green: 0.90, blue: 0.44)

    var body: some View {
        // A card inserted into an already-connected reader can arrive directly as a mount.
        let entering = !appeared && !reduceMotion
        let confirmed = ready && !entering
        let sealSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.14)
        let gatherMotion: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.36)
        let checkSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.08).delay(confirmed ? 0.045 : 0)

        ZStack {
            // Whisper-subtle green core fill inside the ring once sealed (no noisy outer halo).
            Circle()
                .inset(by: 1.5)
                .fill(Self.appleGreen.opacity(0.14))
                .scaleEffect(confirmed ? 1.0 : 0.80)
                .opacity(confirmed ? 1.0 : 0.0)
                .animation(sealSpring, value: confirmed)

            // Persistent frosted track anchoring visual continuity from pending -> confirmed.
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
        .modifier(ConfirmGatherBloom(progress: (confirmed && !reduceMotion) ? 1 : 0, contract: 0.06, bloom: 0.04))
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

/// GPU-composited orbital comet sweep shown strictly while a storage volume is mounting.
private struct PendingOrbitalArc: View {
    let reduceMotion: Bool
    @State private var orbiting = false

    var body: some View {
        Circle()
            .inset(by: 0.9)
            .trim(from: 0.0, to: reduceMotion ? 0.68 : 0.40)
            .stroke(
                AngularGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.0), location: 0.0),
                        .init(color: Color.white.opacity(0.32), location: 0.18),
                        .init(color: Color.white.opacity(0.95), location: reduceMotion ? 0.68 : 0.40)
                    ],
                    center: .center
                ),
                style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
            )
            .rotationEffect(.degrees(orbiting ? 360 : -90))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 0.88).repeatForever(autoreverses: false)) {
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
                    withAnimation(.spring(duration: 0.44, bounce: 0.04).delay(0.07)) {
                        animatedFraction = clampedFraction
                    }
                }
            }
            .onChange(of: clampedFraction) { _, newValue in
                if reduceMotion {
                    animatedFraction = newValue
                } else {
                    withAnimation(.spring(duration: 0.34, bounce: 0.04)) {
                        animatedFraction = newValue
                    }
                }
            }
    }
}

private struct USBSocketOutline: Shape {
    func path(in rect: CGRect) -> Path {
        var socket = Path()
        socket.move(to: CGPoint(x: 21, y: 3))
        socket.addLine(to: CGPoint(x: 24, y: 3))
        socket.addQuadCurve(to: CGPoint(x: 26, y: 5), control: CGPoint(x: 26, y: 3))
        socket.addLine(to: CGPoint(x: 26, y: 13))
        socket.addQuadCurve(to: CGPoint(x: 24, y: 15), control: CGPoint(x: 26, y: 15))
        socket.addLine(to: CGPoint(x: 21, y: 15))
        return socket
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

/// Restrained gather-and-settle scale curve on confirmation (zero timers).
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

/// Subtle single-beat screen illumination inside the external display glyph on connect.
private struct ScreenWakeFlash: ViewModifier, Animatable {
    var progress: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let clamped = min(max(progress, 0), 1)
        let alpha = sin(clamped * .pi) * 0.30
        return content.opacity(alpha)
    }
}
