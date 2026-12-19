import AppKit
import CoreText
import CoreGraphics
import SwiftUI

/// Architecture: Provides a bounded main-actor LRU of dim and lit CoreText glyph images.
/// Geometry invariant: Both raster variants share one measured size, baseline, scale, and text position.
/// Lifecycle invariant: Pixel and entry limits evict oldest keys, and clear releases all retained images.
/// Troubleshooting: Compare font name, scale key, color key, and pixel accounting before changing rasterization.

@MainActor
enum NotchLyricGlyphCache {
    struct Entry: Sendable {
        let dim: Image
        let lit: Image
        let size: CGSize
        fileprivate let key: Key
        fileprivate let pixels: Int
    }

    fileprivate struct Key: Hashable, Sendable {
        let text: String
        let fontName: String
        let fontSize: Int
        let scale: Int
        let color: [Int]
    }

    private static var entries: [Key: Entry] = [:]
    private static var insertionOrder: [Key] = []
    private static var cachedPixels = 0
    private static let pixelLimit = 2_000_000
    private static let entryLimit = 512

    @MainActor
    static func clear() {
        entries.removeAll(keepingCapacity: false)
        insertionOrder.removeAll(keepingCapacity: false)
        cachedPixels = 0
    }

    static func images(text: String, font: NSFont, color: NSColor, scale: CGFloat) -> Entry? {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        let scaleKey = max(1, Int((scale * 100).rounded()))
        let key = Key(
            text: text,
            fontName: font.fontName,
            fontSize: Int((font.pointSize * 100).rounded()),
            scale: scaleKey,
            color: [color.redComponent, color.greenComponent, color.blueComponent]
                .map { Int(($0 * 255).rounded()) }
        )
        if let entry = entries[key] { return entry }

        let ctFont = CTFontCreateWithName(font.fontName as CFString, font.pointSize, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ]
        ))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let pointSize = CGSize(
            width: max(1, ceil(width) + 2),
            height: max(1, ceil(ascent + descent + leading))
        )
        let pixelScale = CGFloat(scaleKey) / 100
        let pixelWidth = max(1, Int(ceil(pointSize.width * pixelScale)))
        let pixelHeight = max(1, Int(ceil(pointSize.height * pixelScale)))
        let imagePixels = pixelWidth * pixelHeight
        guard imagePixels <= pixelLimit,
              let pair = rasterizePair(
                line, width: pixelWidth, height: pixelHeight, scale: pixelScale,
                dimColor: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.34),
                litColor: color.cgColor.copy(alpha: 1) ?? color.cgColor, descent: descent
              ) else { return nil }

        let entry = Entry(
            dim: Image(decorative: pair.dim, scale: pixelScale),
            lit: Image(decorative: pair.lit, scale: pixelScale),
            size: pointSize,
            key: key,
            pixels: imagePixels * 2
        )
        entries[key] = entry
        insertionOrder.append(key)
        cachedPixels += entry.pixels
        while entries.count > entryLimit || cachedPixels > pixelLimit {
            let evictedKey = insertionOrder.removeFirst()
            if let evicted = entries.removeValue(forKey: evictedKey) {
                cachedPixels -= evicted.pixels
            }
        }
        return entry
    }

    private static func rasterize(
        _ line: CTLine, width: Int, height: Int, scale: CGFloat, color: CGColor, descent: CGFloat
    ) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.textPosition = CGPoint(x: 1, y: descent)
        context.setFillColor(color)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    private static func rasterizePair(
        _ line: CTLine,
        width: Int,
        height: Int,
        scale: CGFloat,
        dimColor: CGColor,
        litColor: CGColor,
        descent: CGFloat
    ) -> (dim: CGImage, lit: CGImage)? {
        guard let dim = rasterize(line, width: width, height: height, scale: scale, color: dimColor, descent: descent),
              let lit = rasterize(line, width: width, height: height, scale: scale, color: litColor, descent: descent) else {
            return nil
        }
        return (dim, lit)
    }
}
