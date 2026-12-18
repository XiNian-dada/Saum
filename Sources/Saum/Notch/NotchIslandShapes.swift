import AppKit
import SaumCore
import SwiftUI

// MARK: - Gesture-Aware Non-Activating Notch Panel

@MainActor
final class NotchGesturePanel: NSPanel {
    var allowsKeyboardFocus = false
    var onVerticalSwipeDelta: ((CGFloat) -> Void)?
    var onHorizontalDayStep: ((Int) -> Void)?
    var interceptsHorizontalScrollProvider: (() -> Bool)?
    let escapeHotkey = NotchScopedEscapeHotkey()
    var canRubberBandProvider: (() -> Bool)?
    var onRubberBandChange: ((CGFloat, Bool) -> Void)?
    var onDirectNotchClick: (() -> Void)?
    var onRightClickDismiss: (() -> Void)?
    var onLocalEscape: (() -> Void)?

    private var horizontalAccumulatedX: CGFloat = 0
    private var horizontalConsumedInGesture = false
    private var lastHorizontalStepAt: CFAbsoluteTime = 0
    private var rubberBandAccumulatedPull: CGFloat = 0
    private var verticalAccumulatedY: CGFloat = 0
    private var verticalConsumedInGesture = false
    private var beganAtVerticalScrollTop = true
    private var interceptedVerticalGesture = false

    override var canBecomeKey: Bool { allowsKeyboardFocus }

    func resetRubberBand() {
        rubberBandAccumulatedPull = 0
    }

    override func orderOut(_ sender: Any?) {
        escapeHotkey.unregister()
        super.orderOut(sender)
    }

    override func close() {
        escapeHotkey.unregister()
        super.close()
    }

    override func cancelOperation(_ sender: Any?) {
        onLocalEscape?()
    }

