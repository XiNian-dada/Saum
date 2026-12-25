import AppKit
import SwiftUI
import SaumCore

/// Renders a cached fan symbol on a CALayer and spins it only while the fan is active.
/// Reduce Motion is honored by stopping the layer animation at the representable boundary.
struct FanRotorGlyph: NSViewRepresentable {
    let rpm: Double
    let tint: NSColor
    let isAnimating: Bool

    func makeNSView(context: Context) -> FanRotorNSView {
        let view = FanRotorNSView()
        view.configure(rpm: rpm, tint: tint, isAnimating: isAnimating)
        return view
    }

    func updateNSView(_ nsView: FanRotorNSView, context: Context) {
        nsView.configure(rpm: rpm, tint: tint, isAnimating: isAnimating)
    }

    static func dismantleNSView(_ nsView: FanRotorNSView, coordinator: ()) {
        nsView.dismantle()
    }
}

@MainActor
final class FanRotorNSView: NSView {
    private static var glyphCache: [UInt64: CGImage] = [:]
    private let rotorLayer = CALayer()
    private var requestedDuration: CFTimeInterval = 0
    private var activeDuration: CFTimeInterval = 0
    private var screensAsleep = false
    private var currentTint: NSColor = .secondaryLabelColor
    private var lastGlyphKey: UInt64 = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        rotorLayer.contentsGravity = .resizeAspect
        rotorLayer.minificationFilter = .trilinear
        rotorLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.addSublayer(rotorLayer)

        // A cached tab can detach during sleep and reattach after wake.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(displayStateChanged(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side = min(bounds.width, bounds.height)
        rotorLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        rotorLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderFanImage()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let name = NSWindow.didChangeOcclusionStateNotification
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)), name: name, object: window)
            renderFanImage()
        }
        syncAnimation()
    }

    @objc private func displayStateChanged(_ notification: Notification) {
        screensAsleep = notification.name == NSWorkspace.screensDidSleepNotification
        syncAnimation()
    }

    @objc private func occlusionChanged(_ notification: Notification) {
        syncAnimation()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderFanImage()
    }

    override func viewDidHide() {
        super.viewDidHide()
        syncAnimation()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncAnimation()
    }

    func dismantle() {
        requestedDuration = 0
        syncAnimation()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.removeObserver(self, name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.removeObserver(self, name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    func configure(rpm: Double, tint: NSColor, isAnimating: Bool) {
        let tintChanged = (currentTint != tint)
        currentTint = tint
        if tintChanged || rotorLayer.contents == nil { renderFanImage() }

        // Bucket small sensor fluctuations without resetting the blade angle.
        let running = isAnimating && rpm.isFinite && rpm >= 100
        requestedDuration = running ? (min(2.6, max(0.45, 3200 / rpm)) * 4).rounded() / 4 : 0
        syncAnimation()
    }

    private func renderFanImage() {
        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        var key = UInt64((scale * 1000).rounded()) << 34
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let isHC = effectiveAppearance.name == .accessibilityHighContrastDarkAqua || effectiveAppearance.name == .accessibilityHighContrastAqua
            key |= (isDark ? 1 : 0) << 32 | (isHC ? 1 : 0) << 33
            if let c = currentTint.usingColorSpace(.sRGB) {
                key |= (UInt64((c.redComponent * 255).rounded()) << 24) | (UInt64((c.greenComponent * 255).rounded()) << 16)
                    | (UInt64((c.blueComponent * 255).rounded()) << 8) | UInt64((c.alphaComponent * 255).rounded())
            }
        }
        guard key != lastGlyphKey || rotorLayer.contents == nil else { return }
        lastGlyphKey = key
        let cgImage = Self.glyphCache[key] ?? {
            var rendered: CGImage?
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(hierarchicalColor: currentTint))
                if let symbol = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                    rendered = Self.centeredRotor(symbol, scale: scale)
                }
            }
            if let rendered {
                if Self.glyphCache.count >= 8 { Self.glyphCache.removeAll(keepingCapacity: true) }
                Self.glyphCache[key] = rendered
            }
            return rendered
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotorLayer.contentsScale = scale
        rotorLayer.contents = cgImage
        CATransaction.commit()
    }

    // Center the symbol's optical alignment rect, excluding typographic side bearings.
    private static func centeredRotor(_ symbol: NSImage, scale: CGFloat) -> CGImage? {
        let pixels = Int((32 * scale).rounded())
        let optical = symbol.alignmentRect.isEmpty ? CGRect(origin: .zero, size: symbol.size) : symbol.alignmentRect
        guard !optical.isEmpty, let bitmap = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let side = CGFloat(pixels)
        let fit = side * 0.94 / max(optical.width, optical.height)
        bitmap.translateBy(x: side / 2, y: side / 2)
        bitmap.scaleBy(x: fit, y: fit)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        let bounds = CGRect(origin: CGPoint(x: -optical.midX, y: -optical.midY), size: symbol.size)
        symbol.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
        return bitmap.makeImage()
    }

    private func syncAnimation() {
        let visible = requestedDuration > 0 && !screensAsleep && !isHiddenOrHasHiddenAncestor
            && window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        let duration = visible ? requestedDuration : 0
        guard duration != activeDuration else { return }
        activeDuration = duration
        // Hold the presentation angle on stop and use it as the next spin's starting phase.
        let pose = rotorLayer.presentation()?.transform ?? rotorLayer.transform
        let angle = atan2(pose.m12, pose.m11)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        rotorLayer.transform = pose
        guard duration > 0 else { return rotorLayer.removeAnimation(forKey: "fanSpin") }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = angle
        spin.toValue = angle - 2 * CGFloat.pi
        spin.duration = duration
        spin.repeatCount = .infinity
        rotorLayer.add(spin, forKey: "fanSpin")
    }
}

