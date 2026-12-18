import SwiftUI
import SaumCore

// MARK: - Multi-Era Apple iPhone & iPad USB Hardware Glyphs (Connect / Disconnect)

struct AppleMobileDeviceGlyph: View {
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
                ? Animation.spring(duration: 0.30, bounce: 0.12).delay(first ? 0.04 : 0.0)
                : Animation.spring(duration: 0.28, bounce: 0.06).delay(first ? 0.03 : 0.0)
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
        .frame(width: 42, height: 24)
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

