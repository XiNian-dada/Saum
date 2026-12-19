import CoreAudio
import Foundation
import SaumCore

/// Observes read-only HAL metadata. A new available output is a connection, even if it is not selected.
/// Architecture: tracks output routes plus optional AirPods ear and listening-mode properties with generation-scoped listeners.
/// Troubleshooting: callbacks must use the main dispatch queue and exact registered block for reliable stop/restart cleanup.
@MainActor
final class NotchAudioMonitor {
    var onNotice: ((NotchAudioNotice) -> Void)?
    var onUpdate: ((NotchAudioNotice) -> Void)?
    var onRemoval: ((String) -> Void)?
    var onListeningModeChanged: ((AirPodsListeningModeNotice) -> Void)?

    /// Architecture: binds one HAL object, selector, scope, and element for observers and typed readers.
    /// Invariant: listener removal reuses the same address and block on the main dispatch queue.
    /// Troubleshooting: optional AirPods properties can vanish. Unregister first, then re-check exists before resubscribing.
    struct Property: Hashable {
        static let systemObject = AudioObjectID(kAudioObjectSystemObject)

        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let element: AudioObjectPropertyElement

        init(
            _ object: AudioObjectID,
            _ selector: AudioObjectPropertySelector,
            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
            _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
        ) {
            self.object = object
            self.selector = selector
            self.scope = scope
            self.element = element
        }

        init(_ object: AudioObjectID, address: AudioObjectPropertyAddress) {
            self.init(object, address.mSelector, address.mScope, address.mElement)
        }

        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        }

        var exists: Bool {
            var address = self.address
            return AudioObjectHasProperty(object, &address)
        }

        /// All HAL blocks use the main dispatch queue, so their actor-isolated state is never read on a HAL thread.
        /// Removal must use the same queue and block, even after the optional property disappears.
        @discardableResult
        func setListener(_ block: @escaping AudioObjectPropertyListenerBlock, enabled: Bool) -> Bool {
            var address = self.address
            if enabled {
                return AudioObjectHasProperty(object, &address)
                    && AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr
            }
            return AudioObjectRemovePropertyListenerBlock(object, &address, .main, block) == noErr
        }

