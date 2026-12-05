import SwiftUI

/// Semantic motion category for transient Notch Island HUD strips (Focus, Power, Caps Lock).
enum NotchHUDMotionKind: Equatable {
    case focusOn
    case focusOff
    case powerConnected
    case powerDisconnected
    case capsOn
    case capsOff
}

/// GPU-composited Apple Dynamic Island blur-crystallize transition (zero blur under Reduce Motion).
struct NotchBlurMorphModifier: ViewModifier {
    let blurRadius: CGFloat
    let scale: CGFloat
    let offsetY: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: blurRadius)
            .scaleEffect(scale, anchor: .top)
            .offset(y: offsetY)
            .opacity(opacity)
    }
}

extension AnyTransition {
    /// Asymmetric Apple Dynamic Island blur-crystallize transition:
    /// - Insertion waits briefly for the black liquid silhouette to open space, then crystallizes smoothly.
    /// - Removal evaporates rapidly (105ms) BEFORE the shrinking notch mask can clip or squish text.
    static func notchMorph(offsetY: CGFloat = 6, scale: CGFloat = 0.94, blurRadius: CGFloat = 5.5) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: NotchBlurMorphModifier(blurRadius: blurRadius, scale: scale, offsetY: -offsetY, opacity: 0),
                identity: NotchBlurMorphModifier(blurRadius: 0, scale: 1, offsetY: 0, opacity: 1)
            )
            .animation(SaumMotion.Notch.content.delay(SaumChoreography.wingDelay)),
            removal: .modifier(
                active: NotchBlurMorphModifier(blurRadius: blurRadius * 0.9, scale: min(0.94, scale), offsetY: -offsetY * 0.45, opacity: 0),
                identity: NotchBlurMorphModifier(blurRadius: 0, scale: 1, offsetY: 0, opacity: 1)
            )
            .animation(SaumMotion.Notch.exit)
        )
    }

    /// Horizontal directional blur-glide transition for switching days inside the expanded calendar card.
    static func notchDayGlide(direction: CGFloat) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: NotchBlurMorphModifier(blurRadius: 3.0, scale: 0.97, offsetY: 0, opacity: 0),
                identity: NotchBlurMorphModifier(blurRadius: 0, scale: 1, offsetY: 0, opacity: 1)
            )
            .combined(with: .offset(x: direction * 16))
            .animation(SaumMotion.Notch.content.delay(0.02)),
            removal: .modifier(
                active: NotchBlurMorphModifier(blurRadius: 3.0, scale: 0.97, offsetY: 0, opacity: 0),
                identity: NotchBlurMorphModifier(blurRadius: 0, scale: 1, offsetY: 0, opacity: 1)
            )
            .combined(with: .offset(x: -direction * 12))
            .animation(SaumMotion.Notch.exit)
        )
    }
}

/// Directional top-lit inner hairline (`inset 0 0.5px 0` specular highlight) that gives dark Bento cards
/// and anodized controls subtle physical relief without raising their base luminance.
struct NotchTopLitBorder<S: InsettableShape>: View {
    let shape: S
    var topOpacity: Double = NotchSurface.cardTopRimOpacity
    var bottomOpacity: Double = NotchSurface.cardBottomRimOpacity
    var lineWidth: CGFloat = 0.5

    var body: some View {
        shape
            .strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(topOpacity), location: 0.0),
                        .init(color: .white.opacity(topOpacity * 0.34), location: 0.30),
                        .init(color: .white.opacity(bottomOpacity), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: lineWidth
            )
            .allowsHitTesting(false)
    }
}

/// Isolated monochrome utility-rail button whose glyph brightens cleanly (`0.78 -> 1.0`) on hover
/// while the background pill remains GPU-driven via `HoverHighlightBackdrop`.
struct NotchRailIconButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbolName: String
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(isHovered ? 1.0 : 0.78))
                .frame(width: 24, height: 22)
                .background(
                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                )
                .clipShape(Capsule())
                .contentShape(Capsule())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(NotchTactileButtonStyle())
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Tactile press-compression button style for interactive controls inside the Notch Island.
/// Keeps foreground luminance crisp (no muddy press dimming) and snaps back with a high-stiffness micro-switch spring.
struct NotchTactileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var pressScale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressScale : 1.0)
            .animation(reduceMotion ? nil : SaumMotion.Notch.press, value: configuration.isPressed)
    }
}

