import Foundation
import SaumCore

@MainActor
final class NotchDownloadMonitor {
    private var source: DispatchSourceFileSystemObject?
    private var debounceTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var sampleTask: Task<Void, Never>?
    private var fallbackTask: Task<Void, Never>?
    private var scanner: DownloadDirectoryScanner?
    private var directoryChanged = false
    private var uncoveredPollPending = false
    private var retries = 0
    private static let fallbackSamplingInterval: Duration = .seconds(5)
    var onChange: (([DownloadProgressItem], [DownloadProgressItem]) -> Void)?

    func start() {
        guard source == nil,
              let directory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .extend],
            queue: .main
        )
        watcher.setEventHandler { [weak self] in self?.scheduleScan() }
        watcher.setCancelHandler { close(descriptor) }
        scanner = DownloadDirectoryScanner(directory: directory) { [weak self] in
            self?.scan(directoryChanged: false)
        }
        source = watcher
        watcher.resume()
        scan(directoryChanged: true)
    }

    func stop() {
        directoryChanged = false
        uncoveredPollPending = false
        retries = 0
        debounceTask?.cancel()
        debounceTask = nil
        scanTask?.cancel()
        scanTask = nil
        sampleTask?.cancel()
        sampleTask = nil
        fallbackTask?.cancel()
        fallbackTask = nil
        source?.cancel()
        source = nil
        scanner = nil
    }

    private func scheduleScan() {
        guard debounceTask == nil else { return }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            debounceTask = nil
            scan(directoryChanged: true)
        }
    }

    private func scan(directoryChanged: Bool) {
        guard let scanner else { return }
        guard scanTask == nil else {
            self.directoryChanged = true
            uncoveredPollPending = false
            return
        }
        sampleTask?.cancel()
        sampleTask = nil
        fallbackTask?.cancel()
        fallbackTask = nil
        uncoveredPollPending = false
        launchScan(scanner: scanner, directoryChanged: directoryChanged, uncoveredOnly: false)
    }

    private func pollUncoveredPaths() {
        guard let scanner else { return }
        fallbackTask = nil
        guard scanTask == nil else {
            uncoveredPollPending = true
            return
        }
        launchScan(scanner: scanner, directoryChanged: false, uncoveredOnly: true)
    }

    private func launchScan(scanner: DownloadDirectoryScanner, directoryChanged: Bool, uncoveredOnly: Bool) {
        scanTask = Task(priority: .utility) { [weak self] in
            let result = uncoveredOnly ? await scanner.pollUncoveredPaths() : await scanner.scan(directoryChanged: directoryChanged)
            guard !Task.isCancelled, let self, self.scanner === scanner else { return }
            scanTask = nil
            if let result {
                retries = 0
                if result.needsSampling {
                    sampleTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(800))
                        guard !Task.isCancelled else { return }
                        self?.scan(directoryChanged: false)
                    }
                } else if result.needsFallbackSampling {
                    fallbackTask = Task { [weak self] in
                        try? await Task.sleep(for: Self.fallbackSamplingInterval)
                        guard !Task.isCancelled else { return }
                        self?.pollUncoveredPaths()
                    }
                }
                if result.changed { onChange?(result.active, result.completed) }
            } else if retries < 3 {
                retries += 1
                scheduleScan()
            }
            if self.directoryChanged {
                self.directoryChanged = false
                scan(directoryChanged: true)
            } else if self.uncoveredPollPending {
                self.uncoveredPollPending = false
                pollUncoveredPaths()
            }
        }
    }
}

