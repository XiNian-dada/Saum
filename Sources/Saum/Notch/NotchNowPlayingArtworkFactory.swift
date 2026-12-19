import AppKit

/// Architecture: Generates deterministic preview artwork without touching the live Now Playing pipeline.
/// Geometry invariant: Cover, disc, ring, and symbol remain centered in one fixed 128px square.
/// Lifecycle invariant: Artwork is created on demand by preview callers and is not retained by the monitor.
/// Troubleshooting: Compare the variant palette and bitmap representation before changing preview captures.

@MainActor
enum NotchNowPlayingArtworkFactory {
    static func previewCover(variant: Int = 0) -> (image: NSImage, accent: NSColor) {
        let side = 128
        let size = NSSize(width: side, height: side)
        let accent = variant == 0
            ? NSColor(red: 0.98, green: 0.38, blue: 0.56, alpha: 1.0)
            : NSColor(red: 0.22, green: 0.86, blue: 0.66, alpha: 1.0)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let gfx = NSGraphicsContext(bitmapImageRep: rep) else {
            return (NSImage(size: size), accent)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gfx
        let rect = NSRect(origin: .zero, size: size)
        let palette: [(CGFloat, CGFloat, CGFloat)] = variant == 0
            ? [(0.96, 0.28, 0.48), (0.56, 0.24, 0.94), (0.14, 0.12, 0.34)]
            : [(0.16, 0.80, 0.62), (0.14, 0.44, 0.92), (0.08, 0.14, 0.28)]
        let colors = palette.map { NSColor(red: $0.0, green: $0.1, blue: $0.2, alpha: 1) }
        NSGradient(colors: colors)?.draw(in: rect, angle: -42)
        NSColor.white.withAlphaComponent(0.18).setFill()
        NSBezierPath(ovalIn: NSRect(x: 24, y: 24, width: 80, height: 80)).fill()
        NSColor.white.withAlphaComponent(0.32).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 34, y: 34, width: 60, height: 60))
        ring.lineWidth = 2.0
        ring.stroke()
        if let sym = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 34, weight: .semibold).applying(.init(hierarchicalColor: .white))) {
            sym.draw(in: NSRect(x: 45, y: 43, width: 38, height: 42))
        }
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return (img, accent)
    }
}