/// A tachometer can report a stopped or coasting fan outside its adjustable range.
enum FanRPM {
    static func isReading(_ rpm: Double) -> Bool {
        rpm.isFinite && rpm >= 0 && Int(exactly: rpm.rounded()) != nil
    }

    static func hasRange(_ fan: FanInfo) -> Bool {
        isReading(fan.minRPM) && isReading(fan.maxRPM) && fan.maxRPM > max(1, fan.minRPM)
    }

    static func fraction(_ rpm: Double, for fan: FanInfo) -> CGFloat? {
        guard hasRange(fan), isReading(rpm), rpm.rounded() > 0 else { return nil }
        let bounded = min(fan.maxRPM, max(fan.minRPM, rpm))
        return CGFloat((bounded - fan.minRPM) / (fan.maxRPM - fan.minRPM))
    }
}

/// A single hardware channel. Staged edits belong to the controls, never to this gauge.
struct FanReadout: View {
    let state: AppState
    let fan: FanInfo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let name = fan.localizedName(totalFans: state.fans.count, language: state.language)
        let paired = state.fans.count == 2
        let showTargets = fan.mode == .manual || (paired && state.fans.contains { $0.mode == .manual })
        let spinning = FanRPM.isReading(fan.actualRPM) && fan.actualRPM >= 100
        VStack(alignment: .leading, spacing: SaumSpace.xs) {
            HStack(spacing: SaumSpace.sm) {
                FanRotorGlyph(
                    rpm: fan.actualRPM,
                    tint: spinning ? NSColor.controlAccentColor : NSColor.secondaryLabelColor,
                    isAnimating: spinning && state.isPopoverOpen && state.selectedTab == .fans && !reduceMotion
                )
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
                Text(name)
                    .font(.callout.weight(.medium)).monospacedDigit()
                    .foregroundStyle(secondaryInk)
                if !showTargets && !paired {
                    Spacer(minLength: SaumSpace.xs)
                    speedValue(fan.actualRPM, target: false)
                }
            }
            if showTargets {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .lastTextBaseline, spacing: SaumSpace.xs) {
                        speedReading(state.t("fans.actual_label"), rpm: fan.actualRPM, target: false)
                        Spacer(minLength: SaumSpace.xs)
                        speedReading(state.t("fans.target_label"), rpm: fan.targetRPM, target: true)
                    }
                    VStack(spacing: SaumSpace.xs) {
                        speedLine(state.t("fans.actual_label"), rpm: fan.actualRPM, target: false)
                        speedLine(state.t("fans.target_label"), rpm: fan.targetRPM, target: true)
                    }
                }
            } else if paired {
                speedValue(fan.actualRPM, target: false)
            }

            FanSpeedBar(fan: fan)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                if FanRPM.isReading(fan.actualRPM), fan.actualRPM.rounded() == 0 {
                    Text(state.t("fans.stopped"))
                } else if !showTargets, spinning, FanRPM.isReading(fan.targetRPM), fan.targetRPM.rounded() > 0 {
                    Text(state.f("fans.target_fmt", fan.targetRPM.rounded()))
                        .appleNumericRoll(value: fan.targetRPM.rounded())
                }
                if FanRPM.hasRange(fan) {
                    Text(state.f("fans.range_fmt", fan.minRPM, fan.maxRPM))
                }
            }
            .font(.caption).fontDesign(.rounded).monospacedDigit()
            .foregroundStyle(secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var secondaryInk: Color { contrast == .increased ? .primary : .readableSecondary }

    private func speedReading(_ label: String, rpm: Double, target: Bool) -> some View {
        VStack(alignment: target ? .trailing : .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(secondaryInk)
            speedValue(rpm, target: target, compact: true)
        }
        .fixedSize()
    }

    private func speedLine(_ label: String, rpm: Double, target: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SaumSpace.xs) {
            Text(label).font(.caption).foregroundStyle(secondaryInk)
            Spacer(minLength: 0)
            speedValue(rpm, target: target, compact: true)
        }
    }

    private func speedValue(_ rpm: Double, target: Bool, compact: Bool = false) -> some View {
        Group {
            if FanRPM.isReading(rpm) {
                Text(state.f("unit.rpm_fmt", rpm.rounded())).appleNumericRoll(value: rpm.rounded())
            } else {
                Text(verbatim: "—")
            }
        }
        .font(compact ? .title3.weight(target ? .medium : .semibold) : .title2.weight(.semibold))
        .fontDesign(.rounded)
        .foregroundStyle(target ? secondaryInk : Color.primary)
        .fixedSize()
    }
}

