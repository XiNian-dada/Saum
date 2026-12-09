import Foundation

/// Parsed snapshot from an Apple Continuity BLE Proximity Pairing advertisement (`0x004C`, type `0x07`).
public struct AirPodsProximityPacket: Sendable, Equatable {
    public let productID: UInt16
    public let model: AirPodsModel
    public let leftPercent: Int?
    public let rightPercent: Int?
    public let casePercent: Int?
    public let leftCharging: Bool
    public let rightCharging: Bool
    public let caseCharging: Bool
    public let leftInEar: Bool
    public let rightInEar: Bool
    public let leftInCase: Bool
    public let rightInCase: Bool
    public let isLidOpen: Bool
    public let lidOpenCounter: UInt8
    public let rssi: Int

    public init(
        productID: UInt16,
        model: AirPodsModel,
        leftPercent: Int?,
        rightPercent: Int?,
        casePercent: Int?,
        leftCharging: Bool,
        rightCharging: Bool,
        caseCharging: Bool,
        leftInEar: Bool,
        rightInEar: Bool,
        leftInCase: Bool,
        rightInCase: Bool,
        isLidOpen: Bool,
        lidOpenCounter: UInt8,
        rssi: Int
    ) {
        self.productID = productID
        self.model = model
        self.leftPercent = leftPercent
        self.rightPercent = rightPercent
        self.casePercent = casePercent
        self.leftCharging = leftCharging
        self.rightCharging = rightCharging
        self.caseCharging = caseCharging
        self.leftInEar = leftInEar
        self.rightInEar = rightInEar
        self.leftInCase = leftInCase
        self.rightInCase = rightInCase
        self.isLidOpen = isLidOpen
        self.lidOpenCounter = lidOpenCounter
        self.rssi = rssi
    }

    public var anyInEar: Bool { leftInEar || rightInEar }

    package var audioBattery: NotchAudioNotice.Battery {
        if !model.hasChargingCase {
            return NotchAudioNotice.Battery(mainPercent: leftPercent ?? rightPercent ?? casePercent)
        }
        return NotchAudioNotice.Battery(
            leftPercent: leftPercent,
            rightPercent: rightPercent,
            casePercent: casePercent
        )
    }

    package var audioPlacement: NotchAudioNotice.Placement {
        if anyInEar {
            // Real AirPods Continuity beacons clear bit 0x04 (both-in-case) once either bud leaves
            // and clear charging on a 100%-full seated bud. When at least one ear is confirmed worn,
            // treat a non-worn bud still accompanied by an awake charging case as seated rather than
            // falsely lifting both ears.
            let leftOutside: Bool? = leftInEar ? true : (leftInCase || casePercent != nil ? false : nil)
            let rightOutside: Bool? = rightInEar ? true : (rightInCase || casePercent != nil ? false : nil)
            return NotchAudioNotice.Placement(left: leftOutside, right: rightOutside)
        }
        return NotchAudioNotice.Placement(
            left: leftInCase ? false : (leftPercent != nil ? true : nil),
            right: rightInCase ? false : (rightPercent != nil ? true : nil)
        )
    }

