import AppKit
import CoreText
import SaumCore

/// Single-color artwork at menu bar point sizes. The renderer caches the quantized fills.
@MainActor enum MenuBarMeterArtwork {
    nonisolated static let steps = 16

    static func size(for icon: MenuBarIcon) -> CGSize {
        switch icon {
        case .cells: CGSize(width: 24, height: 18)
        case .notchedDIMM, .sodimm: CGSize(width: 22, height: 18)
        default: CGSize(width: 18, height: 18)
        }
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
        case .cpuLabel, .ramLabel, .gpuLabel, .cpuBadge, .ramBadge, .gpuBadge:
            drawLabel(icon, fraction: fraction, in: ctx)
        case .notchedDIMM, .sodimm:
            let sideClips = icon == .sodimm
            ctx.addPath(sideClips ? sideClipOutline : notchedOutline)
            ctx.strokePath()
            let count = sideClips ? 2 : 3
            let width: CGFloat = sideClips ? 5.6 : 3.8
            let left: CGFloat = sideClips ? 4.5 : 3.8
            func chips() {
                for i in 0..<count { rounded(left + CGFloat(i) * (width + 1.5), 6.2, width, 5.6, radius: 1) }
            }
            track { chips() }
            ctx.clip(to: CGRect(x: left, y: 5.5, width: (22 - 2 * left) * fraction, height: 7))
            chips()
        case .layers:
            func pages() {
                ctx.move(to: CGPoint(x: 9, y: 16.5))
                for point in [CGPoint(x: 17, y: 12.5), CGPoint(x: 9, y: 8.5), CGPoint(x: 1, y: 12.5)] {
                    ctx.addLine(to: point)
                }
                ctx.closePath()
                ctx.fillPath()
                ctx.setLineWidth(2.1)
                for y: CGFloat in [9, 5.5] {
                    ctx.move(to: CGPoint(x: 2, y: y))
                    ctx.addLine(to: CGPoint(x: 9, y: y - 3.5))
                    ctx.addLine(to: CGPoint(x: 16, y: y))
                    ctx.strokePath()
                }
            }
            track { pages() }
            ctx.clip(to: CGRect(x: 0, y: 0.9, width: 18, height: 15.7 * fraction))
            pages()
        case .dial:
            let pivot = CGPoint(x: 9, y: 7.25)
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
            let bulb = CGRect(x: 2.65, y: 1.4, width: 7, height: 7)
            rounded(4.4, 5, 3.5, 10.85, radius: 1.75, stroke: true)
            ctx.fillEllipse(in: bulb)
            rounded(5.3, 5, 1.7, 9.6 * fraction, radius: 0.85)
            for i in 0..<3 {
                let y = 7.4 + CGFloat(i) * 3.6
                line(CGPoint(x: 10.65, y: y), CGPoint(x: i == 1 ? 12.65 : 14.65, y: y))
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

    // Cut the actual key and latch recesses out of the DIMM outline, including its stroke.
    private static let chipShell = CGPath(roundedRect: CGRect(x: 1.1, y: 3.1, width: 19.8, height: 11.8), cornerWidth: 2.6, cornerHeight: 2.6, transform: nil)
    private static let notchedOutline = chipShell.subtracting(CGPath(ellipseIn: CGRect(x: 9.25, y: 0.9, width: 3.5, height: 4.4), transform: nil))
    private static let sideClipOutline = chipShell
        .subtracting(CGPath(ellipseIn: CGRect(x: -1, y: 6.9, width: 4.2, height: 4.2), transform: nil))
        .subtracting(CGPath(ellipseIn: CGRect(x: 18.8, y: 6.9, width: 4.2, height: 4.2), transform: nil))

    // The same vector letters serve the top label and the knockout inside the badge.
    private static let labels: [MenuBarIcon: CGPath] = {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 12, nil)!
        var paths: [MenuBarIcon: CGPath] = [:]
        for (word, bar, badge) in [("CPU", MenuBarIcon.cpuLabel, MenuBarIcon.cpuBadge), ("RAM", .ramLabel, .ramBadge), ("GPU", .gpuLabel, .gpuBadge)] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [.font: font]))
            let path = CGMutablePath()
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                for index in 0..<CTRunGetGlyphCount(run) {
                    var glyph = CGGlyph()
                    var point = CGPoint.zero
                    let range = CFRange(location: index, length: 1)
                    CTRunGetGlyphs(run, range, &glyph)
                    CTRunGetPositions(run, range, &point)
                    if let letter = CTFontCreatePathForGlyph(font, glyph, nil) {
                        path.addPath(letter, transform: CGAffineTransform(translationX: point.x, y: point.y))
                    }
                }
            }
            let bounds = path.boundingBoxOfPath
            guard !bounds.isEmpty else { continue }
            for (id, width, y) in [(bar, CGFloat(16.4), CGFloat(12.15)), (badge, 13.6, 9)] {
                let scale = width / bounds.width
                var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: 9 - bounds.midX * scale, ty: y - bounds.midY * scale)
                paths[id] = path.copy(using: &transform)
            }
        }
        return paths
    }()

    private static func drawLabel(_ icon: MenuBarIcon, fraction: CGFloat, in ctx: CGContext) {
        guard let letters = labels[icon] else { return }
        ctx.addPath(letters)
        ctx.fillPath()
        if [.cpuLabel, .ramLabel, .gpuLabel].contains(icon) {
            let bar = CGRect(x: 0.8, y: 2.95, width: 16.4, height: 3.4)
            let track = CGPath(roundedRect: bar, cornerWidth: 1.7, cornerHeight: 1.7, transform: nil)
            ctx.addPath(track)
            ctx.clip()
            ctx.setAlpha(0.26)
            ctx.fill(bar)
            ctx.setAlpha(1)
            ctx.fill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * fraction, height: bar.height))
        } else {
            let shell = CGRect(x: 0.8, y: 2.5, width: 16.4, height: 13)
            ctx.setAlpha(0.6)
            ctx.addPath(CGPath(roundedRect: shell, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.setLineWidth(1.25)
            ctx.strokePath()
            let inner = shell.insetBy(dx: 1.5, dy: 1.5)
            ctx.setAlpha(1)
            ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 1.6, cornerHeight: 1.6, transform: nil))
            ctx.clip()
            ctx.clip(to: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height * fraction))
            ctx.fill(inner)
            ctx.setBlendMode(.clear)
            ctx.addPath(letters)
            ctx.fillPath()
        }
    }
}