    // Allow placing flush with the absolute top edge of the display above the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func mouseDown(with event: NSEvent) {
        onDirectNotchClick?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClickDismiss?()
        super.rightMouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let interceptsHorizontal = interceptsHorizontalScrollProvider?() ?? false
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let physicalDownDelta = event.isDirectionInvertedFromDevice ? dy : -dy
        let activeScrollView = activeVerticalScrollView(at: event.locationInWindow)
        guard event.momentumPhase == [] else {
            if interceptedVerticalGesture {
                if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                    interceptedVerticalGesture = false
                }
                return
            }
            if !interceptsHorizontal || abs(dy) >= abs(dx) { super.scrollWheel(with: event) }
            return
        }
        if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
            horizontalAccumulatedX = 0
            horizontalConsumedInGesture = false
            verticalAccumulatedY = 0
            verticalConsumedInGesture = false
            if event.phase == .began {
                interceptedVerticalGesture = false
                beganAtVerticalScrollTop = activeScrollView.map(isScrollViewAtTop) ?? true
            } else {
                beganAtVerticalScrollTop = true
            }
        }
        if abs(dy) >= abs(dx), let activeScrollView, activeScrollView.documentView != nil {
            let atTop = isScrollViewAtTop(activeScrollView)
            let mayCollapse = event.phase != [] && physicalDownDelta < 0 && atTop && beganAtVerticalScrollTop
            if !mayCollapse {
                verticalAccumulatedY = 0
                super.scrollWheel(with: event)
                return
            }
        }
        if event.phase != .ended && event.phase != .cancelled && abs(dy) > abs(dx) && !verticalConsumedInGesture {
            verticalAccumulatedY += physicalDownDelta
            if abs(verticalAccumulatedY) > 14 {
                verticalConsumedInGesture = event.phase != []
                interceptedVerticalGesture = true
                onVerticalSwipeDelta?(verticalAccumulatedY)
                verticalAccumulatedY = 0
                return
            }
        }

        if interceptsHorizontal && abs(dx) > abs(dy) && abs(dx) > 0.5 {
            // Trackpad gesture phase handling: ignore inertia momentum so 1 swipe strictly steps 1 day.
            if event.momentumPhase != [] {
                return
            }
            if event.phase == .began {
                horizontalAccumulatedX = 0
                horizontalConsumedInGesture = false
            }
            if event.phase == .ended || event.phase == .cancelled {
                horizontalAccumulatedX = 0
                horizontalConsumedInGesture = false
                return
            }
            if !horizontalConsumedInGesture {
                horizontalAccumulatedX += dx
                let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 26 : 2.5
                let now = CFAbsoluteTimeGetCurrent()
                if abs(horizontalAccumulatedX) >= threshold && (now - lastHorizontalStepAt) > 0.22 {
                    horizontalConsumedInGesture = event.phase != []
                    horizontalAccumulatedX = 0
                    lastHorizontalStepAt = now
                    // Natural scrolling: swipe fingers left (dx < 0) advances to next day (+1); right (dx > 0) goes back (-1).
                    let physicalX = event.isDirectionInvertedFromDevice ? dx : -dx
                    onHorizontalDayStep?(physicalX < 0 ? 1 : -1)
                }
            }
            return
        }

        // Elastic downward rubber-band stretch on expanded non-scrolling surfaces (trackpad pull & wheel downward nudge).
        if abs(dy) >= abs(dx), canRubberBandProvider?() == true {
            let physicalDownDelta: CGFloat = event.isDirectionInvertedFromDevice ? dy : -dy
            let isDiscreteWheel = (event.phase == [] && event.momentumPhase == [])
            if isDiscreteWheel {
                if physicalDownDelta > 0 {
                    rubberBandAccumulatedPull = min(220, rubberBandAccumulatedPull + physicalDownDelta * 12)
                    onRubberBandChange?(NotchRubberBand.stretch(forAccumulatedPull: rubberBandAccumulatedPull), true)
                    return
                } else if rubberBandAccumulatedPull > 0 {
                    rubberBandAccumulatedPull = 0
                    onRubberBandChange?(0, false)
                    return
                }
            } else {
                if event.momentumPhase != [] {
                    if rubberBandAccumulatedPull > 0 {
                        rubberBandAccumulatedPull = 0
                        onRubberBandChange?(0, false)
                    }
                    return
                }
                if event.phase == .began {
                    rubberBandAccumulatedPull = 0
                }
                if event.phase == .ended || event.phase == .cancelled {
                    if rubberBandAccumulatedPull > 0 {
                        rubberBandAccumulatedPull = 0
                        onRubberBandChange?(0, false)
                        return
                    }
                } else {
                    let nextPull = max(0, min(260, rubberBandAccumulatedPull + physicalDownDelta))
                    if nextPull != rubberBandAccumulatedPull {
                        rubberBandAccumulatedPull = nextPull
                        onRubberBandChange?(NotchRubberBand.stretch(forAccumulatedPull: nextPull), false)
                    }
                    if nextPull > 0 {
                        return
                    }
                }
            }
        } else if rubberBandAccumulatedPull > 0 {
            rubberBandAccumulatedPull = 0
            onRubberBandChange?(0, false)
        }

        if event.phase == .ended || event.phase == .cancelled {
            horizontalAccumulatedX = 0
            horizontalConsumedInGesture = false
        }

        super.scrollWheel(with: event)
    }

    private func isScrollViewAtTop(_ scrollView: NSScrollView) -> Bool {
        guard let documentView = scrollView.documentView else { return true }
        if documentView.isFlipped {
            return scrollView.contentView.bounds.origin.y <= 0.5
        }
        return scrollView.contentView.bounds.maxY >= documentView.frame.height - 0.5
    }

    private func activeVerticalScrollView(at locationInWindow: CGPoint) -> NSScrollView? {
        guard let contentView else { return nil }
        var view = contentView.superview?.hitTest(locationInWindow) ?? contentView.hitTest(locationInWindow)
        while let current = view {
            if let scrollView = current as? NSScrollView,
               let documentView = scrollView.documentView,
               documentView.frame.height > scrollView.contentView.bounds.height + 1 {
                return scrollView
            }
            view = current.superview
        }
        return nil
    }
}

