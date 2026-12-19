import AppKit
import Foundation
import ImageIO
import SaumCore
import UniformTypeIdentifiers

/// Architecture: Owns clipboard image normalization and temporary Drop Shelf staging primitives.
/// Geometry invariant: Thumbnail pixels are generated before the item enters the animated shelf.
/// Lifecycle invariant: Work registry entries are cancelled by controller owner and staged files are disposable.
/// Troubleshooting: Check payload format, size bounds, staging collisions, and task ownership in that order.

enum DropShelfWorkKind: Equatable {
    case fileMetadata
    case clipboardImage
}

@MainActor
enum DropShelfDateFormatting {
    private static let screenshot = DateFormatter()

    static func screenshotTimestamp(_ date: Date) -> String {
        screenshot.locale = Locale(identifier: "en_US_POSIX")
        screenshot.timeZone = .current
        screenshot.dateFormat = "HH-mm-ss"
        return screenshot.string(from: date)
    }
}

@MainActor
enum DropShelfWorkRegistry {
    private static var entries: [UUID: (owner: ObjectIdentifier, kind: DropShelfWorkKind, task: Task<Void, Never>)] = [:]

    static func register(_ task: Task<Void, Never>, id: UUID, owner: ObjectIdentifier, kind: DropShelfWorkKind) {
        if kind == .clipboardImage { cancel(owner: owner, kind: .clipboardImage) }
        entries[id] = (owner, kind, task)
    }

    static func cancel(owner: ObjectIdentifier, kind: DropShelfWorkKind? = nil) {
        let ids = entries.compactMap { id, entry in
            entry.owner == owner && (kind == nil || entry.kind == kind) ? id : nil
        }
        for id in ids { entries.removeValue(forKey: id)?.task.cancel() }
    }

    static func remove(_ id: UUID) { entries.removeValue(forKey: id) }
}

enum RawClipboardImageFormat: Sendable {
    case encoded(NotchDropClipboardPlanner.ImageFormat)
    case tiff
}

struct RawClipboardImage: Sendable {
    let data: Data
    let format: RawClipboardImageFormat
}

struct PreparedClipboardImage: Sendable {
    let fileSizeBytes: Int64
    let thumbnailData: Data
    let fileName: String
    let url: URL
    let contentHash: String
    let createdAt: Date
}

func isValidClipboardImageSize(_ data: Data) -> Bool {
    (NotchDropClipboardPlanner.minClipboardImageBytes...NotchDropClipboardPlanner.maxClipboardImageBytes).contains(data.count)
}

func writeStagedFile(_ data: Data, directory: URL, primaryName: String, collisionName: String) -> (name: String, url: URL)? {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let primaryURL = directory.appendingPathComponent(primaryName)
        let name = FileManager.default.fileExists(atPath: primaryURL.path) ? collisionName : primaryName
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try data.write(to: url, options: .atomic)
        return (name, url)
    } catch {
        return nil
    }
}

func clipboardPNGData(_ image: CGImage) -> Data? {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
}

func prepareClipboardImage(
    _ raw: RawClipboardImage, stagingDirectory: URL, language: AppLanguage, now: Date
) -> PreparedClipboardImage? {
    guard !Task.isCancelled, isValidClipboardImageSize(raw.data),
          let source = CGImageSourceCreateWithData(raw.data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil), !Task.isCancelled else { return nil }
    let data: Data
    let outputFormat: NotchDropClipboardPlanner.ImageFormat
    switch raw.format {
    case .encoded(let format):
        data = raw.data
        outputFormat = format
    case .tiff:
        guard let converted = clipboardPNGData(image) else { return nil }
        data = converted
        outputFormat = .png
    }
    guard !Task.isCancelled, isValidClipboardImageSize(data),
          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceThumbnailMaxPixelSize: 136,
              kCGImageSourceShouldCacheImmediately: true
          ] as CFDictionary),
          let thumbnailOutput = clipboardPNGData(thumbnail), !Task.isCancelled else { return nil }
    let hash = NotchDropClipboardPlanner.contentFingerprint(for: data)
    let fileName = NotchDropClipboardPlanner.suggestedFileName(format: outputFormat, at: now, language: language)
    let collisionName = NotchDropClipboardPlanner.suggestedFileName(
        format: outputFormat, at: now, language: language, collisionSuffix: String(hash.prefix(6))
    )
    guard !Task.isCancelled,
          let stagedFile = writeStagedFile(data, directory: stagingDirectory, primaryName: fileName, collisionName: collisionName) else { return nil }
    return PreparedClipboardImage(
        fileSizeBytes: Int64(data.count), thumbnailData: thumbnailOutput, fileName: stagedFile.name,
        url: stagedFile.url, contentHash: hash, createdAt: now
    )
}

func makeDropShelfItem(_ url: URL, requireExisting: Bool) -> NotchDropItem? {
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedNameKey])
    guard !requireExisting || values != nil else { return nil }
    return NotchDropItem(
        url: url, fileName: values?.localizedName ?? url.lastPathComponent,
        isDirectory: values?.isDirectory ?? false, fileSizeBytes: values?.fileSize.map(Int64.init)
    )
}

func isManagedDropShelfFile(_ url: URL, in directory: URL) -> Bool {
    NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
        url: url, stagingDirectory: directory, isManagedTempFile: true
    )
}

func shouldDeleteManagedDropShelfItem(
    _ item: NotchDropItem, stagingDirectory: URL, protectedPaths: Set<String>
) -> Bool {
    !protectedPaths.contains(item.canonicalPath)
        && NotchDropClipboardPlanner.shouldDeleteManagedTempFile(
            url: item.url, stagingDirectory: stagingDirectory, isManagedTempFile: item.isManagedTempFile
        )
}
