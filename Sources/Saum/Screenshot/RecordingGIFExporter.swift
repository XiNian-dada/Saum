import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import SaumCore
import UniformTypeIdentifiers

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
                let image = try await generator.image(at: time).image
                autoreleasepool {
                    CGImageDestinationAddImage(destination, image, frameProperties)
                }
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
}

private enum RecordingGIFExportError: Error {
    case missingVideoTrack
    case invalidVideo
    case destinationUnavailable
    case finalizationFailed
}
