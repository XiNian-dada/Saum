import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import SaumCore
import UniformTypeIdentifiers

/// Architecture: samples bounded video frames and atomically promotes a completed temporary GIF.
/// Troubleshooting: cancellation removes the temporary file and destination names are collision-free.
enum RecordingGIFExporter {
    static func exportGIF(from sourceURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw RecordingGIFExportError.missingVideoTrack }

        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let orientedSize = CGSize(width: abs(transformedRect.width), height: abs(transformedRect.height))
        let durationSeconds = CMTimeGetSeconds(duration)
        guard let plan = GIFExportPolicy.plan(durationSeconds: durationSeconds, naturalSize: orientedSize) else {
            throw RecordingGIFExportError.invalidVideo
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = plan.outputPixelSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)

        let fileManager = FileManager.default
        let sourceDirectory = sourceURL.deletingLastPathComponent()
        let temporaryDirectory = fileManager.isWritableFile(atPath: sourceDirectory.path)
            ? sourceDirectory : fileManager.temporaryDirectory
        let outputBaseURL = temporaryDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        let temporaryURL = temporaryDirectory.appendingPathComponent(".Saum-\(UUID().uuidString).gif")
        defer { try? fileManager.removeItem(at: temporaryURL) }

        guard let destination = CGImageDestinationCreateWithURL(
            temporaryURL as CFURL,
            UTType.gif.identifier as CFString,
            plan.frameTimestamps.count,
            nil
        ) else { throw RecordingGIFExportError.destinationUnavailable }

        let globalProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(destination, globalProperties)
        let delay = plan.frameDelaySeconds as NSNumber
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: delay,
                kCGImagePropertyGIFDelayTime: delay
            ]
        ] as CFDictionary
        var addedFrames = 0
        for timestamp in plan.frameTimestamps {
            try Task.checkCancellation()
            let time = CMTime(seconds: timestamp, preferredTimescale: 600)
            do {
                var decodedImage: CGImage? = try await generator.image(at: time).image
                let compactImage = autoreleasepool {
                    decodedImage.flatMap { compactFrame($0, maximumSize: plan.outputPixelSize) }
                }
                decodedImage = nil
                let wasAdded = autoreleasepool {
                    guard let compactImage else { return false }
                    CGImageDestinationAddImage(destination, compactImage, frameProperties)
                    return true
                }
                guard wasAdded else { throw RecordingGIFExportError.invalidVideo }
                addedFrames += 1
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if addedFrames == 0 { throw error }
            }
        }
        guard addedFrames > 0 else { throw RecordingGIFExportError.invalidVideo }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(destination) else { throw RecordingGIFExportError.finalizationFailed }
        let finalURL = GIFExportPolicy.collisionFreeGIFDestination(for: outputBaseURL) {
            fileManager.fileExists(atPath: $0.path)
        }
        try fileManager.moveItem(at: temporaryURL, to: finalURL)
        return finalURL
    }

    private static func compactFrame(_ image: CGImage, maximumSize: CGSize) -> CGImage? {
        let scale = min(
            1,
            CGFloat(maximumSize.width) / CGFloat(image.width),
            CGFloat(maximumSize.height) / CGFloat(image.height)
        )
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

private enum RecordingGIFExportError: Error {
    case missingVideoTrack
    case invalidVideo
    case destinationUnavailable
    case finalizationFailed
}