        func read(into value: UnsafeMutableRawPointer, size: inout UInt32) -> OSStatus {
            var address = self.address
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, value)
        }

        func readUInt32Values() -> [UInt32]? {
            var address = self.address
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
                  Int(size).isMultiple(of: MemoryLayout<UInt32>.stride) else { return nil }
            let count = Int(size) / MemoryLayout<UInt32>.stride
            guard count > 0 else { return [] }
            var values = [UInt32](repeating: 0, count: count)
            let result = values.withUnsafeMutableBytes { buffer in
                guard let baseAddress = buffer.baseAddress else { return kAudioHardwareBadObjectError }
                return read(into: baseAddress, size: &size)
            }
            guard result == noErr else { return nil }
            return Array(values.prefix(Int(size) / MemoryLayout<UInt32>.stride))
        }

        func readUInt32() -> UInt32? {
            readValue(as: UInt32.self)
        }

        func readValue<Value>(as type: Value.Type) -> Value? {
            guard exists else { return nil }
            let storage = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<Value>.size, alignment: MemoryLayout<Value>.alignment)
            defer { storage.deallocate() }
            var size = UInt32(MemoryLayout<Value>.size)
            guard read(into: storage, size: &size) == noErr, size == UInt32(MemoryLayout<Value>.size) else { return nil }
            return storage.load(as: type)
        }

        func readString() -> String? {
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: value))
            guard read(into: &value, size: &size) == noErr, let string = value?.takeRetainedValue() else { return nil }
            return string as String
        }
    }

    private static let system = Property.systemObject
    private static let devices = Property(system, kAudioHardwarePropertyDevices)
    private static let output = kAudioDevicePropertyScopeOutput
    private static let builtInHeadphoneSources: Set<UInt32> = [0x6864706e, 0x68647068] // 'hdpn', 'hdph'
    private static let builtInSpeakerSource: UInt32 = 0x6973706b // 'ispk'
    // Read-only optional BTAudioHAL properties, using global scope / main element.
    private static let budStates: UInt32 = 0x69657362 // 'iesb', [primary, secondary]
    private static let primaryBudSide: UInt32 = 0x70726973 // 'pris'
    private static let earDetectionEnabled: UInt32 = 0x69656465 // 'iede'
    private static let listeningModeSelector: UInt32 = 0x6c73746d // 'lstm', 1=Off, 2=ANC, 3=Transparency, 4=Adaptive

    private struct BluetoothIdentity {
        enum Lookup {
            case initial
            case retry(at: ContinuousClock.Instant)
            case complete
        }

        let address: String
        let requestID = UUID()
        var recognizedByHAL: Bool
        var lookup: Lookup = .initial
        var details: NotchAudioOutput.AirPodsDetails?
    }

    private var connectionState = NotchAudioConnections()
    private var listener: AudioObjectPropertyListenerBlock?
    private var registrations: Set<Property> = []
    private var generation = 0
    private var refreshTask: Task<Void, Never>?
    private var bluetoothIdentityTask: Task<Void, Never>?
    private var bluetoothRetryTask: Task<Void, Never>?
    private var bluetoothBaseline: Set<String>?
    private var bluetoothIdentities: [String: BluetoothIdentity] = [:]
    private let casePower = AirPodsCasePowerMonitor()
    private var budListeners: [AudioObjectID: (key: String, block: AudioObjectPropertyListenerBlock)] = [:]
    private var listeningModeListeners: [AudioObjectID: (key: String, name: String, block: AudioObjectPropertyListenerBlock)] = [:]
    private var listeningModeTracker = AirPodsListeningModeTracker()
    private var pendingBudRefresh: [String: Task<Void, Never>] = [:]
    private var lastBudEvent: [String: NotchAudioNotice.Placement] = [:]
    private var recentDetachments: [String: (notice: NotchAudioNotice, expiry: Task<Void, Never>)] = [:]
    private var recentUSBHeadphones: [String: (name: String, connectedAt: ContinuousClock.Instant)] = [:]

    func recognizesUSBHeadphone(named name: String) -> Bool {
        let now = ContinuousClock.now
        return recentUSBHeadphones.values.contains { $0.name == name && $0.connectedAt.duration(to: now) < .seconds(1) }
    }

    func start() {
        guard listener == nil else { return }
        generation &+= 1
        casePower.onInsertion = { [weak self] address, reading in
            self?.handleCasePower(address: address, reading: reading)
        }
        listener = makeListener { $0.scheduleRefresh() }
        updateRegistrations(to: [Self.devices, Property(Self.system, kAudioHardwarePropertyDefaultOutputDevice)])
        refresh()
    }

    func stop() {
        guard listener != nil else { return }
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        bluetoothIdentityTask?.cancel()
        bluetoothIdentityTask = nil
        bluetoothRetryTask?.cancel()
        bluetoothRetryTask = nil
        bluetoothIdentities.removeAll()
        bluetoothBaseline = nil
        updateBudListeners([:])
        updateListeningModeListeners([:])
        listeningModeTracker.reset()
        for task in pendingBudRefresh.values { task.cancel() }
        pendingBudRefresh.removeAll()
        lastBudEvent.removeAll()
        for entry in recentDetachments.values { entry.expiry.cancel() }
        recentDetachments.removeAll()
        casePower.stop()
        updateRegistrations(to: [])
        listener = nil
        connectionState = NotchAudioConnections()
        recentUSBHeadphones.removeAll()
    }

    /// Coalesce list, stream and route callbacks without extending the first event's 90 ms settling window.
    /// Refresh only after that window so a partially published route is not mistaken for a disconnection.
    private func scheduleRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self else { return }
            self.refreshTask = nil
            self.refresh()
        }
    }

    /// Generation checks reject queued callbacks from a stopped or restarted monitoring session.
    private func makeListener(_ action: @escaping @MainActor @Sendable (NotchAudioMonitor) -> Void) -> AudioObjectPropertyListenerBlock {
        let generation = generation
        return { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                action(self)
            }
        }
    }

    private func refresh() {
        guard let devices = Self.devices.readUInt32Values() else { return }
        var watched: Set<Property> = [Self.devices, Property(Self.system, kAudioHardwarePropertyDefaultOutputDevice)]
        var connected: [String: NotchAudioNotice.Kind] = [:]
        var bluetoothOutputs: Set<String> = []
        var pendingBluetooth: Set<String> = []
        var bluetoothCandidates: [String: String] = [:]
        var knownAirPods: Set<String> = []
        var airPodsNames: [String: String] = [:]
        var airPodsModels: [String: AirPodsModel] = [:]
        var airPodsProductIDs: [String: UInt16] = [:]
        var batteries: [String: NotchAudioNotice.Battery] = [:]
        var budDevices: [AudioObjectID: String] = [:]
        var modeDevices: [AudioObjectID: (key: String, name: String)] = [:]
        var placements: [String: NotchAudioNotice.Placement] = [:]
        var usbNames: [String: String] = [:]
        for device in devices {
            let (alive, streams) = (
                Property(device, kAudioDevicePropertyDeviceIsAlive),
                Property(device, kAudioDevicePropertyStreams, Self.output)
            )
            let transport = Self.transport(of: device)
            guard transport != .other else { continue }
            watched.formUnion([alive, streams])

            let jack = Property(device, kAudioDevicePropertyJackIsConnected, Self.output)
            let source = Property(device, kAudioDevicePropertyDataSource, Self.output)
            let sources = Property(device, kAudioDevicePropertyDataSources, Self.output)
            if transport == .builtIn { watched.formUnion([jack, source, sources]) }

            guard let isAlive = alive.readUInt32(), isAlive != 0,
                  let outputStreams = streams.readUInt32Values(), !outputStreams.isEmpty else { continue }
            let terminals = outputStreams.map { Property($0, kAudioStreamPropertyTerminalType) }
            watched.formUnion(terminals)

            let uid = Property(device, kAudioDevicePropertyDeviceUID).readString() ?? "object:\(device)"
            let key = switch transport {
            case .builtIn: "built-in-headphone-jack"
            case .bluetooth: NotchAudioOutput.bluetoothConnectionKey(uid)
            default: uid
            }
            let headphoneTerminal = terminals.contains { property in
                let terminal = property.readUInt32()
                // Apple drivers may expose the USB Audio terminal code directly instead of the HAL FourCC.
                return terminal == kAudioStreamTerminalTypeHeadphones || terminal == 0x0302 || terminal == 0x0402
            }
            let deviceName = transport == .bluetooth ? Property(device, kAudioObjectPropertyName).readString() : nil
            var kind: NotchAudioNotice.Kind?
            if transport == .builtIn {
                let connectedJack = jack.readUInt32().map { $0 != 0 }
                let dedicatedOutput = uid.hasPrefix("BuiltInHeadphoneOutput")
                let selectedSources = source.readUInt32Values() ?? []
                let selectedHeadphones = selectedSources.contains(where: Self.builtInHeadphoneSources.contains)
                let terminalIsActive = headphoneTerminal && (connectedJack == true || !selectedSources.contains(Self.builtInSpeakerSource))
                kind = NotchAudioOutput.kind(transport: transport, headphoneTerminal: terminalIsActive,
                                             jackConnected: connectedJack, builtInHeadphoneRoute: dedicatedOutput || selectedHeadphones)
            } else {
                kind = Self.externalKind(of: device, transport: transport, headphoneTerminal: headphoneTerminal, deviceName: deviceName)
            }
            if transport == .bluetooth {
                bluetoothOutputs.insert(key)
                if kind == .airPods { knownAirPods.insert(key) }
                let details = bluetoothIdentities[key]?.details
                if kind == nil, headphoneTerminal, details?.isAirPods == true { kind = .airPods }
                if (kind == .airPods || headphoneTerminal), let address = NotchAudioOutput.bluetoothAddress(uid) {
                    bluetoothCandidates[key] = address
                }
                if kind == .airPods {
                    airPodsNames[key] = NotchAudioOutput.cleanedDisplayName(deviceName) ?? details?.displayName
                    if let pid = details?.productID {
                        airPodsProductIDs[key] = pid
                    }
                    let inferredModel = details?.model ?? AirPodsModel.infer(from: [
                        Property(device, kAudioObjectPropertyModelName).readString(),
                        Property(device, kAudioDevicePropertyModelUID).readString(),
                        deviceName,
                        details?.displayName
                    ])
                    if let inferredModel {
                        airPodsModels[key] = inferredModel
                    }
                    batteries[key] = details?.battery
                    if let position = Self.readPlacement(device) {
                        budDevices[device] = key
                        placements[key] = position.supplementing(placements[key] ?? .init())
                    }
                }
                if Self.supportsListeningMode(device) {
                    let resolvedName = NotchAudioOutput.cleanedDisplayName(deviceName) ?? details?.displayName ?? "AirPods"
                    modeDevices[device] = (key, resolvedName)
                }
                if kind == nil { pendingBluetooth.insert(key) }
            }
            guard let kind else { continue }
            connected[key] = kind
            if transport == .usb, let name = Property(device, kAudioObjectPropertyName).readString(), !name.isEmpty {
                usbNames[key] = name
            }
        }
        for key in lastBudEvent.keys.filter({ !bluetoothOutputs.contains($0) }) {
            pendingBudRefresh.removeValue(forKey: key)?.cancel()
            if let reading = lastBudEvent.removeValue(forKey: key),
               let update = connectionState.updatePlacement(reading, for: key) { onUpdate?(update) }
        }
        updateRegistrations(to: watched)
        updateBudListeners(budDevices)
        updateListeningModeListeners(modeDevices)
        updateBluetoothIdentities(available: bluetoothOutputs, candidates: bluetoothCandidates, recognizedByHAL: knownAirPods)
        let changes = connectionState.update(connected, pendingBluetooth: pendingBluetooth,
                                             models: airPodsModels, productIDs: airPodsProductIDs,
                                             displayNames: airPodsNames, batteries: batteries, placements: placements)
        for key in bluetoothOutputs { recentDetachments.removeValue(forKey: key)?.expiry.cancel() }
        for (key, notice) in changes.detachedAirPods where notice.placement.hasOutsideEar {
            let expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, let self, self.recentDetachments[key]?.notice.id == notice.id else { return }
                recentDetachments.removeValue(forKey: key)
                syncCasePower()
            }
            recentDetachments[key] = (notice, expiry)
        }
        syncCasePower()
        let now = ContinuousClock.now
        recentUSBHeadphones = recentUSBHeadphones.filter { key, endpoint in
            usbNames[key] == endpoint.name && endpoint.connectedAt.duration(to: now) < .seconds(1)
        }
        for key in changes.newEndpointKeys {
            if let name = usbNames[key] { recentUSBHeadphones[key] = (name, now) }
        }
        let generation = self.generation
        for id in changes.removals where self.generation == generation { onRemoval?(id) }
        for notice in changes.arrivals where self.generation == generation { onNotice?(notice) }
        for notice in changes.updates where self.generation == generation { onUpdate?(notice) }
    }

    private func syncCasePower() {
        let keys = Set(budListeners.values.map(\.key)).union(recentDetachments.keys)
        casePower.watch(addresses: Set(keys.compactMap {
            $0.hasPrefix("bluetooth:") ? String($0.dropFirst("bluetooth:".count)) : nil
        }))
    }

    private func handleCasePower(address: String, reading: NotchAudioNotice.Placement) {
        let key = "bluetooth:" + address
        if let entry = recentDetachments[key], let returned = entry.notice.confirmingInsertion(reading) {
            recentDetachments[key]?.notice = returned
            onUpdate?(returned)
        } else {
            // Prefer a live position sensor to a lagging powerd update from an earlier docking.
            let live = budListeners.first { $0.value.key == key }.flatMap { Self.readPlacement($0.key) }
            let confirmed = NotchAudioNotice.Placement(left: live?.left == true ? nil : reading.left,
                                                       right: live?.right == true ? nil : reading.right)
            if let update = connectionState.updatePlacement(confirmed, for: key) { onUpdate?(update) }
        }
    }

    private static func readPlacement(_ device: AudioObjectID) -> NotchAudioNotice.Placement? {
        guard Property(device, budStates).exists else { return nil }
        guard Property(device, earDetectionEnabled).readUInt32() == 1,
              let side = Property(device, primaryBudSide).readUInt32(),
              let states = Property(device, budStates).readUInt32Values(),
              Property(device, primaryBudSide).readUInt32() == side else { return .init() }
        return .init(halStates: states, primarySide: side)
    }

    private static func supportsListeningMode(_ device: AudioObjectID) -> Bool {
        Property(device, listeningModeSelector).exists
    }

    private static func readListeningMode(_ device: AudioObjectID) -> AirPodsListeningMode? {
        guard let raw = Property(device, listeningModeSelector).readUInt32() else { return nil }
        return AirPodsListeningMode(halValue: raw)
    }

    private func updateListeningModeListeners(_ devices: [AudioObjectID: (key: String, name: String)]) {
        for (device, entry) in listeningModeListeners where devices[device]?.key != entry.key {
            Property(device, Self.listeningModeSelector).setListener(entry.block, enabled: false)
            listeningModeListeners.removeValue(forKey: device)
        }
        listeningModeTracker.prune(keeping: Set(devices.values.map(\.key)))

        for (device, info) in devices {
            if let existing = listeningModeListeners[device] {
                if existing.name != info.name {
                    listeningModeListeners[device] = (info.key, info.name, existing.block)
                }
                continue
            }
            // Record the initial mode silently. Emit HUD only for genuine user transitions.
            _ = listeningModeTracker.update(deviceKey: info.key, deviceName: info.name, mode: Self.readListeningMode(device))

            let block = makeListener { monitor in
                guard let entry = monitor.listeningModeListeners[device],
                      let mode = Self.readListeningMode(device),
                      let notice = monitor.listeningModeTracker.update(deviceKey: entry.key, deviceName: entry.name, mode: mode) else { return }
                monitor.onListeningModeChanged?(notice)
            }
            listeningModeListeners[device] = (info.key, info.name, block)
            Property(device, Self.listeningModeSelector).setListener(block, enabled: true)
        }
    }

    private func updateBudListeners(_ devices: [AudioObjectID: String]) {
        let selectors = [Self.budStates, Self.primaryBudSide, Self.earDetectionEnabled]
        for (device, entry) in budListeners where devices[device] != entry.key {
            for selector in selectors {
                Property(device, selector).setListener(entry.block, enabled: false)
            }
            budListeners.removeValue(forKey: device)
        }
        let generation = self.generation
        for (device, key) in devices where budListeners[device] == nil {
            let block = makeListener { monitor in
                monitor.scheduleBudRefresh(device: device, key: key, generation: generation)
            }
            budListeners[device] = (key, block)
            for selector in selectors {
                Property(device, selector).setListener(block, enabled: true)
            }
        }
    }

    private func scheduleBudRefresh(device: AudioObjectID, key: String, generation: Int) {
        guard budListeners[device]?.key == key else { return }
        // HAL may report role and ear-state changes separately. Preserve readings before route teardown.
        if let current = Self.readPlacement(device), current != .init() {
            lastBudEvent[key] = current.supplementing(lastBudEvent[key] ?? .init())
        }
        guard pendingBudRefresh[key] == nil else { return }
        pendingBudRefresh[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            self.pendingBudRefresh.removeValue(forKey: key)
            let last = self.lastBudEvent.removeValue(forKey: key) ?? .init()
            let settled = self.budListeners[device]?.key == key ? Self.readPlacement(device) : nil
            // A role switch can hide either sensor temporarily. Absence never means removal.
            let reading = settled?.supplementing(last) ?? last
            if let update = self.connectionState.updatePlacement(reading, for: key) { self.onUpdate?(update) }
        }
    }

    private func updateBluetoothIdentities(available: Set<String>, candidates: [String: String], recognizedByHAL: Set<String>) {
        let baseline = bluetoothBaseline?.intersection(available) ?? available
        bluetoothBaseline = baseline
        bluetoothIdentities = bluetoothIdentities.filter { available.contains($0.key) }
        for (key, address) in candidates where bluetoothIdentities[key] == nil {
            bluetoothIdentities[key] = BluetoothIdentity(address: address, recognizedByHAL: recognizedByHAL.contains(key))
        }
        for key in recognizedByHAL {
            bluetoothIdentities[key]?.recognizedByHAL = true
        }
        bluetoothRetryTask?.cancel()
        bluetoothRetryTask = nil
        guard bluetoothIdentityTask == nil else { return }
        let now = ContinuousClock.now
        var nextRetry: ContinuousClock.Instant?
        let pending = bluetoothIdentities.filter { key, identity in
            guard candidates[key] != nil else { return false }
            switch identity.lookup {
            case .initial: return true
            case .retry(let at):
                if at <= now { return true }
                nextRetry = min(nextRetry ?? at, at)
                return false
            case .complete: return false
            }
        }
        if pending.isEmpty, let nextRetry {
            bluetoothRetryTask = Task { [weak self] in
                try? await Task.sleep(until: nextRetry, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                self.bluetoothRetryTask = nil
                self.refresh()
            }
        }
        guard !pending.isEmpty else { return }
        let addresses = Set(pending.values.map(\.address))
        bluetoothIdentityTask = Task { [weak self] in
            let details = await Self.resolveBluetoothIdentity(for: addresses)
            guard !Task.isCancelled, let self else { return }
            for (key, request) in pending {
                guard var current = self.bluetoothIdentities[key], current.requestID == request.requestID else { continue }
                if let reading = details[request.address] {
                    current.details = reading.supplementing(current.details)
                }
                if case .initial = request.lookup,
                   (current.recognizedByHAL || current.details?.isAirPods == true),
                   !baseline.contains(key), current.details?.battery?.hasBothEarReadings != true {
                    current.lookup = .retry(at: .now.advanced(by: .milliseconds(600)))
                } else {
                    current.lookup = .complete
                }
                self.bluetoothIdentities[key] = current
            }
            self.bluetoothIdentityTask = nil
            self.refresh()
        }
    }

    /// One bounded profiler snapshot serves every pending address. Request IDs prevent a late snapshot
    /// from updating a reconnected device, and only new devices missing ear batteries receive one retry.
    nonisolated private static func resolveBluetoothIdentity(for addresses: Set<String>) async -> [String: NotchAudioOutput.AirPodsDetails] {
        let result = await CommandRunner.run(executable: "/usr/sbin/system_profiler", arguments: ["SPBluetoothDataType", "-json"],
                                             timeout: 1, captureStderr: false, maxOutputBytes: 128 * 1024)
        guard result.exitCode == 0, !result.timedOut, !result.cancelled, !result.truncated else { return [:] }
        return NotchAudioOutput.airPodsDetails(in: result.stdout, addresses: addresses)
    }

    private func updateRegistrations(to watched: Set<Property>) {
        guard let listener else { return }
        for property in registrations.subtracting(watched) {
            property.setListener(listener, enabled: false)
            registrations.remove(property)
        }
        for property in watched.subtracting(registrations) {
            if property.setListener(listener, enabled: true) { registrations.insert(property) }
        }
    }

    private static func transport(of device: AudioObjectID) -> NotchAudioOutput.Transport {
        switch Property(device, kAudioDevicePropertyTransportType).readUInt32() {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        default: .other
        }
    }

    private static func externalKind(of device: AudioObjectID, transport: NotchAudioOutput.Transport,
                                     headphoneTerminal: Bool, deviceName: String?) -> NotchAudioNotice.Kind? {
        NotchAudioOutput.kind(
            transport: transport,
            headphoneTerminal: headphoneTerminal,
            manufacturer: transport == .bluetooth ? Property(device, kAudioObjectPropertyManufacturer).readString() : nil,
            modelName: Property(device, kAudioObjectPropertyModelName).readString(),
            modelUID: Property(device, kAudioDevicePropertyModelUID).readString(),
            deviceName: deviceName
        )
    }
}
