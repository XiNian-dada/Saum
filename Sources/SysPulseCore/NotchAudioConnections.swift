import Foundation

package struct NotchAudioNotice: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case headphones
        case airPods
    }

    package struct Battery: Sendable, Equatable {
        package let leftPercent: Int?
        package let rightPercent: Int?
        package let casePercent: Int?
        package let mainPercent: Int?

        package var hasEarReadings: Bool {
            leftPercent != nil || rightPercent != nil
        }

        package var hasBothEarReadings: Bool {
            leftPercent != nil && rightPercent != nil
        }

        package init(leftPercent: Int? = nil, rightPercent: Int? = nil, casePercent: Int? = nil, mainPercent: Int? = nil) {
            self.leftPercent = Self.validPercent(leftPercent)
            self.rightPercent = Self.validPercent(rightPercent)
            self.casePercent = Self.validPercent(casePercent)
            self.mainPercent = Self.validPercent(mainPercent)
        }

        private static func validPercent(_ value: Int?) -> Int? {
            guard let value, (0...100).contains(value) else { return nil }
            return value
        }
    }

    package let id: String
    package let kind: Kind
    package let displayName: String?
    package let battery: Battery?

    package init(id: String, kind: Kind, displayName: String? = nil, battery: Battery? = nil) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.battery = battery
    }
}

