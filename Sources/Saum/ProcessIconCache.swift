@preconcurrency import AppKit
import Foundation
import SwiftUI
import SaumCore

@MainActor
final class ProcessIconCache {
    static let shared = ProcessIconCache()
    private static let pointSize = NSSize(width: 18, height: 18)
    private let cache = LRUCache<String, NSImage>(capacity: 128)
    private var pending: [String: Task<CGImage?, Never>] = [:]
    private let fallback = NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage(size: pointSize)

    private init() {}

    func cachedIcon(forExecutablePath path: String) -> NSImage? {
        guard let bundlePath = Self.resolveAppBundlePath(path) else { return nil }
        return cache.get(bundlePath)
    }

    func fallbackIcon() -> NSImage { fallback }

    func resolveIcon(forExecutablePath path: String) async -> NSImage {
        guard let bundlePath = Self.resolveAppBundlePath(path) else { return fallback }
        if let image = cache.get(bundlePath) { return image }
        if let task = pending[bundlePath] {
            let cgImage = await task.value
            return cache.get(bundlePath) ?? cgImage.map { NSImage(cgImage: $0, size: Self.pointSize) } ?? fallback
        }

        let task = Task.detached(priority: .utility) { () -> CGImage? in
            guard FileManager.default.fileExists(atPath: bundlePath) else { return nil }
            return Self.downsample(NSWorkspace.shared.icon(forFile: bundlePath))
        }
        pending[bundlePath] = task
        let cgImage = await task.value
        pending[bundlePath] = nil
        let resolved = cgImage.map { NSImage(cgImage: $0, size: Self.pointSize) } ?? fallback
        cache.set(bundlePath, value: resolved)
        return resolved
    }

    func clearCache() {
        cache.removeAll(keepingCapacity: false)
    }

    nonisolated private static func downsample(_ source: NSImage) -> CGImage? {
        let size = NSSize(width: 18, height: 18)
        let scale = 2.0
        guard let context = CGContext(
            data: nil, width: 36, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    nonisolated private static func resolveAppBundlePath(_ path: String) -> String? {
        guard path.hasPrefix("/"), let range = path.range(of: ".app") else { return nil }
        let end = range.upperBound
        guard end == path.endIndex || path[end] == "/" else { return nil }
        return String(path[..<end])
    }
}

struct ProcessIconView: View {
    let executablePath: String
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Image(nsImage: image ?? ProcessIconCache.shared.cachedIcon(forExecutablePath: executablePath)
              ?? ProcessIconCache.shared.fallbackIcon())
            .resizable()
            .frame(width: size, height: size)
            .task(id: executablePath) {
                image = await ProcessIconCache.shared.resolveIcon(forExecutablePath: executablePath)
            }
    }
}
