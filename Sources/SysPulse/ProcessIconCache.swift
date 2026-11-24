import AppKit
import Foundation

/// Main-actor cache mapping `.app` bundle executables to downsampled `18×18 pt` (`36×36 px` Retina) icons.
/// Avoids retaining `NSWorkspace.icon(forFile:)`'s full `1024×1024` multi-representation bitmaps (~350 KB/icon -> ~5 KB/icon).
@MainActor
final class ProcessIconCache {
    static let shared = ProcessIconCache()

    private static let pointSize = NSSize(width: 18, height: 18)
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private var cache: [String: NSImage] = [:]
    private lazy var genericExecutableIcon: NSImage = {
        downsample(NSWorkspace.shared.icon(forFile: "/bin/zsh"))
    }()

    private init() {}

    func icon(forExecutablePath path: String) -> NSImage {
        guard let bundlePath = resolveAppBundlePath(path) else {
            return genericExecutableIcon
        }

        if let existing = cache[bundlePath] {
            return existing
        }

        let image: NSImage
        if FileManager.default.fileExists(atPath: bundlePath) {
            image = downsample(NSWorkspace.shared.icon(forFile: bundlePath))
        } else {
            image = genericExecutableIcon
        }

        if cache.count >= 64 {
            cache.removeAll(keepingCapacity: false)
        }
        cache[bundlePath] = image
        return image
    }

    func clearCache() {
        cache.removeAll(keepingCapacity: false)
    }

    private func downsample(_ source: NSImage) -> NSImage {
        let scale = max(1.0, NSScreen.main?.backingScaleFactor ?? 2.0)
        let pxW = max(1, Int(ceil(Self.pointSize.width * scale)))
        let pxH = max(1, Int(ceil(Self.pointSize.height * scale)))

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: Self.colorSpace,
            bitmapInfo: Self.bitmapInfo
        ) else {
            source.size = Self.pointSize
            return source
        }

        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        source.draw(
            in: NSRect(origin: .zero, size: Self.pointSize),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let cg = ctx.makeImage() else {
            source.size = Self.pointSize
            return source
        }
        return NSImage(cgImage: cg, size: Self.pointSize)
    }

    private func resolveAppBundlePath(_ path: String) -> String? {
        guard path.hasPrefix("/"),
              let appRange = path.range(of: ".app") else {
            return nil
        }

        let endIdx = appRange.upperBound
        if endIdx == path.endIndex || path[endIdx] == "/" {
            return String(path[..<endIdx])
        }
        return nil
    }
}
