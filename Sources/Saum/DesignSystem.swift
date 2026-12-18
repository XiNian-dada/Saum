import AppKit
import QuartzCore
import SwiftUI
import SaumCore

enum SaumMotion {
    /// Tactile spring for interactive disclosures, pills, and presets.
    static let snappy: Animation = .spring(duration: 0.28, bounce: 0.22)
    /// Fluid spring for layout expansion and card transitions.
    static let smooth: Animation = .spring(duration: 0.28, bounce: 0.14)
    /// Crisp macOS navigation spring for switching primary surfaces (Main <-> Settings <-> Report).
    static let panel: Animation = .spring(duration: 0.28, bounce: 0.08)
    /// Continuous velocity-preserving spring for live CPU/RAM/Battery gauges.
    static let metric: Animation = .spring(duration: 0.36, bounce: 0.0)
    static let numericRoll: Animation = .snappy(duration: 0.28, extraBounce: 0.04)
    static let gentle: Animation = .spring(duration: 0.24, bounce: 0.06)
    static let disclosure: Animation = .easeOut(duration: 0.20)
}

extension AnyTransition {
    /// Anchor-aware top disclosure reveal with fast exit so collapsing rows never feel sluggish.
    static var appleReveal: AnyTransition {
        anchoredCardSwap(insertionScale: 0.96, insertionY: -5, removalScale: 0.98, removalY: -3, exitDuration: 0.15)
    }

    /// Subtle spatial card swap for section and editor transitions.
    static var appleCardSwap: AnyTransition {
        anchoredCardSwap(insertionScale: 0.975, insertionY: 6, removalScale: 0.985, removalY: -4, exitDuration: 0.14)
    }

    static var appleControlSwap: AnyTransition {
        anchoredCardSwap(
            insertionScale: 0.98, insertionY: -3, removalScale: nil, removalY: 0,
            exitDuration: 0.10, insertionDuration: 0.18, insertionDelay: 0.10
        )
    }

    private static func anchoredCardSwap(
        insertionScale: CGFloat, insertionY: CGFloat, removalScale: CGFloat?, removalY: CGFloat,
        exitDuration: Double, insertionDuration: Double? = nil, insertionDelay: Double = 0
    ) -> AnyTransition {
        let insertion = AnyTransition.opacity
            .combined(with: .scale(scale: insertionScale, anchor: .top))
            .combined(with: .offset(y: insertionY))
        let removal = removalScale.map {
            AnyTransition.opacity
                .combined(with: .scale(scale: $0, anchor: .top))
                .combined(with: .offset(y: removalY))
        } ?? .opacity
        let animatedInsertion = insertionDuration.map {
            insertion.animation(.easeOut(duration: $0).delay(insertionDelay))
        } ?? insertion
        return .asymmetric(
            insertion: animatedInsertion,
            removal: removal.animation(.easeOut(duration: exitDuration))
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

struct SectionEntrance<Value: Hashable & Sendable>: ViewModifier {
    let selection: Value
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .transaction { transaction in transaction.animation = nil }
            .id(selection)
            .transition(reduceMotion ? .opacity : .appleControlSwap)
            .animation(reduceMotion ? nil : SaumMotion.disclosure, value: selection)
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
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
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
            .fixedSize(horizontal: true, vertical: false)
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

    private var statusText: String {
        if criticalCount > 0 && warningCount > 0 {
            return "\(state.f("health.critical_short_fmt", criticalCount)) · \(state.f("health.warning_short_fmt", warningCount))"
        }
        if criticalCount > 0 { return state.f("health.critical_count", criticalCount) }
        if warningCount > 0 { return state.f("health.warning_count", warningCount) }
        return state.t("health.healthy")
    }

    private var statusSymbol: String {
        if criticalCount > 0 { return "exclamationmark.octagon.fill" }
        if warningCount > 0 { return "exclamationmark.triangle.fill" }
        return "checkmark.circle.fill"
    }

    var body: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        let content = HStack(spacing: 6) {
            Image(systemName: statusSymbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(containerColor)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .animation(reduceMotion ? nil : SaumMotion.smooth, value: statusSymbol)
            Text(statusText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.readableSecondary)
                .lineLimit(1)
                .monospacedDigit()
                .contentTransition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: statusText)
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
        .clipShape(Capsule())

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
                        tint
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
        updateNSView(view, context: context)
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
            liquidGlassFallbackSurface(in: shape, tint: tint)
        }
        #else
        liquidGlassFallbackSurface(in: shape, tint: tint)
        #endif
    }

    private func liquidGlassFallbackSurface<S: Shape>(in shape: S, tint: Color?) -> some View {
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
            saumBorderedButton(prominent: prominent)
        }
        #else
        saumBorderedButton(prominent: prominent)
        #endif
    }

    @ViewBuilder
    private func saumBorderedButton(prominent: Bool) -> some View {
        if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    }

    @ViewBuilder
    func compactPillButton(_ tone: CompactPillTone = .neutral, fullWidth: Bool = false) -> some View {
        switch tone {
        case .prominent:
            frame(maxWidth: fullWidth ? .infinity : nil)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        case .destructive:
            frame(maxWidth: fullWidth ? .infinity : nil)
                .buttonStyle(.borderedProminent)
                .tint(SaumPalette.critical)
                .controlSize(.regular)
        case .neutral, .positive:
            frame(maxWidth: fullWidth ? .infinity : nil)
                .buttonStyle(.bordered)
                .tint(tone == .positive ? SaumPalette.normal : nil)
                .controlSize(.regular)
        }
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

struct NotchOptionalMatchedGeometry: ViewModifier {
    let id: String
    let namespace: Namespace.ID?
    var properties: MatchedGeometryProperties = .frame

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedGeometryEffect(id: id, in: namespace, properties: properties)
        } else {
            content
        }
    }
}