/// Lightweight zero-timer staggered tier settle so expanded Notch Island sections cascade with crisp 15ms steps
/// without compounding an `α²` double-opacity trough on top of the parent `notchMorph` transition.
struct NotchTierReveal: ViewModifier {
    let delay: Double
    let offsetY: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    func body(content: Content) -> some View {
        let visible = revealed || reduceMotion
        content
            .opacity(visible ? 1 : 0.70)
            .scaleEffect(visible ? 1 : 0.982, anchor: .top)
            .offset(y: visible ? 0 : -offsetY)
            .onAppear {
                guard !reduceMotion else {
                    revealed = true
                    return
                }
                withAnimation(SaumMotion.Notch.content.delay(delay)) {
                    revealed = true
                }
            }
    }
}

/// Notch-anchored horizontal wing unfold: left wing emerges leftward (`offsetX: +6 -> 0`)
/// and right wing emerges rightward (`offsetX: -6 -> 0`) out of the physical camera bezel.
struct NotchWingUnfold: ViewModifier {
    let edge: HorizontalEdge
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unfolded = false

    func body(content: Content) -> some View {
        let active = unfolded || reduceMotion
        let initialOffset: CGFloat = edge == .leading ? 6.5 : -6.5
        content
            .opacity(active ? 1.0 : 0.22)
            .offset(x: active ? 0 : initialOffset)
            .scaleEffect(active ? 1.0 : 0.95, anchor: edge == .leading ? .trailing : .leading)
            .onAppear {
                guard !reduceMotion else {
                    unfolded = true
                    return
                }
                withAnimation(SaumMotion.Notch.content.delay(delay)) {
                    unfolded = true
                }
            }
    }
}

/// Subtle liquid bezel handle pill that breathes gently outward when hovering the collapsed notch.
struct NotchHoverHandlePill: View {
    let reduceMotion: Bool
    @State private var expanded = false

    var body: some View {
        let active = expanded || reduceMotion
        Capsule(style: .continuous)
            .fill(Color.white.opacity(active ? 0.34 : 0.14))
            .frame(width: active ? 28 : 16, height: 2.5)
            .onAppear {
                guard !reduceMotion else {
                    expanded = true
                    return
                }
                withAnimation(SaumMotion.Notch.emphasis.delay(0.02)) {
                    expanded = true
                }
            }
    }
}

/// Restrained, post-open choreographed semantic glyph for Focus, Power, and Caps Lock HUD banners.
/// Delays ~0.10s so the motion plays clearly AFTER the Notch Island unfurls out of the camera housing.
struct NotchHUDGlyph: View {
    let symbolName: String
    let tint: Color
    let kind: NotchHUDMotionKind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    private var isMoon: Bool {
        symbolName.contains("moon")
    }

    var body: some View {
        let active = settled || reduceMotion
        Group {
            if kind == .powerConnected || kind == .powerDisconnected {
                NotchPowerBatteryGlyph(connected: kind == .powerConnected, active: active)
            } else {
                Image(systemName: symbolName)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .rotationEffect(.degrees(kind == .focusOn && isMoon && !active ? -26 : 0))
                    .scaleEffect(initialScale(active: active))
                    .offset(y: initialOffsetY(active: active))
                    .opacity(initialOpacity(active: active))
            }
        }
        .frame(width: NotchFocusHUD.iconWidth)
        .onAppear {
            guard !reduceMotion else {
                settled = true
                return
            }
            let anim: Animation = switch kind {
            case .focusOn:
                .spring(duration: 0.44, bounce: 0.32).delay(0.08)
            case .powerConnected:
                .spring(duration: 0.44, bounce: 0.24).delay(0.08)
            case .capsOn:
                .spring(duration: 0.36, bounce: 0.32).delay(0.07)
            case .focusOff, .powerDisconnected:
                .spring(duration: 0.34, bounce: 0.08).delay(0.07)
            case .capsOff:
                .spring(duration: 0.30, bounce: 0.06).delay(0.06)
            }
            withAnimation(anim) {
                settled = true
            }
        }
        .accessibilityHidden(true)
    }

