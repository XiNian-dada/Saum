import Foundation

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

    public enum AccessoryCategory: String, Hashable, Sendable {
        case generic
        case storage
        case display
        case iPhone
        case iPad

        public var isAppleMobileDevice: Bool {
            self == .iPhone || self == .iPad
        }
    }

    /// Distinct Apple mobile hardware generations inferred from USB descriptors (PID, CPID serial prefix,
    /// bus speed) or product metadata so iPhone and iPad silhouettes match the connected device's era.
    public enum AppleMobileDeviceVariant: String, Hashable, Sendable, CaseIterable {
        /// iPhone 8 and earlier: classic rounded bezel with top speaker and circular Touch ID Home button.
        case iPhoneClassic
        /// iPhone SE series: compact Touch ID Home-button chassis with signature SE colorway.
        case iPhoneSE
        /// iPhone X – 13 / 14 / 16e: edge-to-edge display with top Notch cutout.
        case iPhoneNotch
        /// iPhone 14 Pro / 15 / 16 / 17+: ultra-thin bezel with floating Dynamic Island pill.
        case iPhoneDynamicIsland
        /// Classic iPad (1–9 / Air 1–3 / mini 1–5): landscape wide bezels with Touch ID Home button.
        case iPadHomeButton
        /// iPad mini (6 / A17 Pro): compact 3:2 all-screen landscape chassis.
        case iPadMini
        /// iPad Pro / Air 4+ / iPad 10+: thin-bezel all-screen landscape flagship.
        case iPadPro

        public var isIPad: Bool {
            switch self {
            case .iPadHomeButton, .iPadMini, .iPadPro: true
            case .iPhoneClassic, .iPhoneSE, .iPhoneNotch, .iPhoneDynamicIsland: false
            }
        }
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
    public var volumeURL: URL?
    public let id: UInt64
    public let name: String
    /// A port can be reused by a new attachment with a different registry ID.
    public let port: UInt32?
    public let kind: Kind
    public var isVolume: Bool { kind == .volumeReady }
    /// A clean disconnect alone does not tell us whether the device was a drive or a cable.
    public let isStorageDevice: Bool
    /// Hardware device family preserved from attachment through disconnect (iPhone, iPad, storage, display, generic).
    public let category: AccessoryCategory
    /// Specific Apple mobile hardware era (e.g. Dynamic Island, Notch, SE, Classic Home, iPad Pro/mini/Home).
    public let mobileVariant: AppleMobileDeviceVariant?

    public init(id: UInt64, name: String = "", kind: Kind, port: UInt32? = nil, usage: Usage? = nil,
                isStorageDevice: Bool = false, category: AccessoryCategory? = nil,
                mobileVariant: AppleMobileDeviceVariant? = nil, volumeURL: URL? = nil) {
        self.volumeURL = volumeURL
        self.usage = usage
        self.id = id
        self.name = name
        let resolvedStorage: Bool = switch kind {
        case .storageConnected, .volumeReady, .ejected, .unsafeRemoval: true
        case .disconnected: isStorageDevice || category == .storage
        default: false
        }
        self.isStorageDevice = resolvedStorage
        let resolvedCategory: AccessoryCategory
        if let category {
            resolvedCategory = kind.isDisplay ? .display : (resolvedStorage ? .storage : category)
        } else if let mobileVariant {
            resolvedCategory = kind.isDisplay ? .display : (resolvedStorage ? .storage : (mobileVariant.isIPad ? .iPad : .iPhone))
        } else if kind.isDisplay {
            resolvedCategory = .display
        } else if resolvedStorage {
            resolvedCategory = .storage
        } else {
            resolvedCategory = .generic
        }
        self.category = resolvedCategory
        if resolvedCategory == .iPhone {
            self.mobileVariant = (mobileVariant?.isIPad == false) ? mobileVariant : .iPhoneDynamicIsland
        } else if resolvedCategory == .iPad {
            self.mobileVariant = (mobileVariant?.isIPad == true) ? mobileVariant : .iPadPro
        } else {
            self.mobileVariant = nil
        }
        self.kind = kind
        self.port = port
    }
}

