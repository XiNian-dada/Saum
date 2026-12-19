import Foundation

import CoreGraphics

/// Architecture: samples screenshot pixels, formats colors, and groups OCR boxes into reading order.
/// Invariants: sampling stays within image bounds, alpha is safely unpremultiplied, and OCR rows use geometric overlap.
/// Troubleshooting: check image scale and color space, then inspect OCR coordinates and punctuation spacing.
public enum PickedColorFormat: String, CaseIterable, Identifiable, Sendable {
    case hex, rgb, hsl, swiftUI

    public var id: String { rawValue }

    public var next: PickedColorFormat {
        switch self {
        case .hex: .rgb
        case .rgb: .hsl
        case .hsl: .swiftUI
        case .swiftUI: .hex
        }
    }

    public var labelKey: String { "screenshot.color.format.\(rawValue.lowercased())" }
}

public struct PickedPixelColor: Equatable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public var hexString: String { String(format: "#%02X%02X%02X", Int(r), Int(g), Int(b)) }
    public var rgbString: String { "rgb(\(r), \(g), \(b))" }

    public var hslString: String {
        let red = Double(r) / 255
        let green = Double(g) / 255
        let blue = Double(b) / 255
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        let lightness = (maximum + minimum) / 2
        var hue = 0.0
        var saturation = 0.0
        if delta > 0 {
            saturation = delta / (1 - abs(2 * lightness - 1))
            if maximum == red {
                hue = (green - blue) / delta
            } else if maximum == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
        }
        return "hsl(\(Int(hue.rounded()) % 360), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)"
    }

    public var swiftUIString: String {
        String(
            format: "Color(red: %.3f, green: %.3f, blue: %.3f)",
            locale: Locale(identifier: "en_US_POSIX"),
            Double(r) / 255, Double(g) / 255, Double(b) / 255
        )
    }

    public var relativeLuminance: Double {
        func linear(_ component: UInt8) -> Double {
            let value = Double(component) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    public var isDark: Bool { relativeLuminance < 0.42 }

    public func formatted(as format: PickedColorFormat) -> String {
        switch format {
        case .hex: hexString
        case .rgb: rgbString
        case .hsl: hslString
        case .swiftUI: swiftUIString
        }
    }
}

public enum PixelColorSampler {
    public static func sample(from image: CGImage, pixelX: Int, pixelY: Int) -> PickedPixelColor? {
        guard pixelX >= 0, pixelY >= 0, pixelX < image.width, pixelY < image.height else { return nil }
        return render(image, rect: CGRect(x: pixelX, y: pixelY, width: 1, height: 1))?.first
    }

    public static func sample(from image: CGImage, atViewPoint point: CGPoint, viewSize: CGSize) -> PickedPixelColor? {
        guard viewSize.width.isFinite, viewSize.height.isFinite, viewSize.width > 0, viewSize.height > 0,
              point.x.isFinite, point.y.isFinite else { return nil }
        let pixelX = Int(min(max(point.x / viewSize.width, 0), 1) * CGFloat(image.width))
        let pixelY = Int(min(max(point.y / viewSize.height, 0), 1) * CGFloat(image.height))
        return sample(from: image, pixelX: min(pixelX, image.width - 1), pixelY: min(pixelY, image.height - 1))
    }

    public static func sampleGrid(
        from image: CGImage, centerPixelX: Int, centerPixelY: Int, radius: Int = 5
    ) -> [[PickedPixelColor?]] {
        guard radius >= 0, radius <= (Int.max - 1) / 2 else { return [] }
        let side = radius * 2 + 1
        let originX = CGFloat(centerPixelX) - CGFloat(radius)
        let originY = CGFloat(centerPixelY) - CGFloat(radius)
        let requested = CGRect(x: originX, y: originY, width: CGFloat(side), height: CGFloat(side))
        let clipped = requested.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let colors = clipped.isEmpty ? nil : render(image, rect: clipped)
        return (0..<side).map { row in
            (0..<side).map { column in
                let pixelX = originX + CGFloat(column)
                let pixelY = originY + CGFloat(row)
                guard let colors, pixelX >= clipped.minX, pixelX < clipped.maxX,
                      pixelY >= clipped.minY, pixelY < clipped.maxY else { return nil }
                return colors[Int(pixelY - clipped.minY) * Int(clipped.width) + Int(pixelX - clipped.minX)]
            }
        }
    }

    private static func render(_ image: CGImage, rect: CGRect) -> [PickedPixelColor]? {
        guard let crop = image.cropping(to: rect), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = crop.width
        let height = crop.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        return stride(from: 0, to: bytes.count, by: 4).map { offset in
            let alpha = Int(bytes[offset + 3])
            func component(_ index: Int) -> UInt8 {
                guard alpha > 0 else { return 0 }
                return UInt8(min(255, (Int(bytes[offset + index]) * 255 + alpha / 2) / alpha))
            }
            return PickedPixelColor(r: component(0), g: component(1), b: component(2))
        }
    }
}

public struct RecognizedTextBox: Equatable, Sendable {
    public let text: String
    public let boundingBox: CGRect

    public init(text: String, boundingBox: CGRect) {
        self.text = text
        self.boundingBox = boundingBox
    }
}

public enum ScreenshotOCRFormatter {
    public static func format(_ boxes: [RecognizedTextBox]) -> String {
        let sorted = boxes.compactMap { box -> RecognizedTextBox? in
            let text = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let rect = box.boundingBox
            guard !text.isEmpty, rect.minX.isFinite, rect.minY.isFinite,
                  rect.width.isFinite, rect.height.isFinite, rect.width >= 0, rect.height > 0 else { return nil }
            return RecognizedTextBox(text: text, boundingBox: rect)
        }.sorted {
            if $0.boundingBox.midY != $1.boundingBox.midY { return $0.boundingBox.midY > $1.boundingBox.midY }
            if $0.boundingBox.minX != $1.boundingBox.minX { return $0.boundingBox.minX < $1.boundingBox.minX }
            return $0.text < $1.text
        }
        var lines: [[RecognizedTextBox]] = []
        var prefixMinimumAnchorY: [CGFloat] = []
        for box in sorted {
            var matchingIndex: Int?
            for index in lines.indices.reversed() {
                let line = lines[index]
                guard let anchor = line.first?.boundingBox else { continue }
                let overlap = min(anchor.maxY, box.boundingBox.maxY) - max(anchor.minY, box.boundingBox.minY)
                if overlap >= min(anchor.height, box.boundingBox.height) * 0.5 {
                    matchingIndex = index
                    break
                }
                if anchor.minY > box.boundingBox.maxY,
                   index == 0 || prefixMinimumAnchorY[index - 1] > box.boundingBox.maxY {
                    break
                }
            }
            if let matchingIndex {
                lines[matchingIndex].append(box)
            } else {
                lines.append([box])
                let anchorMinY = box.boundingBox.minY
                prefixMinimumAnchorY.append(
                    min(prefixMinimumAnchorY.last ?? .greatestFiniteMagnitude, anchorMinY)
                )
            }
        }
        var output = ""
        var previousBounds: CGRect?
        for line in lines {
            let ordered = line.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            let bounds = line.reduce(CGRect.null) { $0.union($1.boundingBox) }
            if let previousBounds {
                let spacing = previousBounds.midY - bounds.midY
                output += spacing > 1.6 * max(previousBounds.height, bounds.height) ? "\n\n" : "\n"
            }
            var text = ""
            for box in ordered {
                if let last = text.last, let first = box.text.first, needsSpace(last, first) { text += " " }
                text += box.text
            }
            output += text
            previousBounds = bounds
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func needsSpace(_ left: Character, _ right: Character) -> Bool {
        func isCJK(_ character: Character) -> Bool {
            character.unicodeScalars.contains {
                (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                    || (0x20000...0x323AF).contains($0.value) || (0x3040...0x30FF).contains($0.value)
                    || (0xAC00...0xD7AF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value)
            }
        }
        let isClosingPunctuation = ",.!?)]}".contains(right)
            || right.unicodeScalars.contains { $0.value == 59 }
        return !left.isWhitespace && !right.isWhitespace && !isCJK(left) && !isCJK(right)
            && !isClosingPunctuation && !"([{\"".contains(left)
    }
}
