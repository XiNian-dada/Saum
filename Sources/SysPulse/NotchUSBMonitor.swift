import DiskArbitration
import Foundation
import IOKit
import OSLog
import SysPulseCore

@MainActor
final class NotchUSBMonitor {
    static let log = Logger(subsystem: "com.bernard.SysPulse", category: "USB")
    var onNotice: ((USBConnectionNotice) -> Void)?
    var onUnmount: ((UInt64) -> Void)?

    private var started = false
    private var port: IONotificationPortRef?
    private var arrivals: io_iterator_t = 0
    private var removals: io_iterator_t = 0
    private var diskSession: DASession?
    private var connections = USBConnections()
    private var pending: [UInt64: Task<Void, Never>] = [:]

    func start() {
        guard !started else { return }
        started = true
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            self.port = port
            IONotificationPortSetDispatchQueue(port, .main)
            let removal = IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("IOUSBHostDevice"), { context, iterator in
                guard let context else { return }
                MainActor.assumeIsolated { Unmanaged<NotchUSBMonitor>.fromOpaque(context).takeUnretainedValue().drain(iterator, removed: true) }
            }, context, &removals)
            if removal == KERN_SUCCESS { drain(removals, removed: true) }

            let arrival = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"), { context, iterator in
                guard let context else { return }
                MainActor.assumeIsolated { Unmanaged<NotchUSBMonitor>.fromOpaque(context).takeUnretainedValue().drain(iterator) }
            }, context, &arrivals)
            if arrival == KERN_SUCCESS { drain(arrivals, existing: true) }
            Self.log.notice("IOKit listening arrival=\(arrival) removal=\(removal)")
        } else {
            Self.log.error("IOKit notification port unavailable")
        }

        // Seed only volumes already mounted. A later mount in an existing reader is a new event.
        guard let session = DASessionCreate(nil) else { Self.log.error("Disk Arbitration unavailable"); return }
        diskSession = session
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? [] {
            if let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL) { readVolume(disk, existing: true) }
        }
        DARegisterDiskAppearedCallback(session, nil, { disk, context in
            guard let context else { return }
            MainActor.assumeIsolated { Unmanaged<NotchUSBMonitor>.fromOpaque(context).takeUnretainedValue().readVolume(disk) }
        }, context)
        DARegisterDiskDescriptionChangedCallback(session, nil, [kDADiskDescriptionVolumePathKey] as CFArray, { disk, _, context in
            guard let context else { return }
            MainActor.assumeIsolated { Unmanaged<NotchUSBMonitor>.fromOpaque(context).takeUnretainedValue().readVolume(disk) }
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { disk, context in
            guard let context, let bsd = DADiskGetBSDName(disk) else { return }
            MainActor.assumeIsolated { Unmanaged<NotchUSBMonitor>.fromOpaque(context).takeUnretainedValue().unmount(String(cString: bsd)) }
        }, context)
        DASessionSetDispatchQueue(session, .main)
        Self.log.notice("Disk Arbitration listening")
    }

    func stop() {
        guard started else { return }
        started = false
        if let diskSession { DASessionSetDispatchQueue(diskSession, nil) }
        diskSession = nil
        if let port { IONotificationPortSetDispatchQueue(port, nil) }
        if arrivals != 0 { IOObjectRelease(arrivals); arrivals = 0 }
        if removals != 0 { IOObjectRelease(removals); removals = 0 }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        for task in pending.values { task.cancel() }
        pending.removeAll()
        connections = USBConnections()
    }

    private func drain(_ iterator: io_iterator_t, removed: Bool = false, existing: Bool = false) {
        guard started, iterator != 0 else { return }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
            if removed {
                pending.removeValue(forKey: id)?.cancel()
                if let notice = connections.detach(id: id) {
                    Self.log.notice("Detached id=\(id)")
                    onNotice?(notice)
                }
                continue
            }
            // A dock often enumerates a USB 2 and a USB 3 hub before the accessory on its port.
            guard Self.isExternal(service), Self.property(service, "bDeviceClass") as? Int != 9 else { continue }
            let existingName = existing && Self.isStorage(service) == false ? Self.productName(service) : ""
            guard connections.attach(id: id, existing: existing, existingName: existingName) else { continue }
            Self.log.notice("Attached id=\(id)")
            pending[id] = Task { [weak self] in
                // Composite devices publish their interface class shortly after the physical node.
                // Recheck only while that descriptor is missing, with no timer once the device settles.
                for delay in [100, 150, 300, 500] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let self else { return }
                    let node = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
                    guard node != 0 else { pending[id] = nil; return }
                    defer { IOObjectRelease(node) }
                    let storage = Self.isStorage(node)
                    guard storage != nil || delay == 500 else { continue }
                    let name = Self.productName(node)
                    pending[id] = nil
                    if let notice = connections.announceDevice(id: id, name: storage == nil ? "" : name, isStorage: storage == true) { onNotice?(notice) }
                    return
                }
            }
        }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }

    private static func productName(_ device: io_service_t) -> String {
        (property(device, "USB Product Name") as? String ?? property(device, "kUSBProductString") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isExternal(_ device: io_service_t) -> Bool {
        let builtIn = property(device, "Built-In") ?? property(device, "built-in")
        if (builtIn as? NSNumber)?.boolValue == true { return false }
        if let data = builtIn as? Data, data.first == 1 { return false }
        return (property(device, "non-removable") as? String)?.lowercased() != "yes"
    }

    private static func isStorage(_ device: io_service_t) -> Bool? {
        let deviceClass = property(device, "bDeviceClass") as? Int
        if deviceClass == 8 { return true }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(children) }
        var hasInterface = false
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0,
                  let interfaceClass = property(child, "bInterfaceClass") as? Int else { continue }
            if interfaceClass == 8 { return true }
            hasInterface = true
        }
        if hasInterface || (deviceClass != nil && deviceClass != 0 && deviceClass != 0xef) { return false }
        return nil
    }

    private func unmount(_ disk: String) {
        if let id = connections.unmount(disk: disk) { onUnmount?(id) }
    }

    private func readVolume(_ disk: DADisk, existing: Bool = false) {
        guard started, let bsd = DADiskGetBSDName(disk), let info = DADiskCopyDescription(disk) as? [String: Any] else { return }
        let key = String(cString: bsd)
        guard info[kDADiskDescriptionVolumePathKey as String] is URL else { unmount(key); return }
        guard info[kDADiskDescriptionDeviceInternalKey as String] as? Bool != true,
              let name = info[kDADiskDescriptionVolumeNameKey as String] as? String, !name.isEmpty,
              let id = Self.usbAncestor(of: disk) else { return }
        pending.removeValue(forKey: id)?.cancel()
        if let notice = connections.mount(id: id, disk: key, name: name, existing: existing) {
            Self.log.notice("Volume ready id=\(id)")
            onNotice?(notice)
        }
    }

    static func usbAncestor(of disk: DADisk) -> UInt64? {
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
                return id
            }
        }
        return nil
    }
}
