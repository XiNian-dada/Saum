import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import SaumCore
import UniformTypeIdentifiers

/// Architecture: samples bounded video frames and atomically promotes a completed temporary GIF.
/// Troubleshooting: cancellation removes the temporary file and destination names are collision-free.
struct RecordingGIFExportResult: Sendable {
    let url: URL
    let wasTrimmedToCap: Bool
}

enum RecordingGIFExporter {
    static func exportGIF(from sourceURL: URL) async throws -> URL {
        let result = try await exportGIFResult(from: sourceURL)
        return result.url
    }

    static func exportGIFResult(from sourceURL: URL) async throws -> RecordingGIFExportResult {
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
        var pendingImage: CGImage?
        var pendingTimestamp = 0.0
        for timestamp in plan.frameTimestamps {
            try Task.checkCancellation()
            let time = CMTime(seconds: timestamp, preferredTimescale: 600)
            do {
                var decodedImage: CGImage? = try await generator.image(at: time).image
                let compactImage = autoreleasepool {
                    decodedImage.flatMap { compactFrame($0, maximumSize: plan.outputPixelSize) }
                }
                decodedImage = nil
                guard let compactImage else { throw RecordingGIFExportError.invalidVideo }
                if let pendingImage {
                    addFrame(pendingImage, delay: plan.encodedDelay(from: pendingTimestamp, until: timestamp), to: destination)
                    pendingTimestamp = timestamp
                }
                // If early samples failed, hold the first usable frame from time zero.
                pendingImage = compactImage
            } catch {
                try Task.checkCancellation()
            }
        }
        guard let pendingImage else { throw RecordingGIFExportError.invalidVideo }
        addFrame(pendingImage, delay: plan.encodedDelay(from: pendingTimestamp, until: nil), to: destination)
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(destination) else { throw RecordingGIFExportError.finalizationFailed }
        let finalURL = GIFExportPolicy.collisionFreeGIFDestination(for: outputBaseURL) {
            fileManager.fileExists(atPath: $0.path)
        }
        try fileManager.moveItem(at: temporaryURL, to: finalURL)
        return RecordingGIFExportResult(url: finalURL, wasTrimmedToCap: plan.wasTrimmedToCap)
    }

    private static func addFrame(_ image: CGImage, delay: Double, to destination: CGImageDestination) {
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: delay as NSNumber,
                kCGImagePropertyGIFDelayTime: delay as NSNumber
            ]
        ] as CFDictionary
        autoreleasepool {
            CGImageDestinationAddImage(destination, image, frameProperties)
        }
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