    /// Parses raw `CBAdvertisementDataManufacturerDataKey` bytes (starting with Apple Company ID `0x4C, 0x00`).
    /// Returns `nil` for non-Apple packets, non-proximity (`!= 0x07`) packets, or unsupported models.
    public static func parse(manufacturerData data: Data, rssi: Int) -> AirPodsProximityPacket? {
        // Minimum: 2 bytes company ID (0x4C, 0x00) + 9 bytes proximity payload (indices 0...8).
        guard data.count >= 11 else { return nil }
        let companyIndex = data.startIndex
        guard data[companyIndex] == 0x4C,
              data[data.index(after: companyIndex)] == 0x00 else { return nil }

        // Apple Continuity payload starts at index 2: [0x07, length, prefix, modelLo, modelHi, status, budsBat, chargeAndCase, lid, ...]
        let payloadStart = data.index(companyIndex, offsetBy: 2)
        func payloadByte(_ offset: Int) -> UInt8 {
            data[data.index(payloadStart, offsetBy: offset)]
        }
        guard payloadByte(0) == 0x07, payloadByte(1) >= 0x10 else { return nil }

        let productLow = payloadByte(3)
        let productHigh = payloadByte(4)
        let leProductID = UInt16(productLow) | (UInt16(productHigh) << 8)
        let beProductID = (UInt16(productLow) << 8) | UInt16(productHigh)
        let resolvedModel: AirPodsModel
        let resolvedProductID: UInt16
        if let m = AirPodsModel(appleProductID: leProductID) {
            resolvedModel = m
            resolvedProductID = leProductID
        } else if let m = AirPodsModel(appleProductID: beProductID) {
            resolvedModel = m
            resolvedProductID = beProductID
        } else {
            return nil
        }

        let status = payloadByte(5)
        let flipped = (status & 0x20) == 0
        let primaryInEar = (status & 0x02) != 0
        let secondaryInEar = (status & 0x08) != 0
        let leftInEar = flipped ? primaryInEar : secondaryInEar
        let rightInEar = flipped ? secondaryInEar : primaryInEar

        // Bit 0x04 indicates case-seated state, whereas bit 0x40 alternates periodically in real
        // AirPods Continuity beacons. Ignore 0x40 and derive in-case state reliably per ear below.
        let caseSeatedBit = (status & 0x04) != 0

        let budsByte = payloadByte(6)
        let highNibble = Int((budsByte >> 4) & 0x0F)
        let lowNibble = Int(budsByte & 0x0F)
        let leftRaw = flipped ? highNibble : lowNibble
        let rightRaw = flipped ? lowNibble : highNibble

        let chargeCaseByte = payloadByte(7)
        let chargeNibble = (chargeCaseByte >> 4) & 0x0F
        let leftCharging = (chargeNibble & (flipped ? 0x01 : 0x02)) != 0
        let rightCharging = (chargeNibble & (flipped ? 0x02 : 0x01)) != 0
        let caseCharging = (chargeNibble & 0x04) != 0
        let caseRaw = Int(chargeCaseByte & 0x0F)

        let leftPercent = decodeBatteryNibble(leftRaw)
        let rightPercent = decodeBatteryNibble(rightRaw)
        let casePercent = decodeBatteryNibble(caseRaw)

        let leftInCase = !leftInEar && (leftCharging || (caseSeatedBit && leftPercent != nil))
        let rightInCase = !rightInEar && (rightCharging || (caseSeatedBit && rightPercent != nil))

        let lidByte = payloadByte(8)
        let lidCounter = lidByte & 0x07
        // Require the case itself to be awake and reporting battery so buds-only broadcasts with a closed
        // pocketed case can never falsely trigger a lid-open showcase.
        let isLidOpen = resolvedModel.hasChargingCase && casePercent != nil && ((lidByte & 0x08) == 0)

        return AirPodsProximityPacket(
            productID: resolvedProductID,
            model: resolvedModel,
            leftPercent: leftPercent,
            rightPercent: rightPercent,
            casePercent: casePercent,
            leftCharging: leftCharging,
            rightCharging: rightCharging,
            caseCharging: caseCharging,
            leftInEar: leftInEar,
            rightInEar: rightInEar,
            leftInCase: leftInCase,
            rightInCase: rightInCase,
            isLidOpen: isLidOpen,
            lidOpenCounter: lidCounter,
            rssi: rssi
        )
    }

    private static func decodeBatteryNibble(_ nibble: Int) -> Int? {
        guard (0...10).contains(nibble) else { return nil }
        return nibble * 10
    }
}

/// Pure, deterministic state machine governing the AirPods open-case showcase lifecycle:
/// `idle` → `showcasing` (lid opened near Mac) → `handoffToConnected` (earbud worn or audio routed)
/// or `dismiss` (lid closed / timeout / manual close), with strict anti-spam suppression.
public struct AirPodsProximityStateMachine: Sendable {
    public enum Action: Sendable, Equatable {
        case none
        case presentShowcase(AirPodsProximityPacket)
        case updateShowcase(AirPodsProximityPacket)
        case handoffToConnected(AirPodsProximityPacket)
        case dismissShowcase
    }

    public struct ActiveShowcase: Sendable, Equatable {
        public var packet: AirPodsProximityPacket
        public let openedAt: Date
        public var lastSeenAt: Date
        public var lidClosedSince: Date?
    }

    public var pairedRSSIThreshold: Int = -64
    public var unpairedRSSIThreshold: Int = -54
    public var lidCloseDebounce: TimeInterval = 1.2
    public var staleTimeout: TimeInterval = 14.0
    public var suppressionCooldown: TimeInterval = 20.0

