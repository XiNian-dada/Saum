import SwiftUI
import SaumCore

/// Unified Apple-style peripheral glyph for the Notch Island left wing.
/// Keeps the exact same hardware object across its entire lifecycle:
/// - Storage devices render a single USB flash drive across insert -> ready -> eject -> disconnect -> unsafe removal.
/// - Non-storage USB peripherals render a matching Apple USB-C plug & braided cable.
/// - External displays render a matching Studio Display silhouette with screen-wake sweep.
struct NotchUSBConnectionGlyph: View {
    let notice: USBConnectionNotice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if notice.kind.isDisplay {
                ExternalDisplayGlyph(
                    connected: notice.kind == .displayConnected,
                    reduceMotion: reduceMotion
                )
            } else if notice.category.isAppleMobileDevice {
                AppleMobileDeviceGlyph(
                    variant: notice.mobileVariant ?? (notice.category == .iPad ? .iPadPro : .iPhoneDynamicIsland),
                    connected: !notice.kind.isDeparture,
                    reduceMotion: reduceMotion
                )
            } else if notice.isStorageDevice {
                USBFlashDriveScene(
                    kind: notice.kind,
                    reduceMotion: reduceMotion
                )
                .scaleEffect(1.10, anchor: .center)
            } else {
                USBCablePlugScene(
                    connected: notice.kind != .disconnected,
                    reduceMotion: reduceMotion
                )
                .scaleEffect(1.10, anchor: .center)
            }
        }
        .frame(width: 42, height: notice.category.isAppleMobileDevice ? 24 : 22)
        .accessibilityHidden(true)
    }
}

// MARK: - Shared Minimal Vertical Hardware Port Slot

/// Minimal vertical port bezel on the right edge of the left-wing stage, giving USB flash drives,
/// USB-C cables, and 3.5mm audio jacks one cohesive Apple hardware docking vocabulary.
struct NotchHardwarePortSlot: View {
    var activeGlow: CGFloat = 0
    var tint: Color = .white

    var body: some View {
        ZStack {
            if activeGlow > 0.01 {
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.45 * activeGlow))
                    .frame(width: 5.5, height: 14)
                    .blur(radius: 2.2)
            }
            Capsule(style: .continuous)
                .fill(Color.black)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(0.54 + 0.40 * activeGlow),
                            lineWidth: 1.2
                        )
                }
                .frame(width: 3.0, height: 12.0)
        }
    }
}

// MARK: - Unified USB Flash Drive (Connect / Ready / Eject / Disconnect / Unsafe Removal)

private struct USBFlashDriveScene: View {
    let kind: USBConnectionNotice.Kind
    let reduceMotion: Bool

    @State private var insertion: CGFloat
    @State private var ledGreen: Bool
    @State private var shakeProgress: CGFloat = 0
    @State private var warningBadgeVisible: Bool

    init(kind: USBConnectionNotice.Kind, reduceMotion: Bool) {
        self.kind = kind
        self.reduceMotion = reduceMotion
        // Start from the physically preceding state so every transition expresses continuous motion:
        // - `.storageConnected` glides in from the left (`0 -> 1`).
        // - `.volumeReady` can mount in an already-seated drive/reader (`1`).
        // - `.ejected` / `.disconnected` / `.unsafeRemoval` begin seated (`1`) and visibly pull free.
        let initialInsertion: CGFloat = switch kind {
        case .storageConnected: reduceMotion ? 1.0 : 0.0
        case .volumeReady: 1.0
        case .ejected: reduceMotion ? 0.28 : 1.0
        case .disconnected: reduceMotion ? 0.0 : 1.0
        case .unsafeRemoval: reduceMotion ? 0.08 : 1.0
        default: 1.0
        }
        _insertion = State(initialValue: initialInsertion)
        _ledGreen = State(initialValue: kind == .volumeReady)
        _warningBadgeVisible = State(initialValue: kind == .unsafeRemoval && reduceMotion)
    }

    private var targetInsertion: CGFloat {
        switch kind {
        case .storageConnected, .volumeReady: 1.0
        case .ejected: 0.28
        case .disconnected: 0.0
        case .unsafeRemoval: 0.08
        default: 1.0
        }
    }

