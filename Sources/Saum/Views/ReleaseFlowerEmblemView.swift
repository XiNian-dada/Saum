import AppKit
import SwiftUI
import SaumCore

/// Monochrome botanical emblem rendered for the active release codename in Settings.
struct ReleaseFlowerEmblemView: View {
    let codename: String?
    var size: CGFloat = 58

    @MainActor private static var imageCache: [String: NSImage] = [:]

    var body: some View {
        if let image = Self.cachedImage(for: codename) {
            Image(nsImage: image)
                .renderingMode(.template)
                .interpolation(.high)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .foregroundStyle(.primary.opacity(0.84))
                .accessibilityHidden(true)
        }
    }

    @MainActor
    static func clearCache() {
        imageCache.removeAll(keepingCapacity: false)
    }

    @MainActor
    static func cachedImage(for codename: String?) -> NSImage? {
        guard let key = ReleaseFlowerAsset.resourceName(forCodename: codename) else {
            return nil
        }
        if let cached = imageCache[key] {
            return cached
        }
        guard let url = ReleaseFlowerAsset.resourceURL(forCodename: codename),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        image.isTemplate = true
        imageCache[key] = image
        return image
    }
}
