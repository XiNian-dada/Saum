/// The IORegistry entry ID stays the same from physical attachment through volume mount.
public struct USBConnectionNotice: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case accessory, storageConnected, volumeReady, disconnected
    }

    public let id: UInt64
    public let name: String
    /// A port can be reused by a new attachment with a different registry ID.
    public let port: UInt32?
    public let kind: Kind
    public var isVolume: Bool { kind == .volumeReady }

    public init(id: UInt64, name: String = "", kind: Kind, port: UInt32? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.port = port
    }
}

public struct USBConnections: Sendable {
    private enum State: Sendable {
        case pending, known(String)
    }
    private var devices: [UInt64: State] = [:]
    private var ports: [UInt64: UInt32] = [:]
    /// Partition names are local to the boot. Track them separately so reinserting a card into
    /// an already-connected reader works, and mounting a second partition doesn't replay the card.
    private var volumes: [String: UInt64] = [:]
    public init() {}

    public mutating func attach(id: UInt64, existing: Bool = false, existingName: String = "", port: UInt32? = nil) -> Bool {
        guard devices[id] == nil else { return false }
        ports[id] = port
        devices[id] = existing ? .known(existingName) : .pending
        return !existing
    }

    public mutating func announceDevice(id: UInt64, name: String, isStorage: Bool) -> USBConnectionNotice? {
        guard case .pending = devices[id] else { return nil }
        devices[id] = .known(name)
        return USBConnectionNotice(id: id, name: name, kind: isStorage ? .storageConnected : .accessory, port: ports[id])
    }

    public mutating func mount(id: UInt64, disk: String, name: String, existing: Bool = false) -> USBConnectionNotice? {
        guard volumes[disk] != id else { return nil }
        let firstVolume = !volumes.values.contains(id)
        volumes[disk] = id
        guard firstVolume else { return nil }
        devices[id] = .known(name)
        guard !existing else { return nil }
        return USBConnectionNotice(id: id, name: name, kind: .volumeReady, port: ports[id])
    }

    /// The last volume disappearing invalidates a queued "ready" card, even for a fixed reader.
    public mutating func unmount(disk: String) -> UInt64? {
        guard let id = volumes.removeValue(forKey: disk), !volumes.values.contains(id) else { return nil }
        return id
    }

    @discardableResult
    public mutating func detach(id: UInt64) -> USBConnectionNotice? {
        guard let state = devices.removeValue(forKey: id) else { return nil }
        volumes = volumes.filter { $0.value != id }
        let name = if case let .known(title) = state { title } else { "" }
        let port = ports.removeValue(forKey: id)
        // A re-enumerated device can already own this port when the old termination arrives.
        if let port, ports.values.contains(port) { return nil }
        return USBConnectionNotice(id: id, name: name, kind: .disconnected, port: port)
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
        entries.removeAll { $0.first.kind == .disconnected && $0.first.port == port }
    }

    public mutating func invalidate(id: UInt64) {
        entries.removeAll { $0.first.id == id && $0.first.kind != .disconnected }
    }

    public mutating func enqueue(_ notice: USBConnectionNotice, now: ContinuousClock.Instant = .now) {
        entries.removeAll { $0.expires <= now }
        let expires = now.advanced(by: .seconds(15))
        if notice.kind == .disconnected {
            invalidate(id: notice.id)
        } else {
            discardDisconnect(on: notice.port)
        }
        if let index = entries.firstIndex(where: { $0.first.id == notice.id }) {
            if notice.isVolume, entries[index].first.kind != .disconnected, !entries[index].first.isVolume {
                entries[index].ready = notice
            }
            entries[index].expires = expires
        } else {
            if entries.count == 8 { entries.removeFirst() }
            let entry = Entry(first: notice, expires: expires)
            if notice.kind != .disconnected, let olderDisconnect = entries.firstIndex(where: { $0.first.kind == .disconnected }) {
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