    var body: some View {
        USBFlashDriveCanvas(
            insertion: reduceMotion ? targetInsertion : insertion,
            kind: kind,
            ledGreen: ledGreen || (reduceMotion && kind == .volumeReady),
            warningBadgeVisible: warningBadgeVisible || (reduceMotion && kind == .unsafeRemoval)
        )
        .modifier(ErrorShakeEffect(progress: reduceMotion ? 0 : shakeProgress, amplitude: 3.4))
        .onChange(of: kind, initial: true) { oldKind, newKind in
            if reduceMotion {
                insertion = targetInsertion
                ledGreen = (newKind == .volumeReady)
                warningBadgeVisible = (newKind == .unsafeRemoval)
                shakeProgress = 0
                return
            }

            let isFirstAppear = (oldKind == newKind)
            switch newKind {
            case .storageConnected:
                ledGreen = false
                warningBadgeVisible = false
                withAnimation(.spring(duration: 0.52, bounce: 0.15).delay(isFirstAppear ? 0.12 : 0.0)) {
                    insertion = 1.0
                }

            case .volumeReady:
                warningBadgeVisible = false
                withAnimation(.spring(duration: 0.46, bounce: 0.14)) {
                    insertion = 1.0
                    ledGreen = true
                }

            case .ejected:
                ledGreen = false
                warningBadgeVisible = false
                withAnimation(.spring(duration: 0.54, bounce: 0.18).delay(isFirstAppear ? 0.10 : 0.02)) {
                    insertion = 0.28
                }

            case .disconnected:
                ledGreen = false
                warningBadgeVisible = false
                withAnimation(.spring(duration: 0.46, bounce: 0.08).delay(isFirstAppear ? 0.08 : 0.0)) {
                    insertion = 0.0
                }

            case .unsafeRemoval:
                ledGreen = false
                withAnimation(.spring(duration: 0.38, bounce: 0.10).delay(isFirstAppear ? 0.08 : 0.0)) {
                    insertion = 0.08
                }
                withAnimation(.spring(duration: 0.42, bounce: 0.22).delay(isFirstAppear ? 0.14 : 0.06)) {
                    warningBadgeVisible = true
                }
                shakeProgress = 0
                withAnimation(.linear(duration: 0.52).delay(isFirstAppear ? 0.14 : 0.06)) {
                    shakeProgress = 1.0
                }

            default:
                break
            }
        }
    }
}

private struct USBFlashDriveCanvas: View, Animatable {
    var insertion: CGFloat
    let kind: USBConnectionNotice.Kind
    let ledGreen: Bool
    let warningBadgeVisible: Bool

    nonisolated var animatableData: CGFloat {
        get { insertion }
        set { insertion = newValue }
    }

    private static let bodyGradient = LinearGradient(
        colors: [Color(white: 0.99), Color(white: 0.85)],
        startPoint: .top,
        endPoint: .bottom
    )
    private static let metalGradient = LinearGradient(
        colors: [Color(white: 0.78), Color(white: 0.56)],
        startPoint: .top,
        endPoint: .bottom
    )
    private static let appleGreen = Color(red: 0.19, green: 0.84, blue: 0.37)
    private static let appleOrange = Color(red: 1.0, green: 0.62, blue: 0.08)

