import Darwin
import Foundation
import IOKit.ps
import SaumCore
import notify

/// Observes existing powerd records without starting a Bluetooth client.
/// Powerd notify signals trigger bounded refreshes. Archived per-ear timestamps reject stale charging state.
/// Troubleshooting: stop cancels notify tokens and refresh work before clearing address history.
@MainActor
final class AirPodsCasePowerMonitor {
    var onInsertion: ((String, NotchAudioNotice.Placement) -> Void)?

    private struct Ear: Sendable {
        var charging: Bool?
        var battery: ArchivedBattery?
    }

    private struct Sample: Sendable {
        let id: UUID
        var left: Ear
        var right: Ear
    }

    private struct EarHistory {
        let baseline: Ear
        let startedAt: CFAbsoluteTime
        var lastCharging: Bool?
        var firstUnconfirmedCharge: CFAbsoluteTime?

        init(_ baseline: Ear, at time: CFAbsoluteTime) {
            self.baseline = baseline
            startedAt = time
            lastCharging = baseline.charging
        }

        mutating func update(_ ear: Ear, at time: CFAbsoluteTime) -> Bool {
            guard let charging = ear.charging else { return false }
            if !charging {
                lastCharging = false
                firstUnconfirmedCharge = nil
                return false
            }
            defer { lastCharging = true }
            if lastCharging == false { return true }
            if lastCharging == nil, baseline.battery?.state == 1 {
                firstUnconfirmedCharge = time
            }
            // A previously absent source can become visible with old charging data. Require a
            // newer per-ear observation to corroborate its first appearance.
            guard let firstUnconfirmedCharge, let battery = ear.battery,
                  (2...4).contains(battery.state),
                  battery.seenAt > (baseline.battery?.seenAt ?? 0),
                  battery.seenAt >= max(startedAt, firstUnconfirmedCharge - 2),
                  battery.seenAt <= firstUnconfirmedCharge + 2 else { return false }
            self.firstUnconfirmedCharge = nil
            return true
        }
    }

    private struct History {
        let id: UUID
        var left: EarHistory
        var right: EarHistory
    }

    private var addresses: Set<String> = []
    private var histories: [String: History] = [:]
    private var tokens: [Int32] = []
    private var refreshTask: Task<Void, Never>?
    private var needsRefresh = false
    private var generation = 0
    private var addressRevision = 0

    deinit {
        for token in tokens { notify_cancel(token) }
        refreshTask?.cancel()
    }

