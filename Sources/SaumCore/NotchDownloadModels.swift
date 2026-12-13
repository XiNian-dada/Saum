import Foundation

public enum DownloadSourceKind: String, Equatable, Sendable {
    case safari, chromium, firefox, generic
}

public enum DownloadPhase: Equatable, Sendable {
    case downloading, completed
}

public struct DownloadEntrySnapshot: Sendable, Equatable {
    public let fileName: String
    public let url: URL
    public let byteSize: Int64
    public let isDirectory: Bool
    public let modifiedAt: Date
    public let safariBytesSoFar: Int64?
    public let safariTotalBytes: Int64?

    public init(fileName: String, url: URL, byteSize: Int64, isDirectory: Bool = false, modifiedAt: Date,
                safariBytesSoFar: Int64? = nil, safariTotalBytes: Int64? = nil) {
        self.fileName = fileName
        self.url = url
        self.byteSize = byteSize
        self.isDirectory = isDirectory
        self.modifiedAt = modifiedAt
        self.safariBytesSoFar = safariBytesSoFar
        self.safariTotalBytes = safariTotalBytes
    }
}

public struct DownloadProgressItem: Identifiable, Equatable, Sendable {
    public let id: String
    public var displayName: String
    public var destinationURL: URL
    public var folderURL: URL
    public var bytesReceived: Int64
    public var totalBytes: Int64?
    public var bytesPerSecond: Double?
    public var phase: DownloadPhase
    public var startedAt: Date
    public var updatedAt: Date
    public var completedAt: Date?
    public var sourceKind: DownloadSourceKind
    public var isPreview: Bool

    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(max(Double(bytesReceived) / Double(totalBytes), 0), 1)
    }
    public var percentInt: Int? { fraction.map { Int(($0 * 100).rounded()) } }
    public var formattedSpeed: String? {
        guard let bytesPerSecond, bytesPerSecond > 0 else { return nil }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file))/s"
    }
    public var formattedSizeSummary: String {
        let received = ByteCountFormatter.string(fromByteCount: bytesReceived, countStyle: .file)
        guard let totalBytes, totalBytes > 0 else { return received }
        return "\(received) / \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))"
    }

    public init(id: String, displayName: String, destinationURL: URL, folderURL: URL, bytesReceived: Int64,
                totalBytes: Int64?, bytesPerSecond: Double?, phase: DownloadPhase, startedAt: Date,
                updatedAt: Date, completedAt: Date? = nil, sourceKind: DownloadSourceKind, isPreview: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.destinationURL = destinationURL
        self.folderURL = folderURL
        self.bytesReceived = bytesReceived
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.phase = phase
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
        self.sourceKind = sourceKind
        self.isPreview = isPreview
    }
}

public struct DownloadDirectoryDiffTracker: Sendable {
    public private(set) var activeItems: [DownloadProgressItem] = []
    public private(set) var newlyCompleted: [DownloadProgressItem] = []
    private var previousBytes: [String: (Int64, Date, Double)] = [:]
    private var startedAt: [String: Date] = [:]
    private var knownOrdinaryFiles: [String: (Int64, Date)] = [:]
    private var initialDestinationState: [String: (Int64, Date)] = [:]

    public init() {}

    public mutating func seed(entries: [DownloadEntrySnapshot], now: Date = .now) {
        activeItems = []
        previousBytes = [:]
        startedAt = [:]
        knownOrdinaryFiles = [:]
        initialDestinationState = [:]
        _ = update(entries: entries, now: now)
        newlyCompleted = []
    }

    @discardableResult
    public mutating func update(entries: [DownloadEntrySnapshot], now: Date = .now) -> [DownloadProgressItem] {
        let byName = Dictionary(entries.map { ($0.fileName, $0) }, uniquingKeysWith: { _, newest in newest })
        var active: [DownloadProgressItem] = []
        var completed: [DownloadProgressItem] = []
        var presentIDs = Set<String>()
        for entry in entries {
            guard let descriptor = Self.descriptor(entry) else { continue }
            let (destinationName, source, safari) = descriptor
            if source == .generic, entry.fileName.lowercased().hasSuffix(".aria2"), byName[destinationName] == nil {
                continue
            }
            let id = destinationName
            presentIDs.insert(id)
            if startedAt[id] == nil, let preexisting = knownOrdinaryFiles[id] {
                initialDestinationState[id] = preexisting
            }
            let destination = entry.url.deletingLastPathComponent().appendingPathComponent(destinationName)
            let received = max(0, safari?.0 ?? (entry.fileName.lowercased().hasSuffix(".aria2")
                ? byName[destinationName]?.byteSize ?? entry.byteSize : entry.byteSize))
            let total = safari?.1
            let prior = previousBytes[id]
            let elapsed = prior.map { now.timeIntervalSince($0.1) } ?? 0
            let instantSpeed = elapsed > 0 ? Double(max(0, received - (prior?.0 ?? received))) / elapsed : nil
            let speed = instantSpeed.map { (prior?.2 ?? $0) * 0.65 + $0 * 0.35 }
            let start = startedAt[id] ?? now
            startedAt[id] = start
            previousBytes[id] = (received, now, speed ?? 0)
            active.append(DownloadProgressItem(id: id, displayName: destinationName, destinationURL: destination,
                folderURL: entry.url.deletingLastPathComponent(), bytesReceived: received, totalBytes: total,
                bytesPerSecond: speed, phase: .downloading, startedAt: start,
                updatedAt: prior?.0 == received ? activeItems.first(where: { $0.id == id })?.updatedAt ?? now : now, sourceKind: source))
        }
        for item in activeItems where !presentIDs.contains(item.id) {
            if let file = byName[item.id], file.byteSize > 0 || file.isDirectory {
                let isUnchangedPreexisting: Bool
                if let initial = initialDestinationState[item.id] {
                    isUnchangedPreexisting = (file.byteSize == initial.0 && file.modifiedAt == initial.1)
                } else {
                    isUnchangedPreexisting = false
                }
                if !isUnchangedPreexisting {
                    var done = item
                    done.bytesReceived = file.byteSize
                    done.phase = .completed
                    done.completedAt = now
                    done.updatedAt = now
                    completed.append(done)
                }
            }
            previousBytes.removeValue(forKey: item.id)
            startedAt.removeValue(forKey: item.id)
            initialDestinationState.removeValue(forKey: item.id)
        }
        knownOrdinaryFiles = Dictionary(
            entries.compactMap { entry in
                guard Self.descriptor(entry) == nil, !presentIDs.contains(entry.fileName) else { return nil }
                return (entry.fileName, (entry.byteSize, entry.modifiedAt))
            },
            uniquingKeysWith: { _, newest in newest }
        )
        activeItems = active.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
        newlyCompleted = completed
        return completed
    }

    private static func descriptor(_ entry: DownloadEntrySnapshot) -> (String, DownloadSourceKind, (Int64, Int64?)?)? {
        let lower = entry.fileName.lowercased()
        if lower.hasSuffix(".download"), entry.isDirectory {
            return (String(entry.fileName.dropLast(9)), .safari,
                    entry.safariBytesSoFar.map { ($0, entry.safariTotalBytes) })
        }
        for (suffix, kind) in [(".crdownload", DownloadSourceKind.chromium), (".part", .firefox), (".partial", .generic)] {
            if lower.hasSuffix(suffix) { return (String(entry.fileName.dropLast(suffix.count)), kind, nil) }
        }
        if lower.hasSuffix(".aria2") { return (String(entry.fileName.dropLast(6)), .generic, nil) }
        return nil
    }
}