private actor DownloadDirectoryScanner {
    struct Result: Sendable {
        let active: [DownloadProgressItem]
        let completed: [DownloadProgressItem]
        let needsSampling: Bool
        let needsFallbackSampling: Bool
        let changed: Bool
    }

    private let directory: URL
    private let onResume: @MainActor @Sendable () -> Void
    private let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey, .contentModificationDateKey, .fileIdentifierKey]
    private var tracker = DownloadDirectoryDiffTracker()
    private var unchangedSampleTicks = 0
    private var pausedFiles: [DispatchSourceFileSystemObject] = []
    private var uncoveredGroups: [[String]] = []
    private var uncoveredGroupOffset = 0
    private static let maxPausedFileHandles = 64
    private static let maxFallbackGroupsPerPoll = 32

    init(directory: URL, onResume: @escaping @MainActor @Sendable () -> Void) {
        self.directory = directory
        self.onResume = onResume
    }

    func scan(directoryChanged: Bool) -> Result? {
        let previous = tracker.activeItems
        if directoryChanged || !sampleActive() {
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { return nil }
            let entries = urls.compactMap(readEntry)
            // Do not infer cancellation from an incomplete snapshot during a rename.
            guard entries.count == urls.count else { return nil }
            tracker.update(entries: entries)
        }
        let active = tracker.activeItems
        let advancing = !active.elementsEqual(previous) { $0.id == $1.id && $0.bytesReceived == $1.bytesReceived }
        if advancing || active.isEmpty || !pausedFiles.isEmpty {
            unchangedSampleTicks = 0
        } else if !directoryChanged {
            unchangedSampleTicks += 1
        }
        pausedFiles.forEach { $0.cancel() }
        pausedFiles.removeAll()
        // Once a transfer stalls, watch its contents: resuming a write need not change the parent directory.
        let paused = unchangedSampleTicks >= 12
        if paused { watchPausedFiles() }
        return Result(active: active, completed: tracker.newlyCompleted, needsSampling: !active.isEmpty && !paused,
                      needsFallbackSampling: paused && !uncoveredGroups.isEmpty,
                      changed: previous != active || !tracker.newlyCompleted.isEmpty)
    }

    func pollUncoveredPaths() -> Result? {
        guard !uncoveredGroups.isEmpty else { return nil }
        let count = min(Self.maxFallbackGroupsPerPoll, uncoveredGroups.count)
        let groups = (0..<count).map { uncoveredGroups[(uncoveredGroupOffset + $0) % uncoveredGroups.count] }
        uncoveredGroupOffset = (uncoveredGroupOffset + count) % uncoveredGroups.count
        let paths = Set(groups.flatMap { $0 })
        let previous = tracker.activeItems
        let entries = paths.compactMap { name in readEntry(directory.appendingPathComponent(name, isDirectory: false)) }
        let markers = Set(groups.compactMap(\.first))
        guard tracker.sampleActive(entries: entries, matchingMarkers: markers) else {
            return scan(directoryChanged: true)
        }
        let active = tracker.activeItems
        let advancing = !active.elementsEqual(previous) { $0.id == $1.id && $0.bytesReceived == $1.bytesReceived }
        if advancing {
            unchangedSampleTicks = 0
            cancelPausedFileWatchers()
        }
        let paused = unchangedSampleTicks >= 12
        return Result(active: active, completed: tracker.newlyCompleted, needsSampling: !active.isEmpty && !paused,
                      needsFallbackSampling: paused && !uncoveredGroups.isEmpty,
                      changed: previous != active || !tracker.newlyCompleted.isEmpty)
    }

    private func sampleActive() -> Bool {
        let entries = tracker.activeFileNames.compactMap { name in
            readEntry(directory.appendingPathComponent(name, isDirectory: false))
        }
        return tracker.sampleActive(entries: entries)
    }

    private func watchPausedFiles() {
        let groups = tracker.activeFilePathGroups
        let names = Set(groups.flatMap { $0 }).sorted()
        var existing = Set<String>()
        var covered = Set<String>()
        for name in names {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            guard readEntry(url) != nil else { continue }
            existing.insert(name)
            guard pausedFiles.count < Self.maxPausedFileHandles else { continue }
            let descriptor = open(url.path, O_EVTONLY | O_NOFOLLOW)
            guard descriptor >= 0 else { continue }
            let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .extend, .rename, .delete], queue: .main)
            watcher.setEventHandler { [onResume] in Task { @MainActor in onResume() } }
            watcher.setCancelHandler { close(descriptor) }
            pausedFiles.append(watcher)
            watcher.resume()
            covered.insert(name)
        }
        uncoveredGroups = groups.filter { group in
            let existingPaths = group.filter { existing.contains($0) }
            return !existingPaths.isEmpty && existingPaths.contains { !covered.contains($0) }
        }
        uncoveredGroupOffset %= max(uncoveredGroups.count, 1)
    }

    private func cancelPausedFileWatchers() {
        pausedFiles.forEach { $0.cancel() }
        pausedFiles.removeAll()
        uncoveredGroups.removeAll()
        uncoveredGroupOffset = 0
    }

    private func readEntry(_ url: URL) -> DownloadEntrySnapshot? {
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        var metadata: [String: Any]?
        if values.isDirectory == true, url.lastPathComponent.lowercased().hasSuffix(".download"),
           let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")) {
            metadata = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        }
        return DownloadEntrySnapshot(
            fileName: url.lastPathComponent,
            url: url,
            byteSize: Int64(values.fileSize ?? 0),
            isDirectory: values.isDirectory ?? false,
            modifiedAt: values.contentModificationDate ?? .distantPast,
            safariBytesSoFar: (metadata?["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value,
            safariTotalBytes: (metadata?["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value,
            fileIdentifier: values.fileIdentifier
        )
    }
}
