import AppKit
import SaumCore

extension NotchNowPlayingMonitor {
    nonisolated static func queryAppleMusicPositionAndArtwork() async -> (position: NowPlayingPositionSample?, artwork: NSImage?) {
        let tempPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("saum-am-art-\(UUID().uuidString).dat")
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let script = """
        tell application id "com.apple.Music"
            if player state is stopped then return ""
            try
                if (count of artworks of current track) > 0 then
                    set rawData to raw data of artwork 1 of current track
                    set fRef to open for access POSIX file "\(tempPath)" with write permission
                    set eof fRef to 0
                    write rawData to fRef
                    close access fRef
                end if
            end try
            return (player position as string)
        end tell
        """
        let res = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.8, maxOutputBytes: 1024)
        let ok = (res.exitCode == 0 && !res.timedOut && !res.cancelled)
        let elapsed = ok ? Double(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        let pos = NowPlayingPositionSample(elapsed: elapsed, sampledAt: Date())
        var image: NSImage?
        if let data = try? Data(contentsOf: URL(fileURLWithPath: tempPath)),
           data.count > 64 && data.count <= 4 * 1024 * 1024,
           let rawImg = NSImage(data: data) {
            image = downscaleArtwork(rawImg, maxSide: 128)
        }
        return (pos, image)
    }

    nonisolated static func querySpotifyPositionAndArtworkURL() async -> (position: NowPlayingPositionSample?, artworkURL: URL?) {
        let script = """
        tell application id "com.spotify.client"
            if player state is stopped then return ""
            set artUrl to artwork url of current track
            return (player position as string) & "|" & artUrl
        end tell
        """
        let res = await CommandRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeout: 1.8, maxOutputBytes: 4096)
        guard res.exitCode == 0 && !res.timedOut && !res.cancelled else { return (nil, nil) }
        let parts = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|", maxSplits: 1)
        let pos = NowPlayingPositionSample(elapsed: parts.first.flatMap { Double($0) }, sampledAt: Date())
        let url = parts.count > 1 ? URL(string: String(parts[1])) : nil
        return (pos, url)
    }

    nonisolated static func downloadArtwork(url: URL, session: URLSession) async -> NSImage? {
        guard let data = try? await DesktopMusicCatalog.data(for: URLRequest(url: url), in: session, limit: 1024 * 1024),
              !Task.isCancelled, data.count > 64,
              let raw = NSImage(data: data) else {
            return nil
        }
        return downscaleArtwork(raw, maxSide: 128)
    }

    private nonisolated static func downscaleArtwork(_ image: NSImage, maxSide: CGFloat) -> NSImage {
        let side = max(1, Int(maxSide.rounded()))
        let target = NSSize(width: CGFloat(side), height: CGFloat(side))
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(
                  data: nil,
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        ctx.interpolationQuality = .high
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        if srcW > 0 && srcH > 0 {
            let scale = max(target.width / srcW, target.height / srcH)
            let w = srcW * scale
            let h = srcH * scale
            ctx.draw(cgImage, in: CGRect(x: (target.width - w) * 0.5, y: (target.height - h) * 0.5, width: w, height: h))
        }
        guard let scaledCG = ctx.makeImage() else { return image }
        return NSImage(cgImage: scaledCG, size: target)
    }

    nonisolated static let neutralLoadingTint = NSColor(srgbRed: 0.82, green: 0.85, blue: 0.90, alpha: 1.0)

    nonisolated static func defaultTint(for source: NowPlayingSource) -> NSColor {
        switch source {
        case .qqMusic: return .systemGreen
        case .netEase: return .systemRed
        case .appleMusic: return NSColor(red: 0.98, green: 0.30, blue: 0.44, alpha: 1.0)
        case .spotify: return NSColor(red: 0.18, green: 0.84, blue: 0.44, alpha: 1.0)
        }
    }

    /// Hue-histogram dominant album accent sampler on a 16x16 sRGB bitmap.
    /// Requires a genuine color region (>= 3 pixels) so tiny stray badges/watermarks never hijack the theme,
    /// and returns a refined temperature-matched silver/platinum accent for monochrome covers instead of `nil`.
    nonisolated static func extractAccentColor(from image: NSImage) -> NSColor? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let dim = 16
        var pixels = [UInt8](repeating: 0, count: dim * dim * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        struct HueBin {
            var count: Int = 0
            var score: CGFloat = 0
            var sumR: CGFloat = 0
            var sumG: CGFloat = 0
            var sumB: CGFloat = 0
            var sumWeight: CGFloat = 0
        }

        var bins = Array(repeating: HueBin(), count: 12)
        var monoR: CGFloat = 0, monoB: CGFloat = 0, monoCount: CGFloat = 0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = CGFloat(pixels[i]) / 255.0
            let g = CGFloat(pixels[i + 1]) / 255.0
            let b = CGFloat(pixels[i + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let sat = maxC > 0.01 ? delta / maxC : 0
            let lum = 0.299 * r + 0.587 * g + 0.114 * b

            if lum > 0.08 && lum < 0.96 {
                monoR += r
                monoB += b
                monoCount += 1
            }
            guard lum > 0.06 && lum < 0.96, sat >= 0.09, delta > 0.01 else { continue }

            var hue: CGFloat
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }

            let binIdx = min(11, max(0, Int(hue * 12)))
            let lumWeight = 1.0 - abs(lum - 0.52) * 0.75
            let w = (0.35 + sat * 1.85) * max(0.35, lumWeight)
            bins[binIdx].count += 1
            bins[binIdx].score += w
            bins[binIdx].sumR += r * w
            bins[binIdx].sumG += g * w
            bins[binIdx].sumB += b * w
            bins[binIdx].sumWeight += w
        }

        let totalColored = bins.reduce(0) { $0 + $1.count }
        let winningBin = bins.filter { $0.count >= 2 && $0.sumWeight > 0 }.max { $0.score < $1.score }
            ?? (totalColored >= 3 ? bins.filter { $0.count >= 1 && $0.sumWeight > 0 }.max { $0.score < $1.score } : nil)
        if let winner = winningBin {
            let w = winner.sumWeight
            let rawColor = NSColor(srgbRed: winner.sumR / w, green: winner.sumG / w, blue: winner.sumB / w, alpha: 1.0)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 1
            rawColor.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            return NSColor(hue: h, saturation: min(0.88, max(0.44, s * 1.24)), brightness: min(0.96, max(0.80, v * 1.14 + 0.14)), alpha: 1.0)
        }

        // Monochrome / grayscale cover: derive a tasteful warm-ivory or cool-platinum accent from cover tone.
        if monoCount > 0 {
            let warmth = max(-0.08, min(0.08, ((monoR - monoB) / monoCount) * 0.6))
            return NSColor(srgbRed: min(0.92, max(0.76, 0.84 + warmth)), green: 0.85, blue: min(0.94, max(0.76, 0.88 - warmth)), alpha: 1.0)
        }
        return Self.neutralLoadingTint
    }
}
