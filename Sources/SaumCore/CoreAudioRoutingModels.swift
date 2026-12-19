import Foundation

/// Architecture: represents audio routes and applies stable visibility and ordering to CoreAudio snapshots.
/// Invariants: aggregate virtual devices are hidden unless default, and identity uses the HAL device ID.
/// Troubleshooting: inspect transport, UID, and default-device ID when a route is filtered or sorted unexpectedly.
public enum AudioDeviceTransportKind: String, Sendable, Equatable, Hashable {
    case builtIn
    case bluetooth
    case bluetoothLE
    case usb
    case airPlay
    case hdmi
    case virtual
    case unknown
}

public struct AudioOutputDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let transport: AudioDeviceTransportKind
    public let isDefault: Bool

    public init(
        id: UInt32,
        uid: String,
        name: String,
        transport: AudioDeviceTransportKind,
        isDefault: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transport = transport
        self.isDefault = isDefault
    }

    public var symbolName: String {
        switch transport {
        case .builtIn:
            return "macbook"
        case .bluetooth, .bluetoothLE:
            let lowercasedName = name.lowercased()
            return lowercasedName.contains("airpods") || lowercasedName.contains("beats") ? "airpodspro" : "headphones"
        case .usb:
            return "cable.connector"
        case .airPlay:
            return "airplayaudio"
        case .hdmi:
            return "display"
        case .virtual, .unknown:
            return "hifispeaker"
        }
    }
}

public enum AudioInputMuteState: Equatable, Sendable {
    case unavailable
    case muted(deviceName: String)
    case unmuted(deviceName: String)
    case unsupported(deviceName: String)

    public var isMuted: Bool {
        if case .muted = self { return true }
        return false
    }

    public var canToggle: Bool {
        switch self {
        case .muted, .unmuted: true
        case .unavailable, .unsupported: false
        }
    }

    public var deviceName: String? {
        switch self {
        case .unavailable: nil
        case .muted(let deviceName), .unmuted(let deviceName), .unsupported(let deviceName): deviceName
        }
    }
}

public struct AudioRoutingSnapshot: Equatable, Sendable {
    public let outputDevices: [AudioOutputDeviceInfo]
    public let defaultOutputDeviceID: UInt32?
    public let micState: AudioInputMuteState

    public init(
        outputDevices: [AudioOutputDeviceInfo],
        defaultOutputDeviceID: UInt32?,
        micState: AudioInputMuteState
    ) {
        self.outputDevices = outputDevices
        self.defaultOutputDeviceID = defaultOutputDeviceID
        self.micState = micState
    }

    public static let empty = AudioRoutingSnapshot(outputDevices: [], defaultOutputDeviceID: nil, micState: .unavailable)
}

public enum AudioRoutingPolicy: Sendable {
    public static func filterAndSortOutputDevices(
        _ raw: [AudioOutputDeviceInfo],
        defaultID: UInt32?
    ) -> [AudioOutputDeviceInfo] {
        raw.filter { device in
            guard !device.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if device.transport == .virtual && device.uid.contains("CADefaultDeviceAggregate") {
                return device.id == defaultID
            }
            return true
        }
        .map { device in
            AudioOutputDeviceInfo(
                id: device.id,
                uid: device.uid,
                name: device.name,
                transport: device.transport,
                isDefault: device.id == defaultID
            )
        }
        .sorted { lhs, rhs in
            let leftIsBuiltIn = lhs.transport == .builtIn
            let rightIsBuiltIn = rhs.transport == .builtIn
            if leftIsBuiltIn != rightIsBuiltIn { return leftIsBuiltIn }
            let comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return lhs.id < rhs.id
        }
    }
}
