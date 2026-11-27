import AppKit
import SysPulseCore

/// Single-color artwork at menu bar point sizes. The renderer caches the quantized fills.
enum MenuBarMeterArtwork {
    static let steps = 16

    static func size(for icon: MenuBarIcon) -> CGSize {
        CGSize(width: icon == .cells ? 24 : 18, height: 18)
    }

    static func draw(_ icon: MenuBarIcon, level: Int, in ctx: CGContext) {
        let fraction = CGFloat(level) / CGFloat(steps)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(1.5)

        func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat, stroke: Bool = false) {
            guard w > 0, h > 0 else { return }
            let r = min(radius, w / 2, h / 2)
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.drawPath(using: stroke ? .stroke : .fill)
        }
        func line(_ a: CGPoint, _ b: CGPoint) {
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.strokePath()
        }
        func arc(center: CGPoint, radius: CGFloat, start: CGFloat, sweep: CGFloat) {
            guard sweep > 0 else { return }
            ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: start - sweep, clockwise: true)
            ctx.strokePath()
        }
        func track(_ draw: () -> Void) {
            ctx.saveGState()
            ctx.setAlpha(0.30)
            draw()
            ctx.restoreGState()
        }
        switch icon {
        case .dial:
            let pivot = CGPoint(x: 9, y: 7.75)
            let start = CGFloat.pi * 7 / 6
            let range = CGFloat.pi * 4 / 3
            let angle = start - range * fraction
            track { arc(center: pivot, radius: 7.1, start: start, sweep: range) }
            arc(center: pivot, radius: 7.1, start: start, sweep: range * fraction)
            line(pivot, CGPoint(x: pivot.x + 5.3 * cos(angle), y: pivot.y + 5.3 * sin(angle)))
            ctx.fillEllipse(in: CGRect(x: pivot.x - 1.5, y: pivot.y - 1.5, width: 3, height: 3))
        case .cores:
            rounded(1.5, 1.5, 15, 15, radius: 3.3, stroke: true)
            for index in 0..<4 {
                let x = 4 + CGFloat(index % 2) * 5.8
                let y = 4 + CGFloat(index / 2) * 5.8
                track { rounded(x, y, 4.2, 4.2, radius: 0.9) }
                rounded(x, y, 4.2, 4.2 * min(1, max(0, 4 * fraction - CGFloat(index))), radius: 0.9)
            }
        case .pie:
            let rect = CGRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5)
            ctx.strokeEllipse(in: rect)
            if level == steps {
                ctx.fillEllipse(in: rect)
            } else if level > 0 {
                ctx.move(to: CGPoint(x: 9, y: 9))
                ctx.addArc(center: CGPoint(x: 9, y: 9), radius: 6, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * fraction, clockwise: true)
                ctx.closePath()
                ctx.fillPath()
            }
        case .banks:
            for index in 0..<3 {
                let y = 2.5 + CGFloat(index) * 4.9
                track { rounded(1.5, y, 15, 3.1, radius: 1.5) }
                rounded(1.5, y, 15 * min(1, max(0, 3 * fraction - CGFloat(index))), 3.1, radius: 1.5)
            }
        case .cells:
            rounded(1.25, 3.5, 19.5, 11, radius: 2.7, stroke: true)
            rounded(22, 7, 1.5, 4, radius: 0.75)
            for i in 0..<4 {
                let x = 3.4 + CGFloat(i) * 4
                track { rounded(x, 5.6, 3, 6.8, radius: 0.6) }
                rounded(x, 5.6, 3 * min(1, max(0, 4 * fraction - CGFloat(i))), 6.8, radius: 0.6)
            }
        case .upright:
            rounded(4.5, 1.5, 9, 13.15, radius: 2.1, stroke: true)
            rounded(7, 16, 4, 1.3, radius: 0.6)
            rounded(6.25, 3.25, 5.5, 9.65 * fraction, radius: 0.75)
        case .graduated:
            let bulb = CGRect(x: 3, y: 1.4, width: 7, height: 7)
            rounded(4.75, 5, 3.5, 11.3, radius: 1.75, stroke: true)
            ctx.fillEllipse(in: bulb)
            rounded(5.65, 5, 1.7, 10 * fraction, radius: 0.85)
            for i in 0..<3 {
                let y = 7.5 + CGFloat(i) * 3.75
                line(CGPoint(x: 11, y: y), CGPoint(x: i == 1 ? 13 : 15, y: y))
            }
        case .blades, .speedRing:
            let center = CGPoint(x: 9, y: 9)
            ctx.setLineWidth(1.65)
            if icon == .speedRing {
                track { ctx.strokeEllipse(in: CGRect(x: 1.1, y: 1.1, width: 15.8, height: 15.8)) }
                arc(center: center, radius: 7.9, start: .pi / 2, sweep: 2 * .pi * fraction)
            }
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            if icon == .blades { ctx.scaleBy(x: 1.45, y: 1.45) }
            for _ in 0..<4 {
                ctx.move(to: CGPoint(x: -0.7, y: 1.15))
                ctx.addQuadCurve(to: CGPoint(x: 0.5, y: 5.3), control: CGPoint(x: -2.8, y: 4.9))
                ctx.addQuadCurve(to: CGPoint(x: 2.2, y: 3), control: CGPoint(x: 3.5, y: 5.7))
                ctx.addLine(to: CGPoint(x: 0.65, y: 1.1))
                ctx.closePath()
                ctx.fillPath()
                ctx.rotate(by: .pi / 2)
            }
            ctx.fillEllipse(in: CGRect(x: -0.8, y: -0.8, width: 1.6, height: 1.6))
            ctx.restoreGState()
            if level == 0 {
                let a = CGPoint(x: 2, y: 16), b = CGPoint(x: 16, y: 2)
                ctx.saveGState()
                ctx.setBlendMode(.clear)
                ctx.setLineWidth(3.8)
                line(a, b)
                ctx.restoreGState()
                line(a, b)
            }
        default: break // SF Symbols and the two bundled hardware outlines use their native artwork.
        }
    }
}
