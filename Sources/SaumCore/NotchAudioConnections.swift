import Foundation

/// Exact Apple AirPods & Beats audio hardware family derived from Bluetooth Product ID or HAL model metadata.
public enum AirPodsModel: String, Sendable, Equatable, Hashable, CaseIterable {
    case airPodsGen1_2
    case airPodsGen3
    case airPodsGen4
    case airPodsPro1
    case airPodsPro2
    case airPodsPro3
    case airPodsMax
    case powerbeatsPro2
    case powerbeatsFit
    case beatsSoloBuds
    case beatsStudioBudsPlus
    case beatsStudioPro
    case beatsSolo4
    case beatsFlex
    case beatsPill
    case beatsEarbuds
    case beatsHeadphones

    public var hasChargingCase: Bool {
        switch self {
        case .airPodsMax, .beatsHeadphones, .beatsStudioPro, .beatsSolo4, .beatsFlex, .beatsPill: false
        default: true
        }
    }

    public var isOverEar: Bool {
        switch self {
        case .airPodsMax, .beatsHeadphones, .beatsStudioPro, .beatsSolo4: true
        default: false
        }
    }

    /// Official macOS SF Symbol representing the matching charging case (or unit itself for non-case devices).
    public var caseSymbolName: String {
        switch self {
        case .airPodsGen1_2: return "airpods.chargingcase.wireless"
        case .airPodsGen3: return "airpods.gen3.chargingcase.wireless"
        case .airPodsGen4:
            if #available(macOS 15.2, *) {
                return "airpods.gen4.chargingcase.wireless"
            }
            return "airpods.gen3.chargingcase.wireless"
        case .airPodsPro1, .airPodsPro2, .airPodsPro3: return "airpodspro.chargingcase.wireless"
        case .airPodsMax: return "airpodsmax"
        case .powerbeatsPro2: return "beats.powerbeatspro.chargingcase"
        case .powerbeatsFit: return "beats.fitpro.chargingcase"
        case .beatsSoloBuds:
            if #available(macOS 15, *) { return "beats.solobuds.chargingcase" }
            return "beats.studiobuds.chargingcase"
        case .beatsStudioBudsPlus: return "beats.studiobuds.chargingcase"
        case .beatsEarbuds: return "earbuds.case"
        case .beatsStudioPro, .beatsSolo4, .beatsHeadphones: return "beats.headphones"
        case .beatsFlex: return "beats.earphones"
        case .beatsPill:
            if #available(macOS 15.0, *) {
                return "beats.pill"
            }
            return "hifispeaker.fill"
        }
    }

    /// Official macOS SF Symbol representing the headset or speaker itself.
    public var deviceSymbolName: String {
        switch self {
        case .airPodsGen1_2: return "airpods"
        case .airPodsGen3: return "airpods.gen3"
        case .airPodsGen4:
            if #available(macOS 15.2, *) {
                return "airpods.gen4"
            }
            return "airpods.gen3"
        case .airPodsPro1, .airPodsPro2, .airPodsPro3: return "airpodspro"
        case .airPodsMax: return "airpodsmax"
        case .powerbeatsPro2: return "beats.powerbeatspro"
        case .powerbeatsFit: return "beats.fitpro"
        case .beatsSoloBuds:
            if #available(macOS 15, *) { return "beats.solobuds" }
            return "beats.studiobuds"
        case .beatsStudioBudsPlus: return "beats.studiobuds"
        case .beatsEarbuds: return "earbuds"
        case .beatsFlex: return "beats.earphones"
        case .beatsStudioPro, .beatsSolo4, .beatsHeadphones: return "beats.headphones"
        case .beatsPill:
            if #available(macOS 15.0, *) {
                return "beats.pill"
            }
            return "hifispeaker.fill"
        }
    }

    /// Canonical Apple Bluetooth Product ID (Vendor 0x004C) for this hardware family.
    public var defaultProductID: UInt16 {
        switch self {
        case .airPodsGen1_2: 0x200F
        case .airPodsGen3: 0x2013
        case .airPodsGen4: 0x2019
        case .airPodsPro1: 0x200E
        case .airPodsPro2: 0x2024
        case .airPodsPro3: 0x2027
        case .airPodsMax: 0x202D
        case .powerbeatsPro2: 0x201D
        case .powerbeatsFit: 0x2012
        case .beatsSoloBuds: 0x2026
        case .beatsStudioBudsPlus: 0x2016
        case .beatsStudioPro: 0x2017
        case .beatsSolo4: 0x2025
        case .beatsFlex: 0x2010
        case .beatsPill: 0x202C
        case .beatsEarbuds: 0x200B
        case .beatsHeadphones: 0x2009
        }
    }

    /// Maps Apple Inc. (Vendor ID `0x004C`) Bluetooth Product IDs to their hardware generation.
    public init?(appleProductID: UInt16) {
        switch appleProductID {
        case 0x2002, 0x200F: self = .airPodsGen1_2
        case 0x2013: self = .airPodsGen3
        case 0x2019, 0x201B: self = .airPodsGen4
        case 0x200E: self = .airPodsPro1
        case 0x2014, 0x2024: self = .airPodsPro2
        case 0x2027: self = .airPodsPro3
        case 0x200A, 0x201F, 0x202D: self = .airPodsMax
        case 0x201D: self = .powerbeatsPro2
        case 0x2012, 0x202F: self = .powerbeatsFit
        case 0x2026: self = .beatsSoloBuds
        case 0x2011, 0x2016: self = .beatsStudioBudsPlus
        case 0x2017: self = .beatsStudioPro
        case 0x2025: self = .beatsSolo4
        case 0x2010: self = .beatsFlex
        case 0x202C: self = .beatsPill
        case 0x2003, 0x2005, 0x200B, 0x200D:
            self = .beatsEarbuds
        case 0x2006, 0x2009, 0x200C:
            self = .beatsHeadphones
        default:
            return nil
        }
    }

    /// Infers the AirPods / Beats generation from CoreAudio `modelName`, `modelUID`, or `deviceName`
    /// when a Bluetooth Product ID has not yet been read.
    public static func infer(from names: [String?]) -> AirPodsModel? {
        for raw in names {
            guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            let lower = name.lowercased()
            let compact = lower.filter { $0.isLetter || $0.isNumber }
            if compact.contains("airpodsmax") { return .airPodsMax }
            if compact.contains("airpodspro3") || lower.contains("airpods pro 3") { return .airPodsPro3 }
            if compact.contains("airpodspro2") || lower.contains("airpods pro 2") || lower.contains("airpods pro (2") {
                return .airPodsPro2
            }
            if compact.contains("airpodspro") { return .airPodsPro1 }
            if compact.contains("airpods4") || lower.contains("airpods 4") || lower.contains("airpods (4") {
                return .airPodsGen4
            }
            if compact.contains("airpods3") || lower.contains("airpods 3") || lower.contains("airpods (3") {
                return .airPodsGen3
            }
            if compact.contains("airpods1") || compact.contains("airpods2")
                || compact.contains("airpodsgen1") || compact.contains("airpodsgen2") {
                return .airPodsGen1_2
            }
            if compact.contains("beatsstudiopro") { return .beatsStudioPro }
            if compact.contains("beatssolo4") { return .beatsSolo4 }
            if compact.contains("beatssolobuds") { return .beatsSoloBuds }
            if compact.contains("beatsstudiobuds") { return .beatsStudioBudsPlus }
            if compact.contains("powerbeatspro2") { return .powerbeatsPro2 }
            if compact.contains("powerbeatsfit") || compact.contains("beatsfitpro") { return .powerbeatsFit }
            if compact.contains("beatsflex") { return .beatsFlex }
            if compact.contains("beatspill") { return .beatsPill }
            if compact.contains("beatssolo") || compact.contains("beatsstudio3") {
                return .beatsHeadphones
            }
            if compact.contains("powerbeats") {
                return .beatsEarbuds
            }
        }
        return nil
    }
}

