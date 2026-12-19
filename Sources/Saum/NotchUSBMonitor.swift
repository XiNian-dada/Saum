import DiskArbitration
import Foundation
import IOKit
import OSLog
import SaumCore

/// IOKit match iterators and Disk Arbitration callbacks share this monitor's main-queue lifetime and retained context.
/// Troubleshooting: stop detaches both dispatch queues before releasing iterators, the notification port, and pending tasks.
@MainActor
final class NotchUSBMonitor {
    static let log = Logger(subsystem: "com.leeinx.saum", category: "USB")
    var onNotice: ((USBConnectionNotice) -> Void)?
    var shouldSuppressAccessory: ((String) -> Bool?)?

    private var started = false
    private var port: IONotificationPortRef?
    private var arrivals: io_iterator_t = 0
    private var removals: io_iterator_t = 0
    private var diskSession: DASession?
    private var unmountRequests: [String: ContinuousClock.Instant] = [:]
    private var connections = USBConnections()
    private var pending: [UInt64: Task<Void, Never>] = [:]
    private var suppressedAccessories: Set<UInt64> = []

    func start() {
        guard !started else { return }
        started = true
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            self.port = port
            IONotificationPortSetDispatchQueue(port, .main)
            let removal = IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching("IOUSBHostDevice"), { context, iterator in
                MainActor.assumeIsolated { NotchUSBMonitor.monitor(from: context)?.drain(iterator, removed: true) }
            }, context, &removals)
            if removal == KERN_SUCCESS { drain(removals, removed: true) }

