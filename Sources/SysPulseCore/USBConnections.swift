/// One physical USB attachment can produce device, partition and volume notifications in any order.
public struct USBConnectionNotice: Equatable, Sendable {
    public let id: UInt64
    public let name: String
    public let isVolume: Bool

    public init(id: UInt64, name: String, isVolume: Bool) {
        self.id = id
        self.name = name
        self.isVolume = isVolume
    }
}

public struct USBConnections: Sendable {
    private enum State: Sendable {
        case existing, pending(String), announced, mounted
    }
    private var devices: [UInt64: State] = [:]
    public init() {}

    /// Returns true when a newly attached device needs a short wait for its Finder volume name.
    public mutating func attach(id: UInt64, name: String, existing: Bool = false) -> Bool {
        guard devices[id] == nil else { return false }
        devices[id] = existing ? .existing : .pending(name)
        return !existing
    }

    public mutating func announceDevice(id: UInt64) -> USBConnectionNotice? {
        guard case let .pending(name) = devices[id] else { return nil }
        devices[id] = .announced
        return USBConnectionNotice(id: id, name: name, isVolume: false)
    }

    public mutating func mount(id: UInt64, name: String) -> (notice: USBConnectionNotice, renameOnly: Bool)? {
        let renameOnly: Bool
        switch devices[id] {
        case .existing, .mounted: return nil
        case .announced: renameOnly = true
        case .pending, nil: renameOnly = false
        }
        devices[id] = .mounted
        return (USBConnectionNotice(id: id, name: name, isVolume: true), renameOnly)
    }

    public mutating func detach(id: UInt64) { devices[id] = nil }
}
