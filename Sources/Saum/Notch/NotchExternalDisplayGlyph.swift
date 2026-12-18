import SwiftUI
import SaumCore

// MARK: - External Display Wake and USB Confirmation Glyphs

struct ExternalDisplayGlyph: View {
    let connected: Bool
    let reduceMotion: Bool
    @State private var wakeProgress: CGFloat

    init(connected: Bool, reduceMotion: Bool) {
        self.connected = connected
        self.reduceMotion = reduceMotion
        _wakeProgress = State(initialValue: reduceMotion ? (connected ? 1 : 0) : (connected ? 0 : 1))
    }

    var body: some View {
        ExternalDisplayCanvas(
            wake: reduceMotion ? (connected ? 1 : 0) : wakeProgress,
            connected: connected
        )
        .onChange(of: connected, initial: true) { oldVal, isConnected in
            if reduceMotion {
                wakeProgress = isConnected ? 1 : 0
                return
            }
            let first = (oldVal == isConnected)
            let anim = isConnected
                ? Animation.spring(duration: 0.30, bounce: 0.08).delay(first ? 0.04 : 0.0)
                : Animation.spring(duration: 0.28, bounce: 0.06).delay(first ? 0.03 : 0.0)
            withAnimation(anim) {
                wakeProgress = isConnected ? 1 : 0
            }
        }
    }
}

private struct ExternalDisplayCanvas: View, Animatable {
    var wake: CGFloat
    let connected: Bool

    nonisolated var animatableData: CGFloat {
        get { wake }
        set { wake = newValue }
    }

    var body: some View {
        let unit = min(max(wake, 0), 1)
        let sweepPulse = sin(unit * .pi)
        // Clamp monotonic scale (0.94 -> 1.00) so the display never pops oversized and shrinks back.
        let scale: CGFloat = connected ? (0.94 + 0.06 * unit) : (0.95 + 0.05 * unit)
        let frameOpacity: Double = connected ? (0.76 + 0.24 * unit) : (0.50 + 0.46 * unit)

        ZStack {
            // Proportioned Studio Display stand centered cleanly on the 42x22 optical axis
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color(white: 0.78))
                    .frame(width: 3.0, height: 2.8)
                Capsule(style: .continuous)
                    .fill(Color(white: 0.90))
                    .frame(width: 9.4, height: 1.4)
            }
            .position(x: 21.0, y: 17.6)

            // Display glass & anodized bezel proportioned consistently with USB drive / plug glyphs
            ZStack {
                RoundedRectangle(cornerRadius: 2.4, style: .continuous)
                    .fill(Color(white: 0.06))

                // Cool-blue screen illumination + strictly clipped glass wake sheen inside the display viewport
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.36, green: 0.72, blue: 1.0).opacity(0.30 * unit),
                                Color.white.opacity(0.14 * unit)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        if connected && sweepPulse > 0.02 {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [.clear, Color.white.opacity(0.55 * sweepPulse), .clear],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: 6.5, height: 18)
                                .rotationEffect(.degrees(SaumEdgeLight.sheenAngleDegrees))
                                .offset(x: -13 + 26 * unit)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                    .padding(1.6)

                RoundedRectangle(cornerRadius: 2.4, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color(white: 0.98), Color(white: 0.80)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.35
                    )
            }
            .frame(width: 20.0, height: 12.8)
            .position(x: 21.0, y: 9.6)
        }
        .frame(width: 42, height: 22)
        .scaleEffect(scale)
        .frame(width: 42, height: 22)
        .opacity(frameOpacity)
    }
}

/// Right-wing Face ID-inspired semantic geometric confirmation glyph.
/// Unified 15×15 geometry with 1.8pt rounded strokes:
/// 1. Pending: seamless 360° GPU orbital comet arc expresses active mounting.
/// 2. Confirmed: the exact same ring contracts lightly ("聚拢"), seals continuously in Apple green
///    with a whisper-subtle interior tint, and draws a matching emerald checkmark path inside.
struct NotchUSBConfirmationGlyph: View {
    let ready: Bool
    var reduceMotionOverride: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @State private var appeared = false

    private var reduceMotion: Bool { reduceMotionOverride ?? envReduceMotion }

    private static let appleGreen = SaumPalette.normal
    private static let checkGreen = Color(red: 0.28, green: 0.92, blue: 0.45)

    var body: some View {
        // A card inserted into an already-connected reader can arrive directly as a mount.
        let entering = !appeared && !reduceMotion
        let confirmed = ready && !entering
        let sealSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.15)
        let gatherMotion: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.30)
        let checkSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12).delay(confirmed ? 0.04 : 0)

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
                withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) { orbiting = true }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { orbiting = false }
                } else {
                    withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) { orbiting = true }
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

    private var leadingTint: Color {
        clampedFraction >= 0.88 ? Color.orange.opacity(0.92) : Color.white.opacity(0.76)
    }

    private var trailingTint: Color {
        clampedFraction >= 0.88 ? Color(red: 1.0, green: 0.72, blue: 0.28) : Color.white.opacity(0.94)
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.bottom, 7)
            .overlay(alignment: .bottom) {
                SaumSeamBar(
                    progress: CGFloat(reduceMotion ? clampedFraction : animatedFraction),
                    barHeight: SaumSeam.compactHeight,
                    trackOpacity: SaumSeam.trackOpacity,
                    leadingColor: leadingTint,
                    trailingColor: trailingTint,
                    gleamIntensity: 1.0
                )
                .frame(height: SaumSeam.compactHeight)
                .accessibilityHidden(true)
            }
            .onAppear {
                if reduceMotion {
                    animatedFraction = clampedFraction
                } else {
                    animatedFraction = 0
                    withAnimation(SaumMotion.Notch.content) { animatedFraction = clampedFraction }
                }
            }
            .onChange(of: clampedFraction) { _, newValue in
                if reduceMotion {
                    animatedFraction = newValue
                } else {
                    withAnimation(SaumMotion.Notch.content) { animatedFraction = newValue }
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
