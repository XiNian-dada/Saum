import SwiftUI
import SysPulseCore

/// Left-wing USB hardware glyph. Keeps its exact 32×18 optical frame and glides the connector
/// visibly into the drive/socket once the Notch Island unfurls (~0.10s post-open choreography).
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
                    .foregroundStyle(isSeated ? Color.white.opacity(0.94) : Color.white.opacity(0.52))
            }

            USBPlugGlyph()
                .frame(width: storage ? 11 : 17, height: storage ? 7 : 9)
                .foregroundStyle(.white)
                .offset(x: (storage ? -1 : 4) - (isSeated ? 0 : 10), y: storage ? 3.5 : 0)
        }
        .frame(width: 32, height: 18, alignment: .leading)
        .onAppear {
            guard !reduceMotion && !ready else {
                seated = true
                return
            }
            withAnimation(.spring(duration: 0.38, bounce: 0.22).delay(0.10)) {
                seated = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Left-wing glyph for USB departures (ejected, disconnected, unsafe removal) and external displays.
/// Delayed ~0.10s so each physical gesture plays visibly after the Notch Island reveals the wings.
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
                        .foregroundStyle(Color.white.opacity(settled ? 0.38 : 0.76))
                    USBPlugGlyph()
                        .frame(width: 17, height: 9)
                        .foregroundStyle(.white)
                        .opacity(settled ? 0.55 : 0.96)
                        .offset(x: settled ? -1 : 5)
                }
                .frame(width: 32, height: 18, alignment: .leading)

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

            case .accessory, .storageConnected, .volumeReady:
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
                .easeOut(duration: 0.44).delay(0.12)
            case .displayConnected:
                .spring(duration: 0.40, bounce: 0.24).delay(0.10)
            case .ejected:
                .spring(duration: 0.38, bounce: 0.22).delay(0.10)
            case .disconnected, .displayDisconnected:
                .spring(duration: 0.38, bounce: 0.10).delay(0.11)
            default:
                .spring(duration: 0.34, bounce: 0.16).delay(0.10)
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

/// Pure vector horizontal USB connector plug (immune to macOS SwiftUI blur/small-point SF Symbol dropouts).
private struct USBPlugGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let midY = h * 0.5
            let bodyH = h * 0.78
            let tipH = h * 0.44
            ZStack(alignment: .leading) {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: midY))
                    p.addLine(to: CGPoint(x: w * 0.28, y: midY))
                }
                .stroke(style: StrokeStyle(lineWidth: max(1.4, h * 0.20), lineCap: .round))

                RoundedRectangle(cornerRadius: max(1.2, h * 0.18), style: .continuous)
                    .frame(width: w * 0.46, height: bodyH)
                    .offset(x: w * 0.26)

                RoundedRectangle(cornerRadius: 0.9, style: .continuous)
                    .frame(width: w * 0.26, height: tipH)
                    .opacity(0.88)
                    .offset(x: w * 0.72)
            }
            .frame(width: w, height: h, alignment: .leading)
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
