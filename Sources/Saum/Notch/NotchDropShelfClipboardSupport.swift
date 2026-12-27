import AppKit
import Foundation
import ImageIO
import SaumCore
import UniformTypeIdentifiers
import os

/// Architecture: Owns clipboard image normalization and temporary Drop Shelf staging primitives.
/// Geometry invariant: Prepared thumbnails fit the existing Drop Shelf tiles.
/// Lifecycle invariant: Work registry entries are cancelled by controller owner and staged files are disposable.
/// Troubleshooting: Check payload format, size bounds, staging collisions, and task ownership in that order.

enum DropShelfWorkKind: Equatable, Sendable {
    case fileMetadata
    case clipboardImage
    case smallClipboardImage
    case screenshotImage

    var isImagePaste: Bool { self == .clipboardImage || self == .smallClipboardImage }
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
    private static var thumbnailRequests: [ObjectIdentifier: [UUID: DropShelfThumbnailRequest]] = [:]

    static func register(_ task: Task<Void, Never>, id: UUID, owner: ObjectIdentifier, kind: DropShelfWorkKind) {
        if kind.isImagePaste {
            cancel(owner: owner, kind: .clipboardImage)
            cancel(owner: owner, kind: .smallClipboardImage)
        }
        entries[id] = (owner, kind, task)
    }

    static func cancel(owner: ObjectIdentifier, kind: DropShelfWorkKind? = nil) {
        let ids = entries.compactMap { id, entry in
            entry.owner == owner && (kind == nil || entry.kind == kind) ? id : nil
        }
        for id in ids { entries.removeValue(forKey: id)?.task.cancel() }
    }

    static func remove(_ id: UUID) { entries.removeValue(forKey: id) }

    static func pendingImagePasteTasks(owner: ObjectIdentifier) -> [Task<Void, Never>] {
        entries.values.compactMap { entry in
            entry.owner == owner && entry.kind.isImagePaste ? entry.task : nil
        }
    }

    static func thumbnailRequest(for id: UUID, owner: ObjectIdentifier) -> DropShelfThumbnailRequest? {
        thumbnailRequests[owner]?[id]
    }

    static func setThumbnailRequest(_ request: DropShelfThumbnailRequest?, for id: UUID, owner: ObjectIdentifier) {
        thumbnailRequests[owner, default: [:]][id] = request
        if thumbnailRequests[owner]?.isEmpty == true { thumbnailRequests[owner] = nil }
    }

    static func clearThumbnailRequests(owner: ObjectIdentifier) {
        thumbnailRequests[owner] = nil
    }
}

struct DropShelfThumbnailRequest: Equatable, Sendable {
    let url: URL
    let token = UUID()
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
    let thumbnail: CGImage
    let fileName: String
    let url: URL
    let contentHash: String
    let createdAt: Date
}

func isValidClipboardImageSize(_ data: Data) -> Bool {
    (NotchDropClipboardPlanner.minClipboardImageBytes...NotchDropClipboardPlanner.maxClipboardImageBytes).contains(data.count)
}

enum DropShelfClipboardStaging {
    static let byteLimit = 256 * 1024 * 1024
    private static let pendingPaths = OSAllocatedUnfairLock(initialState: Set<String>())

    static func write(_ data: Data, directory: URL, primaryName: String, collisionName: String) -> URL? {
        pendingPaths.withLock { pending in
            do {
                guard !Task.isCancelled, data.count <= byteLimit else { return nil }
                let fm = FileManager.default
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
                let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
                var remaining = byteLimit - data.count
                for file in files {
                    let values = try file.resourceValues(forKeys: keys)
                    guard values.isRegularFile == true else { continue }
                    guard let size = values.fileSize else { return nil }
                    remaining -= size
                    guard remaining >= 0 else { return nil }
                }
                var url = directory.appendingPathComponent(primaryName, isDirectory: false)
                if fm.fileExists(atPath: url.path) { url = directory.appendingPathComponent(collisionName, isDirectory: false) }
                if fm.fileExists(atPath: url.path) {
                    let suffix = "_\(UUID().uuidString)"
                    url = directory.appendingPathComponent(url.deletingPathExtension().lastPathComponent + suffix, isDirectory: false)
                        .appendingPathExtension((collisionName as NSString).pathExtension)
                }
                try data.write(to: url, options: .atomic)
                pending.insert(url.standardizedFileURL.path)
                return url
            } catch {
                return nil
            }
        }
    }