/// The gradient spans the hardware range, so a low speed can never reveal the amber end.
enum FanSpeedSpectrum {
    static let gradient = Gradient(stops: [
        .init(color: .blue, location: 0),
        .init(color: .teal, location: 0.32),
        .init(color: .mint, location: 0.55),
        .init(color: .green, location: 0.72),
        .init(color: .orange, location: 0.98)
    ])
}

private struct FanSpeedBar: View {
    let fan: FanInfo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let increased = contrast == .increased
        let progress = FanRPM.fraction(fan.actualRPM, for: fan)
        let target = FanRPM.fraction(fan.targetRPM, for: fan)
        GeometryReader { geometry in
            let width = geometry.size.width
            let span = max(0, width - 6)
            let fill = progress.map { min(width, 6 + span * $0) } ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(increased ? 0.16 : 0.08))
                LinearGradient(gradient: FanSpeedSpectrum.gradient, startPoint: .leading, endPoint: .trailing)
                    .mask(alignment: .leading) {
                        Capsule().frame(width: fill)
                            .animation(reduceMotion ? nil : SaumMotion.metric, value: fill)
                    }
                Capsule().strokeBorder(Color.primary.opacity(increased ? 0.55 : 0.09), lineWidth: increased ? 1 : SaumStroke.hairline)
            }
            .frame(height: 6)
            .frame(height: 12)
            .overlay(alignment: .leading) {
                if let target, width >= 6, progress != nil || fan.mode == .manual {
                    // The core contrasts with the empty track, the opposing rim with a bright or dark fill.
                    let thickness: CGFloat = increased ? 6 : 4
                    let left = 3 + span * target - thickness / 2
                    let snapped = scale > 0 ? (left * scale).rounded() / scale : left
                    Capsule().fill(scheme == .dark ? Color.white : Color.black)
                        .overlay(Capsule().strokeBorder(scheme == .dark ? Color.black : Color.white, lineWidth: increased ? 2 : 1))
                        .frame(width: thickness, height: 12)
                        .offset(x: min(width - thickness, max(0, snapped)))
                        .animation(reduceMotion ? nil : SaumMotion.metric, value: target)
                }
            }
        }
        .frame(height: 12)
    }
}

struct FanPresetButton: View {
    let label: String
    let selected: Bool
    let action: @MainActor () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Text(label).monospacedDigit().lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(FanPresetStyle(selected: selected, focused: focused))
        .focused($focused)
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FanPresetStyle: ButtonStyle {
    let selected: Bool
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.control, style: .continuous)
        let increased = contrast == .increased
        let ink = scheme == .dark ? Color.white : Color.black
        let inverted = increased && selected
        let foreground = inverted ? (scheme == .dark ? Color.black : Color.white) : ink
        let tint = selected && !increased ? Color.accentColor : ink
        let fill = inverted ? 1.0 : selected ? 0.16 : 0.055
        let pressed = inverted ? 0.88 : 0.20
        let rim = LinearGradient(colors: [.white.opacity(0.65), .clear, .clear], startPoint: .top, endPoint: .bottom)
        return configuration.label
            .font(.callout.weight(selected ? .semibold : .medium)).fontDesign(.rounded)
            .foregroundStyle(foreground)
            .frame(minHeight: 28)
            .background {
                shape.fill(tint.opacity(configuration.isPressed ? pressed : fill))
                if enabled && !inverted { HoverHighlightBackdrop(cornerRadius: SaumRadius.control) }
                shape.strokeBorder(tint.opacity(selected ? 1 : increased ? 0.7 : 0.14), lineWidth: selected ? 2 : 1)
                if selected && !increased {
                    shape.strokeBorder(ink.opacity(scheme == .dark ? 0.60 : 0.52), lineWidth: 1)
                    shape.inset(by: 1).strokeBorder(rim, lineWidth: 1)
                }
            }
            .overlay {
                if focused && enabled {
                    shape.inset(by: 3).strokeBorder(foreground, lineWidth: increased ? 2 : 1.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : SaumMotion.snappy, value: configuration.isPressed)
            .animation(reduceMotion || increased ? nil : SaumMotion.quickFade, value: selected)
    }
}