    private func initialScale(active: Bool) -> CGFloat {
        switch kind {
        case .focusOn:
            return active ? 1.0 : 0.78
        case .capsOn:
            return active ? 1.0 : 0.84
        case .focusOff:
            return active ? 0.94 : 1.08
        case .capsOff, .powerConnected, .powerDisconnected:
            return 1.0
        }
    }

    private func initialOffsetY(active: Bool) -> CGFloat {
        switch kind {
        case .capsOn:
            return active ? 0 : 5.5
        case .capsOff:
            return active ? 0 : -4.5
        default:
            return 0
        }
    }

    private func initialOpacity(active: Bool) -> Double {
        switch kind {
        case .focusOff:
            return active ? 0.68 : 1.0
        default:
            return active ? 1.0 : 0.35
        }
    }
}

/// Simple, intuitive geometric battery morph: smooth green charge fill + lightning bolt on AC connect,
/// calm amber fill settle on switching to battery power.
private struct NotchPowerBatteryGlyph: View {
    let connected: Bool
    let active: Bool

    private static let chargeGreen = Color(red: 0.22, green: 0.86, blue: 0.42)
    private static let batteryAmber = Color(red: 1.0, green: 0.68, blue: 0.24)

    var body: some View {
        let fillFraction: CGFloat = connected ? (active ? 0.96 : 0.32) : (active ? 0.62 : 0.88)
        let fillColor = connected ? Self.chargeGreen : Self.batteryAmber

        HStack(spacing: 1.2) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.6, style: .continuous)
                    .stroke(Color.white.opacity(0.68), lineWidth: 1.25)

                Rectangle()
                    .fill(fillColor)
                    .scaleEffect(x: fillFraction, y: 1.0, anchor: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 1.4, style: .continuous))
                    .padding(2.0)

                if connected {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7.2, weight: .black))
                        .foregroundStyle(Color.black.opacity(0.90))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .scaleEffect(active ? 1.0 : 0.55)
                        .offset(y: active ? 0 : 2.5)
                        .opacity(active ? 1.0 : 0.0)
                }
            }
            .frame(width: 17.5, height: 10.5)

            RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                .fill(Color.white.opacity(0.58))
                .frame(width: 1.4, height: 4.0)
        }
        .scaleEffect(connected ? (active ? 1.0 : 0.90) : (active ? 0.97 : 1.03))
    }
}

/// Single-shot damped bell swing for schedule reminders and newly arriving notifications.
struct NotchBellGlyph: View {
    let symbolName: String
    let color: Color
    let triggerID: String
    let shouldSwing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swingCount: CGFloat = 0

    var body: some View {
        Image(systemName: symbolName)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .modifier(BellSwingEffect(count: reduceMotion ? 0 : swingCount))
            .onAppear {
                triggerSwing(delay: 0.11)
            }
            .onChange(of: triggerID) { _, _ in
                triggerSwing(delay: 0.02)
            }
    }

    private func triggerSwing(delay: Double) {
        guard shouldSwing && !reduceMotion else { return }
        // Linear driver so the analytical exponential pendulum decay provides the exact physical damping curve.
        withAnimation(.linear(duration: 0.62).delay(delay)) {
            swingCount += 1
        }
    }
}

private struct BellSwingEffect: ViewModifier, Animatable {
    var count: CGFloat
    nonisolated var animatableData: CGFloat {
        get { count }
        set { count = newValue }
    }

    func body(content: Content) -> some View {
        let phase = count - floor(count)
        let decay = exp(-phase * 2.6) * (1.0 - phase)
        let angle = sin(phase * .pi * 4.0) * decay * 22.0
        let liftY = -sin(phase * .pi) * exp(-phase * 1.8) * 1.3
        return content
            .rotationEffect(.degrees(angle), anchor: .top)
            .offset(y: liftY)
    }
}

/// Vertical calendar color bar that unfurls smoothly downward after the schedule strip opens.
struct NotchScheduleAccentBar: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unfurled = false

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(color)
            .frame(width: 3, height: 28)
            .scaleEffect(y: (unfurled || reduceMotion) ? 1.0 : 0.22, anchor: .top)
            .onAppear {
                guard !reduceMotion else {
                    unfurled = true
                    return
                }
                withAnimation(SaumMotion.Notch.content.delay(SaumChoreography.contentDelay)) {
                    unfurled = true
                }
            }
    }
}
