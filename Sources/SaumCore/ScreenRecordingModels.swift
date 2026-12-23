import CoreGraphics
import Darwin
import Foundation

/// Architecture: defines recording geometry, filenames, copy policy, and bounded GIF export planning.
/// Invariants: regions clamp to display bounds and encoded dimensions remain positive and even.
/// Troubleshooting: check backing scale and display dimensions when capture regions differ by a pixel.
public enum ScreenRecordingStatus: String, Sendable, Equatable {
    case idle
    case recording
    case paused
    case finalizing

    /// A countdown has no recording to lose. Once capture starts even a short clip can be valuable.
    package var hasUnsavedRecording: Bool { self == .recording || self == .paused }
}

public struct ScreenRecordingRegion: Sendable, Equatable {
    public let displayID: CGDirectDisplayID
    public let displayLocalPointRect: CGRect
    public let globalAppKitRect: CGRect
    public let backingScale: CGFloat

    public init(
        displayID: CGDirectDisplayID,
        displayLocalPointRect: CGRect,
        globalAppKitRect: CGRect,
        backingScale: CGFloat
    ) {
        self.displayID = displayID
        self.displayLocalPointRect = displayLocalPointRect
        self.globalAppKitRect = globalAppKitRect
        self.backingScale = backingScale
    }

    public var evenPixelSize: CGSize {
        CGSize(
            width: CGFloat(ScreenRecordingConfiguration.evenPixelDimension(displayLocalPointRect.width * backingScale)),
            height: CGFloat(ScreenRecordingConfiguration.evenPixelDimension(displayLocalPointRect.height * backingScale))
        )
    }
}

public enum ScreenRecordingConfiguration: Sendable {
    public static func clampedSourceRect(_ rect: CGRect, displaySize: CGSize) -> CGRect {
        let validDisplay = displaySize.width.isFinite && displaySize.height.isFinite
            && displaySize.width > 0 && displaySize.height > 0
        let horizontal = clampedAxis(
            origin: rect.origin.x,
            length: rect.size.width,
            limit: validDisplay ? displaySize.width : .greatestFiniteMagnitude
        )
        let vertical = clampedAxis(
            origin: rect.origin.y,
            length: rect.size.height,
            limit: validDisplay ? displaySize.height : .greatestFiniteMagnitude
        )
        return CGRect(x: horizontal.origin, y: vertical.origin, width: horizontal.length, height: vertical.length)
    }

    private static func clampedAxis(origin: CGFloat, length: CGFloat, limit: CGFloat) -> (origin: CGFloat, length: CGFloat) {
        let minimum = min(2, limit)
        let safeOrigin = origin.isFinite ? origin : 0
        let safeLength = length.isFinite ? max(length, 0) : minimum
        let lowerBound = min(max(safeOrigin, 0), limit)
        let upperBound = min(max(safeOrigin + safeLength, 0), limit)
        let clampedLength = min(max(upperBound - lowerBound, minimum), limit)
        return (min(lowerBound, limit - clampedLength), clampedLength)
    }

    public static func evenPixelDimension(_ value: CGFloat) -> Int {
        // CGFloat(Int.max - 1) rounds up to 2^63 on macOS. Reject unrepresentable sizes.
        guard let integer = Int(exactly: value.rounded()), integer >= 2, integer < Int.max else { return 2 }
        return integer.isMultiple(of: 2) ? integer : integer + 1
    }

    public static func recommendedVideoBitrate(pixelWidth: Int, pixelHeight: Int, fps: Int = 60) -> Int {
        let pixelRate = Double(max(pixelWidth, 1)) * Double(max(pixelHeight, 1)) * Double(max(fps, 1))
        return Int(min(max(pixelRate * 0.12, 2_000_000), 20_000_000))
    }

    public static func formatElapsed(_ seconds: TimeInterval) -> String {
        guard let elapsed = Int(exactly: seconds.rounded(.down)), elapsed > 0 else { return "00:00" }
        let hours = elapsed / 3_600
        let minutes = (elapsed % 3_600) / 60
        let remainingSeconds = elapsed % 60
        if hours > 0 {
            return String(format: "%lld:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }

    public static func defaultFilename(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        formattedFilename(prefix: "Saum_Recording", extension: "mp4", now: now, timeZone: timeZone)
    }

    public static func collisionFreeRecordingFilename(
        defaultFilename: String,
        fileExists: (String) -> Bool
    ) -> String {
        guard fileExists(defaultFilename) else { return defaultFilename }
        let filenameURL = URL(fileURLWithPath: defaultFilename)
        let stem = filenameURL.deletingPathExtension().lastPathComponent
        let fileExtension = filenameURL.pathExtension
        for suffix in 2...999 {
            let candidate = "\(stem)_\(suffix).\(fileExtension)"
            if !fileExists(candidate) { return candidate }
        }
        while true {
            let candidate = "\(stem)_\(UUID().uuidString.prefix(8)).\(fileExtension)"
            if !fileExists(candidate) { return candidate }
        }
    }

    public static func defaultScrollingScreenshotFilename(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        formattedFilename(prefix: "Saum_LongScreenshot", extension: "png", now: now, timeZone: timeZone)
    }

    public static func saveRecordingCopy(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager = .default
    ) throws {
        var sourceStat = stat()
        guard stat(sourceURL.path, &sourceStat) == 0 else {
            let errorCode = errno
            if errorCode == ENOENT {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: sourceURL.path])
            }
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errorCode),
                userInfo: [NSFilePathErrorKey: sourceURL.path]
            )
        }