public struct USBConnections: Sendable {
    private enum State: Sendable {
        case pending, known(name: String, isStorage: Bool, category: USBConnectionNotice.AccessoryCategory, mobileVariant: USBConnectionNotice.AppleMobileDeviceVariant?)
    }
    private var devices: [UInt64: State] = [:]
    private var ports: [UInt64: UInt32] = [:]
    /// Partition names are local to the boot. Track them separately so reinserting a card into
    /// an already-connected reader works, and mounting a second partition doesn't replay the card.
    private var volumes: [String: UInt64] = [:]
    private var unconfirmedRemovals: Set<UInt64> = []
    public func deviceID(forDisk disk: String) -> UInt64? { volumes[disk] }
    public init() {}

    /// Classifies Apple USB mobile devices (iPhone / iPad) using Apple's USB Vendor ID (`0x05AC`),
    /// known USB Product IDs, and fallback product string matching for Apple-vendor endpoints only.
    public static func classifyAccessory(vendorID: UInt16?, productID: UInt16?, productName: String) -> USBConnectionNotice.AccessoryCategory {
        classifyAppleMobileDevice(vendorID: vendorID, productID: productID, productName: productName).category
    }

    /// Classifies both the device category and hardware era from standard public USB descriptors
    /// (`idVendor`, `idProduct`, `USB Product Name`, `USB Serial Number` Apple Silicon CPID prefix, and `Device Speed`).
    public static func classifyAppleMobileDevice(
        vendorID: UInt16?,
        productID: UInt16?,
        productName: String,
        serialNumber: String? = nil,
        deviceSpeed: Int? = nil
    ) -> (category: USBConnectionNotice.AccessoryCategory, variant: USBConnectionNotice.AppleMobileDeviceVariant?) {
        guard vendorID == 0x05AC else { return (.generic, nil) }

        let legacyIPhonePIDs: Set<UInt16> = [0x1290, 0x1292, 0x1294, 0x1297, 0x129C, 0x12A0]
        let legacyIPadPIDs: Set<UInt16> = [0x129A, 0x129F, 0x12A2, 0x12A3, 0x12A4, 0x12A5, 0x12A6, 0x12A9]

        let words = productName.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var category: USBConnectionNotice.AccessoryCategory = .generic
        if let productID {
            if legacyIPhonePIDs.contains(productID) || productID == 0x12A8 {
                category = .iPhone
            } else if legacyIPadPIDs.contains(productID) || productID == 0x12AB {
                category = .iPad
            }
        }
        if category == .generic {
            if words.contains("iphone") { category = .iPhone }
            else if words.contains("ipad") { category = .iPad }
        }
        guard category.isAppleMobileDevice else { return (.generic, nil) }

        let cpid = parseAppleSiliconCPID(from: serialNumber)
        let isLegacy40CharUDID = isLegacyHexUDID(serialNumber)

        if category == .iPhone {
            if let named = inferIPhoneVariant(from: words) {
                return (.iPhone, named)
            }
            if let productID, legacyIPhonePIDs.contains(productID) {
                return (.iPhone, .iPhoneClassic)
            }
            if let deviceSpeed, deviceSpeed >= 3 {
                // SuperSpeed USB 3 (5/10 Gbps) on iPhone is exclusive to USB-C Pro models (15 Pro+).
                return (.iPhone, .iPhoneDynamicIsland)
            }
            if let cpid {
                switch cpid {
                case 0x8020, 0x8030, 0x8101, 0x8110:
                    // A12 (XS/XR), A13 (11), A14 (12), A15 (13 / 14) -> Notch era
                    return (.iPhone, .iPhoneNotch)
                case 0x8120...:
                    // A16 (14 Pro / 15), A17 Pro (15 Pro), A18 (16), A19 (17+) -> Dynamic Island era
                    return (.iPhone, .iPhoneDynamicIsland)
                default:
                    return (.iPhone, .iPhoneClassic)
                }
            }
            if isLegacy40CharUDID {
                return (.iPhone, .iPhoneClassic)
            }
            return (.iPhone, .iPhoneDynamicIsland)
        } else {
            if let named = inferIPadVariant(from: words) {
                return (.iPad, named)
            }
            if let productID, legacyIPadPIDs.contains(productID) {
                return (.iPad, .iPadHomeButton)
            }
            if let cpid {
                switch cpid {
                case 0x8020, 0x8030:
                    // A12 (iPad 8 / Air 3 / mini 5) & A13 (iPad 9) -> Classic Touch ID Home-button iPads
                    return (.iPad, .iPadHomeButton)
                case 0x8110, 0x8130:
                    // A15 (iPad mini 6) & A17 Pro (iPad mini A17 Pro) -> exclusively iPad mini
                    return (.iPad, .iPadMini)
                default:
                    // A12X/Z, A14, M1, M2, M3, M4, A16 -> All-screen iPad Pro / Air / 10+
                    return (.iPad, .iPadPro)
                }
            }
            if let deviceSpeed, deviceSpeed >= 3 {
                return (.iPad, .iPadPro)
            }
            if isLegacy40CharUDID {
                return (.iPad, .iPadHomeButton)
            }
            return (.iPad, .iPadPro)
        }
    }

