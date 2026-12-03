import AppKit
import QuartzCore
import SwiftUI
import SaumCore

enum SaumMotion {
    /// Tactile spring for interactive disclosures, pills, and presets.
    static let snappy: Animation = .spring(duration: 0.28, bounce: 0.22)
    /// Fluid spring for layout expansion and card transitions.
    static let smooth: Animation = .spring(duration: 0.34, bounce: 0.14)
    /// Crisp macOS navigation spring for switching primary surfaces (Main <-> Settings <-> Report).
    static let panel: Animation = .spring(duration: 0.34, bounce: 0.08)
    /// Continuous velocity-preserving spring for live CPU/RAM/Battery gauges.
    static let metric: Animation = .spring(duration: 0.36, bounce: 0.0)
    static let numericRoll: Animation = .snappy(duration: 0.28, extraBounce: 0.04)
    static let gentle: Animation = .spring(duration: 0.24, bounce: 0.06)
}

extension AnyTransition {
    /// Anchor-aware top disclosure reveal with fast exit so collapsing rows never feel sluggish.
    static var appleReveal: AnyTransition {
        .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.96, anchor: .top))
                .combined(with: .offset(y: -5)),
            removal: .opacity
                .combined(with: .scale(scale: 0.98, anchor: .top))
                .combined(with: .offset(y: -3))
                .animation(.easeOut(duration: 0.15))
        )
    }

    /// Subtle spatial card swap for section and editor transitions.
    static var appleCardSwap: AnyTransition {
        .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.975, anchor: .top))
                .combined(with: .offset(y: 6)),
            removal: .opacity
                .combined(with: .scale(scale: 0.985, anchor: .top))
                .combined(with: .offset(y: -4))
                .animation(.easeOut(duration: 0.14))
        )
    }
}

/// Native Apple SwiftUI glyph-rolling numeric transition (`.contentTransition(.numericText(value:))`)
/// that rolls digits up on increase and down on decrease, with monospaced tabular digits and Reduce Motion support.
private struct AppleNumericRollModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Double

    func body(content: Content) -> some View {
        content
            .monospacedDigit()
            .contentTransition(.numericText(value: value))
            .animation(reduceMotion ? nil : SaumMotion.numericRoll, value: value)
    }
}

/// Damped horizontal shake conveying warning or rejection (Apple HIG Purposeful Motion), zero timers.
struct ErrorShakeEffect: ViewModifier, Animatable {
    var progress: CGFloat
    var amplitude: CGFloat = 3.5

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let clamped = min(max(progress, 0), 1)
        // Exponentially damped harmonic shake (matches macOS rejection shake rather than a rigid sine wave).
        let decay = exp(-clamped * 2.5) * (1.0 - clamped)
        let dx = sin(clamped * .pi * 4.0) * decay * amplitude * 1.25
        return content.offset(x: dx)
    }
}

extension View {
    func appleNumericRoll(value: Double) -> some View {
        modifier(AppleNumericRollModifier(value: value))
    }
}

extension Color {
    static var readableSecondary: Color {
        Color(nsColor: .secondaryLabelColor)
    }
}

enum SaumRadius {
    static let card: CGFloat = 16
    static let subcard: CGFloat = 12
    static let row: CGFloat = 10
    static let control: CGFloat = 8
    static let menuItem: CGFloat = 7
}

struct SaumHairlineDivider: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    var leadingInset: CGFloat = 0
    var horizontalInset: CGFloat = 0
    var prominent: Bool = false

    var body: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        let alpha: Double = isHighContrast ? 0.26 : (prominent ? 0.095 : 0.065)

        Rectangle()
            .fill(Color.primary.opacity(alpha))
            .frame(height: isHighContrast ? 1.0 : 0.5)
            .padding(.leading, leadingInset)
            .padding(.horizontal, horizontalInset)
    }
}