/// Lightweight borderless sensor panel strictly sized to the physical hardware camera cutout.
/// Always accepts native CoreDrag hit-testing without obstructing any menu bar or app pixels.
@MainActor
final class NotchDropSensorPanel: NSPanel {
    var onDirectNotchClick: (() -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func mouseDown(with event: NSEvent) {
        onDirectNotchClick?()
        super.mouseDown(with: event)
    }
}

// MARK: - Circular Schedule Countdown Ring

struct ScheduleCountdownRing: View {
    let remainingFraction: Double
    let color: Color
    let size: CGFloat
    let lineWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = CGFloat(min(max(remainingFraction, 0.04), 1.0))
        // Inset by half the stroke width so the outer ring edge stays strictly inside `size × size`
        // and never clips against ScrollView or tight wing bounds.
        let strokeInset = lineWidth * 0.5
        ZStack {
            Circle()
                .inset(by: strokeInset)
                .stroke(color.opacity(0.26), lineWidth: lineWidth)
            Circle()
                .inset(by: strokeInset)
                .trim(from: 0, to: clamped)
                .stroke(
                    color,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : SaumMotion.metric, value: clamped)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Apple-Style Concave-Ear Peninsula Shape

struct NotchPeninsulaShape: Shape {
    var topEarRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topEarRadius, bottomCornerRadius) }
        set {
            topEarRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = min(topEarRadius, rect.width * 0.14, rect.height * 0.45)
        let br = min(bottomCornerRadius, (rect.width - ear * 2) * 0.45, rect.height * 0.65)
        // True G2-continuous 3-segment Apple squircle bottom corners (top concave ear geometry unchanged).
        let maxLead: CGFloat = 1.528665
        let r = min(
            br,
            max(0, (rect.width - ear * 2) * 0.48) / maxLead,
            max(0, (rect.height - ear) * 0.88) / maxLead
        )
        let lead = r * maxLead
        let k: CGFloat = 0.58
        var p = Path()

        let leftX = rect.minX + ear
        let rightX = rect.maxX - ear
        let bottomY = rect.maxY

        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Top-left concave flare into vertical wall
        p.addCurve(
            to: CGPoint(x: leftX, y: rect.minY + ear),
            control1: CGPoint(x: rect.minX + ear * k, y: rect.minY),
            control2: CGPoint(x: leftX, y: rect.minY + ear * (1 - k))
        )
        p.addLine(to: CGPoint(x: leftX, y: bottomY - lead))
        // Bottom-left continuous-curvature squircle corner
        p.addCurve(
            to: CGPoint(x: leftX + 0.074911 * r, y: bottomY - 0.631494 * r),
            control1: CGPoint(x: leftX, y: bottomY - 1.088493 * r),
            control2: CGPoint(x: leftX, y: bottomY - 0.868407 * r)
        )
        p.addCurve(
            to: CGPoint(x: leftX + 0.631494 * r, y: bottomY - 0.074911 * r),
            control1: CGPoint(x: leftX + 0.169060 * r, y: bottomY - 0.372824 * r),
            control2: CGPoint(x: leftX + 0.372824 * r, y: bottomY - 0.169060 * r)
        )
        p.addCurve(
            to: CGPoint(x: leftX + lead, y: bottomY),
            control1: CGPoint(x: leftX + 0.868407 * r, y: bottomY),
            control2: CGPoint(x: leftX + 1.088493 * r, y: bottomY)
        )
        p.addLine(to: CGPoint(x: rightX - lead, y: bottomY))
        // Bottom-right continuous-curvature squircle corner (exact horizontal reflection)
        p.addCurve(
            to: CGPoint(x: rightX - 0.631494 * r, y: bottomY - 0.074911 * r),
            control1: CGPoint(x: rightX - 1.088493 * r, y: bottomY),
            control2: CGPoint(x: rightX - 0.868407 * r, y: bottomY)
        )
        p.addCurve(
            to: CGPoint(x: rightX - 0.074911 * r, y: bottomY - 0.631494 * r),
            control1: CGPoint(x: rightX - 0.372824 * r, y: bottomY - 0.169060 * r),
            control2: CGPoint(x: rightX - 0.169060 * r, y: bottomY - 0.372824 * r)
        )
        p.addCurve(
            to: CGPoint(x: rightX, y: bottomY - lead),
            control1: CGPoint(x: rightX, y: bottomY - 0.868407 * r),
            control2: CGPoint(x: rightX, y: bottomY - 1.088493 * r)
        )
        p.addLine(to: CGPoint(x: rightX, y: rect.minY + ear))
        // Top-right concave flare back to screen bezel
        p.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control1: CGPoint(x: rightX, y: rect.minY + ear * (1 - k)),
            control2: CGPoint(x: rect.maxX - ear * k, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Unified Seam Progress Track

/// Single-pass Animatable seam progress bar shared by USB storage meters, Now Playing scrubbing,
/// and dark Notch status indicators, matching `LiquidHUDProgressBar`'s track luminance and tip gleam.
struct SaumSeamBar: View, Animatable {
    var progress: CGFloat
    var barHeight: CGFloat = SaumSeam.standardHeight
    var trackOpacity: Double = SaumSeam.trackOpacity
    let leadingColor: Color
    let trailingColor: Color
    var gleamIntensity: CGFloat = 1.0

    nonisolated var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(progress, AnimatablePair(barHeight, CGFloat(trackOpacity)))
        }
        set {
            progress = newValue.first
            barHeight = newValue.second.first
            trackOpacity = Double(newValue.second.second)
        }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let gleam = min(max(gleamIntensity, 0), 1)

        Canvas { ctx, size in
            guard size.width > 1, size.height > 1 else { return }
            let barH = min(size.height, max(1, barHeight))
            let barY = (size.height - barH) * 0.5
            let trackRect = CGRect(x: 0, y: barY, width: size.width, height: barH)
            let corner = barH * 0.5
            let trackPath = Path(roundedRect: trackRect, cornerRadius: corner, style: .continuous)

            ctx.fill(trackPath, with: .color(Color.white.opacity(trackOpacity)))
            ctx.stroke(trackPath, with: .color(Color.white.opacity(SaumSeam.trackRimOpacity)), lineWidth: 0.5)

            let activeWidth = p > 0.004 ? max(min(barH, size.width), size.width * p) : 0
            guard activeWidth > 0.5 else { return }

            let fillRect = CGRect(x: 0, y: barY, width: activeWidth, height: barH)
            let fillPath = Path(roundedRect: fillRect, cornerRadius: corner, style: .continuous)

            ctx.drawLayer { layerCtx in
                layerCtx.clip(to: trackPath)
                layerCtx.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [leadingColor, trailingColor]),
                        startPoint: CGPoint(x: 0, y: barY),
                        endPoint: CGPoint(x: activeWidth, y: barY)
                    )
                )

                let gleamVis = min(1, max(0, (p - 0.04) / 0.08)) * gleam
                if gleamVis > 0.01 {
                    let gleamW = min(SaumSeam.headGleamMaxWidth, activeWidth * 0.45)
                    let gleamRect = CGRect(x: activeWidth - gleamW, y: barY, width: gleamW, height: barH)
                    let gleamPeak = SaumSeam.headGleamOpacity * Double(gleamVis)
                    layerCtx.clip(to: fillPath)
                    layerCtx.fill(
                        Path(gleamRect),
                        with: .linearGradient(
                            Gradient(colors: [.clear, Color.white.opacity(gleamPeak)]),
                            startPoint: CGPoint(x: gleamRect.minX, y: barY),
                            endPoint: CGPoint(x: gleamRect.maxX, y: barY)
                        )
                    )
                }
            }
        }
    }
}

