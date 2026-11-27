import Foundation

package struct NotchAudioNotice: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case headphones
        case airPods
    }

    package let id: String
    package let kind: Kind

    package init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

/// Recognizes physical headphone outputs from HAL metadata without exposing user-assigned device names.
package enum NotchAudioOutput {
    package enum Transport: Sendable {
        case builtIn, usb, bluetooth, other
    }

    package static func kind(
        transport: Transport,
        headphoneTerminal: Bool,
        jackConnected: Bool? = nil,
        builtInHeadphoneRoute: Bool = false,
        manufacturer: String? = nil,
        modelName: String? = nil,
        modelUID: String? = nil,
        deviceName: String? = nil
    ) -> NotchAudioNotice.Kind? {
        switch transport {
        case .builtIn:
            return jackConnected != false && (headphoneTerminal || builtInHeadphoneRoute) ? .headphones : nil
        case .usb:
            return headphoneTerminal || [modelName, modelUID].contains(where: isHeadphoneModel) ? .headphones : nil
        case .bluetooth:
            let apple = manufacturer?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isApple = apple == "apple" || apple == "apple inc." || apple == "apple inc" || apple == "apple computer, inc."
            if [modelName, modelUID].contains(where: isAirPodsModel) || (isApple && headphoneTerminal && isAirPodsModel(deviceName)) {
                return .airPods
            }
            return nil
        case .other:
            return nil
        }
    }

    private static func isHeadphoneModel(_ name: String?) -> Bool {
        guard let name else { return false }
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.contains("headphones") || words.contains("headphone") || words.contains("headset") || words.contains("earpods")
    }

    /// Bluetooth Classic audio profiles can publish separate endpoints for one address.
    package static func bluetoothConnectionKey(_ uid: String) -> String {
        if let range = uid.range(of: #"^(?:[0-9a-f]{2}[-:]){5}[0-9a-f]{2}(?=$|:)"#, options: [.caseInsensitive, .regularExpression]) {
            return "bluetooth:" + uid[range].lowercased().filter(\.isHexDigit)
        }
        return uid
    }

    private static func isAirPodsModel(_ name: String?) -> Bool {
        guard let name else { return false }
        return name.range(of: #"(?:^|[^a-z0-9])airpods(?:pro|max|[0-9]+)?(?:$|[^a-z0-9])"#,
                          options: [.caseInsensitive, .regularExpression]) != nil
    }
}

/// Diffs connected physical outputs. Selecting an already-available route leaves this set unchanged.
package struct NotchAudioConnections {
    package struct Changes {
        package fileprivate(set) var arrivals: [NotchAudioNotice] = []
        package fileprivate(set) var removals: [String] = []
        package fileprivate(set) var newEndpointKeys: [String] = []
    }

    private struct Endpoint {
        let notice: NotchAudioNotice
        let announced: Bool
    }

    private var endpoints: [String: Endpoint] = [:]
    private var seeded = false

    package init() {}

    package mutating func update(_ outputs: [String: NotchAudioNotice.Kind]) -> Changes {
        var changes = Changes()
        for key in endpoints.keys.sorted() where outputs[key] == nil {
            if let endpoint = endpoints.removeValue(forKey: key), endpoint.announced {
                changes.removals.append(endpoint.notice.id)
            }
        }
        for key in outputs.keys.sorted() where endpoints[key] == nil {
            guard let kind = outputs[key] else { continue }
            let notice = NotchAudioNotice(id: UUID().uuidString, kind: kind)
            endpoints[key] = Endpoint(notice: notice, announced: seeded)
            if seeded {
                changes.arrivals.append(notice)
                changes.newEndpointKeys.append(key)
            }
        }
        seeded = true
        return changes
    }
}
