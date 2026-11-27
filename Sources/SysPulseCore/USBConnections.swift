/// The IORegistry entry ID stays the same from physical attachment through volume mount.
public struct USBConnectionNotice: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case accessory, storageConnected, volumeReady, ejected, disconnected, unsafeRemoval
        case displayConnected, displayDisconnected

        public var isDeparture: Bool {
            self == .disconnected || self == .ejected || self == .unsafeRemoval || self == .displayDisconnected
        }
        public var isDisplay: Bool { self == .displayConnected || self == .displayDisconnected }
    }

    public struct Usage: Hashable, Sendable {
        public let used: Int64
        public let total: Int64

        public init?(total: Int64, available: Int64) {
            guard total > 0, available >= 0, available <= total else { return nil }
            self.total = total
            used = total - available
        }
        public var fraction: Double { Double(used) / Double(total) }
    }

    public let usage: Usage?
    public let id: UInt64
    public let name: String
    /// A port can be reused by a new attachment with a different registry ID.
    public let port: UInt32?
    public let kind: Kind
    public var isVolume: Bool { kind == .volumeReady }
    /// A clean disconnect alone does not tell us whether the device was a drive or a cable.
    public let isStorageDevice: Bool

    public init(id: UInt64, name: String = "", kind: Kind, port: UInt32? = nil, usage: Usage? = nil, isStorageDevice: Bool = false) {
        self.usage = usage
        self.id = id
        self.name = name
        self.isStorageDevice = switch kind {
        case .storageConnected, .volumeReady, .ejected, .unsafeRemoval: true
        case .disconnected: isStorageDevice
        default: false
        }
        self.kind = kind
        self.port = port
    }
}

public struct USBConnections: Sendable {
    private enum State: Sendable {
        case pending, known(name: String, isStorage: Bool)
    }
    private var devices: [UInt64: State] = [:]
    private var ports: [UInt64: UInt32] = [:]
    /// Partition names are local to the boot. Track them separately so reinserting a card into
    /// an already-connected reader works, and mounting a second partition doesn't replay the card.
    private var volumes: [String: UInt64] = [:]
    private var unconfirmedRemovals: Set<UInt64> = []
    public func deviceID(forDisk disk: String) -> UInt64? { volumes[disk] }
    public init() {}

    public mutating func attach(id: UInt64, existing: Bool = false, existingName: String = "", existingIsStorage: Bool = false, port: UInt32? = nil) -> Bool {
        guard devices[id] == nil else { return false }
        ports[id] = port
        devices[id] = existing ? .known(name: existingName, isStorage: existingIsStorage) : .pending
        return !existing
    }

    public mutating func announceDevice(id: UInt64, name: String, isStorage: Bool) -> USBConnectionNotice? {
        guard case .pending = devices[id] else { return nil }
        devices[id] = .known(name: name, isStorage: isStorage)
        return USBConnectionNotice(id: id, name: name, kind: isStorage ? .storageConnected : .accessory, port: ports[id])
    }

    public mutating func mount(id: UInt64, disk: String, name: String, existing: Bool = false, usage: USBConnectionNotice.Usage? = nil) -> USBConnectionNotice? {
        guard volumes[disk] != id else { return nil }
        let firstVolume = !volumes.values.contains(id)
        volumes[disk] = id
        if firstVolume { unconfirmedRemovals.remove(id) }
        guard firstVolume else { return nil }
        devices[id] = .known(name: name, isStorage: true)
        guard !existing else { return nil }
        return USBConnectionNotice(id: id, name: name, kind: .volumeReady, port: ports[id], usage: usage)
    }

    /// DA may report media disappearance before the USB termination. A vanished disk alone
    /// cannot certify a clean unmount; preserve that distinction until the physical removal.
    public mutating func unmount(disk: String, confirmed: Bool) -> USBConnectionNotice? {
        guard let id = volumes.removeValue(forKey: disk) else { return nil }
        if !confirmed { unconfirmedRemovals.insert(id) }
        guard !volumes.values.contains(id), !unconfirmedRemovals.contains(id),
              case let .known(name, _) = devices[id] else { return nil }
        return USBConnectionNotice(id: id, name: name, kind: .ejected, port: ports[id])
    }

