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
        bluetoothAddress(uid).map { "bluetooth:" + $0 } ?? uid
    }

    package static func bluetoothAddress(_ endpoint: String) -> String? {
        guard let range = endpoint.range(of: #"^(?:[0-9a-f]{2}[-:]){5}[0-9a-f]{2}(?=$|:)"#,
                                         options: [.caseInsensitive, .regularExpression]) else { return nil }
        return endpoint[range].lowercased().filter(\.isHexDigit)
    }

    /// Reads paired product identity only for active HAL candidates. Bluetooth's connection status can lag HAL.
    package static func confirmedAirPods(in profilerOutput: String, addresses: Set<String>) -> Set<String> {
        guard !addresses.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: Data(profilerOutput.utf8)) as? [String: Any],
              let reports = json["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        // This fallback covers the AirPods Pro 2 product identifier reported by macOS for the USB-C model.
        let airPodsPro2Product: UInt16 = 0x2024
        var matches: Set<String> = []
        var otherProducts: Set<String> = []
        for report in reports {
            for section in ["device_connected", "device_not_connected"] {
                guard let devices = report[section] as? [[String: Any]] else { continue }
                for entry in devices {
                    for case let device as [String: Any] in entry.values {
                        guard let rawAddress = device["device_address"] as? String, rawAddress.utf8.count == 17,
                              let address = bluetoothAddress(rawAddress), addresses.contains(address),
                              let vendor = device["device_vendorID"] as? String,
                              let product = device["device_productID"] as? String, product.lowercased().hasPrefix("0x"),
                              let productID = UInt16(product.dropFirst(2), radix: 16) else { continue }
                        if vendor.lowercased() == "0x004c", productID == airPodsPro2Product {
                            matches.insert(address)
                        } else {
                            otherProducts.insert(address)
                        }
                    }
                }
            }
        }
        return matches.subtracting(otherProducts)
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
    private var baselineOutputs: Set<String>?

    package init() {}

    package mutating func update(_ outputs: [String: NotchAudioNotice.Kind], pendingBluetooth: Set<String> = []) -> Changes {
        let availableOutputs = Set(outputs.keys).union(pendingBluetooth)
        // An existing Bluetooth output may learn its AirPods identity just after monitoring starts.
        let baseline = baselineOutputs?.intersection(availableOutputs) ?? availableOutputs
        baselineOutputs = baseline
        var changes = Changes()
        for key in endpoints.keys.sorted() where !availableOutputs.contains(key) {
            if let endpoint = endpoints.removeValue(forKey: key), endpoint.announced {
                changes.removals.append(endpoint.notice.id)
            }
        }
        for key in outputs.keys.sorted() where endpoints[key] == nil {
            guard let kind = outputs[key] else { continue }
            let notice = NotchAudioNotice(id: UUID().uuidString, kind: kind)
            let announce = !baseline.contains(key)
            endpoints[key] = Endpoint(notice: notice, announced: announce)
            if announce {
                changes.arrivals.append(notice)
                changes.newEndpointKeys.append(key)
            }
        }
        return changes
    }
}