        let resolvedSource = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedDestination = destinationURL.standardizedFileURL.resolvingSymlinksInPath()
        if resolvedSource == resolvedDestination {
            return
        }

        var destinationStat = stat()
        let destinationExists = stat(destinationURL.path, &destinationStat) == 0
        if destinationExists,
           sourceStat.st_dev == destinationStat.st_dev,
           sourceStat.st_ino == destinationStat.st_ino {
            return
        }

        if destinationExists || fileManager.fileExists(atPath: destinationURL.path) {
            let directory = destinationURL.deletingLastPathComponent()
            let tempURL = directory.appendingPathComponent(
                ".\(destinationURL.lastPathComponent).saum-tmp-\(UUID().uuidString)"
            )
            do {
                try fileManager.copyItem(at: sourceURL, to: tempURL)
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: tempURL)
            } catch {
                try? fileManager.removeItem(at: tempURL)
                throw error
            }
        } else {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        }
    }

    private static func formattedFilename(
        prefix: String,
        extension fileExtension: String,
        now: Date,
        timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "\(prefix)_\(formatter.string(from: now)).\(fileExtension)"
    }
}

public struct GIFExportPlan: Sendable, Equatable {
    public let outputPixelSize: CGSize
    public let frameTimestamps: [Double]
    public let frameDelaySeconds: Double
    public let wasTrimmedToCap: Bool

    public init(
        outputPixelSize: CGSize,
        frameTimestamps: [Double],
        frameDelaySeconds: Double,
        wasTrimmedToCap: Bool
    ) {
        self.outputPixelSize = outputPixelSize
        self.frameTimestamps = frameTimestamps
        self.frameDelaySeconds = frameDelaySeconds
        self.wasTrimmedToCap = wasTrimmedToCap
    }
}

public enum GIFExportPolicy {
    public static let maxDimension = 960
    public static let targetFPS = 12
    public static let maxFrames = 240
    public static let maxDurationSeconds = 20.0

    public static func isSupportedVideoExtension(_ fileExtension: String) -> Bool {
        ["mp4", "mov", "m4v"].contains(fileExtension.lowercased())
    }

    public static func plan(
        durationSeconds: Double,
        naturalSize: CGSize,
        maxDimension: Int = maxDimension,
        targetFPS: Int = targetFPS,
        maxFrames: Int = maxFrames
    ) -> GIFExportPlan? {
        guard durationSeconds.isFinite, durationSeconds > 0,
              naturalSize.width.isFinite, naturalSize.height.isFinite,
              naturalSize.width >= 2, naturalSize.height >= 2,
              maxDimension >= 2, targetFPS > 0, maxFrames > 0 else { return nil }

        let dimensionScale = min(1, Double(maxDimension) / Double(max(naturalSize.width, naturalSize.height)))
        let width = evenDimension(Double(naturalSize.width) * dimensionScale)
        let height = evenDimension(Double(naturalSize.height) * dimensionScale)
        guard width >= 2, height >= 2 else { return nil }

        let boundedDuration = min(durationSeconds, maxDurationSeconds)
        // Apply the export budget before converting to Int or allocating timestamps.
        let requestedFrames = max(1, ceil(boundedDuration * Double(targetFPS)))
        let frameLimit = min(maxFrames, Self.maxFrames)
        let frameCount = Int(min(requestedFrames, Double(frameLimit)))
        let frameDelay = 1 / Double(targetFPS)
        let timestamps = (0..<frameCount).map { Double($0) * frameDelay }
        return GIFExportPlan(
            outputPixelSize: CGSize(width: width, height: height),
            frameTimestamps: timestamps,
            frameDelaySeconds: frameDelay,
            wasTrimmedToCap: durationSeconds > boundedDuration || requestedFrames > Double(frameLimit)
        )
    }

    public static func collisionFreeGIFDestination(for sourceURL: URL, fileExists: (URL) -> Bool) -> URL {
        let directory = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let first = directory.appendingPathComponent(stem).appendingPathExtension("gif")
        guard fileExists(first) else { return first }
        var suffix = 2
        while true {
            let candidate = directory.appendingPathComponent("\(stem)_\(suffix)").appendingPathExtension("gif")
            if !fileExists(candidate) { return candidate }
            suffix += 1
        }
    }

    private static func evenDimension(_ value: Double) -> Int {
        guard let integer = Int(exactly: max(value.rounded(.down), 2)) else { return 0 }
        return integer.isMultiple(of: 2) ? integer : integer - 1
    }
}