    static func finish(_ url: URL, keep: Bool) {
        pendingPaths.withLock { pending in
            guard pending.remove(url.standardizedFileURL.path) != nil else { return }
            if !keep { try? FileManager.default.removeItem(at: url) }
        }
    }

    static func staleFiles(in directory: URL, before cutoff: Date) -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        return (files ?? []).filter { isStale($0, before: cutoff) }
    }

    static func removeIfStale(_ url: URL, before cutoff: Date) {
        // A scan can see the published name before ownership moves from the writer to the shelf.
        _ = pendingPaths.withLockIfAvailable { pending in
            let freshURL = URL(fileURLWithPath: url.path)
            guard !pending.contains(freshURL.standardizedFileURL.path), isStale(freshURL, before: cutoff) else { return }
            try? FileManager.default.removeItem(at: freshURL)
        }
    }

    private static func isStale(_ url: URL, before cutoff: Date) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
              values.isRegularFile == true, let modified = values.contentModificationDate else { return false }
        return modified < cutoff
    }
}

private func clipboardPNGData(_ image: CGImage) -> Data? {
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
          CGImageSourceGetCount(source) > 0 else { return nil }
    let data: Data
    let outputFormat: NotchDropClipboardPlanner.ImageFormat
    switch raw.format {
    case .encoded(let format):
        data = raw.data
        outputFormat = format
    case .tiff:
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let converted = clipboardPNGData(image) else { return nil }
        data = converted
        outputFormat = .png
    }
    guard !Task.isCancelled, isValidClipboardImageSize(data), let thumbnail = dropShelfThumbnail(from: source) else { return nil }
    let hash = NotchDropClipboardPlanner.contentFingerprint(for: data)
    let fileName = NotchDropClipboardPlanner.suggestedFileName(format: outputFormat, at: now, language: language)
    let collisionName = NotchDropClipboardPlanner.suggestedFileName(
        format: outputFormat, at: now, language: language, collisionSuffix: String(hash.prefix(6))
    )
    guard !Task.isCancelled,
          let url = DropShelfClipboardStaging.write(data, directory: stagingDirectory, primaryName: fileName, collisionName: collisionName) else { return nil }
    return PreparedClipboardImage(
        fileSizeBytes: Int64(data.count), thumbnail: thumbnail, fileName: url.lastPathComponent,
        url: url, contentHash: hash, createdAt: now
    )
}

func prepareDropShelfScreenshot(
    _ data: Data, stagingDirectory: URL, fileName: String, now: Date
) -> PreparedClipboardImage? {
    guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let preview = dropShelfThumbnail(from: source),
          let thumbnail = makeSquareThumbnail(from: preview, pixelSide: 136) else { return nil }
    let hash = NotchDropClipboardPlanner.contentFingerprint(for: data)
    let url = URL(fileURLWithPath: fileName)
    let collisionName = "\(url.deletingPathExtension().lastPathComponent)_\(hash.prefix(6)).png"
    guard let staged = DropShelfClipboardStaging.write(data, directory: stagingDirectory, primaryName: fileName, collisionName: collisionName) else { return nil }
    return PreparedClipboardImage(fileSizeBytes: Int64(data.count), thumbnail: thumbnail, fileName: staged.lastPathComponent,
                                  url: staged, contentHash: hash, createdAt: now)
}

private func dropShelfThumbnail(from source: CGImageSource) -> CGImage? {
    CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 136,
        kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary)
}

func makeDropShelfItem(_ url: URL, requireExisting: Bool) -> NotchDropItem? {
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedNameKey])
    guard !requireExisting || values != nil else { return nil }
    return NotchDropItem(
        url: url, fileName: values?.localizedName ?? url.lastPathComponent,
        isDirectory: values?.isDirectory ?? false, fileSizeBytes: values?.fileSize.map(Int64.init)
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