    var body: some View {
        let unit = min(max(insertion, 0), 1)
        let contact = min(1, max(0, (insertion - 0.80) / 0.20))
        let seatPulse = sin(contact * .pi)
        let portX: CGFloat = 35.0
        // Drive body + metal USB connector glide smoothly along the horizontal port axis.
        // At insertion == 1: the metal plug seats fully inside the port slot; drive shoulder sits flush at the bezel.
        // At insertion == 0.28 (.ejected): drive detaches cleanly leftward, exposing the full silver USB connector.
        let driveCenterX: CGFloat = 13.0 + 13.65 * insertion
        let alignTilt: Double = kind == .storageConnected ? -7.0 * (1 - min(1, unit / 0.62)) : 0.0
        let driveOpacity: Double = kind == .disconnected ? (0.54 + 0.46 * unit) : 1.0

        let ledColor: Color = {
            if kind == .unsafeRemoval { return Self.appleOrange }
            if ledGreen { return Self.appleGreen }
            if kind == .storageConnected { return Color.white.opacity(0.60 + 0.35 * contact) }
            return Color.black.opacity(0.32)
        }()

        ZStack {
            // Clip the right edge at the port slot center so the silver USB connector physically slides
            // into the port cavity rather than poking out the far right side.
            ZStack {
                // Sleek horizontal USB flash drive (body + metallic USB-A/C plug).
                HStack(spacing: -0.5) {
                    // Anodized white-silver drive housing
                    ZStack {
                        RoundedRectangle(cornerRadius: 3.1, style: .continuous)
                            .fill(Self.bodyGradient)
                            .overlay {
                                RoundedRectangle(cornerRadius: 3.1, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5)
                            }

                        // Subtle tail lanyard recess on the left edge
                        Capsule()
                            .fill(Color.black.opacity(0.30))
                            .frame(width: 1.4, height: 4.4)
                            .offset(x: -6.4)

                        // Micro status LED on the right shoulder of the drive body
                        Circle()
                            .fill(ledColor)
                            .frame(width: 2.3, height: 2.3)
                            .shadow(
                                color: (ledGreen ? Self.appleGreen : (kind == .unsafeRemoval ? Self.appleOrange : .clear)).opacity(0.85),
                                radius: ledGreen || kind == .unsafeRemoval ? 2.2 : 0
                            )
                            .offset(x: 5.5)
                    }
                    .frame(width: 19.0, height: 11.0)

                    // Authentic brushed-silver metallic USB connector with dual contact cutouts
                    ZStack {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0,
                            bottomLeadingRadius: 0,
                            bottomTrailingRadius: 1.3,
                            topTrailingRadius: 1.3,
                            style: .continuous
                        )
                        .fill(Self.metalGradient)
                        .overlay {
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 1.3,
                                topTrailingRadius: 1.3,
                                style: .continuous
                            )
                            .strokeBorder(Color.white.opacity(0.38), lineWidth: 0.5)
                        }

                        VStack(spacing: 1.4) {
                            RoundedRectangle(cornerRadius: 0.35)
                                .fill(Color.black.opacity(0.62))
                                .frame(width: 2.1, height: 1.4)
                            RoundedRectangle(cornerRadius: 0.35)
                                .fill(Color.black.opacity(0.62))
                                .frame(width: 2.1, height: 1.4)
                        }
                        .offset(x: 0.5)
                    }
                    .frame(width: 7.4, height: 6.8)
                }
                .rotationEffect(.degrees(alignTilt), anchor: .trailing)
                .position(x: driveCenterX, y: 11.0)
                .opacity(driveOpacity)
            }
            .mask(
                Rectangle()
                    .frame(width: portX + 0.5, height: 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
            )

            // Right-edge minimal vertical port slot
            NotchHardwarePortSlot(
                activeGlow: ledGreen ? 0.55 : seatPulse * 0.85,
                tint: ledGreen ? Self.appleGreen : .white
            )
            .position(x: portX, y: 11.0)

            // Crisp warning badge anchored to the drive shoulder strictly for unsafe removal
            if kind == .unsafeRemoval {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Self.appleOrange)
                    .padding(1.2)
                    .background(Circle().fill(Color.black))
                    .scaleEffect(warningBadgeVisible ? 1.0 : 0.45)
                    .opacity(warningBadgeVisible ? 1.0 : 0.0)
                    .position(x: driveCenterX + 4.5, y: 5.0)
            }
        }
        .frame(width: 42, height: 22)
    }
}

// MARK: - Unified Apple USB-C Plug & Cable (Accessory Connect / Disconnect)

private struct USBCablePlugScene: View {
    let connected: Bool
    let reduceMotion: Bool
    @State private var insertion: CGFloat

    init(connected: Bool, reduceMotion: Bool) {
        self.connected = connected
        self.reduceMotion = reduceMotion
        _insertion = State(initialValue: reduceMotion ? (connected ? 1 : 0) : (connected ? 0 : 1))
    }

    var body: some View {
        USBCablePlugCanvas(
            insertion: reduceMotion ? (connected ? 1 : 0) : insertion,
            dimming: !connected
        )
        .onChange(of: connected, initial: true) { oldVal, isConnected in
            if reduceMotion {
                insertion = isConnected ? 1 : 0
                return
            }
            let first = (oldVal == isConnected)
            let motion = isConnected
                ? Animation.spring(duration: 0.52, bounce: 0.15).delay(first ? 0.12 : 0.0)
                : Animation.spring(duration: 0.46, bounce: 0.08).delay(first ? 0.08 : 0.0)
            withAnimation(motion) {
                insertion = isConnected ? 1 : 0
            }
        }
    }
}

