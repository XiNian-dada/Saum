import AppKit
import QuartzCore
import SwiftUI
import SaumCore

/// Architecture: Shared design primitives keep transitions, cards, badges, and row surfaces visually consistent.
/// Performance: High-frequency hover is layer-only and never invalidates SwiftUI state.
/// Troubleshooting: If hover sticks, inspect tracking-area teardown and effective-appearance color resolution.
enum SaumMotion {
    /// Tactile spring for interactive disclosures, pills, and presets.
    static let snappy: Animation = .spring(duration: 0.26, bounce: 0.14)
    /// Fluid spring for layout expansion and card transitions.
    static let smooth: Animation = .spring(duration: 0.28, bounce: 0.14)
    /// Crisp macOS navigation spring for switching primary surfaces (Main <-> Settings <-> Report).
    static let panel: Animation = .spring(duration: 0.28, bounce: 0.08)
    /// Continuous velocity-preserving spring for live CPU/RAM/Battery gauges.
    static let metric: Animation = .spring(duration: 0.30, bounce: 0.0)
    static let numericRoll: Animation = .snappy(duration: 0.28, extraBounce: 0.04)
    static let gentle: Animation = .spring(duration: 0.24, bounce: 0.06)
    static let disclosure: Animation = .easeOut(duration: 0.20)
    static let quickFade: Animation = .easeOut(duration: 0.16)
    static let swiftEase: Animation = .easeOut(duration: 0.20)
    static let calmEase: Animation = .easeInOut(duration: 0.24)

    @MainActor static let hoverCurve = CAMediaTimingFunction(name: .easeOut)
    static func hoverDuration(entering: Bool) -> CFTimeInterval { entering ? 0.15 : 0.18 }

    static func cardSwap(duration: Double) -> Animation {
        .easeOut(duration: duration)
    }
}

extension AnyTransition {
    /// Anchor-aware top disclosure reveal with fast exit so collapsing rows never feel sluggish.
    static var appleReveal: AnyTransition { anchoredCardSwap(insertionScale: 0.96, insertionY: -5, removalScale: 0.98, removalY: -3, exitDuration: 0.15) }

    /// Subtle spatial card swap for section and editor transitions.
    static var appleCardSwap: AnyTransition { anchoredCardSwap(insertionScale: 0.975, insertionY: 6, removalScale: 0.985, removalY: -4, exitDuration: 0.14) }

    static var appleControlSwap: AnyTransition {
        anchoredCardSwap(insertionScale: 0.98, insertionY: -3, removalScale: nil, removalY: 0,
                         exitDuration: 0.10, insertionDuration: 0.18, insertionDelay: 0.10)
    }

    private static func anchoredCardSwap(
        insertionScale: CGFloat, insertionY: CGFloat, removalScale: CGFloat?, removalY: CGFloat,
        exitDuration: Double, insertionDuration: Double? = nil, insertionDelay: Double = 0
    ) -> AnyTransition {
        let insertion = AnyTransition.opacity.combined(with: .scale(scale: insertionScale, anchor: .top))
            .combined(with: .offset(y: insertionY))
        let removal = removalScale.map {
            AnyTransition.opacity.combined(with: .scale(scale: $0, anchor: .top))
                .combined(with: .offset(y: removalY))
        } ?? .opacity
        let animatedInsertion = insertionDuration.map { insertion.animation(SaumMotion.cardSwap(duration: $0).delay(insertionDelay)) } ?? insertion
        return .asymmetric(
            insertion: animatedInsertion,
            removal: removal.animation(SaumMotion.cardSwap(duration: exitDuration))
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
            .contentTransition(reduceMotion ? .identity : .numericText(value: value))
            .animation(reduceMotion ? nil : SaumMotion.numericRoll, value: value)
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
            .animation(SaumMotion.adaptive(SaumMotion.disclosure, reduceMotion: reduceMotion), value: selection)
    }
}

extension View {
    func appleNumericRoll(value: Double) -> some View { modifier(AppleNumericRollModifier(value: value)) }
}

extension Color {
    // The system secondary label can fall below 4.5:1 on a white card.
    static var readableSecondary: Color { Color(nsColor: .labelColor).opacity(0.88) }
}

private struct ReadableSecondaryTextStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        if !environment.isEnabled { return Color(nsColor: .disabledControlTextColor) }
        return environment.colorSchemeContrast == .increased ? Color.primary : Color.readableSecondary
    }
}