            let arrival = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"), { context, iterator in
                MainActor.assumeIsolated { NotchUSBMonitor.monitor(from: context)?.drain(iterator) }
            }, context, &arrivals)
            if arrival == KERN_SUCCESS { drain(arrivals, existing: true) }
            Self.log.notice("IOKit listening arrival=\(arrival) removal=\(removal)")
        } else {
            Self.log.error("IOKit notification port unavailable")
        }

        // Seed only volumes already mounted. A later mount in an existing reader is a new event.
        guard let session = DASessionCreate(nil) else {
            Self.log.error("Disk Arbitration unavailable")
            return
        }
        diskSession = session
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? [] {
            if let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL) { readVolume(disk, existing: true) }
        }
        DARegisterDiskAppearedCallback(session, nil, { disk, context in
            MainActor.assumeIsolated { NotchUSBMonitor.monitor(from: context)?.readVolume(disk) }
        }, context)
        DARegisterDiskDescriptionChangedCallback(session, nil, [kDADiskDescriptionVolumePathKey] as CFArray, { disk, _, context in
            MainActor.assumeIsolated { NotchUSBMonitor.monitor(from: context)?.readVolume(disk) }
        }, context)
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, context in
            MainActor.assumeIsolated {
                guard let monitor = NotchUSBMonitor.monitor(from: context), let bsd = DADiskGetBSDName(disk) else { return }
                let key = String(cString: bsd)
                if monitor.connections.deviceID(forDisk: key) != nil { monitor.unmountRequests[key] = .now }
            }
            return nil
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { disk, context in
            MainActor.assumeIsolated {
                guard let monitor = NotchUSBMonitor.monitor(from: context), let bsd = DADiskGetBSDName(disk) else { return }
                monitor.unmount(String(cString: bsd), confirmed: false)
            }
        }, context)
        DASessionSetDispatchQueue(session, .main)
        Self.log.notice("Disk Arbitration listening")
    }

    private nonisolated static func monitor(from context: UnsafeMutableRawPointer?) -> NotchUSBMonitor? {
        context.map { Unmanaged<NotchUSBMonitor>.fromOpaque($0).takeUnretainedValue() }
    }

    func stop() {
        guard started else { return }
        started = false
        if let diskSession { DASessionSetDispatchQueue(diskSession, nil) }
        diskSession = nil
        unmountRequests.removeAll()
        if let port { IONotificationPortSetDispatchQueue(port, nil) }
        if arrivals != 0 {
            IOObjectRelease(arrivals)
            arrivals = 0
        }
        if removals != 0 {
            IOObjectRelease(removals)
            removals = 0
        }
        if let port { IONotificationPortDestroy(port) }
        port = nil
        for task in pending.values { task.cancel() }
        pending.removeAll()
        suppressedAccessories.removeAll()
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
                if suppressedAccessories.remove(id) != nil {
                    connections.detach(id: id)
                    continue
                }
                if let notice = connections.detach(id: id) {
                    Self.log.notice("Detached id=\(id)")
                    onNotice?(notice)
                }
                continue
            }
            // A dock often enumerates a USB 2 and a USB 3 hub before the accessory on its port.
            guard Self.isExternal(service), Self.property(service, "bDeviceClass") as? Int != 9 else { continue }
            let port = Self.property(service, "locationID") as? UInt32
            let existingName = existing ? Self.productName(service) : ""
            let existingStorage = existing && Self.isStorage(service)
            let existingInfo: (category: USBConnectionNotice.AccessoryCategory, variant: USBConnectionNotice.AppleMobileDeviceVariant?) = existing
                ? Self.accessoryInfo(of: service, productName: existingName, isStorage: existingStorage)
                : (.generic, nil)
            guard connections.attach(id: id, existing: existing, existingName: existingName,
                                     existingIsStorage: existingStorage, existingCategory: existingInfo.category,
                                     existingMobileVariant: existingInfo.variant, port: port) else { continue }
            Self.log.notice("Attached id=\(id)")
            pending[id] = Task { [weak self] in
                // Let composite devices publish their interfaces, but their product name is useful
                // even when the vendor-specific interface has no class driver (e.g. a serial board).
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                defer { pending[id] = nil }
                let node = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
                guard node != 0 else { return }
                defer { IOObjectRelease(node) }
                let name = Self.productName(node)
                let storage = Self.isStorage(node)
                let info = Self.accessoryInfo(of: node, productName: name, isStorage: storage)
                if !storage, Self.hasInterfaceClass(1, device: node), let suppress = shouldSuppressAccessory?(name) {
                    // The HAL driver may publish the headphone output after the USB interface is enumerated.
                    if !suppress {
                        try? await Task.sleep(for: .milliseconds(240))
                        guard !Task.isCancelled else { return }
                    }
                    if suppress || shouldSuppressAccessory?(name) == true {
                        suppressedAccessories.insert(id)
                        return
                    }
                }
                if let notice = connections.announceDevice(id: id, name: name, isStorage: storage, category: info.category, mobileVariant: info.variant) {
                    onNotice?(notice)
                }
            }
        }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }

    private static func uint16Property(_ device: io_service_t, _ key: String) -> UInt16? {
        guard let num = property(device, key) as? NSNumber else { return nil }
        let value = num.intValue
        guard (0...Int(UInt16.max)).contains(value) else { return nil }
        return UInt16(value)
    }

    private static func accessoryInfo(
        of device: io_service_t, productName: String, isStorage: Bool
    ) -> (category: USBConnectionNotice.AccessoryCategory, variant: USBConnectionNotice.AppleMobileDeviceVariant?) {
        if isStorage { return (.storage, nil) }
        let serial = (property(device, "USB Serial Number") as? String) ?? (property(device, "kUSBSerialNumberString") as? String)
        let speed = (property(device, "Device Speed") as? NSNumber)?.intValue
        return USBConnections.classifyAppleMobileDevice(
            vendorID: uint16Property(device, "idVendor"),
            productID: uint16Property(device, "idProduct"),
            productName: productName,
            serialNumber: serial,
            deviceSpeed: speed
        )
    }

    private static func productName(_ device: io_service_t) -> String {
        for key in ["USB Product Name", "kUSBProductString"] {
            if let raw = property(device, key) as? String {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { return name }
            }
        }
        guard let vendor = uint16Property(device, "idVendor"),
              let product = uint16Property(device, "idProduct") else { return "" }
        return String(format: "USB %04X:%04X", vendor, product)
    }

    private static func isExternal(_ device: io_service_t) -> Bool {
        let builtIn = property(device, "Built-In") ?? property(device, "built-in")
        if (builtIn as? NSNumber)?.boolValue == true { return false }
        if let data = builtIn as? Data, data.first == 1 { return false }
        return (property(device, "non-removable") as? String)?.lowercased() != "yes"
    }

    private static func isStorage(_ device: io_service_t) -> Bool {
        property(device, "bDeviceClass") as? Int == 8 || hasInterfaceClass(8, device: device)
    }

    private static func hasInterfaceClass(_ usbClass: Int, device: io_service_t) -> Bool {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0,
                  let interfaceClass = property(child, "bInterfaceClass") as? Int else { continue }
            if interfaceClass == usbClass { return true }
        }
        return false
    }

    private func unmount(_ disk: String, confirmed: Bool) {
        let request = unmountRequests.removeValue(forKey: disk)
        let requested = request.map { $0.duration(to: .now) < .seconds(15) } ?? false
        var clean = confirmed
        if !clean, requested, let id = connections.deviceID(forDisk: disk) {
            let device = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
            if device != 0 {
                clean = true
                IOObjectRelease(device)
            }
        }
        if let notice = connections.unmount(disk: disk, confirmed: clean) {
            Self.log.notice("Volume unmounted id=\(notice.id)")
            onNotice?(notice)
        }
    }

    private func readVolume(_ disk: DADisk, existing: Bool = false) {
        guard started, let bsd = DADiskGetBSDName(disk), let info = DADiskCopyDescription(disk) as? [String: Any] else { return }
        let key = String(cString: bsd)
        guard let url = info[kDADiskDescriptionVolumePathKey as String] as? URL else {
            guard let id = connections.deviceID(forDisk: key) else { return }
            // A successful logical unmount still has a live physical USB device. A cleanup
            // notification after the hardware disappeared must not be labelled a safe eject.
            let physical = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
            if physical != 0 { IOObjectRelease(physical) }
            unmount(key, confirmed: physical != 0)
            return
        }
        guard info[kDADiskDescriptionDeviceInternalKey as String] as? Bool != true,
              let name = info[kDADiskDescriptionVolumeNameKey as String] as? String, !name.isEmpty,
              let device = Self.usbAncestor(of: disk) else { return }
        defer { IOObjectRelease(device) }
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(device, &id) == KERN_SUCCESS else { return }
        let port = Self.property(device, "locationID") as? UInt32
        // DA may win the race with the IOKit match or the short interface-settling delay.
        _ = connections.attach(id: id, existing: existing, port: port)
        pending.removeValue(forKey: id)?.cancel()
        if !existing, let attach = connections.announceDevice(id: id, name: Self.productName(device), isStorage: true) {
            onNotice?(attach)
        }
        var usage: USBConnectionNotice.Usage?
        if !existing, connections.deviceID(forDisk: key) != id,
           let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity {
            usage = USBConnectionNotice.Usage(total: Int64(total), available: Int64(free))
        }
        if var notice = connections.mount(id: id, disk: key, name: name, existing: existing, usage: usage) {
            notice.volumeURL = url
            Self.log.notice("Volume ready id=\(id)")
            onNotice?(notice)
        }
    }

    /// Returns a retained physical USB device. The caller releases it after reading its descriptors.
    private static func usbAncestor(of disk: DADisk) -> io_service_t? {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        var parents: io_iterator_t = 0
        let options = IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)
        guard IORegistryEntryCreateIterator(media, kIOServicePlane, options, &parents) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parents) }
        while case let parent = IOIteratorNext(parents), parent != 0 {
            if IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 {
                if isExternal(parent) { return parent }
                IOObjectRelease(parent)
                return nil
            }
            IOObjectRelease(parent)
        }
        return nil
    }
}
