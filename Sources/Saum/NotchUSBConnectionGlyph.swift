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
                                .rotationEffect(.degrees(22))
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

// MARK: - Multi-Era Apple iPhone & iPad USB Hardware Glyphs (Connect / Disconnect)

private struct AppleMobileDeviceGlyph: View {
    let variant: USBConnectionNotice.AppleMobileDeviceVariant
    let connected: Bool
    let reduceMotion: Bool
    @State private var wakeProgress: CGFloat

    init(variant: USBConnectionNotice.AppleMobileDeviceVariant, connected: Bool, reduceMotion: Bool) {
        self.variant = variant
        self.connected = connected
        self.reduceMotion = reduceMotion
        _wakeProgress = State(initialValue: reduceMotion ? (connected ? 1 : 0) : (connected ? 0 : 1))
    }

    var body: some View {
        AppleMobileDeviceCanvas(
            variant: variant,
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
                ? Animation.spring(duration: 0.56, bounce: 0.12).delay(first ? 0.08 : 0.0)
                : Animation.spring(duration: 0.46, bounce: 0.06).delay(first ? 0.06 : 0.0)
            withAnimation(anim) {
                wakeProgress = isConnected ? 1 : 0
            }
        }
    }
}

/// Pure SwiftUI vector Apple.com-style hardware illustrations for 4 iPhone eras
/// (Classic 8-, SE, Notch X–13/14, Dynamic Island 14 Pro/15+) and 3 iPad eras
/// (Classic Home Button, compact iPad mini, thin-bezel iPad Pro/Air).
private struct AppleMobileDeviceCanvas: View, Animatable {
    let variant: USBConnectionNotice.AppleMobileDeviceVariant
    var wake: CGFloat
    let connected: Bool

    nonisolated var animatableData: CGFloat {
        get { wake }
        set { wake = newValue }
    }

    private struct Spec {
        let width: CGFloat
        let height: CGFloat
        let cornerRadius: CGFloat
        let sideBezel: CGFloat
        let topBezel: CGFloat
        let bottomBezel: CGFloat
        let screenCornerRadius: CGFloat
        let frameTopWhite: Double
        let frameBottomWhite: Double
    }

    private var spec: Spec {
        switch variant {
        case .iPhoneDynamicIsland:
            Spec(width: 12.4, height: 23.0, cornerRadius: 3.1, sideBezel: 0.9, topBezel: 0.9, bottomBezel: 0.9, screenCornerRadius: 2.25, frameTopWhite: 0.92, frameBottomWhite: 0.68)
        case .iPhoneNotch:
            Spec(width: 12.2, height: 22.8, cornerRadius: 2.8, sideBezel: 0.95, topBezel: 0.95, bottomBezel: 0.95, screenCornerRadius: 1.95, frameTopWhite: 0.94, frameBottomWhite: 0.72)
        case .iPhoneSE:
            Spec(width: 11.8, height: 21.6, cornerRadius: 2.6, sideBezel: 0.85, topBezel: 2.85, bottomBezel: 3.0, screenCornerRadius: 0.35, frameTopWhite: 0.94, frameBottomWhite: 0.72)
        case .iPhoneClassic:
            Spec(width: 12.2, height: 22.4, cornerRadius: 3.2, sideBezel: 0.9, topBezel: 2.95, bottomBezel: 3.1, screenCornerRadius: 0.35, frameTopWhite: 0.95, frameBottomWhite: 0.74)
        case .iPadPro:
            Spec(width: 28.0, height: 20.0, cornerRadius: 2.6, sideBezel: 1.2, topBezel: 1.2, bottomBezel: 1.2, screenCornerRadius: 1.5, frameTopWhite: 0.93, frameBottomWhite: 0.70)
        case .iPadMini:
            Spec(width: 23.2, height: 16.4, cornerRadius: 2.5, sideBezel: 1.15, topBezel: 1.15, bottomBezel: 1.15, screenCornerRadius: 1.45, frameTopWhite: 0.92, frameBottomWhite: 0.70)
        case .iPadHomeButton:
            Spec(width: 27.2, height: 19.6, cornerRadius: 2.6, sideBezel: 2.95, topBezel: 1.15, bottomBezel: 1.15, screenCornerRadius: 0.35, frameTopWhite: 0.95, frameBottomWhite: 0.74)
        }
    }