extension View {
    func readableSecondaryText(font: Font = .subheadline) -> some View {
        self.font(font).foregroundStyle(ReadableSecondaryTextStyle())
    }

    func readableSecondaryNumericText(font: Font = .subheadline) -> some View {
        readableSecondaryText(font: font).monospacedDigit()
    }
}

struct SurfaceCard<Content: View>: View {
    let padding: CGFloat
    let tint: Color?
    let ambientTint: Color?
    let content: Content

    // Keep references to the original initializer valid as function values.
    init(padding: CGFloat, tint: Color?, @ViewBuilder content: () -> Content) {
        self.init(padding: padding, tint: tint, ambientTint: nil, content: content)
    }

    init(padding: CGFloat = SaumSpace.content, tint: Color? = nil, ambientTint: Color? = nil, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.tint = tint
        self.ambientTint = ambientTint
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                SurfaceCardBackdrop(tint: tint, ambientTint: ambientTint)
                    .allowsHitTesting(false)
            }
    }
}

// Isolate the lighting from the changing readings inside the card.
private struct SurfaceCardBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let tint: Color?
    let ambientTint: Color?

    var body: some View {
        let dark = colorScheme == .dark
        let increased = colorSchemeContrast == .increased
        let shape = RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous)
        let width = increased ? SaumStroke.increased : SaumStroke.hairline
        let base: Color = if reduceTransparency {
            Color(nsColor: dark ? .underPageBackgroundColor : .controlBackgroundColor)
        } else if dark {
            Color.white.opacity(increased ? 0.11 : 0.065)
        } else {
            Color(nsColor: .controlBackgroundColor).opacity(0.80)
        }

        let border: Color = if let tint {
            tint.opacity(increased ? 0.78 : 0.46)
        } else if dark && !reduceTransparency {
            Color.white.opacity(increased ? 0.34 : 0.11)
        } else if increased {
            Color.primary.opacity(0.48)
        } else {
            Color(nsColor: .separatorColor)
        }

        ZStack(alignment: .top) {
            shape.fill(base)

            if !reduceTransparency, let wash = tint ?? ambientTint {
                let semantic = dark ? (increased ? 0.06 : 0.10) : (increased ? 0.12 : 0.08)
                let strength = tint == nil ? semantic * 0.55 : semantic
                shape.fill(wash.opacity(strength))
            }

            // A 1pt top catchlight gives cards sculpted glass depth without full-card gradient bitmaps.
            if !reduceTransparency && !increased {
                Group {
                    if dark {
                        Rectangle().fill(SaumSurface.darkRim)
                    } else {
                        Rectangle().fill(Color.white.opacity(0.55))
                    }
                }
                .frame(height: SaumStroke.regular)
                .padding(.horizontal, SaumRadius.card)
            }

            shape.strokeBorder(border, lineWidth: width)
        }
    }
}

