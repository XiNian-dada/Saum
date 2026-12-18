import AppKit
import SwiftUI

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
}

@MainActor
final class FanRotorNSView: NSView {
    private static var glyphCache: [UInt64: CGImage] = [:]
    private let rotorLayer = CALayer()
    private var lastQuantizedDuration: CFTimeInterval = 0
    private var currentTint: NSColor = .secondaryLabelColor
    private var lastGlyphKey: UInt64 = 0
    private var shouldAnimate = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        rotorLayer.contentsGravity = .resizeAspect
        rotorLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.addSublayer(rotorLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotorLayer.bounds = bounds
        rotorLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderFanImage()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            rotorLayer.removeAnimation(forKey: "fanSpin")
            lastQuantizedDuration = 0
        } else {
            renderFanImage()
            syncAnimation()
        }
    }

    func configure(rpm: Double, tint: NSColor, isAnimating: Bool) {
        let tintChanged = (currentTint != tint)
        currentTint = tint
        shouldAnimate = isAnimating && rpm >= 100
        if tintChanged || rotorLayer.contents == nil { renderFanImage() }

        // Quantize rev duration to 0.25s buckets so tiny ±40 RPM sensor noise never restarts the GPU spin.
        let rawDuration = shouldAnimate ? min(2.6, max(0.45, 3200.0 / max(rpm, 100.0))) : 0
        let quantized = shouldAnimate ? (rawDuration * 4.0).rounded() / 4.0 : 0
        if quantized != lastQuantizedDuration {
            lastQuantizedDuration = quantized
            syncAnimation()
        }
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
                let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(hierarchicalColor: currentTint))
                if let symbol = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                    let ctm = NSAffineTransform()
                    ctm.scale(by: scale)
                    var rect = NSRect(origin: .zero, size: NSSize(width: 13, height: 13))
                    rendered = symbol.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: ctm])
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

    private func syncAnimation() {
        guard window != nil, shouldAnimate, lastQuantizedDuration > 0 else { return rotorLayer.removeAnimation(forKey: "fanSpin") }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0.0
        spin.toValue = -Double.pi * 2.0
        spin.duration = lastQuantizedDuration
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        rotorLayer.add(spin, forKey: "fanSpin")
    }
}
