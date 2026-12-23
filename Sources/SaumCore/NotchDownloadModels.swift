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
    public let fileIdentifier: UInt64?
    public let safariBytesSoFar: Int64?
    public let safariTotalBytes: Int64?

    public init(fileName: String, url: URL, byteSize: Int64, isDirectory: Bool = false, modifiedAt: Date,
                safariBytesSoFar: Int64? = nil, safariTotalBytes: Int64? = nil, fileIdentifier: UInt64? = nil) {
        self.fileName = fileName
        self.url = url
        self.byteSize = byteSize
        self.isDirectory = isDirectory
        self.modifiedAt = modifiedAt
        self.fileIdentifier = fileIdentifier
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
        guard let bytesPerSecond, bytesPerSecond > 0, bytesPerSecond < Double(Int64.max) else { return nil }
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
    private struct FileVersion: Equatable, Sendable {
        let identifier: UInt64?
        let size: Int64
        let modified: Date

        init(_ entry: DownloadEntrySnapshot) {
            identifier = entry.fileIdentifier
            size = entry.byteSize
            modified = entry.modifiedAt
        }
    }

    private struct Transfer: Sendable {
        let item: DownloadProgressItem
        let marker: String
        let fileIdentifier: UInt64?
        var initialDestination: FileVersion?
        let sampledAt: Date

        var usesCompanion: Bool { marker.lowercased().hasSuffix(".aria2") }
    }

    private var transfers: [String: Transfer] = [:]

    public init() {}

    public var activeFileNames: Set<String> {
        Set(transfers.values.flatMap { [$0.marker, $0.item.displayName] })
    }

    public var activeFilePathGroups: [[String]] {
        transfers.values.sorted { $0.item.id < $1.item.id }.map { [$0.marker, $0.item.displayName] }
    }

    public mutating func seed(entries: [DownloadEntrySnapshot], now: Date = .now) {
        self = Self()
        update(entries: entries, now: now)
    }

    @discardableResult
    public mutating func update(entries: [DownloadEntrySnapshot], now: Date = .now) -> [DownloadProgressItem] {
        let byName = Dictionary(entries.map { ($0.fileName, $0) }, uniquingKeysWith: { _, latest in latest })
        var next: [String: Transfer] = [:]
        for entry in byName.values {
            guard let descriptor = Self.descriptor(entry) else { continue }
            let destination = byName[descriptor.0]
            if let transfer = sampledTransfer(entry, descriptor: descriptor, destination: destination, now: now) {
                next[transfer.item.id] = transfer
            }
        }
        // A single final file can satisfy only one of several simultaneous browser transfers.
        let removed = transfers.values.filter { next[$0.item.id] == nil }
        let byDestination = Dictionary(grouping: removed, by: { $0.item.displayName })
        var completed: [DownloadProgressItem] = []
        for (name, candidates) in byDestination {
            guard let file = byName[name], file.byteSize > 0 || file.isDirectory,
                  !next.values.contains(where: { $0.usesCompanion && $0.item.displayName == name }),
                  var done = Self.completionCandidate(candidates, file: file) else { continue }
            done.bytesReceived = file.byteSize
            done.bytesPerSecond = nil
            done.phase = .completed
            done.completedAt = now
            done.updatedAt = now
            completed.append(done)
            // A later cancellation of a sibling must not claim this same final file.
            for id in next.keys where next[id]?.item.displayName == name {
                next[id]?.initialDestination = FileVersion(file)
            }
        }
        setActive(next)
        newlyCompleted = completed.sorted { $0.id < $1.id }
        return newlyCompleted
    }

    /// Refresh only the tracked paths. A rename or replacement requires a consistent directory snapshot.
    public mutating func sampleActive(entries: [DownloadEntrySnapshot], matchingMarkers: Set<String>? = nil,
                                      now: Date = .now) -> Bool {
        let byName = Dictionary(entries.map { ($0.fileName, $0) }, uniquingKeysWith: { _, latest in latest })
        var next = transfers
        for (id, transfer) in transfers {
            if let matchingMarkers, !matchingMarkers.contains(transfer.marker) { continue }
            guard let entry = byName[transfer.marker], let descriptor = Self.descriptor(entry),
                  let sample = sampledTransfer(entry, descriptor: descriptor, destination: byName[transfer.item.displayName], now: now),
                  sample.item.id == id else { return false }
            next[id] = sample
        }
        setActive(next)
        newlyCompleted = []
        return true
    }

    private mutating func setActive(_ next: [String: Transfer]) {
        transfers = next
        activeItems = next.values.map(\.item).sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }

    private static func completionCandidate(_ candidates: [Transfer], file: DownloadEntrySnapshot) -> DownloadProgressItem? {
        let eligible = candidates.filter { $0.initialDestination != FileVersion(file) }
        if let identifier = file.fileIdentifier, let renamed = eligible.first(where: { $0.fileIdentifier == identifier }) {
            return renamed.item
        }
        // Safari extracts a file from its package. Copy-based downloads may also change inode.
        return eligible.count == 1 ? eligible.first?.item : nil
    }

    private func sampledTransfer(_ entry: DownloadEntrySnapshot, descriptor: (String, DownloadSourceKind, (Int64, Int64?)?),
                                 destination: DownloadEntrySnapshot?, now: Date) -> Transfer? {
        let (name, source, safari) = descriptor
        let companion = entry.fileName.lowercased().hasSuffix(".aria2")
        guard !name.isEmpty, !companion || destination != nil else { return nil }
        // aria2 rewrites its control file. The destination carries the actual transfer identity.
        let identifier = companion ? destination?.fileIdentifier : entry.fileIdentifier
        let id = (identifier.map(String.init) ?? "") + ":" + entry.fileName
        let prior = transfers[id]
        let safariBytes = safari?.0 ?? (source == .safari ? prior?.item.bytesReceived : nil)
        let received = max(0, safariBytes ?? (companion ? destination?.byteSize : nil) ?? entry.byteSize)
        let elapsed = prior.map { now.timeIntervalSince($0.sampledAt) } ?? 0
        var speed = prior?.item.bytesPerSecond
        if let prior, elapsed > 0 {
            let instant = Double(max(0, received - prior.item.bytesReceived)) / elapsed
            let stalled = received == prior.item.bytesReceived && now.timeIntervalSince(prior.item.updatedAt) >= 2
            speed = stalled ? 0 : (speed ?? 0) * 0.65 + instant * 0.35
        }
        let folder = entry.url.deletingLastPathComponent()
        let item = DownloadProgressItem(id: id, displayName: name, destinationURL: folder.appendingPathComponent(name),
            folderURL: folder, bytesReceived: received, totalBytes: safari?.1 ?? prior?.item.totalBytes, bytesPerSecond: speed,
            phase: .downloading, startedAt: prior?.item.startedAt ?? now,
            updatedAt: prior?.item.bytesReceived == received ? prior?.item.updatedAt ?? now : now, sourceKind: source)
        // Capture a destination already present in the same snapshot as its .aria2 marker.
        let baseline = destination.map(FileVersion.init)
        return Transfer(item: item, marker: entry.fileName, fileIdentifier: identifier,
                        initialDestination: prior == nil ? baseline : prior?.initialDestination, sampledAt: now)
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