package struct NotchAudioNotice: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case headphones
        case airPods
    }

    /// Each side is true outside its case, false inside it, and nil without a sensor reading.
    package struct Placement: Sendable, Equatable {
        package let left: Bool?
        package let right: Bool?

        package init(left: Bool? = nil, right: Bool? = nil) {
            self.left = left
            self.right = right
        }

        /// BTAudioHAL's global 'iesb' supplies two UInt32s in primary/secondary order.
        package init(halStates: [UInt32], primarySide: UInt32) {
            func outside(_ state: UInt32) -> Bool? {
                switch state {
                case 1, 2: true // in ear / outside the ear and case
                case 3: false   // in case
                default: nil
                }
            }
            guard halStates.count == 2, primarySide == 1 || primarySide == 2 else { self.init(); return }
            let leftIndex = primarySide == 1 ? 0 : 1
            self.init(left: outside(halStates[leftIndex]), right: outside(halStates[1 - leftIndex]))
        }

        package func supplementing(_ previous: Self) -> Self {
            Self(left: left ?? previous.left, right: right ?? previous.right)
        }

        func moved(since previous: Self) -> Bool {
            (previous.left != nil && left != nil && left != previous.left)
                || (previous.right != nil && right != nil && right != previous.right)
        }

        package var bothInCase: Bool { left == false && right == false }

        package var hasOutsideEar: Bool { left == true || right == true }
    }

    package func confirmingInsertion(_ reading: Placement) -> Self? {
        guard kind == .airPods, reading.left != true, reading.right != true else { return nil }
        let next = reading.supplementing(placement)
        guard next.moved(since: placement) else { return nil }
        return Self(id: id, kind: kind, model: model, productID: productID, displayName: displayName, battery: battery,
                    placement: next, previousPlacement: placement)
    }

    package func adoptingHALNotice(_ incoming: Self) -> Self {
        let mergedPlacement = incoming.placement.supplementing(placement)
        let mergedBattery: Battery? = if incoming.battery != nil || battery != nil {
            {
                let b = Battery(
                    leftPercent: incoming.battery?.leftPercent ?? battery?.leftPercent,
                    rightPercent: incoming.battery?.rightPercent ?? battery?.rightPercent,
                    casePercent: incoming.battery?.casePercent ?? battery?.casePercent,
                    mainPercent: incoming.battery?.mainPercent ?? battery?.mainPercent
                )
                return (b.hasEarReadings || b.casePercent != nil || b.mainPercent != nil) ? b : nil
            }()
        } else {
            nil
        }
        return Self(
            id: incoming.id,
            kind: incoming.kind,
            model: incoming.model ?? model,
            productID: incoming.productID ?? productID,
            displayName: incoming.displayName ?? displayName,
            battery: mergedBattery,
            placement: mergedPlacement,
            previousPlacement: mergedPlacement.moved(since: placement) ? placement : nil
        )
    }

    package var showsCaseReturn: Bool {
        guard let previousPlacement else { return false }
        return (previousPlacement.left == true && placement.left == false)
            || (previousPlacement.right == true && placement.right == false)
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
    package let model: AirPodsModel?
    package let productID: UInt16?
    package let displayName: String?
    package let battery: Battery?
    package let placement: Placement
    package let previousPlacement: Placement?

    package func artworkModel(title: String) -> AirPodsModel? {
        guard kind == .airPods else { return nil }
        if let model { return model }
        if let productID, let hardware = AirPodsModel(appleProductID: productID) { return hardware }
        if let inferred = AirPodsModel.infer(from: [displayName, title]) { return inferred }
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let compact = (name.isEmpty ? title : name).lowercased().filter { $0.isLetter || $0.isNumber }
        return compact == "airpods" ? .airPodsGen1_2 : nil
    }

    package init(id: String, kind: Kind, model: AirPodsModel? = nil, productID: UInt16? = nil,
                 displayName: String? = nil, battery: Battery? = nil,
                 placement: Placement = .init(), previousPlacement: Placement? = nil) {
        self.id = id
        self.kind = kind
        self.model = model
        self.productID = productID
        self.displayName = displayName
        self.battery = battery
        self.placement = placement
        self.previousPlacement = previousPlacement
    }
}