struct SurfaceCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let padding: CGFloat
    let tint: Color?
    let content: Content

    init(padding: CGFloat = 14, tint: Color? = nil, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        let isHighContrast = (colorSchemeContrast == .increased)

        let fillColor: Color = {
            if reduceTransparency { return Color(nsColor: .controlBackgroundColor) }
            if let tint {
                return tint.opacity(colorScheme == .dark ? (isHighContrast ? 0.16 : 0.11) : (isHighContrast ? 0.12 : 0.08))
            }
            return colorScheme == .dark
                ? Color.white.opacity(isHighContrast ? 0.11 : 0.075)
                : Color.white.opacity(isHighContrast ? 0.88 : 0.76)
        }()

        let strokeColor: Color = {
            if let tint {
                return tint.opacity(isHighContrast ? 0.72 : 0.42)
            }
            return colorScheme == .dark
                ? Color.white.opacity(isHighContrast ? 0.42 : 0.095)
                : Color.black.opacity(isHighContrast ? 0.38 : 0.085)
        }()

        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous)
                    .fill(fillColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous)
                            .strokeBorder(strokeColor, lineWidth: isHighContrast ? 1.15 : 0.75)
                    )
                    .shadow(
                        color: colorScheme == .light && !reduceTransparency && !isHighContrast && tint == nil
                            ? Color.black.opacity(0.035)
                            : .clear,
                        radius: 6,
                        x: 0,
                        y: 2
                    )
            )
    }
}

struct StatusBadge: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let text: String
    let color: Color

    var body: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 3.5)
            .background(color.opacity(isHighContrast ? 0.24 : 0.16))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(color.opacity(isHighContrast ? 0.68 : 0.30), lineWidth: isHighContrast ? 1.0 : 0.6)
            )
    }
}

struct HealthPill: View {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let criticalCount: Int
    let warningCount: Int
    let state: AppState
    var onTap: (() -> Void)? = nil

    private var hasAlerts: Bool {
        criticalCount > 0 || warningCount > 0
    }

    private var containerColor: Color {
        if criticalCount > 0 { return SaumPalette.critical }
        if warningCount > 0 { return SaumPalette.warning }
        return SaumPalette.normal
    }

    var body: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        let content = HStack(spacing: 6) {
            if !hasAlerts {
                HStack(spacing: 4.5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SaumPalette.normal)
                        .contentTransition(.symbolEffect(.replace))
                    Text(state.t("health.healthy"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SaumPalette.normal)
                }
            } else if criticalCount > 0 && warningCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SaumPalette.critical)
                    Text(state.f("health.critical_short_fmt", criticalCount))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SaumPalette.critical)
                        .appleNumericRoll(value: Double(criticalCount))
                }
                Text("·")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.readableSecondary.opacity(0.65))
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SaumPalette.warning)
                    Text(state.f("health.warning_short_fmt", warningCount))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SaumPalette.warning)
                        .appleNumericRoll(value: Double(warningCount))
                }
            } else if criticalCount > 0 {
                HStack(spacing: 4.5) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SaumPalette.critical)
                        .contentTransition(.symbolEffect(.replace))
                    Text(state.f("health.critical_count", criticalCount))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SaumPalette.critical)
                        .appleNumericRoll(value: Double(criticalCount))
                }
            } else {
                HStack(spacing: 4.5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SaumPalette.warning)
                        .contentTransition(.symbolEffect(.replace))
                    Text(state.f("health.warning_count", warningCount))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SaumPalette.warning)
                        .appleNumericRoll(value: Double(warningCount))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            ZStack {
                Capsule()
                    .fill(containerColor.opacity(isHighContrast ? 0.22 : 0.14))
                if hasAlerts && onTap != nil {
                    HoverHighlightBackdrop(isCapsule: true, hoverAlpha: 0.08)
                }
            }
            .overlay(
                Capsule()
                    .strokeBorder(containerColor.opacity(isHighContrast ? 0.68 : 0.30), lineWidth: isHighContrast ? 1.0 : 0.7)
            )
        )
        .contentShape(Capsule())
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: criticalCount)
        .animation(reduceMotion ? nil : SaumMotion.smooth, value: warningCount)

        if hasAlerts, let onTap {
            Button(action: onTap) {
                content
            }
            .buttonStyle(.plain)
            .help(state.t("header.alerts_pill.help"))
        } else {
            content
        }
    }
}

