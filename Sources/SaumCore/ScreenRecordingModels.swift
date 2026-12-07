import CoreGraphics
import Foundation

public enum ScreenRecordingStatus: String, Sendable, Equatable {
    case idle
    case recording
    case paused
    case finalizing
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
        guard value.isFinite else { return 2 }
        let rounded = value.rounded()
        let bounded = min(max(rounded, 2), CGFloat(Int.max - 1))
        let integer = Int(bounded)
        return integer.isMultiple(of: 2) ? integer : integer + 1
    }

    public static func recommendedVideoBitrate(pixelWidth: Int, pixelHeight: Int, fps: Int = 60) -> Int {
        let pixelRate = Double(max(pixelWidth, 1)) * Double(max(pixelHeight, 1)) * Double(max(fps, 1))
        return Int(min(max(pixelRate * 0.12, 2_000_000), 20_000_000))
    }

    public static func formatElapsed(_ seconds: TimeInterval) -> String {
        let elapsed = seconds.isFinite ? max(Int(min(seconds, Double(Int.max))), 0) : 0
        let hours = elapsed / 3_600
        let minutes = (elapsed % 3_600) / 60
        let remainingSeconds = elapsed % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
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