    func watch(addresses: Set<String>) {
        let normalized = Set(addresses.compactMap(Self.normalizedAddress))
        guard normalized != self.addresses else { return }
        guard !normalized.isEmpty else {
            stop()
            return
        }
        self.addresses = normalized
        addressRevision &+= 1
        histories = histories.filter { normalized.contains($0.key) }
        if tokens.isEmpty {
            let generation = self.generation
            for suffix in ["attach", "source", "timeremaining"] {
                var token: Int32 = 0
                let result = notify_register_dispatch("com.apple.system.accpowersources." + suffix, &token, .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == generation else { return }
                        self.scheduleRefresh()
                    }
                }
                if result == NOTIFY_STATUS_OK { tokens.append(token) }
            }
        }
        scheduleRefresh()
    }

    func stop() {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        needsRefresh = false
        for token in tokens { notify_cancel(token) }
        tokens.removeAll()
        addresses.removeAll()
        histories.removeAll()
    }

    private func scheduleRefresh() {
        guard !addresses.isEmpty else { return }
        if refreshTask != nil {
            needsRefresh = true
            return
        }
        let generation = self.generation
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, let addresses = self?.addresses, let revision = self?.addressRevision else { return }
            self?.needsRefresh = false
            let result = await Task.detached(priority: .utility) {
                Samples.read(addresses: addresses)
            }.value
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            self.refreshTask = nil
            if revision == self.addressRevision { self.receive(result) }
            if self.needsRefresh { self.scheduleRefresh() }
        }
    }

    private func receive(_ result: Samples) {
        for (address, sample) in result.devices where addresses.contains(address) {
            guard var history = histories[address], history.id == sample.id else {
                histories[address] = History(id: sample.id, left: EarHistory(sample.left, at: result.time),
                                             right: EarHistory(sample.right, at: result.time))
                continue
            }
            let left = history.left.update(sample.left, at: result.time)
            let right = history.right.update(sample.right, at: result.time)
            histories[address] = history
            if left || right {
                onInsertion?(address, .init(left: left ? false : nil, right: right ? false : nil))
            }
        }
    }

    nonisolated private static func normalizedAddress(_ value: String) -> String? {
        let address = value.lowercased().filter { $0 != ":" && $0 != "-" }
        guard address.utf8.count == 12, address.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return address
    }

    private struct ArchivedBattery: Sendable {
        let state: Int
        let seenAt: CFAbsoluteTime
    }

    // Decode only the fields needed to match the paired address and reject stale battery reports.
    @objc(SaumAirPodsCaseBatteryDecoder)
    private final class BatteryDecoder: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let battery: ArchivedBattery

        init?(coder: NSCoder) {
            battery = ArchivedBattery(state: coder.decodeInteger(forKey: "aabs"), seenAt: coder.decodeDouble(forKey: "lstS"))
            super.init()
        }

        func encode(with coder: NSCoder) {}
    }

    @objc(SaumAirPodsCaseDeviceDecoder)
    private final class DeviceDecoder: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let address: String?
        let id: String?
        let left: ArchivedBattery?
        let right: ArchivedBattery?

        init?(coder: NSCoder) {
            address = coder.decodeObject(of: NSString.self, forKey: "bta") as String?
            id = coder.decodeObject(of: NSString.self, forKey: "idfb") as String?
            left = coder.containsValue(forKey: "bale") ? coder.decodeObject(of: BatteryDecoder.self, forKey: "bale")?.battery : nil
            right = coder.containsValue(forKey: "bari") ? coder.decodeObject(of: BatteryDecoder.self, forKey: "bari")?.battery : nil
            super.init()
        }

        func encode(with coder: NSCoder) {}
    }

    private struct Samples: Sendable {
        typealias CopyPowerSources = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?

        private static let copyPowerSources: CopyPowerSources? = {
            guard let image = dlopen("/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", RTLD_LAZY | RTLD_NOLOAD) else {
                return nil
            }
            defer { dlclose(image) }
            guard let symbol = dlsym(image, "IOPSCopyPowerSourcesByType") else { return nil }
            return unsafeBitCast(symbol, to: CopyPowerSources.self)
        }()

        let time: CFAbsoluteTime
        let devices: [String: Sample]

        static func read(addresses: Set<String>) -> Self {
            let time = CFAbsoluteTimeGetCurrent()
            var devices = readBindings(addresses: addresses)
            // The public snapshot excludes accessories. 4 is kIOPSSourceForAccessories.
            guard !devices.isEmpty, let snapshot = copyPowerSources?(4)?.takeRetainedValue(),
                  let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
                return Self(time: time, devices: [:])
            }
            for source in sources {
                guard let detail = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                      detail["Type"] as? String == "Accessory Source",
                      detail["Accessory Category"] as? String == "Headset",
                      let identifier = detail["Accessory Identifier"] as? String, let id = UUID(uuidString: identifier),
                      let address = devices.first(where: { $0.value.id == id })?.key, var sample = devices[address] else { continue }
                let parts = detail["Combined Parts"] as? [[String: Any]] ?? [detail]
                for part in parts {
                    guard let charging = part["Is Charging"] as? NSNumber, CFGetTypeID(charging) == CFBooleanGetTypeID() else { continue }
                    switch part["Part Identifier"] as? String {
                    case "Left": sample.left.charging = charging.boolValue
                    case "Right": sample.right.charging = charging.boolValue
                    default: break
                    }
                }
                devices[address] = sample
            }
            return Self(time: time, devices: devices)
        }

        private static func readBindings(addresses: Set<String>) -> [String: Sample] {
            guard let archive = CFPreferencesCopyAppValue("lastSeenBatteryInfosV2" as CFString, "com.apple.AudioAccessory" as CFString) as? Data,
                  let decoder = try? NSKeyedUnarchiver(forReadingFrom: archive) else { return [:] }
            decoder.requiresSecureCoding = true
            decoder.decodingFailurePolicy = .setErrorAndReturn
            decoder.setClass(DeviceDecoder.self, forClassName: "AADeviceBatteryInfo")
            decoder.setClass(BatteryDecoder.self, forClassName: "AABattery")
            let classes = [NSDictionary.self, NSMutableDictionary.self, NSString.self, DeviceDecoder.self, BatteryDecoder.self]
            let archivedDevices = decoder.decodeObject(of: classes, forKey: NSKeyedArchiveRootObjectKey) as? [String: DeviceDecoder]
            decoder.finishDecoding()
            guard decoder.error == nil, let archivedDevices else { return [:] }
            var devices: [String: Sample] = [:]
            var ambiguous: Set<String> = []
            for (key, device) in archivedDevices {
                guard let rawAddress = device.address, let address = normalizedAddress(rawAddress), addresses.contains(address),
                      let identifier = device.id, let id = UUID(uuidString: identifier), UUID(uuidString: key) == id else { continue }
                if devices[address] != nil { ambiguous.insert(address) }
                devices[address] = Sample(id: id, left: Ear(battery: device.left), right: Ear(battery: device.right))
            }
            for address in ambiguous { devices.removeValue(forKey: address) }
            return devices
        }
    }
}