    private static func inferIPhoneVariant(from words: [String]) -> USBConnectionNotice.AppleMobileDeviceVariant? {
        if words.contains("se") { return .iPhoneSE }
        if words.contains("16e") { return .iPhoneNotch }
        if words.contains("17") || words.contains("16") || words.contains("15") {
            return .iPhoneDynamicIsland
        }
        if words.contains("14") {
            return words.contains("pro") ? .iPhoneDynamicIsland : .iPhoneNotch
        }
        if words.contains("13") || words.contains("12") || words.contains("11")
            || words.contains("xs") || words.contains("xr") || words.contains("x") {
            return .iPhoneNotch
        }
        if words.contains("8") || words.contains("7") || words.contains("6s") || words.contains("6")
            || words.contains("5s") || words.contains("5c") || words.contains("5")
            || words.contains("4s") || words.contains("4") || words.contains("3gs") || words.contains("3g") {
            return .iPhoneClassic
        }
        return nil
    }

    private static func inferIPadVariant(from words: [String]) -> USBConnectionNotice.AppleMobileDeviceVariant? {
        let classicNums: Set<String> = ["1", "2", "3", "4", "5", "6", "7", "8", "9"]
        if words.contains("mini") {
            if words.contains(where: { ["1", "2", "3", "4", "5"].contains($0) }) {
                return .iPadHomeButton
            }
            return .iPadMini
        }
        if words.contains("pro") || words.contains("10") || words.contains("11") || words.contains("a16")
            || words.contains("m1") || words.contains("m2") || words.contains("m3") || words.contains("m4") {
            return .iPadPro
        }
        if words.contains("air") {
            if words.contains(where: { ["1", "2", "3"].contains($0) }) {
                return .iPadHomeButton
            }
            return .iPadPro
        }
        if words.contains(where: { classicNums.contains($0) }) {
            return .iPadHomeButton
        }
        return nil
    }

    /// Extracts the 16-bit Apple Silicon CPID from a modern 24-hex-digit UDID (`0000<CPID>-<ECID>` or `0000<CPID><ECID>`).
    private static func parseAppleSiliconCPID(from serial: String?) -> UInt16? {
        guard let serial else { return nil }
        let hex = serial.uppercased().filter { $0.isHexDigit }
        guard hex.count == 24, hex.hasPrefix("0000") else { return nil }
        let start = hex.index(hex.startIndex, offsetBy: 4)
        let end = hex.index(start, offsetBy: 4)
        return UInt16(hex[start..<end], radix: 16)
    }

    private static func isLegacyHexUDID(_ serial: String?) -> Bool {
        guard let serial else { return false }
        let trimmed = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 40 && trimmed.allSatisfy(\.isHexDigit)
    }

