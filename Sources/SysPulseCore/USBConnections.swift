/// The IORegistry entry ID stays the same from physical attachment through volume mount.
public struct USBConnectionNotice: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case accessory, storageConnected, volumeReady, disconnected
    }

    public let id: UInt64
    public let name: String
    public let kind: Kind
    public var isVolume: Bool { kind == .volumeReady }

    public init(id: UInt64, name: String = "", kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public struct USBConnections: Sendable {
    private enum State: Sendable {
        case pending, known(String)
    }
    private var devices: [UInt64: State] = [:]
    /// Partition names are local to the boot. Track them separately so reinserting a card into
    /// an already-connected reader works, and mounting a second partition doesn't replay the card.
    private var volumes: [String: UInt64] = [:]
    public init() {}

    public mutating func attach(id: UInt64, existing: Bool = false, existingName: String = "") -> Bool {
        guard devices[id] == nil else { return false }
        devices[id] = existing ? .known(existingName) : .pending
        return !existing
    }

    public mutating func announceDevice(id: UInt64, name: String, isStorage: Bool) -> USBConnectionNotice? {
        guard case .pending = devices[id] else { return nil }
        let title = isStorage ? "" : name
        devices[id] = .known(title)
        return USBConnectionNotice(id: id, name: title, kind: isStorage ? .storageConnected : .accessory)
    }

    public mutating func mount(id: UInt64, disk: String, name: String, existing: Bool = false) -> USBConnectionNotice? {
        guard volumes[disk] != id else { return nil }
        let firstVolume = !volumes.values.contains(id)
        volumes[disk] = id
        guard firstVolume else { return nil }
        devices[id] = .known(name)
        guard !existing else { return nil }
        return USBConnectionNotice(id: id, name: name, kind: .volumeReady)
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
        return USBConnectionNotice(id: id, name: name, kind: .disconnected)
    }
}
