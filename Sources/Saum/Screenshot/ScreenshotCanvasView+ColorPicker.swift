import AppKit
import SaumCore

/// Architecture: samples immutable capture pixels and draws the magnifier in flipped canvas coordinates.
/// Lifecycle: clear the prior eyedropper overlay when leaving the tool or tearing down the canvas.
/// Troubleshooting: cursor warping converts from view-local top-left points to Quartz screen coordinates.
@MainActor
extension ScreenshotCanvasView {
    struct EyedropperOverlay {
        static let cell: CGFloat = 10
        let point: CGPoint
        let color: PickedPixelColor
        let loupeRect: CGRect
        let capsuleRect: CGRect
        let labelText: NSAttributedString
        let hintText: NSAttributedString
    }

    func handleColorPickerKey(_ event: NSEvent) -> Bool {
        guard activeTextField == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags.subtracting(.shift).isEmpty else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "i" {
            currentTool = currentTool == .eyedropper ? .select : .eyedropper
            refreshToolAppearance()
            return true
        }
        guard currentTool == .eyedropper else { return false }
        if event.keyCode == 48 {
            cycleColorFormat(backwards: flags.contains(.shift))
            return true
        }
        if [123, 124, 125, 126].contains(event.keyCode) {
            var point = steppedColorPoint ?? currentMouseViewPoint()
            let pixelX = bounds.width / CGFloat(capture.image.width)
            let pixelY = bounds.height / CGFloat(capture.image.height)
            point.x += event.keyCode == 123 ? -pixelX : (event.keyCode == 124 ? pixelX : 0)
            point.y += event.keyCode == 126 ? -pixelY : (event.keyCode == 125 ? pixelY : 0)
            point.x = min(max(0, point.x), bounds.width - pixelX)
            point.y = min(max(0, point.y), bounds.height - pixelY)
            steppedColorPoint = point
            let primaryTop = NSScreen.screens.first?.frame.maxY ?? capture.screen.frame.maxY
            CGWarpMouseCursorPosition(CGPoint(
                x: capture.screen.frame.minX + point.x,
                y: primaryTop - capture.screen.frame.maxY + point.y
            ))
            invalidateEyedropper(at: point)
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 || key == "c" {
            pickColor(at: steppedColorPoint ?? currentMouseViewPoint(), stay: flags.contains(.shift))
            return true
        }
        return false
    }

    func cycleColorFormat(backwards: Bool) {
        if backwards {
            let formats = PickedColorFormat.allCases
            let index = formats.firstIndex(of: colorFormat) ?? 0
            colorFormat = formats[(index + formats.count - 1) % formats.count]
        } else {
            colorFormat = colorFormat.next
        }
        invalidateEyedropper(at: eyedropperOverlay?.point)
    }

    func cycleColorFormat(for event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        if event.hasPreciseScrollingDeltas {
            colorScrollDelta += event.scrollingDeltaY
            guard abs(colorScrollDelta) >= 12 else { return }
            cycleColorFormat(backwards: colorScrollDelta < 0)
            colorScrollDelta = 0
        } else {
            cycleColorFormat(backwards: event.scrollingDeltaY < 0)
        }
    }

    func pickColor(at point: CGPoint, stay: Bool = false) {
        guard let color = PixelColorSampler.sample(
            from: capture.image,
            atViewPoint: point,
            viewSize: bounds.size
        ) else { return }
        if stay {
            let copied = ScreenshotHUDChrome.writeTextToPasteboard(color.formatted(as: colorFormat))
            showInlineToast(copied ? "screenshot.color.copied_continue" : "clipboard.preview.copy_failed")
        } else {
            onPickColor?(color, colorFormat)
        }
    }

    func makeEyedropperOverlay(at point: CGPoint) -> EyedropperOverlay? {
        guard bounds.width > 24, bounds.contains(point), toolbarView.isHidden || !toolbarView.frame.contains(point),
              let color = PixelColorSampler.sample(
                  from: capture.image,
                  atViewPoint: point,
                  viewSize: bounds.size
              ) else { return nil }

        let diameter = EyedropperOverlay.cell * 11
        let capsuleGap = SaumSpace.md
        let capsuleHeight: CGFloat = 46
        let totalStackHeight = diameter + capsuleGap + capsuleHeight
        let cursorOffset: CGFloat = 20
        let margin: CGFloat = 12

        let preferredX = point.x + cursorOffset
        let loupeX = preferredX + diameter + margin <= bounds.maxX
            ? preferredX
            : max(bounds.minX + margin, point.x - diameter - cursorOffset)
        let preferredY = point.y + cursorOffset
        let loupeY = preferredY + totalStackHeight + margin <= bounds.maxY
            ? preferredY
            : max(bounds.minY + margin, point.y - cursorOffset - totalStackHeight)
        let loupeRect = CGRect(x: loupeX, y: loupeY, width: diameter, height: diameter)

        let formatLabel = L10n.string(colorFormat.labelKey, language: language)
        let readout = "\(formatLabel)  \(color.formatted(as: colorFormat))"
        let labelText = NSAttributedString(
            string: readout,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
        let hintText = NSAttributedString(
            string: L10n.string("screenshot.color.hint", language: language),
            attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.68)
            ]
        )
        let capsuleWidth = min(bounds.width - 2 * margin, ceil(max(labelText.size().width, hintText.size().width)) + 48)
        let capsuleX = min(max(bounds.minX + margin, loupeRect.midX - capsuleWidth * 0.5), bounds.maxX - capsuleWidth - margin)
        let capsuleY = min(bounds.maxY - capsuleHeight - margin, loupeRect.maxY + capsuleGap)
        let capsuleRect = CGRect(x: capsuleX, y: capsuleY, width: capsuleWidth, height: capsuleHeight)
        return EyedropperOverlay(point: point, color: color, loupeRect: loupeRect, capsuleRect: capsuleRect, labelText: labelText, hintText: hintText)
    }