private struct USBCablePlugCanvas: View, Animatable {
    var insertion: CGFloat
    let dimming: Bool

    nonisolated var animatableData: CGFloat {
        get { insertion }
        set { insertion = newValue }
    }

    private static let bodyGradient = LinearGradient(
        colors: [Color(white: 0.99), Color(white: 0.85)],
        startPoint: .top,
        endPoint: .bottom
    )
    private static let metalGradient = LinearGradient(
        colors: [Color(white: 0.78), Color(white: 0.56)],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        let unit = min(max(insertion, 0), 1)
        let contact = min(1, max(0, (insertion - 0.80) / 0.20))
        let seatPulse = sin(contact * .pi)
        let cableWave = sin(unit * .pi) * 1.5
        let portX: CGFloat = 35.0
        let plugCenterX: CGFloat = 17.0 + 11.7 * insertion
        let cableJoinX = plugCenterX - 7.5
        let plugOpacity: Double = dimming ? (0.54 + 0.46 * unit) : 1.0

        ZStack {
            ZStack {
                // Smooth white braided cable curve flowing cleanly into the strain relief
                Path { path in
                    path.move(to: CGPoint(x: 3.5, y: 17.0))
                    path.addCurve(
                        to: CGPoint(x: cableJoinX, y: 11.0),
                        control1: CGPoint(x: 6.5 + 2.5 * unit, y: 17.0 - 1.5 * unit + cableWave),
                        control2: CGPoint(x: cableJoinX - 5.0, y: 11.0 - cableWave * 0.6)
                    )
                }
                .stroke(
                    Color.white.opacity(0.82),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )

                // Apple USB-C connector assembly: strain-relief collar + housing + silver USB-C tip
                HStack(spacing: -0.4) {
                    RoundedRectangle(cornerRadius: 1.1, style: .continuous)
                        .fill(Color(white: 0.76))
                        .frame(width: 2.8, height: 4.4)

                    RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                        .fill(Self.bodyGradient)
                        .overlay {
                            RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5)
                        }
                        .frame(width: 11.0, height: 7.4)

                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 1.5,
                        topTrailingRadius: 1.5,
                        style: .continuous
                    )
                    .fill(Self.metalGradient)
                    .overlay {
                        Capsule()
                            .fill(Color.black.opacity(0.52))
                            .frame(width: 2.8, height: 1.0)
                    }
                    .frame(width: 5.8, height: 4.4)
                }
                .position(x: plugCenterX, y: 11.0)
            }
            .opacity(plugOpacity)
            .mask(
                Rectangle()
                    .frame(width: portX + 0.5, height: 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
            )

            NotchHardwarePortSlot(activeGlow: seatPulse * 0.90)
                .position(x: portX, y: 11.0)
        }
        .frame(width: 42, height: 22)
    }
}

// MARK: - Unified External Studio Display (Connect / Disconnect)

private struct ExternalDisplayGlyph: View {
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
                ? Animation.spring(duration: 0.56, bounce: 0.08).delay(first ? 0.09 : 0.0)
                : Animation.spring(duration: 0.46, bounce: 0.06).delay(first ? 0.06 : 0.0)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private static let appleGreen = Color(red: 0.19, green: 0.82, blue: 0.35)
    private static let checkGreen = Color(red: 0.28, green: 0.92, blue: 0.45)

    var body: some View {
        // A card inserted into an already-connected reader can arrive directly as a mount.
        let entering = !appeared && !reduceMotion
        let confirmed = ready && !entering
        let sealSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.48, bounce: 0.16)
        let gatherMotion: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.48)
        let checkSpring: Animation? = reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.12).delay(confirmed ? 0.06 : 0)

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
                    withAnimation(SaumMotion.Notch.content.delay(SaumChoreography.contentDelay)) {
                        animatedFraction = clampedFraction
                    }
                }
            }
            .onChange(of: clampedFraction) { _, newValue in
                if reduceMotion {
                    animatedFraction = newValue
                } else {
                    withAnimation(SaumMotion.Notch.content) {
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