struct AnimatedGaugeBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let progress: Double
    let tint: Color
    var height: CGFloat = 6

    private var clampedProgress: Double {
        min(max(progress, 0), 1)
    }

    var body: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(isHighContrast ? 0.16 : 0.10))
            if clampedProgress > 0.001 {
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.84), tint],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .scaleEffect(x: clampedProgress, y: 1.0, anchor: .leading)
                    .animation(reduceMotion ? nil : SaumMotion.metric, value: clampedProgress)
                    .clipShape(Capsule())
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(isHighContrast ? 0.36 : 0.08), lineWidth: isHighContrast ? 1.0 : 0.5)
        )
        .frame(height: height)
        .clipShape(Capsule())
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
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    let configuration: ButtonStyle.Configuration
    let tone: CompactPillTone
    let fullWidth: Bool

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    var body: some View {
        configuration.label
            .font(.callout.weight(tone == .neutral ? .medium : .semibold))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 26)
            .background {
                ZStack {
                    Capsule().fill(backgroundColor)
                    HoverHighlightBackdrop(
                        cornerRadius: 0,
                        isCapsule: true,
                        hoverColor: (tone == .prominent || tone == .destructive) ? .white : .labelColor,
                        hoverAlpha: (tone == .prominent || tone == .destructive) ? 0.16 : 0.09
                    )
                }
            }
            .overlay {
                if let borderColor {
                    Capsule()
                        .strokeBorder(borderColor, lineWidth: (isHighContrast || tone == .positive) ? 1.0 : 0.75)
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }

    private var foregroundColor: Color {
        switch tone {
        case .neutral:
            return .primary
        case .prominent, .destructive:
            return .white
        case .positive:
            return SaumPalette.normal
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .neutral:
            return Color.primary.opacity(isHighContrast ? 0.14 : 0.10)
        case .prominent:
            return Color.accentColor.opacity(isHighContrast ? 0.96 : 0.88)
        case .destructive:
            return SaumPalette.critical.opacity(isHighContrast ? 0.96 : 0.90)
        case .positive:
            return SaumPalette.normal.opacity(isHighContrast ? 0.30 : 0.18)
        }
    }

    private var borderColor: Color? {
        switch tone {
        case .neutral:
            return Color.primary.opacity(isHighContrast ? 0.48 : 0.22)
        case .positive:
            return SaumPalette.normal.opacity(isHighContrast ? 0.85 : 0.55)
        case .prominent, .destructive:
            return Color.white.opacity(isHighContrast ? 0.45 : (colorScheme == .dark ? 0.18 : 0.28))
        }
    }
}

/// Pure CoreAnimation `CALayer` hover highlight using `NSTrackingArea` —
/// smooth 120Hz GPU fade-in/out with ZERO SwiftUI `@State` / `ViewGraph` / `NSHostingView.layout()` invalidation.
struct HoverHighlightBackdrop: View {
    var cornerRadius: CGFloat = SaumRadius.row
    var isCapsule: Bool = false
    var hoverColor: NSColor = .labelColor
    var hoverAlpha: CGFloat = 0.065

    var body: some View {
        HoverHighlightRepresentable(
            cornerRadius: cornerRadius,
            isCapsule: isCapsule,
            hoverColor: hoverColor,
            hoverAlpha: hoverAlpha
        )
        .allowsHitTesting(false)
    }
}

private struct HoverHighlightRepresentable: NSViewRepresentable {
    var cornerRadius: CGFloat
    var isCapsule: Bool
    var hoverColor: NSColor
    var hoverAlpha: CGFloat

    func makeNSView(context: Context) -> HoverBackdropNSView {
        let view = HoverBackdropNSView()
        view.configure(
            cornerRadius: cornerRadius,
            isCapsule: isCapsule,
            hoverColor: hoverColor,
            hoverAlpha: hoverAlpha
        )
        return view
    }

