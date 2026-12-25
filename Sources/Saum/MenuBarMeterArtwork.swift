import AppKit
import CoreText
import SaumCore

/// Single-color artwork at menu bar point sizes. The renderer caches the quantized fills.
@MainActor enum MenuBarMeterArtwork {
    nonisolated static let steps = 16
    private static let strokeWidth: CGFloat = 1.5

    static func size(for icon: MenuBarIcon) -> CGSize {
        switch icon {
        case .cells: CGSize(width: 24, height: 18)
        case .notchedDIMM, .sodimm: CGSize(width: 22, height: 18)
        default: CGSize(width: 18, height: 18)
        }
    }

    static func draw(_ icon: MenuBarIcon, level: Int, in ctx: CGContext) {
        let level = min(steps, max(0, level))
        let fraction = CGFloat(level) / CGFloat(steps)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(strokeWidth)

        // Specify the visible edges. Insetting the stroke keeps the outside sharp at 1×
        // and puts both edges of a three-pixel stroke on the grid at 2×.
        func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat, stroke: Bool = false) {
            guard w > 0, h > 0 else { return }
            let inset = stroke ? strokeWidth / 2 : 0
            let rect = CGRect(x: x, y: y, width: w, height: h).insetBy(dx: inset, dy: inset)
            let r = min(radius, w / 2, h / 2) - inset
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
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
        // Clip only the advancing edge so a partial cell keeps the same corner profile.
        func cell(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat, progress: CGFloat, vertical: Bool = false) {
            if progress >= 1 {
                rounded(x, y, w, h, radius: radius)
                return
            }
            track { rounded(x, y, w, h, radius: radius) }
            guard progress > 0 else { return }
            ctx.saveGState()
            ctx.clip(to: CGRect(x: x, y: y, width: vertical ? w : w * progress, height: vertical ? h * progress : h))
            rounded(x, y, w, h, radius: radius)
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
            let width: CGFloat = sideClips ? 5 : 4
            let left: CGFloat = sideClips ? 5 : 4
            let bottom: CGFloat = sideClips ? 6 : 7
            let pitch: CGFloat = sideClips ? 7 : 5
            for i in 0..<count {
                let x = left + CGFloat(i) * pitch
                cell(x, bottom, width, 12 - bottom, radius: 1, progress: CGFloat(count) * fraction - CGFloat(i))
            }
        case .layers:
            func pages() {
                // One fill keeps the translucent top sheet free of a doubled stroke.
                let top = CGPoint(x: 9, y: 16.75)
                let right = CGPoint(x: 17.5, y: 12.5)
                let bottom = CGPoint(x: 9, y: 8.25)
                let left = CGPoint(x: 0.5, y: 12.5)
                ctx.move(to: CGPoint(x: 4.75, y: 14.625))
                ctx.addArc(tangent1End: top, tangent2End: right, radius: 0.75)
                ctx.addArc(tangent1End: right, tangent2End: bottom, radius: 0.75)
                ctx.addArc(tangent1End: bottom, tangent2End: left, radius: 0.75)
                ctx.addArc(tangent1End: left, tangent2End: top, radius: 0.75)
                ctx.closePath()
                ctx.fillPath()
                for i in 0..<2 {
                    let y = 9 - CGFloat(i) * 3.5
                    ctx.move(to: CGPoint(x: 2, y: y))
                    ctx.addLine(to: CGPoint(x: 9, y: y - 3.5))
                    ctx.addLine(to: CGPoint(x: 16, y: y))
                    ctx.strokePath()
                }
            }
            if level < steps {
                track { pages() }
                guard level > 0 else { return }
                ctx.clip(to: CGRect(x: 0, y: 1, width: 18, height: 16 * fraction))
            }
            pages()
        case .dial:
            let pivot = CGPoint(x: 9, y: 7)
            let start = CGFloat.pi * 7 / 6
            let range = CGFloat.pi * 4 / 3
            let angle = start - range * fraction
            let radius = 8 - strokeWidth / 2
            track { arc(center: pivot, radius: radius, start: start, sweep: range) }
            arc(center: pivot, radius: radius, start: start, sweep: range * fraction)
            let reach = radius - strokeWidth - 1
            line(pivot, CGPoint(x: pivot.x + reach * cos(angle), y: pivot.y + reach * sin(angle)))
            ctx.fillEllipse(in: CGRect(x: pivot.x - 1.5, y: pivot.y - 1.5, width: 3, height: 3))
        case .cores:
            rounded(1, 1, 16, 16, radius: 4, stroke: true)
            for index in 0..<4 {
                let x = 4 + CGFloat(index % 2) * 6
                let y = 4 + CGFloat(index / 2) * 6
                cell(x, y, 4, 4, radius: 1, progress: 4 * fraction - CGFloat(index), vertical: true)
            }
        case .pie:
            let rect = CGRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5)
            ctx.strokeEllipse(in: rect)
            if level == steps {
                ctx.fillEllipse(in: rect.insetBy(dx: 1.75, dy: 1.75))
            } else if level > 0 {
                ctx.move(to: CGPoint(x: 9, y: 9))
                ctx.addArc(center: CGPoint(x: 9, y: 9), radius: 5.5, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * fraction, clockwise: true)
                ctx.closePath()
                ctx.fillPath()
            }
        case .banks:
            for index in 0..<3 {
                let y = 1 + CGFloat(index) * 6
                cell(2, y, 14, 4, radius: 2, progress: 3 * fraction - CGFloat(index))
            }
        case .cells:
            rounded(0, 3, 21, 12, radius: 3, stroke: true)
            rounded(22, 7, 2, 4, radius: 1)
            for i in 0..<4 {
                let x = 3 + CGFloat(i) * 4
                cell(x, 6, 3, 6, radius: 0.75, progress: 4 * fraction - CGFloat(i))
            }
        case .upright:
            rounded(4, 1, 10, 14, radius: 2.5, stroke: true)
            rounded(7, 16, 4, 1, radius: 0.5)
            rounded(7, 4, 4, 8 * fraction, radius: 0.75)
        case .graduated:
            // A one-point tube leaves an open channel on either side of the mercury at 1×.
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: 4.5, y: 6))
            ctx.addArc(center: CGPoint(x: 7, y: 14), radius: 2.5, startAngle: .pi, endAngle: 0, clockwise: true)
            ctx.addLine(to: CGPoint(x: 9.5, y: 6))
            ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: 3, y: 1, width: 8, height: 8))
            if level > 0 { rounded(6, 8, 2, 1 + 5 * fraction, radius: 1) }
            for i in 0..<3 {
                rounded(12, 7 + CGFloat(i) * 4, i == 1 ? 3 : 5, 1, radius: 0.5)
            }
        case .blades, .speedRing:
            let center = CGPoint(x: 9, y: 9)
            if icon == .speedRing {
                let ring = CGRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5)
                if level == steps {
                    ctx.strokeEllipse(in: ring)
                } else {
                    track { ctx.strokeEllipse(in: ring) }
                    arc(center: center, radius: ring.width / 2, start: .pi / 2, sweep: 2 * .pi * fraction)
                }
            }
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            if icon == .blades { ctx.scaleBy(x: 1.45, y: 1.45) }
            for _ in 0..<4 {
                ctx.move(to: CGPoint(x: -0.75, y: 2))
                ctx.addQuadCurve(to: CGPoint(x: 0.5, y: 5.2), control: CGPoint(x: -2.8, y: 4.9))
                ctx.addQuadCurve(to: CGPoint(x: 2.2, y: 3), control: CGPoint(x: 3.5, y: 5.5))
                ctx.addLine(to: CGPoint(x: 0.75, y: 2))
                ctx.closePath()
                ctx.fillPath()
                ctx.rotate(by: .pi / 2)
            }
            ctx.fillEllipse(in: CGRect(x: -1, y: -1, width: 2, height: 2))
            ctx.restoreGState()
            if level == 0 {
                let a = CGPoint(x: 2, y: 16)
                let b = CGPoint(x: 16, y: 2)
                ctx.saveGState()
                ctx.setBlendMode(.clear)
                ctx.setLineWidth(strokeWidth + 2)
                line(a, b)
                ctx.restoreGState()
                line(a, b)
            }
        default: break // SF Symbols and the two bundled hardware outlines use their native artwork.
        }
    }

    // Cut the actual key and latch recesses out of the DIMM outline, including its stroke.
    private static let chipShell = CGPath(roundedRect: CGRect(x: 1.75, y: 3.75, width: 18.5, height: 10.5), cornerWidth: 2.25, cornerHeight: 2.25, transform: nil)
    private static let notchedOutline = chipShell.subtracting(CGPath(ellipseIn: CGRect(x: 9.25, y: 1.75, width: 3.5, height: 3.5), transform: nil))
    private static let sideClipOutline = chipShell
        .subtracting(CGPath(ellipseIn: CGRect(x: -0.25, y: 7.25, width: 3.5, height: 3.5), transform: nil))
        .subtracting(CGPath(ellipseIn: CGRect(x: 18.75, y: 7.25, width: 3.5, height: 3.5), transform: nil))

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
            // The three words have different advances. Give each the same cap line and baseline.
            let frames = [(bar, CGRect(x: 1, y: 9, width: 16, height: 6)), (badge, CGRect(x: 2, y: 8, width: 14, height: 5))]
            for (id, frame) in frames {
                let sx = frame.width / bounds.width
                let sy = frame.height / bounds.height
                var transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: frame.minX - bounds.minX * sx, ty: frame.minY - bounds.minY * sy)
                paths[id] = path.copy(using: &transform)
            }
        }
        return paths
    }()

    private static func drawLabel(_ icon: MenuBarIcon, fraction: CGFloat, in ctx: CGContext) {
        guard let letters = labels[icon] else { return }
        let bar: CGRect
        switch icon {
        case .cpuLabel, .ramLabel, .gpuLabel:
            ctx.addPath(letters)
            ctx.fillPath()
            bar = CGRect(x: 1, y: 3, width: 16, height: 3)
        default:
            // Keep the full knockout legible at every load level.
            let shell = CGRect(x: 0, y: 6, width: 18, height: 9)
            ctx.addPath(CGPath(roundedRect: shell, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            ctx.fillPath()
            ctx.setBlendMode(.clear)
            ctx.addPath(letters)
            ctx.fillPath()
            ctx.setBlendMode(.normal)
            bar = CGRect(x: 1, y: 2, width: 16, height: 2)
        }
        let radius = bar.height / 2
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.setAlpha(0.26)
        ctx.fill(bar)
        ctx.setAlpha(1)
        ctx.fill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * fraction, height: bar.height))
    }
}
