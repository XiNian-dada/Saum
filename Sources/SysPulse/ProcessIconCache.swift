import AppKit
import Foundation

/// Main-actor cache mapping process executable paths (or enclosing `.app` bundles) to native macOS icons.
@MainActor
final class ProcessIconCache {
    static let shared = ProcessIconCache()

    private var cache: [String: NSImage] = [:]

    private init() {}

    func icon(forExecutablePath path: String) -> NSImage {
        let resolvedPath = resolveBundleOrBinaryPath(path)
        let cacheKey = resolvedPath.isEmpty ? "__generic__" : resolvedPath

        if let existing = cache[cacheKey] {
            return existing
        }

        let image: NSImage
        if !resolvedPath.isEmpty && FileManager.default.fileExists(atPath: resolvedPath) {
            image = NSWorkspace.shared.icon(forFile: resolvedPath)
        } else {
            image = NSWorkspace.shared.icon(forFile: "/bin/zsh")
        }
        image.size = NSSize(width: 16, height: 16)

        if cache.count >= 200 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[cacheKey] = image
        return image
    }

    private func resolveBundleOrBinaryPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return "" }
        let parts = path.split(separator: "/").map(String.init)
        var built = ""
        for part in parts {
            built += "/\(part)"
            if part.hasSuffix(".app") {
                return built
            }
        }
        return path
    }
}