struct StatusBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let text: String
    let color: Color

    var body: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        let tintOpacity = if colorScheme == .dark {
            isHighContrast ? 0.26 : 0.18
        } else {
            isHighContrast ? 0.10 : 0.14
        }
        let capsule = Capsule()
        Text(text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .monospacedDigit()
            .foregroundStyle(Color.primary)
            .padding(.horizontal, SaumSpace.sm)
            .padding(.vertical, SaumSpace.xxs)
            .background {
                if reduceTransparency || colorScheme == .light {
                    // Keep light-mode and Reduce Transparency badges legible over any backdrop.
                    capsule.fill(Color(nsColor: .controlBackgroundColor).opacity(reduceTransparency || isHighContrast ? 1 : 0.85))
                        .overlay(capsule.fill(color.opacity(tintOpacity)))
                } else {
                    capsule.fill(color.opacity(tintOpacity))
                }
            }
            .overlay(
                capsule.strokeBorder(color.opacity(isHighContrast ? 0.84 : 0.48), lineWidth: isHighContrast ? SaumStroke.increased : SaumStroke.hairline)
            )
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct HealthPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let criticalCount: Int
    let warningCount: Int
    let state: AppState
    var onTap: (() -> Void)? = nil

    private var status: (color: Color, text: String, symbol: String, hasAlerts: Bool) {
        switch (criticalCount > 0, warningCount > 0) {
        case (true, true):
            return (
                SaumPalette.critical,
                "\(state.f("health.critical_short_fmt", criticalCount)) · \(state.f("health.warning_short_fmt", warningCount))",
                "exclamationmark.octagon.fill",
                true
            )
        case (true, false):
            return (SaumPalette.critical, state.f("health.critical_count", criticalCount), "exclamationmark.octagon.fill", true)
        case (false, true):
            return (SaumPalette.warning, state.f("health.warning_count", warningCount), "exclamationmark.triangle.fill", true)
        case (false, false):
            return (SaumPalette.normal, state.t("health.healthy"), "checkmark.circle.fill", false)
        }
    }

    var body: some View {
        let summary = status
        let content = HStack(spacing: 6) {
            Image(systemName: summary.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(summary.color)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .animation(SaumMotion.adaptive(SaumMotion.smooth, reduceMotion: reduceMotion), value: summary.symbol)
            Text(summary.text)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: summary.text)
        }

        if summary.hasAlerts {
            if let onTap {
                Button(action: onTap) {
                    content
                        .frame(minHeight: 18)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .insetCapsuleFocus()
                .accessibilityLabel(summary.text)
                .help(state.t("header.alerts_pill.help"))
            } else {
                content
            }
        }
    }
}

struct AnimatedGaugeBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let progress: Double
    let tint: Color
    var height: CGFloat = 6
    var showsSheen = true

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
                    .fill(tint)
                    .overlay {
                        if showsSheen && !isHighContrast && !reduceTransparency {
                            SaumSurface.gaugeSheen
                        }
                    }
                    .scaleEffect(x: clampedProgress, y: 1.0, anchor: .leading)
                    .animation(reduceMotion ? nil : SaumMotion.metric, value: clampedProgress)
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(isHighContrast ? 0.36 : 0.08), lineWidth: isHighContrast ? SaumStroke.increased : SaumStroke.hairline)
        )
        .frame(height: height)
        .clipShape(Capsule())
    }
}

extension AnimatedGaugeBar {
    init(progress: Double, tint: Color, height: CGFloat) {
        self.init(progress: progress, tint: tint, height: height, showsSheen: true)
    }
}

enum CompactPillTone {
    case neutral
    case prominent
    case destructive
    case positive
}

/// Tracking-area events retarget the backing layer without publishing SwiftUI hover state.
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
        nsView.configure(cornerRadius: cornerRadius, isCapsule: isCapsule, hoverColor: hoverColor, hoverAlpha: hoverAlpha)
    }
}

@MainActor
final class HoverBackdropNSView: NSView {
    private struct HoverColorKey: Hashable {
        let appearanceName: NSAppearance.Name
        let color: NSColor
        let alpha: CGFloat
    }

    private static let clearFill = NSColor.clear.cgColor
    private static var resolvedColorCache: [HoverColorKey: CGColor] = [:]