// MARK: - Unified Diagonal Specular Sheen

/// Strictly container-clipped single-shot diagonal specular sheen aligned with Saum's signature edge angle.
struct SaumSpecularSheen: View, Animatable {
    var progress: CGFloat
    var peakOpacity: Double = SaumEdgeLight.cardSheenOpacity
    var bandWidthFraction: CGFloat = 0.36
    var minBandWidth: CGFloat = 12
    var maxBandWidth: CGFloat = 140

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        if p <= 0.001 || p >= 0.999 {
            Color.clear
                .allowsHitTesting(false)
        } else {
            let alpha = sin(Double(p) * .pi) * peakOpacity
            GeometryReader { geo in
                let w = geo.size.width
                let bandW = min(maxBandWidth, max(minBandWidth, w * bandWidthFraction))
                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity(alpha * 0.45),
                        Color.white.opacity(alpha),
                        Color.white.opacity(alpha * 0.45),
                        .clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: bandW)
                .rotationEffect(.degrees(SaumEdgeLight.sheenAngleDegrees))
                .offset(x: -bandW + (w + bandW * 2) * p)
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Shared Notch Control Surfaces

extension View {
    func notchControlChrome<S: InsettableShape>(
        in shape: S,
        fill: Color = NotchSurface.controlFill,
        topRimOpacity: Double = NotchSurface.controlTopRimOpacity,
        bottomRimOpacity: Double = NotchSurface.controlBottomRimOpacity
    ) -> some View {
        self
            .background(
                ZStack {
                    shape.fill(fill)
                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                }
            )
            .overlay(NotchTopLitBorder(shape: shape, topOpacity: topRimOpacity, bottomOpacity: bottomRimOpacity))
            .clipShape(shape)
    }
}

struct NotchCircleIconButton: View {
    let systemName: String
    var fontSize: CGFloat = 10.5
    var fontWeight: Font.Weight = .medium
    var hitSize: CGFloat? = nil
    var pressScale: CGFloat = 0.93
    var helpText: String
    var accessibilityText: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let diameter: CGFloat = 22
            let hit = hitSize ?? max(diameter, 28)
            Image(systemName: systemName)
                .font(.system(size: fontSize, weight: fontWeight))
                .foregroundStyle(NotchInk.secondary)
                .frame(width: diameter, height: diameter)
                .notchControlChrome(in: Circle())
                .frame(width: hit, height: hit)
                .contentShape(Circle())
        }
        .buttonStyle(NotchTactileButtonStyle(pressScale: pressScale))
        .help(helpText)
        .accessibilityLabel(accessibilityText ?? helpText)
    }
}

/// Shared choreographed detail-tier reveal used by system event, weather greeting, and audio cards.
struct NotchDetailsReveal: ViewModifier {
    let revealed: Bool
    let reduceMotion: Bool
    var hiddenScale: CGFloat = 0.95
    var hiddenOffsetY: CGFloat = -3
    var fadeWhenReducedMotion: Bool = false

    func body(content: Content) -> some View {
        let visible = revealed || reduceMotion
        content
            .blur(radius: visible ? 0 : 3)
            .scaleEffect(visible ? 1 : hiddenScale, anchor: .top)
            .offset(y: visible ? 0 : hiddenOffsetY)
            .opacity((fadeWhenReducedMotion ? revealed : visible) ? 1 : 0)
    }
}