/// Active Noise Control listening mode reported by CoreAudio BTAudioHAL (`'lstm'`).
public enum AirPodsListeningMode: Int, Sendable, Equatable, CaseIterable {
    case off = 1
    case noiseCancellation = 2
    case transparency = 3
    case adaptive = 4

    public init?(halValue: UInt32) {
        switch halValue {
        case 1: self = .off
        case 2: self = .noiseCancellation
        case 3: self = .transparency
        case 4: self = .adaptive
        default: return nil
        }
    }

    public var titleKey: String {
        switch self {
        case .off: "notch.audio.mode.off"
        case .noiseCancellation: "notch.audio.mode.anc"
        case .transparency: "notch.audio.mode.transparency"
        case .adaptive: "notch.audio.mode.adaptive"
        }
    }
}

/// Notch Island notice emitted when an AirPods / BTAudioHAL headset changes its listening mode.
public struct AirPodsListeningModeNotice: Sendable, Equatable {
    public let id: UUID
    public let deviceKey: String
    public let deviceName: String
    public let mode: AirPodsListeningMode
    public let previousMode: AirPodsListeningMode?

    public init(
        id: UUID = UUID(),
        deviceKey: String,
        deviceName: String,
        mode: AirPodsListeningMode,
        previousMode: AirPodsListeningMode? = nil
    ) {
        self.id = id
        self.deviceKey = deviceKey
        self.deviceName = deviceName
        self.mode = mode
        self.previousMode = previousMode
    }
}