/// Recognizes physical headphone outputs and extracts display metadata for active AirPods.
package enum NotchAudioOutput {
    package enum Transport: Sendable {
        case builtIn, usb, bluetooth, other
    }

    package struct AirPodsDetails: Sendable {
        package let isAirPods: Bool
        package let displayName: String?
        package let battery: NotchAudioNotice.Battery?

        package func supplementing(_ prior: Self?) -> Self {
            let battery: NotchAudioNotice.Battery?
            if let latest = self.battery, let previous = prior?.battery {
                battery = NotchAudioNotice.Battery(leftPercent: latest.leftPercent ?? previous.leftPercent,
                                                   rightPercent: latest.rightPercent ?? previous.rightPercent,
                                                   casePercent: latest.casePercent ?? previous.casePercent,
                                                   mainPercent: latest.mainPercent ?? previous.mainPercent)
            } else {
                battery = self.battery ?? prior?.battery
            }
            return Self(isAirPods: isAirPods || prior?.isAirPods == true,
                        displayName: displayName ?? prior?.displayName, battery: battery)
        }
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
        Set(airPodsDetails(in: profilerOutput, addresses: addresses).compactMap { address, details in
            details.isAirPods ? address : nil
        })
    }

    package static func airPodsDetails(in profilerOutput: String, addresses: Set<String>) -> [String: AirPodsDetails] {
        guard !addresses.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: Data(profilerOutput.utf8)) as? [String: Any],
              let reports = json["SPBluetoothDataType"] as? [[String: Any]] else { return [:] }
        // This fallback covers the AirPods Pro 2 product identifier reported by macOS for the USB-C model.
        let airPodsPro2Product: UInt16 = 0x2024
        var matches: Set<String> = []
        var otherProducts: Set<String> = []
        var connectedNames: [String: String] = [:]
        var batteries: [String: [NotchAudioNotice.Battery]] = [:]
        for report in reports {
            for section in ["device_connected", "device_not_connected"] {
                guard let devices = report[section] as? [[String: Any]] else { continue }
                for entry in devices {
                    for (name, value) in entry {
                        guard let device = value as? [String: Any],
                              let rawAddress = device["device_address"] as? String, rawAddress.utf8.count == 17,
                              let address = bluetoothAddress(rawAddress), addresses.contains(address) else { continue }
                        if section == "device_connected" {
                            connectedNames[address] = cleanedDisplayName(name)
                            batteries[address, default: []].append(battery(in: device))
                        }
                        guard let vendor = device["device_vendorID"] as? String,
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
        return addresses.reduce(into: [:]) { details, address in
            let confirmed = matches.contains(address) && !otherProducts.contains(address)
            let name = connectedNames[address]
            let battery = batteries[address].flatMap(unambiguousBattery)
            if confirmed || name != nil || battery != nil {
                details[address] = AirPodsDetails(isAirPods: confirmed, displayName: name, battery: battery)
            }
        }
    }

    package static func cleanedDisplayName(_ name: String?) -> String? {
        guard let name else { return nil }
        let cleaned = name.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
            .unicodeScalars.filter { $0.properties.generalCategory != .control }
        let display = String(String.UnicodeScalarView(cleaned).prefix(160))
        return display.isEmpty ? nil : display
    }

    private static func battery(in device: [String: Any]) -> NotchAudioNotice.Battery {
        NotchAudioNotice.Battery(
            leftPercent: batteryPercent(device["device_batteryLevelLeft"]),
            rightPercent: batteryPercent(device["device_batteryLevelRight"]),
            casePercent: batteryPercent(device["device_batteryLevelCase"]),
            mainPercent: batteryPercent(device["device_batteryLevelMain"])
        )
    }

    private static func unambiguousBattery(_ readings: [NotchAudioNotice.Battery]) -> NotchAudioNotice.Battery? {
        func percent(_ component: KeyPath<NotchAudioNotice.Battery, Int?>) -> Int? {
            let values = Set(readings.compactMap { $0[keyPath: component] })
            return values.count == 1 ? values.first : nil
        }

        let level = NotchAudioNotice.Battery(leftPercent: percent(\.leftPercent),
                                           rightPercent: percent(\.rightPercent),
                                           casePercent: percent(\.casePercent),
                                           mainPercent: percent(\.mainPercent))
        return level.hasEarReadings || level.mainPercent != nil || level.casePercent != nil ? level : nil
    }

    private static func batteryPercent(_ raw: Any?) -> Int? {
        // System Profiler renders percent values as localized strings, e.g. "83%" or "83 %".
        guard let string = raw as? String else { return nil }
        let symbols = string.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
        }
        let percentSymbols: Set<Unicode.Scalar> = ["%", "％", "٪"]
        let text = String(String.UnicodeScalarView(symbols))
        let digits: Substring
        if let last = text.unicodeScalars.last, percentSymbols.contains(last) {
            digits = text.dropLast()
        } else if let first = text.unicodeScalars.first, percentSymbols.contains(first) {
            digits = text.dropFirst()
        } else {
            return nil
        }
        let values = digits.compactMap(\.wholeNumberValue)
        guard !values.isEmpty, values.count == digits.count, values.count <= 3,
              values.allSatisfy({ (0...9).contains($0) }) else { return nil }
        let value = values.reduce(0) { $0 * 10 + $1 }
        return (0...100).contains(value) ? value : nil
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
        package fileprivate(set) var updates: [NotchAudioNotice] = []
        package fileprivate(set) var removals: [String] = []
        package fileprivate(set) var newEndpointKeys: [String] = []
    }

    private struct Endpoint {
        var notice: NotchAudioNotice
        let announced: Bool
    }

    private var endpoints: [String: Endpoint] = [:]
    private var baselineOutputs: Set<String>?

    package init() {}

    package mutating func update(_ outputs: [String: NotchAudioNotice.Kind], pendingBluetooth: Set<String> = [],
                                 displayNames: [String: String] = [:], batteries: [String: NotchAudioNotice.Battery] = [:]) -> Changes {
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
        for key in outputs.keys.sorted() {
            guard let kind = outputs[key] else { continue }
            let displayName = displayNames[key]
            let battery = batteries[key]
            if var existing = endpoints[key] {
                let notice = NotchAudioNotice(id: existing.notice.id, kind: kind, displayName: displayName, battery: battery)
                guard notice != existing.notice else { continue }
                existing.notice = notice
                endpoints[key] = existing
                if existing.announced { changes.updates.append(notice) }
                continue
            }
            let notice = NotchAudioNotice(id: UUID().uuidString, kind: kind, displayName: displayName, battery: battery)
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
