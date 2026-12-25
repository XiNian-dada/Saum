import AppKit
import SaumCore

/// Architecture: draws selection chrome in the flipped canvas coordinate space.
/// Lifecycle: drawing reads capture state and must not retain transient CGContext values.
/// Troubleshooting: keep CGContext paths and AppKit view geometry top-left based here.
@MainActor
extension ScreenshotCanvasView {
        func drawHintPill(in ctx: CGContext) {
            let text = L10n.string("screenshot.hint.select", language: language)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.94)
            ]
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let textSize = attributed.size()
    
            let iconSize: CGFloat = 13
            let gap: CGFloat = 6
            let hPad: CGFloat = 14
            let vPad: CGFloat = 7
            let pillWidth = ceil(textSize.width + iconSize + gap + hPad * 2)
            let pillHeight = ceil(max(textSize.height, iconSize) + vPad * 2)
            let topInset = max(22, capture.screen.safeAreaInsets.top + 14)
            let pillRect = CGRect(
                x: floor((bounds.width - pillWidth) * 0.5),
                y: topInset,
                width: pillWidth,
                height: pillHeight
            )
    
            drawRoundedChromeRect(
                pillRect,
                cornerRadius: pillHeight * 0.5,
                fillColor: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.84),
                strokeColor: .white.withAlphaComponent(0.16),
                lineWidth: 1,
                in: ctx
            )
    
            if let symbol = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil) {
                let configured = symbol.withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) ?? symbol
                configured.isTemplate = true
                let iconRect = NSRect(
                    x: pillRect.minX + hPad,
                    y: pillRect.minY + (pillHeight - iconSize) * 0.5,
                    width: iconSize,
                    height: iconSize
                )
                NSColor.white.withAlphaComponent(0.9).set()
                configured.draw(in: iconRect)
            }
    
            let textPoint = NSPoint(
                x: pillRect.minX + hPad + iconSize + gap,
                y: pillRect.minY + (pillHeight - textSize.height) * 0.5
            )
            attributed.draw(at: textPoint)
        }
    
        func drawSelectionChrome(
            _ selection: CGRect,
            scaleX: CGFloat,
            scaleY: CGFloat,
            in ctx: CGContext
        ) {
            ctx.saveGState()
            // Subtle outer contrast border + crisp 1.5pt white selection border.
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.42).cgColor)
            ctx.setLineWidth(2.5)
            ctx.stroke(selection)
    
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.96).cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(selection)
    
            // 8 resize handles (7x7 circular handles).
            let handlePoints: [CGPoint] = [
                CGPoint(x: selection.minX, y: selection.minY),
                CGPoint(x: selection.midX, y: selection.minY),
                CGPoint(x: selection.maxX, y: selection.minY),
                CGPoint(x: selection.maxX, y: selection.midY),
                CGPoint(x: selection.maxX, y: selection.maxY),
                CGPoint(x: selection.midX, y: selection.maxY),
                CGPoint(x: selection.minX, y: selection.maxY),
                CGPoint(x: selection.minX, y: selection.midY)
            ]
    
            let handleDiameter: CGFloat = 7
            let handleRadius = handleDiameter * 0.5
            for center in handlePoints {
                let handleRect = CGRect(
                    x: center.x - handleRadius,
                    y: center.y - handleRadius,
                    width: handleDiameter,
                    height: handleDiameter
                )
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: handleRect)
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.60).cgColor)
                ctx.setLineWidth(1.25)
                ctx.strokeEllipse(in: handleRect)
            }
            ctx.restoreGState()
    
            // Pixel dimension pill (`W × H`).
            let pixelW = max(1, Int((selection.width * scaleX).rounded()))
            let pixelH = max(1, Int((selection.height * scaleY).rounded()))
            let label = "\(pixelW) × \(pixelH)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.95)
            ]
            let attributed = NSAttributedString(string: label, attributes: attrs)
            let textSize = attributed.size()
            let pillWidth = ceil(textSize.width + 14)
            let pillHeight = ceil(textSize.height + 6)
            let pillY: CGFloat = selection.minY >= pillHeight + 10
                ? selection.minY - pillHeight - 6
                : min(bounds.maxY - pillHeight - 6, selection.minY + 8)
            let pillX = min(max(8, selection.minX), max(8, bounds.maxX - pillWidth - 8))
            let pillRect = CGRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)
    
            drawRoundedChromeRect(
                pillRect,
                cornerRadius: SaumRadius.insetRow,
                fillColor: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.84),
                strokeColor: .white.withAlphaComponent(0.14),
                lineWidth: 1,
                in: ctx
            )
    
            attributed.draw(
                at: NSPoint(
                    x: pillRect.minX + 7,
                    y: pillRect.minY + (pillHeight - textSize.height) * 0.5
                )
            )
        }

    func drawRoundedChromeRect(
        _ rect: CGRect,
        cornerRadius: CGFloat,
        fillColor: NSColor,
        strokeColor: NSColor,
        lineWidth: CGFloat,
        in context: CGContext
    ) {
        let path = CGPath(
            roundedRect: rect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        context.saveGState()
        context.setFillColor(fillColor.cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(strokeColor.cgColor)
        context.setLineWidth(lineWidth)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }
}
