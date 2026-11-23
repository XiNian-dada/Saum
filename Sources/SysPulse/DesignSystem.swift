import SwiftUI
import SysPulseCore

enum SysPulseMotion {
    static let snappy: Animation = .spring(response: 0.28, dampingFraction: 0.84)
    static let smooth: Animation = .spring(response: 0.34, dampingFraction: 0.86)
    static let metric: Animation = .easeOut(duration: 0.28)
    static let gentle: Animation = .easeInOut(duration: 0.16)
}

extension Color {
    static var readableSecondary: Color {
        Color.primary.opacity(0.68)
    }
}

struct SurfaceCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let padding: CGFloat
    let tint: Color?
    let content: Content

    init(padding: CGFloat = 14, tint: Color? = nil, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.36 : 0.68))
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(colorScheme == .dark ? 0.045 : 0.25))
                    if let tint {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(tint.opacity(0.05))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                if let tint {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(tint.opacity(0.45), lineWidth: 0.9)
                } else {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.22 : 0.80),
                                    Color.white.opacity(colorScheme == .dark ? 0.06 : 0.20)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                }
            }
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 3.5)
            .background(color.opacity(0.18))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(color.opacity(0.32), lineWidth: 0.6)
            )
    }
}

struct HealthPill: View {
    let level: HealthLevel
    let anomalyCount: Int
    let state: AppState

    var body: some View {
        let color: Color = switch level {
        case .healthy: .green
        case .warning: .orange
        case .critical: .red
        }
        let text: String = {
            if anomalyCount == 0 {
                return state.t("health.healthy")
            } else if level == .critical {
                return state.f("health.critical_count", anomalyCount)
            } else {
                return state.f("health.warning_count", anomalyCount)
            }
        }()

        HStack(spacing: 5.5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .liquidGlassCapsule(tint: nil, interactive: false)
    }
}

struct AnimatedGaugeBar: View {
    let progress: Double
    let tint: Color
    var height: CGFloat = 6

    private var clampedProgress: Double {
        min(max(progress, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let fillWidth = min(width, max(height, width * clampedProgress))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                if clampedProgress > 0.001 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.84), tint],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)
                }
            }
        }
        .frame(height: height)
        .animation(SysPulseMotion.metric, value: clampedProgress)
    }
}

enum CompactPillTone {
    case neutral
    case prominent
    case destructive
    case positive
}

struct CompactPillButtonStyle: ButtonStyle {
    let tone: CompactPillTone
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        CompactPillButtonBody(
            configuration: configuration,
            tone: tone,
            fullWidth: fullWidth
        )
    }
}

private struct CompactPillButtonBody: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    let configuration: ButtonStyle.Configuration
    let tone: CompactPillTone
    let fullWidth: Bool

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: tone == .neutral ? .medium : .semibold))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 26)
            .background(Capsule().fill(backgroundColor))
            .overlay {
                if let borderColor {
                    Capsule()
                        .stroke(borderColor, lineWidth: tone == .positive ? 0.9 : 0.75)
                }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(SysPulseMotion.gentle, value: configuration.isPressed)
            .animation(SysPulseMotion.gentle, value: isHovered)
            .onHover { hovered in
                isHovered = hovered
            }
    }

    private var foregroundColor: Color {
        switch tone {
        case .neutral:
            return .primary
        case .prominent, .destructive:
            return .white
        case .positive:
            return colorScheme == .dark
                ? Color(red: 0.36, green: 0.90, blue: 0.56)
                : Color(red: 0.05, green: 0.45, blue: 0.22)
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .neutral:
            return Color.primary.opacity(isHovered ? 0.16 : 0.10)
        case .prominent:
            return Color.accentColor.opacity(isHovered ? 0.96 : 0.86)
        case .destructive:
            return Color(red: 0.84, green: 0.19, blue: 0.19).opacity(isHovered ? 1.0 : 0.88)
        case .positive:
            return Color(red: 0.14, green: 0.65, blue: 0.35).opacity(isHovered ? 0.34 : 0.24)
        }
    }

    private var borderColor: Color? {
        switch tone {
        case .neutral:
            return Color.primary.opacity(0.18)
        case .positive:
            return Color(red: 0.22, green: 0.80, blue: 0.45).opacity(0.65)
        case .prominent, .destructive:
            return Color.white.opacity(colorScheme == .dark ? 0.18 : 0.28)
        }
    }
}

struct LiquidGlassGroup<Content: View>: View {
    let spacing: CGFloat?
    let content: Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

private struct InteractiveRowModifier: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(
                Color.primary.opacity(isHovered ? 0.06 : 0),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovered in
                withAnimation(SysPulseMotion.gentle) {
                    isHovered = hovered
                }
            }
    }
}

extension View {
    @ViewBuilder
    func liquidGlassSurface<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            let baseGlass: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self
                .glassEffect(baseGlass, in: shape)
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.28), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
                )
        } else {
            self
                .background {
                    ZStack {
                        shape.fill(.thinMaterial)
                        if let tint {
                            shape.fill(tint)
                        }
                    }
                }
                .overlay(
                    shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.7)
                )
        }
    }

    func liquidGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        liquidGlassSurface(in: Capsule(), tint: tint, interactive: interactive)
    }

    @ViewBuilder
    func sysPulseGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }

    func compactPillButton(_ tone: CompactPillTone = .neutral, fullWidth: Bool = false) -> some View {
        buttonStyle(CompactPillButtonStyle(tone: tone, fullWidth: fullWidth))
    }

    @ViewBuilder
    func softScrollEdges() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        } else {
            self
        }
    }

    @ViewBuilder
    func popoverWindowBackdrop() -> some View {
        if #available(macOS 26.0, *) {
            self.background(Color.clear)
        } else {
            self.background(.ultraThinMaterial)
        }
    }

    func interactiveRow(cornerRadius: CGFloat = 10) -> some View {
        modifier(InteractiveRowModifier(cornerRadius: cornerRadius))
    }
}
