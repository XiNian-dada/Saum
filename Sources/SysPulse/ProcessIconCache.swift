import AppKit
import Foundation

/// Main-actor cache mapping `.app` bundle executables to native macOS icons,
/// using a single shared generic executable icon for plain Unix binaries to avoid LaunchServices IPC bursts.
@MainActor
final class ProcessIconCache {
    static let shared = ProcessIconCache()

    private var cache: [String: NSImage] = [:]
    private lazy var genericExecutableIcon: NSImage = {
        let img = NSWorkspace.shared.icon(forFile: "/bin/zsh")
        img.size = NSSize(width: 16, height: 16)
        return img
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
            image = NSWorkspace.shared.icon(forFile: bundlePath)
            image.size = NSSize(width: 16, height: 16)
        } else {
            image = genericExecutableIcon
        }

        if cache.count >= 300 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[bundlePath] = image
        return image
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