    private var cornerRadius: CGFloat = 10
    private var isCapsule = false
    private var hoverColor: NSColor = .labelColor
    private var hoverAlpha: CGFloat = 0.065
    private var cachedFill: CGColor?
    private var isHovered = false
    private var observesClose = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = Self.clearFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    // Never intercept clicks, drags, or scroll wheel events.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func configure(cornerRadius: CGFloat, isCapsule: Bool, hoverColor: NSColor, hoverAlpha: CGFloat) {
        let colorChanged = self.hoverColor != hoverColor || self.hoverAlpha != hoverAlpha || cachedFill == nil
        self.cornerRadius = cornerRadius
        if self.isCapsule != isCapsule {
            layer?.cornerCurve = isCapsule ? .circular : .continuous
        }
        self.isCapsule = isCapsule
        self.hoverColor = hoverColor
        self.hoverAlpha = hoverAlpha
        if colorChanged {
            refreshResolvedHoverColor()
        }
        updateCornerRadius()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshResolvedHoverColor()
    }

    private func refreshResolvedHoverColor() {
        // Also discard a previous appearance's in-flight exit, including on cache hits.
        let repaint = isHovered || (cachedFill != nil && hasHoverAnimation)
        defer { if repaint { applyHoverColor(animated: false) } }
        let key = HoverColorKey(appearanceName: effectiveAppearance.name, color: hoverColor, alpha: hoverAlpha)
        if let cached = Self.resolvedColorCache[key] {
            cachedFill = cached
            return
        }
        var resolved = Self.clearFill
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = hoverColor.withAlphaComponent(hoverAlpha).cgColor
        }
        if Self.resolvedColorCache.count >= 64 {
            Self.resolvedColorCache.removeAll(keepingCapacity: true)
        }
        Self.resolvedColorCache[key] = resolved
        cachedFill = resolved
    }

    override func layout() {
        super.layout()
        updateCornerRadius()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // `.inVisibleRect` automatically tracks bounds and scroll visibility without tearing down & re-registering.
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered, let window, window.isVisible else { return }
        // A retained window can close without detaching its views. Observe only visited rows.
        if !observesClose {
            NotificationCenter.default.addObserver(self, selector: #selector(hoverWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
            observesClose = true
        }
        isHovered = true
        applyHoverColor(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        applyHoverColor(animated: true)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow, observesClose {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            observesClose = false
            resetHover()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetHover()
    }

    @objc private func hoverWindowWillClose(_ notification: Notification) {
        resetHover()
    }

    private var hasHoverAnimation: Bool {
        layer?.animation(forKey: "hoverFill") != nil
    }

    private func resetHover() {
        guard isHovered || hasHoverAnimation else { return }
        isHovered = false
        applyHoverColor(animated: false)
    }

    private func updateCornerRadius() {
        let radius = isCapsule ? min(bounds.width, bounds.height) * 0.5 : cornerRadius
        guard let layer, layer.cornerRadius != radius else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = radius
        CATransaction.commit()
    }

    private func applyHoverColor(animated: Bool) {
        guard let layer else { return }
        let target = isHovered ? cachedFill ?? Self.clearFill : Self.clearFill
        let visible = animated ? layer.presentation() : nil
        let fill = (visible ?? layer).backgroundColor
        let shouldFade = animated && (visible != nil || !hasHoverAnimation) && fill != target
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = target
        if shouldFade {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.duration = SaumMotion.hoverDuration(entering: isHovered)
            fade.timingFunction = SaumMotion.hoverCurve
            fade.fromValue = fill
            fade.toValue = target
            layer.add(fade, forKey: "hoverFill")
        } else {
            layer.removeAnimation(forKey: "hoverFill")
        }
        CATransaction.commit()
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

/// Keep the native control as the only focus stop. The stroke stays inside clipped glass tracks.
private struct InsetCapsuleFocus: ViewModifier {
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                if focused {
                    Capsule()
                        .strokeBorder(SaumPalette.keyboardFocus, lineWidth: contrast == .increased ? SaumStroke.ring : SaumStroke.focus)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func insetCapsuleFocus() -> some View {
        modifier(InsetCapsuleFocus())
    }

    func liquidGlassSurface<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: shape, tint: tint, interactive: interactive))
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
                .buttonStyle(.bordered)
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

private struct LiquidGlassSurfaceModifier<S: Shape>: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(shape.stroke(Color.primary.opacity(contrast == .increased ? 0.72 : 0.55),
                                      lineWidth: contrast == .increased ? SaumStroke.increased : SaumStroke.hairline))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let glass: Glass = {
                    var glass = Glass.regular
                    if let tint { glass = glass.tint(tint) }
                    if interactive { glass = glass.interactive() }
                    return glass
                }()
                content.glassEffect(glass, in: shape)
            } else {
                fallback(content)
            }
            #else
            fallback(content)
            #endif
        }
    }

    private func fallback(_ content: Content) -> some View {
        content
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

struct NotchOptionalMatchedGeometry: ViewModifier {
    let id: String
    let namespace: Namespace.ID?
    var properties: MatchedGeometryProperties = .frame

    func body(content: Content) -> some View {
        if let namespace { content.matchedGeometryEffect(id: id, in: namespace, properties: properties) } else { content }
    }
}