    public private(set) var active: ActiveShowcase?
    private var suppressedCounterByModel: [AirPodsModel: (counter: UInt8, until: Date)] = [:]

    public init() {}

    public mutating func ingest(
        _ packet: AirPodsProximityPacket,
        pairedModels: Set<AirPodsModel>,
        at now: Date
    ) -> Action {
        guard packet.model.hasChargingCase else { return .none }
        let matchesPaired = pairedModels.isEmpty ? false : pairedModels.contains(packet.model)
        if !pairedModels.isEmpty && !matchesPaired {
            return .none
        }
        let minRSSI = matchesPaired ? pairedRSSIThreshold : unpairedRSSIThreshold

        // 1. Currently showcasing this AirPods model
        if var current = active, current.packet.model == packet.model {
            current.lastSeenAt = now
            // Wearing either earbud immediately morphs the showcase smoothly into the connected wing card.
            if packet.anyInEar {
                active = nil
                suppressedCounterByModel[packet.model] = (packet.lidOpenCounter, now.addingTimeInterval(suppressionCooldown))
                return .handoffToConnected(packet)
            }
            if !packet.isLidOpen {
                let closedSince = current.lidClosedSince ?? now
                current.lidClosedSince = closedSince
                active = current
                if now.timeIntervalSince(closedSince) >= lidCloseDebounce {
                    active = nil
                    suppressedCounterByModel[packet.model] = (packet.lidOpenCounter, now.addingTimeInterval(suppressionCooldown))
                    return .dismissShowcase
                }
                return .none
            }
            current.lidClosedSince = nil
            current.packet = packet
            active = current
            return .updateShowcase(packet)
        }

        // 2. Idle (or different model): trigger only on nearby, open-lid, not-yet-worn case.
        guard active == nil,
              packet.isLidOpen,
              !packet.anyInEar,
              packet.rssi >= minRSSI,
              packet.rssi < 0 else {
            return .none
        }

        // Suppress repeated popups for the exact same lid-open session while within cooldown.
        if let sup = suppressedCounterByModel[packet.model] {
            if now < sup.until && sup.counter == packet.lidOpenCounter {
                return .none
            }
            if now >= sup.until || sup.counter != packet.lidOpenCounter {
                suppressedCounterByModel[packet.model] = nil
            }
        }

        active = ActiveShowcase(packet: packet, openedAt: now, lastSeenAt: now, lidClosedSince: nil)
        return .presentShowcase(packet)
    }

    /// Called when macOS routes Bluetooth audio to an AirPods model while its case-open showcase is open.
    public mutating func handleAudioConnected(model: AirPodsModel?, at now: Date) -> Action {
        guard let current = active else { return .none }
        if let model, model != current.packet.model { return .none }
        active = nil
        suppressedCounterByModel[current.packet.model] = (
            current.packet.lidOpenCounter,
            now.addingTimeInterval(suppressionCooldown)
        )
        return .handoffToConnected(current.packet)
    }

    /// Called when the user explicitly dismisses the showcase.
    public mutating func dismissManually(at now: Date) -> Action {
        guard let current = active else { return .none }
        active = nil
        suppressedCounterByModel[current.packet.model] = (
            current.packet.lidOpenCounter,
            now.addingTimeInterval(suppressionCooldown)
        )
        return .dismissShowcase
    }

    /// Periodic housekeeping to dismiss a showcase if BLE packets stop arriving (e.g. walked away / lid closed out of range).
    public mutating func tick(at now: Date) -> Action {
        guard let current = active else { return .none }
        if let closedSince = current.lidClosedSince, now.timeIntervalSince(closedSince) >= lidCloseDebounce {
            active = nil
            suppressedCounterByModel[current.packet.model] = (
                current.packet.lidOpenCounter,
                now.addingTimeInterval(suppressionCooldown)
            )
            return .dismissShowcase
        }
        if now.timeIntervalSince(current.lastSeenAt) >= staleTimeout {
            active = nil
            suppressedCounterByModel[current.packet.model] = (
                current.packet.lidOpenCounter,
                now.addingTimeInterval(suppressionCooldown)
            )
            return .dismissShowcase
        }
        return .none
    }

    public mutating func reset() {
        active = nil
        suppressedCounterByModel.removeAll()
    }
}