    func updateNSView(_ nsView: HoverBackdropNSView, context: Context) {
        nsView.configure(
            cornerRadius: cornerRadius,
            isCapsule: isCapsule,
            hoverColor: hoverColor,
            hoverAlpha: hoverAlpha
        )
    }
}

@MainActor
final class HoverBackdropNSView: NSView {
    private static let clearCGColor = NSColor.clear.cgColor

    private var cornerRadius: CGFloat = 10
    private var isCapsule = false
    private var hoverColor: NSColor = .labelColor
    private var hoverAlpha: CGFloat = 0.065
    private var cachedHoverCGColor: CGColor = NSColor.clear.cgColor
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Self.clearCGColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Never intercept clicks, drags, or scroll wheel events.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func configure(cornerRadius: CGFloat, isCapsule: Bool, hoverColor: NSColor, hoverAlpha: CGFloat) {
        let colorChanged = (self.hoverColor != hoverColor) || (self.hoverAlpha != hoverAlpha) || (self.cachedHoverCGColor === Self.clearCGColor)
        self.cornerRadius = cornerRadius
        self.isCapsule = isCapsule
        self.hoverColor = hoverColor
        self.hoverAlpha = hoverAlpha
        if colorChanged {
            refreshResolvedHoverColor()
        }
        updateCornerRadius()
        if isHovered && colorChanged {
            applyHoverColor(animated: false)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshResolvedHoverColor()
        if isHovered {
            applyHoverColor(animated: false)
        }
    }

    private func refreshResolvedHoverColor() {
        var resolved = Self.clearCGColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = hoverColor.withAlphaComponent(hoverAlpha).cgColor
        }
        cachedHoverCGColor = resolved
    }

    override func layout() {
        super.layout()
        updateCornerRadius()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        applyHoverColor(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        applyHoverColor(animated: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil && isHovered {
            isHovered = false
            applyHoverColor(animated: false)
        }
    }

    private func updateCornerRadius() {
        let radius = isCapsule ? (bounds.height * 0.5) : cornerRadius
        if layer?.cornerRadius != radius {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = radius
            CATransaction.commit()
        }
    }

    private func applyHoverColor(animated: Bool) {
        let targetCGColor = isHovered ? cachedHoverCGColor : Self.clearCGColor

        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(isHovered ? 0.10 : 0.14)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        layer?.backgroundColor = targetCGColor
        CATransaction.commit()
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
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct InteractiveRowModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(HoverHighlightBackdrop(cornerRadius: cornerRadius, hoverAlpha: 0.065))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    @ViewBuilder
    func liquidGlassSurface<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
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
                    shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.7)
                )
        }
        #else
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
        #endif
    }

    func liquidGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        liquidGlassSurface(in: Capsule(), tint: tint, interactive: interactive)
    }

    @ViewBuilder
    func saumGlassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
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
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
        #endif
    }

    func compactPillButton(_ tone: CompactPillTone = .neutral, fullWidth: Bool = false) -> some View {
        buttonStyle(CompactPillButtonStyle(tone: tone, fullWidth: fullWidth))
    }

    @ViewBuilder
    func popoverWindowBackdrop(colorScheme: ColorScheme, reduceTransparency: Bool) -> some View {
        if reduceTransparency {
            self.background(Color(nsColor: .windowBackgroundColor))
        } else if #available(macOS 26.0, *), colorScheme == .light {
            // The system popover can sample a dark desktop behind its light-mode text.
            self.background(Color(nsColor: .windowBackgroundColor).opacity(0.90))
        } else if #available(macOS 26.0, *) {
            self.background(Color.clear)
        } else {
            self.background(.ultraThinMaterial)
        }
    }

    func interactiveRow(cornerRadius: CGFloat = SaumRadius.row) -> some View {
        modifier(InteractiveRowModifier(cornerRadius: cornerRadius))
    }
}
