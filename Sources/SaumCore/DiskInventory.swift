import Darwin
import DiskArbitration
import Foundation
import IOKit

/// A mounted filesystem owns its capacity. Volumes on the same physical disk share I/O and SMART.
public struct DiskVolume: Identifiable, Sendable, Equatable {
    public let id: UInt64
    public let isSystem: Bool
    public let name: String
    public let path: String
    public let bsdName: String
    public let fileSystem: String
    public let isReadOnly: Bool
    public let totalBytes: UInt64
    public let freeBytes: UInt64
    public let model: String
    public let connection: String
    public let revision: String?
    public let deviceBytes: UInt64?
    public let driverID: UInt64?
    let provider: SMARTProvider?

    public var usedBytes: UInt64 { totalBytes - min(totalBytes, freeBytes) }
    public var usedPercent: Double { totalBytes == 0 ? 0 : 100 * Double(usedBytes) / Double(totalBytes) }

    public func rate(in vitals: SystemVitals?) -> DiskRate? {
        driverID.flatMap { vitals?.diskRatesByDriver[$0] }
    }

    static func isExternal(internalDevice: Bool?, removable: Bool, connection: String) -> Bool {
        switch connection.lowercased() {
        case "disk image", "virtual interface", "file", "virtual": return false
        default: return internalDevice == false || removable || connection == "USB"
        }
    }

    /// Disk Utility and Finder use decimal storage units, including on large external volumes.
    public static func capacity(_ bytes: UInt64) -> String {
        switch bytes {
        case 1_000_000_000_000...: String(format: "%.2f TB", Double(bytes) / 1e12)
        case 1_000_000_000...: String(format: "%.1f GB", Double(bytes) / 1e9)
        case 1_000_000...: String(format: "%.1f MB", Double(bytes) / 1e6)
        case 1_000...: String(format: "%.1f KB", Double(bytes) / 1e3)
        default: "\(bytes) B"
        }
    }
}

/// All registry and filesystem lookups run off the main actor and independently of the hardware sampler.
public actor DiskInventory {
    public init() {}

    static func byteCounts(
        blocks: UInt64,
        availableBlocks: UInt64,
        blockSize: UInt64
    ) -> (total: UInt64, free: UInt64)? {
        guard blocks > 0, blockSize > 0 else { return nil }
        let (total, totalOverflow) = blocks.multipliedReportingOverflow(by: blockSize)
        let (free, freeOverflow) = min(blocks, availableBlocks).multipliedReportingOverflow(by: blockSize)
        guard !totalOverflow, !freeOverflow else { return nil }
        return (total, free)
    }

    public func health(for volume: DiskVolume) -> DiskHealth {
        guard !Task.isCancelled else { return .unavailable }
        return volume.provider?.read() ?? .unsupported
    }

    public func mountedVolumes() -> [DiskVolume] {
        guard !Task.isCancelled, let session = DASessionCreate(nil) else { return [] }
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var mounts = Array(repeating: statfs(), count: Int(count) + 8)
        let size = Int32(mounts.count * MemoryLayout<statfs>.stride)
        let read = getfsstat(&mounts, size, MNT_NOWAIT)
        guard read > 0 else { return [] }
        let entries = mounts.prefix(Int(read)).filter { $0.f_flags & UInt32(MNT_LOCAL) != 0 }
        let data = "/System/Volumes/Data"
        let systemPath = entries.contains { cString($0.f_mntonname) == data } ? data : "/"
        var ids = Set<UInt64>()
        var volumes: [DiskVolume] = []
        for entry in entries {
            if Task.isCancelled { return [] }
            let path = cString(entry.f_mntonname)
            let system = path == systemPath
            guard system || (path.hasPrefix("/Volumes/") && entry.f_flags & UInt32(MNT_DONTBROWSE) == 0),
                  let volume = volume(for: entry, path: path, system: system, session: session),
                  ids.insert(volume.id).inserted else { continue }
            volumes.append(volume)
        }
        return volumes.sorted {
            if $0.isSystem != $1.isSystem { return $0.isSystem }
            return $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    private func cString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private func volume(for mount: statfs, path: String, system: Bool, session: DASession) -> DiskVolume? {
        let source = cString(mount.f_mntfromname)
        guard source.hasPrefix("/dev/disk"),
              let disk = DADiskCreateFromBSDName(nil, session, source),
              let info = DADiskCopyDescription(disk) as? [String: Any],
              info[kDADiskDescriptionVolumeNetworkKey as String] as? Bool != true,
              let url = info[kDADiskDescriptionVolumePathKey as String] as? URL, url.path == path else { return nil }
        func text(_ key: CFString) -> String {
            (info[key as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let connection = text(kDADiskDescriptionDeviceProtocolKey)
        guard system || DiskVolume.isExternal(
            internalDevice: info[kDADiskDescriptionDeviceInternalKey as String] as? Bool,
            removable: info[kDADiskDescriptionMediaRemovableKey as String] as? Bool == true,
            connection: connection
        ), let hardware = DiskHardware(disk) else { return nil }

        // Refresh only confirmed local disks. A disappearing mount can already resolve to the parent filesystem.
        var stats = statfs()
        guard statfs(path, &stats) == 0, cString(stats.f_mntfromname) == source,
              stats.f_blocks > 0, stats.f_bsize > 0 else { return nil }
        guard let capacity = Self.byteCounts(
            blocks: stats.f_blocks,
            availableBlocks: stats.f_bavail,
            blockSize: UInt64(stats.f_bsize)
        ) else { return nil }
        let name = text(kDADiskDescriptionVolumeNameKey)
        let model = [text(kDADiskDescriptionDeviceVendorKey), text(kDADiskDescriptionDeviceModelKey)]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let revision = text(kDADiskDescriptionDeviceRevisionKey)
        let kind = cString(stats.f_fstypename)
        return DiskVolume(
            id: hardware.mediaID, isSystem: system, name: name.isEmpty ? url.lastPathComponent : name,
            path: path, bsdName: String(source.dropFirst(5)), fileSystem: kind == "exfat" ? "ExFAT" : kind.uppercased(),
            isReadOnly: stats.f_flags & UInt32(MNT_RDONLY) != 0,
            totalBytes: capacity.total, freeBytes: capacity.free,
            model: model, connection: connection, revision: revision.isEmpty || revision == "0" ? nil : revision,
            deviceBytes: hardware.bytes, driverID: hardware.driverID, provider: hardware.provider
        )
    }
}

private struct DiskHardware {
    let mediaID: UInt64
    var driverID: UInt64?
    var bytes: UInt64?
    var provider: SMARTProvider?

    /// APFS synthesizes a different BSD disk number. Follow its actual ancestry, never guess from diskNsM.
    init?(_ disk: DADisk) {
        var entry = DADiskCopyIOMedia(disk)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &id) == kIOReturnSuccess else { return nil }
        mediaID = id
        while true {
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
            }
            if IOObjectConformsTo(entry, "IOMedia") != 0, property("Whole") as? Bool == true {
                bytes = property("Size") as? UInt64
            }
            if IOObjectConformsTo(entry, "IOBlockStorageDriver") != 0 {
                driverID = id
            }
            if IOObjectConformsTo(entry, "IOBlockStorageDevice") != 0 {
                if property("NVMe SMART Capable") as? Bool == true {
                    provider = .nvme(id)
                } else if property("SMART Capable") as? Bool == true {
                    provider = .ata(id)
                }
                break
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == kIOReturnSuccess else { break }
            IOObjectRelease(entry)
            entry = parent
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == kIOReturnSuccess else { break }
        }
    }
}