    func drawColorPicker(in context: CGContext) {
        guard let overlay = eyedropperOverlay else { return }
        let point = overlay.point
        guard toolbarView.isHidden || !toolbarView.frame.contains(point) else { return }
        let centerPixelX = Int(min(max(point.x / bounds.width, 0), 1) * CGFloat(capture.image.width))
        let centerPixelY = Int(min(max(point.y / bounds.height, 0), 1) * CGFloat(capture.image.height))
        let grid = PixelColorSampler.sampleGrid(
            from: capture.image,
            centerPixelX: min(centerPixelX, max(0, capture.image.width - 1)),
            centerPixelY: min(centerPixelY, max(0, capture.image.height - 1))
        )

        let cell = EyedropperOverlay.cell
        let loupeRect = overlay.loupeRect
        let origin = loupeRect.origin
        let diameter = loupeRect.width
        let circle = CGRect(x: 0, y: 0, width: diameter, height: diameter)

        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.addEllipse(in: circle)
        context.clip()
        context.setFillColor(NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.95).cgColor)
        context.fill(circle)

        for row in 0..<grid.count {
            for column in 0..<grid[row].count {
                guard let pixel = grid[row][column] else { continue }
                let fillColor = self.color(pixel.r, pixel.g, pixel.b)
                context.setFillColor(fillColor.cgColor)
                context.fill(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
            }
        }

        // Subtle pixel-grid hairlines keep individual pixels crisp over flat surfaces.
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        context.setLineWidth(SaumStroke.hairline)
        for index in 1..<11 {
            let offset = CGFloat(index) * cell
            context.move(to: CGPoint(x: offset, y: 0))
            context.addLine(to: CGPoint(x: offset, y: diameter))
            context.move(to: CGPoint(x: 0, y: offset))
            context.addLine(to: CGPoint(x: diameter, y: offset))
        }
        context.strokePath()
        context.restoreGState()

        context.saveGState()
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(3.5)
        context.strokeEllipse(in: loupeRect.insetBy(dx: 1.5, dy: 1.5))
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
        context.setLineWidth(SaumStroke.glyph)
        context.strokeEllipse(in: loupeRect.insetBy(dx: SaumStroke.glyph, dy: SaumStroke.glyph))

        let focusCell = CGRect(
            x: origin.x + 5 * cell,
            y: origin.y + 5 * cell,
            width: cell,
            height: cell
        )
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.85).cgColor)
        context.setLineWidth(SaumStroke.ring)
        context.stroke(focusCell.insetBy(dx: -0.5, dy: -0.5))
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(1.2)
        context.stroke(focusCell.insetBy(dx: 0.5, dy: 0.5))
        context.restoreGState()

        drawColorReadoutCapsule(overlay, in: context)
    }

    private func drawColorReadoutCapsule(_ overlay: EyedropperOverlay, in context: CGContext) {
        let capsuleRect = overlay.capsuleRect
        let capsuleX = capsuleRect.minX
        let capsuleY = capsuleRect.minY
        let color = overlay.color
        context.saveGState()
        drawRoundedChromeRect(
            capsuleRect,
            cornerRadius: SaumRadius.subcard,
            fillColor: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.92),
            strokeColor: .white.withAlphaComponent(0.22),
            lineWidth: SaumStroke.regular,
            in: context
        )

        context.clip(to: capsuleRect)
        let swatchRect = CGRect(x: capsuleX + 11, y: capsuleY + 15, width: 16, height: 16)
        let swatchColor = self.color(color.r, color.g, color.b)
        context.setFillColor(swatchColor.cgColor)
        context.fillEllipse(in: swatchRect)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        context.setLineWidth(SaumStroke.regular)
        context.strokeEllipse(in: swatchRect)
        // Flipped coordinates (+Y down): primary readout on top row, hint on bottom row.
        overlay.labelText.draw(at: CGPoint(x: capsuleX + 34, y: capsuleY + 7))
        overlay.hintText.draw(at: CGPoint(x: capsuleX + 34, y: capsuleY + 25))
        context.restoreGState()
    }

    private func color(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    func tearDownColorPicker() {
        colorFormat = .hex
        colorScrollDelta = 0
        steppedColorPoint = nil
        invalidateEyedropper(at: nil)
    }
}