    var body: some View {
        let unit = min(max(wake, 0), 1)
        let sweepPulse = sin(unit * .pi)
        let scale: CGFloat = 0.94 + 0.06 * unit
        let frameOpacity: Double = connected ? (0.80 + 0.20 * unit) : (0.52 + 0.44 * unit)
        let settleOffsetY: CGFloat = connected ? (1.8 * (1 - unit)) : (1.2 * (1 - unit))
        let tiltDeg: Double = (variant.isIPad ? -3.5 : 3.0) * (1 - unit)
        let s = spec

        Canvas { ctx, size in
            let bodyRect = CGRect(
                x: (size.width - s.width) * 0.5,
                y: (size.height - s.height) * 0.5,
                width: s.width,
                height: s.height
            )

            // 1. Subtle physical side/edge hardware buttons protruding outside the metallic frame.
            drawHardwareButtons(in: ctx, body: bodyRect)

            // 2. Jet-black front glass chassis.
            let bodyPath = Path(roundedRect: bodyRect, cornerRadius: s.cornerRadius, style: .continuous)
            ctx.fill(bodyPath, with: .color(Color(white: 0.035)))

            // 3. Display glass window with Apple.com-inspired layered luminous abstract wallpaper + clipped sheen.
            let screenRect = CGRect(
                x: bodyRect.minX + s.sideBezel,
                y: bodyRect.minY + s.topBezel,
                width: bodyRect.width - s.sideBezel * 2,
                height: bodyRect.height - s.topBezel - s.bottomBezel
            )
            let screenPath = Path(roundedRect: screenRect, cornerRadius: s.screenCornerRadius, style: .continuous)

            ctx.drawLayer { screenCtx in
                screenCtx.clip(to: screenPath)
                drawWallpaper(in: screenCtx, rect: screenRect, illumination: unit)

                // Strictly clipped diagonal glass reflection sweep on wake.
                if connected && sweepPulse > 0.02 {
                    var sheenCtx = screenCtx
                    let travelX = screenRect.minX - 5 + (screenRect.width + 10) * unit
                    sheenCtx.translateBy(x: travelX, y: screenRect.midY)
                    sheenCtx.rotate(by: .degrees(22))
                    let sheenRect = CGRect(x: -2.8, y: -(screenRect.height * 0.8), width: 5.6, height: screenRect.height * 1.6)
                    sheenCtx.fill(
                        Path(sheenRect),
                        with: .linearGradient(
                            Gradient(colors: [.clear, Color.white.opacity(0.50 * sweepPulse), .clear]),
                            startPoint: CGPoint(x: sheenRect.minX, y: 0),
                            endPoint: CGPoint(x: sheenRect.maxX, y: 0)
                        )
                    )
                }

                // Display-overlaid hardware cutouts (Dynamic Island / Notch) & modern Home Indicator.
                drawDisplayOverlayDetails(in: screenCtx, screen: screenRect, illumination: unit)
            }

            // 4. Bezel-embedded hardware details (Classic Home Button Touch ID ring, earpiece, landscape camera).
            drawBezelHardwareDetails(in: ctx, body: bodyRect, screen: screenRect)

            // 5. Refined brushed titanium / aluminum outer chassis rim.
            ctx.stroke(
                bodyPath,
                with: .linearGradient(
                    Gradient(colors: [Color(white: s.frameTopWhite), Color(white: s.frameBottomWhite)]),
                    startPoint: CGPoint(x: bodyRect.minX, y: bodyRect.minY),
                    endPoint: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY)
                ),
                lineWidth: 0.85
            )
        }
        .frame(width: 42, height: 24)
        .rotationEffect(.degrees(tiltDeg))
        .offset(y: settleOffsetY)
        .scaleEffect(scale)
        .opacity(frameOpacity)
    }

    private func drawHardwareButtons(in ctx: GraphicsContext, body: CGRect) {
        let buttonColor = GraphicsContext.Shading.color(Color(white: 0.72))
        if variant.isIPad {
            // Top-left volume rocker pair + upper-left edge power/Touch ID button (landscape Apple.com profile).
            let vol1 = CGRect(x: body.minX + 3.4, y: body.minY - 0.55, width: 1.9, height: 0.65)
            let vol2 = CGRect(x: body.minX + 5.9, y: body.minY - 0.55, width: 1.9, height: 0.65)
            let power = CGRect(x: body.minX - 0.55, y: body.minY + 3.0, width: 0.65, height: 2.3)
            ctx.fill(Path(roundedRect: vol1, cornerRadius: 0.3), with: buttonColor)
            ctx.fill(Path(roundedRect: vol2, cornerRadius: 0.3), with: buttonColor)
            ctx.fill(Path(roundedRect: power, cornerRadius: 0.3), with: buttonColor)
        } else {
            // Left edge: Action/Mute toggle + Volume Up & Down; Right edge: Side Power button.
            let mute = CGRect(x: body.minX - 0.55, y: body.minY + body.height * 0.19, width: 0.65, height: 1.35)
            let volUp = CGRect(x: body.minX - 0.55, y: body.minY + body.height * 0.29, width: 0.65, height: 2.2)
            let volDown = CGRect(x: body.minX - 0.55, y: body.minY + body.height * 0.42, width: 0.65, height: 2.2)
            let power = CGRect(x: body.maxX - 0.1, y: body.minY + body.height * 0.31, width: 0.65, height: 3.1)
            ctx.fill(Path(roundedRect: mute, cornerRadius: 0.3), with: buttonColor)
            ctx.fill(Path(roundedRect: volUp, cornerRadius: 0.3), with: buttonColor)
            ctx.fill(Path(roundedRect: volDown, cornerRadius: 0.3), with: buttonColor)
            ctx.fill(Path(roundedRect: power, cornerRadius: 0.3), with: buttonColor)
        }
    }

    private func drawWallpaper(in ctx: GraphicsContext, rect: CGRect, illumination u: CGFloat) {
        ctx.fill(Path(rect), with: .color(Color(white: 0.04)))
        guard u > 0.01 else { return }

        let alpha = Double(u)
        switch variant {
        case .iPhoneDynamicIsland:
            // Apple iPhone 16 Pro / 15 Pro dark titanium luminous ribbon aesthetic (indigo -> warm desert gold).
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.10, green: 0.16, blue: 0.34).opacity(0.95 * alpha),
                        Color(red: 0.24, green: 0.22, blue: 0.48).opacity(0.90 * alpha),
                        Color(red: 0.08, green: 0.10, blue: 0.18).opacity(0.95 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            var ribbon = Path()
            ribbon.move(to: CGPoint(x: rect.minX - 1, y: rect.minY + rect.height * 0.62))
            ribbon.addCurve(
                to: CGPoint(x: rect.maxX + 1, y: rect.minY + rect.height * 0.30),
                control1: CGPoint(x: rect.minX + rect.width * 0.32, y: rect.minY + rect.height * 0.26),
                control2: CGPoint(x: rect.minX + rect.width * 0.72, y: rect.minY + rect.height * 0.56)
            )
            ribbon.addLine(to: CGPoint(x: rect.maxX + 1, y: rect.minY + rect.height * 0.72))
            ribbon.addCurve(
                to: CGPoint(x: rect.minX - 1, y: rect.minY + rect.height * 0.86),
                control1: CGPoint(x: rect.minX + rect.width * 0.66, y: rect.minY + rect.height * 0.88),
                control2: CGPoint(x: rect.minX + rect.width * 0.26, y: rect.minY + rect.height * 0.68)
            )
            ribbon.closeSubpath()
            ctx.fill(
                ribbon,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.96, green: 0.68, blue: 0.44).opacity(0.82 * alpha),
                        Color(red: 0.44, green: 0.56, blue: 0.98).opacity(0.75 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.3),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )

        case .iPhoneNotch:
            // Apple iPhone 13 / 12 sapphire -> electric cyan -> iris glass bloom.
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.12, green: 0.24, blue: 0.62).opacity(0.95 * alpha),
                        Color(red: 0.16, green: 0.56, blue: 0.88).opacity(0.88 * alpha),
                        Color(red: 0.26, green: 0.20, blue: 0.60).opacity(0.92 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            let orb = CGRect(x: rect.minX + rect.width * 0.12, y: rect.minY + rect.height * 0.28, width: rect.width * 0.95, height: rect.height * 0.44)
            ctx.fill(
                Path(ellipseIn: orb),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.52, green: 0.88, blue: 1.0).opacity(0.72 * alpha),
                        Color.clear
                    ]),
                    center: CGPoint(x: orb.midX, y: orb.midY),
                    startRadius: 0.5,
                    endRadius: rect.width * 0.65
                )
            )

        case .iPhoneSE:
            // Apple iPhone SE (3rd gen) official vibrant coral-crimson & pearl-indigo petal wave.
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.14, green: 0.18, blue: 0.44).opacity(0.95 * alpha),
                        Color(red: 0.86, green: 0.26, blue: 0.36).opacity(0.85 * alpha),
                        Color(red: 0.16, green: 0.20, blue: 0.42).opacity(0.95 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            let petal = CGRect(x: rect.minX + 0.8, y: rect.minY + rect.height * 0.22, width: rect.width - 1.6, height: rect.height * 0.56)
            ctx.fill(
                Path(ellipseIn: petal),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1.0, green: 0.82, blue: 0.78).opacity(0.68 * alpha),
                        Color(red: 0.94, green: 0.32, blue: 0.40).opacity(0.40 * alpha),
                        Color.clear
                    ]),
                    center: CGPoint(x: petal.midX, y: petal.midY),
                    startRadius: 0.5,
                    endRadius: petal.width * 0.65
                )
            )

        case .iPhoneClassic:
            // Classic iPhone 8 serene cerulean-blue & silver-aqua studio gradient.
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.16, green: 0.42, blue: 0.74).opacity(0.95 * alpha),
                        Color(red: 0.42, green: 0.76, blue: 0.92).opacity(0.88 * alpha),
                        Color(red: 0.14, green: 0.28, blue: 0.52).opacity(0.95 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            var arc = Path()
            arc.move(to: CGPoint(x: rect.minX, y: rect.maxY * 0.72))
            arc.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.38),
                control: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.24)
            )
            arc.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            arc.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            arc.closeSubpath()
            ctx.fill(arc, with: .color(Color.white.opacity(0.24 * alpha)))

        case .iPadPro:
            // Apple iPad Pro M4 tandem-OLED obsidian canvas with luminous arched sapphire/violet/amber light ribbon.
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.06, green: 0.09, blue: 0.20).opacity(0.96 * alpha),
                        Color(red: 0.14, green: 0.12, blue: 0.30).opacity(0.94 * alpha),
                        Color(red: 0.05, green: 0.07, blue: 0.15).opacity(0.96 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            var wave = Path()
            wave.move(to: CGPoint(x: rect.minX - 1, y: rect.maxY - 1))
            wave.addCurve(
                to: CGPoint(x: rect.maxX + 1, y: rect.minY + rect.height * 0.28),
                control1: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.08),
                control2: CGPoint(x: rect.minX + rect.width * 0.68, y: rect.minY + rect.height * 0.78)
            )
            wave.addLine(to: CGPoint(x: rect.maxX + 1, y: rect.minY + rect.height * 0.76))
            wave.addCurve(
                to: CGPoint(x: rect.minX - 1, y: rect.maxY + 2),
                control1: CGPoint(x: rect.minX + rect.width * 0.65, y: rect.maxY + 1),
                control2: CGPoint(x: rect.minX + rect.width * 0.26, y: rect.minY + rect.height * 0.48)
            )
            wave.closeSubpath()
            ctx.fill(
                wave,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.26, green: 0.68, blue: 1.0).opacity(0.86 * alpha),
                        Color(red: 0.62, green: 0.40, blue: 0.98).opacity(0.80 * alpha),
                        Color(red: 0.98, green: 0.62, blue: 0.42).opacity(0.76 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.maxY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.minY)
                )
            )

        case .iPadMini:
            // Apple iPad mini vibrant lavender-indigo -> sky-cyan flowing wave.
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.26, green: 0.24, blue: 0.64).opacity(0.95 * alpha),
                        Color(red: 0.56, green: 0.42, blue: 0.94).opacity(0.88 * alpha),
                        Color(red: 0.22, green: 0.66, blue: 0.92).opacity(0.90 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            let glow = CGRect(x: rect.minX + rect.width * 0.20, y: rect.minY + rect.height * 0.14, width: rect.width * 0.60, height: rect.height * 0.72)
            ctx.fill(
                Path(ellipseIn: glow),
                with: .radialGradient(
                    Gradient(colors: [Color(red: 0.95, green: 0.74, blue: 1.0).opacity(0.62 * alpha), .clear]),
                    center: CGPoint(x: glow.midX, y: glow.midY),
                    startRadius: 0.5,
                    endRadius: glow.width * 0.6
                )
            )

        case .iPadHomeButton:
            // Classic iPad clean cerulean -> teal-aqua studio gradient.
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.14, green: 0.36, blue: 0.68).opacity(0.95 * alpha),
                        Color(red: 0.22, green: 0.66, blue: 0.80).opacity(0.88 * alpha),
                        Color(red: 0.16, green: 0.24, blue: 0.52).opacity(0.95 * alpha)
                    ]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                )
            )
            var curve = Path()
            curve.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            curve.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.34),
                control: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.20)
            )
            curve.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            curve.closeSubpath()
            ctx.fill(curve, with: .color(Color.white.opacity(0.22 * alpha)))
        }
    }

    private func drawDisplayOverlayDetails(in ctx: GraphicsContext, screen: CGRect, illumination u: CGFloat) {
        switch variant {
        case .iPhoneDynamicIsland:
            // Floating pure-black Dynamic Island pill cleanly inset below top bezel + micro TrueDepth lens glint.
            let pillW: CGFloat = 3.9
            let pillH: CGFloat = 1.15
            let pillRect = CGRect(x: screen.midX - pillW * 0.5, y: screen.minY + 0.95, width: pillW, height: pillH)
            ctx.fill(Path(roundedRect: pillRect, cornerRadius: pillH * 0.5), with: .color(.black))
            let lens = CGRect(x: pillRect.maxX - 1.1, y: pillRect.midY - 0.28, width: 0.56, height: 0.56)
            ctx.fill(Path(ellipseIn: lens), with: .color(Color(red: 0.28, green: 0.42, blue: 0.72).opacity(0.75)))

            // Crisp Home Indicator.
            let barW: CGFloat = 4.2
            let bar = CGRect(x: screen.midX - barW * 0.5, y: screen.maxY - 1.45, width: barW, height: 0.65)
            ctx.fill(Path(roundedRect: bar, cornerRadius: 0.35), with: .color(.white.opacity(0.82 * Double(u))))

        case .iPhoneNotch:
            // Classic flush-attached Notch cutout (iPhone X – 13 / 14 / 16e).
            let notchW: CGFloat = 5.4
            let notchH: CGFloat = 1.65
            let leftX = screen.midX - notchW * 0.5
            let rightX = screen.midX + notchW * 0.5
            let bottomY = screen.minY + notchH
            var notch = Path()
            notch.move(to: CGPoint(x: leftX - 0.5, y: screen.minY - 0.2))
            notch.addQuadCurve(to: CGPoint(x: leftX + 0.15, y: screen.minY + 0.45), control: CGPoint(x: leftX + 0.1, y: screen.minY))
            notch.addLine(to: CGPoint(x: leftX + 0.25, y: bottomY - 0.65))
            notch.addQuadCurve(to: CGPoint(x: leftX + 1.0, y: bottomY), control: CGPoint(x: leftX + 0.3, y: bottomY))
            notch.addLine(to: CGPoint(x: rightX - 1.0, y: bottomY))
            notch.addQuadCurve(to: CGPoint(x: rightX - 0.25, y: bottomY - 0.65), control: CGPoint(x: rightX - 0.3, y: bottomY))
            notch.addLine(to: CGPoint(x: rightX - 0.15, y: screen.minY + 0.45))
            notch.addQuadCurve(to: CGPoint(x: rightX + 0.5, y: screen.minY - 0.2), control: CGPoint(x: rightX - 0.1, y: screen.minY))
            notch.closeSubpath()
            ctx.fill(notch, with: .color(.black))

            // Subtle micro earpiece slit inside the notch.
            let slit = CGRect(x: screen.midX - 0.9, y: screen.minY + 0.42, width: 1.8, height: 0.36)
            ctx.fill(Path(roundedRect: slit, cornerRadius: 0.18), with: .color(Color(white: 0.28)))

            // Crisp Home Indicator.
            let barW: CGFloat = 4.2
            let bar = CGRect(x: screen.midX - barW * 0.5, y: screen.maxY - 1.45, width: barW, height: 0.65)
            ctx.fill(Path(roundedRect: bar, cornerRadius: 0.35), with: .color(.white.opacity(0.82 * Double(u))))

        case .iPadPro, .iPadMini:
            let barW: CGFloat = variant == .iPadPro ? 8.2 : 6.6
            let bar = CGRect(x: screen.midX - barW * 0.5, y: screen.maxY - 1.4, width: barW, height: 0.65)
            ctx.fill(Path(roundedRect: bar, cornerRadius: 0.35), with: .color(.white.opacity(0.80 * Double(u))))

        case .iPhoneSE, .iPhoneClassic, .iPadHomeButton:
            // Classic Home-button devices have no software Home indicator or notch inside the display.
            break
        }
    }

    private func drawBezelHardwareDetails(in ctx: GraphicsContext, body: CGRect, screen: CGRect) {
        switch variant {
        case .iPhoneSE, .iPhoneClassic:
            // Classic top bezel: centered earpiece speaker slit + front FaceTime camera dot to its left.
            let topMidY = (body.minY + screen.minY) * 0.5 + 0.1
            let speaker = CGRect(x: body.midX - 1.15, y: topMidY - 0.24, width: 2.3, height: 0.48)
            ctx.fill(Path(roundedRect: speaker, cornerRadius: 0.24), with: .color(Color(white: 0.36)))
            let cam = CGRect(x: speaker.minX - 1.25, y: topMidY - 0.34, width: 0.68, height: 0.68)
            ctx.fill(Path(ellipseIn: cam), with: .color(Color(red: 0.25, green: 0.35, blue: 0.52)))

            // Classic bottom chin: unmistakable circular Touch ID Home Button ring.
            let bottomMidY = (screen.maxY + body.maxY) * 0.5 - 0.05
            let homeSize: CGFloat = variant == .iPhoneSE ? 2.1 : 2.2
            let homeRect = CGRect(x: body.midX - homeSize * 0.5, y: bottomMidY - homeSize * 0.5, width: homeSize, height: homeSize)
            ctx.fill(Path(ellipseIn: homeRect), with: .color(Color(white: 0.06)))
            ctx.stroke(Path(ellipseIn: homeRect), with: .color(Color(white: 0.68)), lineWidth: 0.52)

        case .iPadHomeButton:
            // Classic landscape iPad: centered camera on left bezel + Touch ID Home Button ring on right bezel.
            let leftBezelMidX = (body.minX + screen.minX) * 0.5 + 0.1
            let cam = CGRect(x: leftBezelMidX - 0.48, y: body.midY - 0.48, width: 0.96, height: 0.96)
            ctx.fill(Path(ellipseIn: cam), with: .color(Color(red: 0.26, green: 0.36, blue: 0.54)))

            let rightBezelMidX = (screen.maxX + body.maxX) * 0.5 - 0.1
            let homeSize: CGFloat = 2.15
            let homeRect = CGRect(x: rightBezelMidX - homeSize * 0.5, y: body.midY - homeSize * 0.5, width: homeSize, height: homeSize)
            ctx.fill(Path(ellipseIn: homeRect), with: .color(Color(white: 0.06)))
            ctx.stroke(Path(ellipseIn: homeRect), with: .color(Color(white: 0.66)), lineWidth: 0.52)

        case .iPadPro, .iPadMini:
            // Subtle landscape FaceTime camera lens embedded in the top black bezel.
            let topBezelMidY = (body.minY + screen.minY) * 0.5 + 0.05
            let cam = CGRect(x: body.midX - 0.42, y: topBezelMidY - 0.42, width: 0.84, height: 0.84)
            ctx.fill(Path(ellipseIn: cam), with: .color(Color(red: 0.28, green: 0.40, blue: 0.62).opacity(0.85)))

        case .iPhoneDynamicIsland, .iPhoneNotch:
            break
        }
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
