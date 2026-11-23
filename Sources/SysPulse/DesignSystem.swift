import SwiftUI
import SysPulseCore

enum SysPulseMotion {
    static let snappy: Animation = .spring(response: 0.28, dampingFraction: 0.82)
    static let smooth: Animation = .spring(response: 0.36, dampingFraction: 0.86)
    static let metric: Animation = .easeOut(duration: 0.35)
    static let gentle: Animation = .easeInOut(duration: 0.18)
}

struct SurfaceCard<Content: View>: View {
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
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.42))
                    if let tint {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(tint.opacity(0.08))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.22), Color.primary.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            )
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(color.opacity(0.22), lineWidth: 0.5)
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

        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .liquidGlassCapsule(tint: color.opacity(0.16), interactive: false)
        .animation(SysPulseMotion.snappy, value: anomalyCount)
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
                    .fill(Color.primary.opacity(0.09))
                if clampedProgress > 0.001 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.82), tint],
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
            self.glassEffect(baseGlass, in: shape)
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
                    shape.stroke(Color.primary.opacity(0.1), lineWidth: 0.7)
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

    func numericRoll<V: Equatable>(value: V) -> some View {
        self
            .contentTransition(.numericText())
            .animation(SysPulseMotion.metric, value: value)
    }
}