    public mutating func attach(id: UInt64, existing: Bool = false, existingName: String = "", existingIsStorage: Bool = false,
                                existingCategory: USBConnectionNotice.AccessoryCategory = .generic,
                                existingMobileVariant: USBConnectionNotice.AppleMobileDeviceVariant? = nil,
                                port: UInt32? = nil) -> Bool {
        guard devices[id] == nil else { return false }
        ports[id] = port
        let resolvedCategory: USBConnectionNotice.AccessoryCategory = existingIsStorage ? .storage : existingCategory
        devices[id] = existing ? .known(name: existingName, isStorage: existingIsStorage, category: resolvedCategory, mobileVariant: existingIsStorage ? nil : existingMobileVariant) : .pending
        return !existing
    }

    public mutating func announceDevice(id: UInt64, name: String, isStorage: Bool,
                                        category: USBConnectionNotice.AccessoryCategory = .generic,
                                        mobileVariant: USBConnectionNotice.AppleMobileDeviceVariant? = nil) -> USBConnectionNotice? {
        guard case .pending = devices[id] else { return nil }
        let resolvedCategory: USBConnectionNotice.AccessoryCategory = isStorage ? .storage : category
        let resolvedVariant = isStorage ? nil : mobileVariant
        devices[id] = .known(name: name, isStorage: isStorage, category: resolvedCategory, mobileVariant: resolvedVariant)
        return USBConnectionNotice(id: id, name: name, kind: isStorage ? .storageConnected : .accessory,
                                   port: ports[id], category: resolvedCategory, mobileVariant: resolvedVariant)
    }

    public mutating func mount(id: UInt64, disk: String, name: String, existing: Bool = false, usage: USBConnectionNotice.Usage? = nil) -> USBConnectionNotice? {
        guard volumes[disk] != id else { return nil }
        let firstVolume = !volumes.values.contains(id)
        volumes[disk] = id
        if firstVolume { unconfirmedRemovals.remove(id) }
        guard firstVolume else { return nil }
        devices[id] = .known(name: name, isStorage: true, category: .storage, mobileVariant: nil)
        guard !existing else { return nil }
        return USBConnectionNotice(id: id, name: name, kind: .volumeReady, port: ports[id], usage: usage)
    }

    /// DA may report media disappearance before the USB termination. A vanished disk alone
    /// cannot certify a clean unmount; preserve that distinction until the physical removal.
    public mutating func unmount(disk: String, confirmed: Bool) -> USBConnectionNotice? {
        guard let id = volumes.removeValue(forKey: disk) else { return nil }
        if !confirmed { unconfirmedRemovals.insert(id) }
        guard !volumes.values.contains(id), !unconfirmedRemovals.contains(id),
              case let .known(name, _, _, _) = devices[id] else { return nil }
        return USBConnectionNotice(id: id, name: name, kind: .ejected, port: ports[id])
    }

    @discardableResult
    public mutating func detach(id: UInt64) -> USBConnectionNotice? {
        guard let state = devices.removeValue(forKey: id) else { return nil }
        let unconfirmed = unconfirmedRemovals.remove(id) != nil
        let unsafeRemoval = volumes.values.contains(id) || unconfirmed
        volumes = volumes.filter { $0.value != id }
        let (name, isStorage, category, variant): (String, Bool, USBConnectionNotice.AccessoryCategory, USBConnectionNotice.AppleMobileDeviceVariant?) = switch state {
        case .pending: ("", false, .generic, nil)
        case let .known(name, storage, category, variant): (name, storage, category, variant)
        }
        let port = ports.removeValue(forKey: id)
        // A re-enumerated device can already own this port when the old termination arrives.
        if let port, ports.values.contains(port) { return nil }
        return USBConnectionNotice(id: id, name: name, kind: unsafeRemoval ? .unsafeRemoval : .disconnected,
                                   port: port, isStorageDevice: isStorage, category: category, mobileVariant: variant)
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
