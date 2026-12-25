@preconcurrency import AppKit
import Foundation
import SwiftUI
import SaumCore

/// Architecture: Bounds background icon loads and coalesces requests behind a main-actor LRU cache.
/// Performance: Loading is capped at four jobs and downsampled to the row's fixed 18-point icon.
/// Troubleshooting: Inspect bundle-path resolution, task reuse, and negative caching before retrying.
private actor ProcessIconLoadLimiter {
    private struct Job {
        let operation: @Sendable () -> CGImage?
        let continuation: CheckedContinuation<CGImage?, Never>
    }

    static let shared = ProcessIconLoadLimiter()

    private let limit = 4
    private var activeLoads = 0
    private var jobs: [Job] = []
    private var nextJobIndex = 0

    func perform(_ operation: @escaping @Sendable () -> CGImage?) async -> CGImage? {
        await withCheckedContinuation { continuation in
            jobs.append(Job(operation: operation, continuation: continuation))
            startAvailableJobs()
        }
    }

    private func startAvailableJobs() {
        while activeLoads < limit, nextJobIndex < jobs.count {
            let job = jobs[nextJobIndex]
            nextJobIndex += 1
            activeLoads += 1

            if nextJobIndex >= 64 && nextJobIndex * 2 >= jobs.count {
                jobs.removeFirst(nextJobIndex)
                nextJobIndex = 0
            }

            Task.detached(priority: .utility) {
                let image = job.operation()
                await self.complete(job.continuation, with: image)
            }
        }
    }

    private func complete(
        _ continuation: CheckedContinuation<CGImage?, Never>,
        with image: CGImage?
    ) {
        activeLoads -= 1
        continuation.resume(returning: image)
        startAvailableJobs()
    }
}

@MainActor
final class ProcessIconCache {
    private enum CachedLookup {
        case image(NSImage)
        case missing
    }

    static let shared = ProcessIconCache()
    private static let pointSize = NSSize(width: 18, height: 18)
    private let cache = LRUCache<String, CachedLookup>(capacity: 128)
    private var pending: [String: Task<CGImage?, Never>] = [:]
    private let fallback = NSWorkspace.shared.icon(forFile: "/bin/sh")

    private init() {}

    func cachedLookup(forExecutablePath path: String) -> NSImage?? {
        guard let bundlePath = Self.resolveAppBundlePath(path) else { return .some(nil) }
        guard let lookup = cache.get(bundlePath) else { return nil }
        switch lookup {
        case .image(let image): return .some(image)
        case .missing: return .some(nil)
        }
    }

    func cachedIcon(forExecutablePath path: String) -> NSImage? {
        guard let bundlePath = Self.resolveAppBundlePath(path),
              case .image(let image)? = cache.get(bundlePath) else { return nil }
        return image
    }

    func fallbackIcon() -> NSImage { fallback }

    func resolveIcon(forExecutablePath path: String) async -> NSImage {
        guard let bundlePath = Self.resolveAppBundlePath(path) else { return fallback }
        if let cached = cache.get(bundlePath) {
            if case .image(let image) = cached { return image }
            return fallback
        }
        if let task = pending[bundlePath] {
            let cgImage = await task.value
            if let cached = cache.get(bundlePath) {
                if case .image(let image) = cached { return image }
                return fallback
            }
            return cgImage.map { NSImage(cgImage: $0, size: Self.pointSize) } ?? fallback
        }

        let limiter = ProcessIconLoadLimiter.shared
        let task = Task {
            await limiter.perform {
                guard FileManager.default.fileExists(atPath: bundlePath) else { return nil }
                return Self.downsample(NSWorkspace.shared.icon(forFile: bundlePath))
            }
        }
        pending[bundlePath] = task
        let cgImage = await task.value
        pending[bundlePath] = nil
        let resolved = cgImage.map { NSImage(cgImage: $0, size: Self.pointSize) } ?? fallback
        if cgImage == nil {
            cache.set(bundlePath, value: .missing)
        } else {
            cache.set(bundlePath, value: .image(resolved))
        }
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

    var body: some View {
        if let cached = ProcessIconCache.shared.cachedLookup(forExecutablePath: executablePath) {
            Image(nsImage: cached ?? ProcessIconCache.shared.fallbackIcon())
                .resizable()
                .frame(width: size, height: size)
        } else {
            AsyncProcessIconView(executablePath: executablePath, size: size)
        }
    }
}

private struct AsyncProcessIconView: View {
    let executablePath: String
    let size: CGFloat
    @State private var loaded: (path: String, image: NSImage)?

    var body: some View {
        let displayImage = (loaded?.path == executablePath ? loaded?.image : nil)
            ?? ProcessIconCache.shared.fallbackIcon()
        Image(nsImage: displayImage)
            .resizable()
            .frame(width: size, height: size)
            .task(id: executablePath) {
                let resolved = await ProcessIconCache.shared.resolveIcon(forExecutablePath: executablePath)
                loaded = (executablePath, resolved)
            }
    }
}