/// Tracks per-device listening mode baselines so initial connection stays silent and only real switches announce.
package struct AirPodsListeningModeTracker: Sendable {
    private var knownModes: [String: AirPodsListeningMode] = [:]

    package init() {}

    package mutating func update(deviceKey: String, deviceName: String, mode: AirPodsListeningMode?) -> AirPodsListeningModeNotice? {
        guard let mode else { return nil }
        guard let previous = knownModes[deviceKey] else {
            knownModes[deviceKey] = mode
            return nil
        }
        guard previous != mode else { return nil }
        knownModes[deviceKey] = mode
        return AirPodsListeningModeNotice(
            deviceKey: deviceKey,
            deviceName: deviceName,
            mode: mode,
            previousMode: previous
        )
    }

    package mutating func prune(keeping activeKeys: Set<String>) {
        knownModes = knownModes.filter { activeKeys.contains($0.key) }
    }

    package mutating func reset() {
        knownModes.removeAll()
    }
}

/// Recognizes physical headphone outputs and extracts display metadata for active AirPods.
package enum NotchAudioOutput {
    package enum Transport: Sendable {
        case builtIn, usb, bluetooth, other
    }

    package struct AirPodsDetails: Sendable, Equatable {
        package let isAirPods: Bool
        package let model: AirPodsModel?
        package let productID: UInt16?
        package let displayName: String?
        package let battery: NotchAudioNotice.Battery?

        package init(isAirPods: Bool, model: AirPodsModel? = nil, productID: UInt16? = nil,
                     displayName: String? = nil, battery: NotchAudioNotice.Battery? = nil) {
            self.isAirPods = isAirPods
            self.model = model
            self.productID = productID
            self.displayName = displayName
            self.battery = battery
        }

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
                        model: model ?? prior?.model,
                        productID: productID ?? prior?.productID,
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
        var matchedProducts: [String: Set<UInt16>] = [:]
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
                        if vendor.lowercased() == "0x004c", AirPodsModel(appleProductID: productID) != nil {
                            matchedProducts[address, default: []].insert(productID)
                        } else {
                            otherProducts.insert(address)
                        }
                    }
                }
            }
        }
        return addresses.reduce(into: [:]) { details, address in
            let pids = matchedProducts[address] ?? []
            let uniquePID = pids.count == 1 ? pids.first : nil
            let confirmed = uniquePID != nil && !otherProducts.contains(address)
            let resolvedPID = confirmed ? uniquePID : nil
            let resolvedModel = resolvedPID.flatMap(AirPodsModel.init(appleProductID:))
            let name = connectedNames[address]
            let battery = batteries[address].flatMap(unambiguousBattery)
            if confirmed || name != nil || battery != nil {
                details[address] = AirPodsDetails(isAirPods: confirmed, model: resolvedModel,
                                                  productID: resolvedPID, displayName: name, battery: battery)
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
        package fileprivate(set) var detachedAirPods: [String: NotchAudioNotice] = [:]
    }

    private struct Endpoint {
        var notice: NotchAudioNotice
        var announced: Bool
    }

    private var endpoints: [String: Endpoint] = [:]
    private var baselineOutputs: Set<String>?

    package init() {}

    /// Handle a sensor callback before a simultaneous HAL device removal discards the snapshot.
    package mutating func updatePlacement(_ reading: NotchAudioNotice.Placement, for key: String) -> NotchAudioNotice? {
        guard var endpoint = endpoints[key], endpoint.notice.kind == .airPods else { return nil }
        let prior = endpoint.notice
        let placement = reading.supplementing(prior.placement)
        guard placement != prior.placement else { return nil }
        let newlyOutside = (prior.placement.left == nil && placement.left == true)
            || (prior.placement.right == nil && placement.right == true)
        let moved = placement.moved(since: prior.placement)
            || (endpoint.announced && prior.placement != .init() && newlyOutside)
        let next = NotchAudioNotice(id: prior.id, kind: prior.kind, model: prior.model, productID: prior.productID,
                                    displayName: prior.displayName, battery: prior.battery,
                                    placement: placement, previousPlacement: moved ? prior.placement : nil)
        endpoint.notice = next
        endpoint.announced = endpoint.announced || moved
        endpoints[key] = endpoint
        return endpoint.announced ? next : nil
    }

    package mutating func update(_ outputs: [String: NotchAudioNotice.Kind], pendingBluetooth: Set<String> = [],
                                 models: [String: AirPodsModel] = [:], productIDs: [String: UInt16] = [:],
                                 displayNames: [String: String] = [:], batteries: [String: NotchAudioNotice.Battery] = [:],
                                 placements: [String: NotchAudioNotice.Placement] = [:]) -> Changes {
        let availableOutputs = Set(outputs.keys).union(pendingBluetooth)
        // An existing Bluetooth output may learn its AirPods identity just after monitoring starts.
        let baseline = baselineOutputs?.intersection(availableOutputs) ?? availableOutputs
        baselineOutputs = baseline
        var changes = Changes()
        for key in endpoints.keys.sorted() where !availableOutputs.contains(key) {
            if let endpoint = endpoints.removeValue(forKey: key) {
                if endpoint.announced { changes.removals.append(endpoint.notice.id) }
                if endpoint.notice.kind == .airPods { changes.detachedAirPods[key] = endpoint.notice }
            }
        }
        for key in outputs.keys.sorted() {
            guard let kind = outputs[key] else { continue }
            let model = models[key]
            let productID = productIDs[key]
            let displayName = displayNames[key]
            let battery = batteries[key]
            let reading = placements[key] ?? .init()
            if endpoints[key] != nil {
                let motion = updatePlacement(reading, for: key)
                guard var existing = endpoints[key] else { continue }
                let prior = existing.notice
                let resolvedModel = model ?? prior.model
                let resolvedPID = productID ?? prior.productID
                guard kind != prior.kind || resolvedModel != prior.model || resolvedPID != prior.productID
                        || displayName != prior.displayName || battery != prior.battery else {
                    if let motion { changes.updates.append(motion) }
                    continue
                }
                let notice = NotchAudioNotice(id: prior.id, kind: kind, model: resolvedModel, productID: resolvedPID,
                                              displayName: displayName, battery: battery,
                                              placement: prior.placement, previousPlacement: motion?.previousPlacement)
                existing.notice = notice
                endpoints[key] = existing
                if existing.announced { changes.updates.append(notice) }
                continue
            }
            let notice = NotchAudioNotice(id: UUID().uuidString, kind: kind, model: model, productID: productID,
                                          displayName: displayName, battery: battery, placement: reading)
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