    @discardableResult
    public mutating func detach(id: UInt64) -> USBConnectionNotice? {
        guard let state = devices.removeValue(forKey: id) else { return nil }
        let unconfirmed = unconfirmedRemovals.remove(id) != nil
        let unsafeRemoval = volumes.values.contains(id) || unconfirmed
        volumes = volumes.filter { $0.value != id }
        let (name, isStorage) = switch state {
        case .pending: ("", false)
        case let .known(name, storage): (name, storage)
        }
        let port = ports.removeValue(forKey: id)
        // A re-enumerated device can already own this port when the old termination arrives.
        if let port, ports.values.contains(port) { return nil }
        return USBConnectionNotice(id: id, name: name, kind: unsafeRemoval ? .unsafeRemoval : .disconnected, port: port, isStorageDevice: isStorage)
    }
}

/// Keeps the hardware introduction and its ready state together while another surface is in use.
public struct PendingUSBNotices: Sendable {
    public struct Entry: Sendable {
        public let first: USBConnectionNotice
        public fileprivate(set) var ready: USBConnectionNotice?
        fileprivate var expires: ContinuousClock.Instant
    }
    private var entries: [Entry] = []
    public init() {}

    public mutating func discardDisconnect(on port: UInt32?) {
        guard let port else { return }
        entries.removeAll { $0.first.kind.isDeparture && $0.first.port == port }
    }

    public mutating func invalidate(id: UInt64) {
        entries.removeAll { $0.first.id == id }
    }

    public mutating func clear(displayEvents: Bool) {
        entries.removeAll { $0.first.kind.isDisplay == displayEvents }
    }

    public mutating func enqueue(_ notice: USBConnectionNotice, now: ContinuousClock.Instant = .now) {
        entries.removeAll { $0.expires <= now }
        let expires = now.advanced(by: .seconds(15))
        if notice.kind.isDeparture || entries.contains(where: { $0.first.id == notice.id && $0.first.kind.isDeparture }) {
            invalidate(id: notice.id)
        }
        if !notice.kind.isDeparture {
            discardDisconnect(on: notice.port)
        }
        if let index = entries.firstIndex(where: { $0.first.id == notice.id }) {
            if notice.isVolume, !entries[index].first.kind.isDeparture, !entries[index].first.isVolume {
                entries[index].ready = notice
            }
            entries[index].expires = expires
        } else {
            if entries.count == 8 { entries.removeFirst() }
            let entry = Entry(first: notice, expires: expires)
            if !notice.kind.isDeparture, let olderDisconnect = entries.firstIndex(where: { $0.first.kind.isDeparture }) {
                entries.insert(entry, at: olderDisconnect)
            } else {
                entries.append(entry)
            }
        }
    }

    public mutating func takeNext(now: ContinuousClock.Instant = .now) -> Entry? {
        entries.removeAll { $0.expires <= now }
        return entries.isEmpty ? nil : entries.removeFirst()
    }
}

/// Diff a settled macOS screen configuration; an arrangement/refresh-rate change keeps the same IDs.
public struct ExternalDisplayConnections: Sendable {
    private var previous: [UInt32: String]?
    public init() {}
    public mutating func update(_ screens: [UInt32: String]) -> [USBConnectionNotice] {
        defer { previous = screens }
        guard let previous else { return [] }
        let added = screens.keys.filter { previous[$0] == nil }.sorted()
        let removed = previous.keys.filter { screens[$0] == nil }.sorted()
        // IOKit registry IDs and CG display IDs are distinct identity spaces.
        let namespace = UInt64(1) << 63
        return added.map { USBConnectionNotice(id: namespace | UInt64($0), name: screens[$0] ?? "", kind: .displayConnected) }
             + removed.map { USBConnectionNotice(id: namespace | UInt64($0), name: previous[$0] ?? "", kind: .displayDisconnected) }
    }
}
