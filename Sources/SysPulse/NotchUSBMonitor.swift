import AppKit
import DiskArbitration
import IOKit
import SysPulseCore

/// Matches physical USB devices and joins Finder mount notifications by IORegistry entry ID.
@MainActor
final class NotchUSBMonitor {
    var onConnect: ((USBConnectionNotice, Bool) -> Void)?
    var onDisconnect: ((UInt64) -> Void)?

    private var port: IONotificationPortRef?
    private var arrivals: io_iterator_t = 0
    private var removals: io_iterator_t = 0
    private var mountObserver: NSObjectProtocol?
    private var diskSession: DASession?
    private var connections = USBConnections()
    private var pending: [UInt64: Task<Void, Never>] = [:]

    func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let callback: IOServiceMatchingCallback = { context, iterator in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<NotchUSBMonitor>.fromOpaque(context).takeUnretainedValue().drain(iterator)
            }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("IOUSBHostDevice"),
                                               callback, context, &removals) == KERN_SUCCESS else { stop(); return }
        drain(removals)
        guard IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"),
                                               callback, context, &arrivals) == KERN_SUCCESS else { stop(); return }
        drain(arrivals, existing: true)

        diskSession = DASessionCreate(nil)
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated { self?.volumeMounted(at: url) }
        }
    }

    func stop() {
        guard port != nil else { return }
        if let mountObserver { NSWorkspace.shared.notificationCenter.removeObserver(mountObserver) }
        mountObserver = nil
        if let port { IONotificationPortSetDispatchQueue(port, nil) }
        if arrivals != 0 { IOObjectRelease(arrivals); arrivals = 0 }
        if removals != 0 { IOObjectRelease(removals); removals = 0 }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        diskSession = nil
        for task in pending.values { task.cancel() }
        pending.removeAll()
        connections = USBConnections()
    }

    private func drain(_ iterator: io_iterator_t, existing: Bool = false) {
        guard iterator != 0, iterator == arrivals || iterator == removals else { return }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
            if iterator == removals {
                pending.removeValue(forKey: id)?.cancel()
                connections.detach(id: id)
                onDisconnect?(id)
                continue
            }
            guard Self.isExternal(service) else { continue }
            let name = (Self.property(service, "USB Product Name") as? String
                ?? Self.property(service, "kUSBProductString") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard connections.attach(id: id, name: name, existing: existing) else { continue }
            pending[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self, let notice = connections.announceDevice(id: id) else { return }
                pending[id] = nil
                onConnect?(notice, false)
            }
        }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }

    private static func isExternal(_ device: io_service_t) -> Bool {
        let builtIn = property(device, "Built-In") ?? property(device, "built-in")
        if (builtIn as? NSNumber)?.boolValue == true { return false }
        if let data = builtIn as? Data, data.first == 1 { return false }
        return (property(device, "non-removable") as? String)?.lowercased() != "yes"
    }

    private func volumeMounted(at url: URL) {
        guard let diskSession, let volume = Self.usbVolume(at: url, session: diskSession),
              let result = connections.mount(id: volume.id, name: volume.name) else { return }
        pending.removeValue(forKey: volume.id)?.cancel()
        onConnect?(result.notice, result.renameOnly)
    }

    static func usbVolume(at url: URL, session: DASession) -> USBConnectionNotice? {
        guard let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL),
              let info = DADiskCopyDescription(disk) as? [String: Any],
              info[kDADiskDescriptionDeviceInternalKey as String] as? Bool != true,
              let name = info[kDADiskDescriptionVolumeNameKey as String] as? String, !name.isEmpty else { return nil }
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        var parents: io_iterator_t = 0
        let options = IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)
        guard IORegistryEntryCreateIterator(media, kIOServicePlane, options, &parents) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parents) }
        while case let parent = IOIteratorNext(parents), parent != 0 {
            defer { IOObjectRelease(parent) }
            if IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 {
                var id: UInt64 = 0
                guard isExternal(parent), IORegistryEntryGetRegistryEntryID(parent, &id) == KERN_SUCCESS else { return nil }
                return USBConnectionNotice(id: id, name: name, isVolume: true)
            }
        }
        return nil
    }
}
