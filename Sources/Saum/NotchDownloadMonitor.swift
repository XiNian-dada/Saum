import AppKit
import Foundation
import SaumCore

@MainActor
final class NotchDownloadMonitor {
    private let queue = DispatchQueue(label: "com.saum.download-monitor", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?
    private var sampleTask: Task<Void, Never>?
    private var tracker = DownloadDirectoryDiffTracker()
    private var directoryURL: URL?
    private var generation = UUID()
    private var seeded = false
    private var scanning = false
    private var scanAgain = false
    var onChange: (([DownloadProgressItem], [DownloadProgressItem]) -> Void)?

    func start() {
        guard source == nil,
              let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        directoryURL = url
        generation = UUID()
        seeded = false
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
            eventMask: [.write, .rename, .extend], queue: queue)
        watcher.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleScan() }
        }
        watcher.setCancelHandler { close(descriptor) }
        source = watcher
        watcher.resume()
        scheduleScan()
    }

    func stop() {
        generation = UUID()
        scanning = false
        scanAgain = false
        debounce?.cancel()
        debounce = nil
        sampleTask?.cancel()
        sampleTask = nil
        source?.cancel()
        source = nil
    }

    private func scheduleScan() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.scan() }
        }
        debounce = work
        queue.asyncAfter(deadline: .now() + .milliseconds(180), execute: work)
    }

    private func scan() {
        guard source != nil, let directoryURL else { return }
        if scanning {
            scanAgain = true
            return
        }
        scanning = true
        let token = generation
        queue.async { [weak self] in
            let entries = Self.readEntries(in: directoryURL)
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.source != nil else { return }
                self.scanning = false
                self.receive(entries)
                if self.scanAgain {
                    self.scanAgain = false
                    self.scan()
                }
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
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .contentModificationDateKey])
            var metadata: [String: Any]?
            if values?.isDirectory == true, url.lastPathComponent.lowercased().hasSuffix(".download"),
               let data = try? Data(contentsOf: url.appendingPathComponent("Info.plist")) {
                metadata = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            }
            return DownloadEntrySnapshot(fileName: url.lastPathComponent, url: url,
                byteSize: Int64(values?.fileSize ?? 0), isDirectory: values?.isDirectory ?? false,
                modifiedAt: values?.contentModificationDate ?? .now,
                safariBytesSoFar: (metadata?["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value,
                safariTotalBytes: (metadata?["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value)
        }
    }
}
