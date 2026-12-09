import AppKit
import Foundation
import SaumCore

@MainActor
final class NotchDownloadMonitor {
    private var source: DispatchSourceFileSystemObject?
    private var debounceTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var sampleTask: Task<Void, Never>?
    private var tracker = DownloadDirectoryDiffTracker()
    private var directoryURL: URL?
    private var generation = UUID()
    private var seeded = false
    private var scanning = false
    private var scanAgain = false
    private var lastProgressBytes: [String: Int64] = [:]
    private var unchangedSampleTicks = 0
    private static let maxUnchangedSampleTicks = 12
    var onChange: (([DownloadProgressItem], [DownloadProgressItem]) -> Void)?

    func start() {
        guard source == nil,
              let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        directoryURL = url
        generation = UUID()
        seeded = false
        lastProgressBytes = [:]
        unchangedSampleTicks = 0
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        // Run the lightweight O_EVTONLY notification source on DispatchQueue.main so Swift 6
        // MainActor-isolated handlers never trip executor assertions; directory reads run detached off-main.
        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .extend],
            queue: .main
        )
        watcher.setEventHandler { [weak self] in
            self?.scheduleScan()
        }
        watcher.setCancelHandler {
            close(descriptor)
        }
        source = watcher
        watcher.resume()
        scheduleScan()
    }

    func stop() {
        generation = UUID()
        scanning = false
        scanAgain = false
        lastProgressBytes = [:]
        unchangedSampleTicks = 0
        debounceTask?.cancel()
        debounceTask = nil
        scanTask?.cancel()
        scanTask = nil
        sampleTask?.cancel()
        sampleTask = nil
        source?.cancel()
        source = nil
    }

    private func scheduleScan() {
        debounceTask?.cancel()
        let token = generation
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.generation == token, self.source != nil else { return }
            self.scan()
        }
    }

    private func scan() {
        guard source != nil, let directoryURL else { return }
        if scanning {
            scanAgain = true
            return
        }
        scanning = true
        let token = generation
        scanTask = Task { [weak self] in
            let entries = await Task.detached(priority: .utility) {
                Self.readEntries(in: directoryURL)
            }.value
            guard !Task.isCancelled, let self, self.generation == token, self.source != nil else { return }
            self.scanning = false
            self.receive(entries)
            if self.scanAgain {
                self.scanAgain = false
                self.scan()
            }
        }
    }

    private func receive(_ entries: [DownloadEntrySnapshot]) {
        let completed: [DownloadProgressItem]
        if !seeded {
            tracker.seed(entries: entries)
            seeded = true
            completed = []
        } else {
            completed = tracker.update(entries: entries)
        }
        onChange?(tracker.activeItems, completed)
        guard !tracker.activeItems.isEmpty else {
            lastProgressBytes = [:]
            unchangedSampleTicks = 0
            sampleTask?.cancel()
            sampleTask = nil
            return
        }
        let snapshot = Dictionary(uniqueKeysWithValues: tracker.activeItems.map { ($0.id, $0.bytesReceived) })
        if snapshot == lastProgressBytes {
            unchangedSampleTicks += 1
        } else {
            lastProgressBytes = snapshot
            unchangedSampleTicks = 0
        }
        // Stop periodic sampling for paused/abandoned partial downloads; O_EVTONLY directory events wake it on resume.
        if unchangedSampleTicks >= Self.maxUnchangedSampleTicks {
            sampleTask?.cancel()
            sampleTask = nil
            return
        }
        guard sampleTask == nil else { return }
        sampleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
                self?.scan()
            }
        }
    }

    nonisolated private static func readEntries(in directory: URL) -> [DownloadEntrySnapshot] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .contentModificationDateKey])
            var metadata: [String: Any]?
            if values?.isDirectory == true, url.lastPathComponent.lowercased().hasSuffix(".download"),
               let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")) {
                metadata = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            }
            return DownloadEntrySnapshot(
                fileName: url.lastPathComponent,
                url: url,
                byteSize: Int64(values?.fileSize ?? 0),
                isDirectory: values?.isDirectory ?? false,
                modifiedAt: values?.contentModificationDate ?? .now,
                safariBytesSoFar: (metadata?["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value,
                safariTotalBytes: (metadata?["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value
            )
        }
    }
}
