import AppKit
import CoreBluetooth
import Foundation
import IOBluetooth
import SaumCore

/// Architecture: opt-in, low-overhead CoreBluetooth listener for nearby AirPods open-case BLE Continuity packets (`0x004C`, type `0x07`).
/// Starts `CBCentralManager` only after explicit user preference and pauses while the screen sleeps.
/// Filters non-Apple packets off the main actor and matches paired macOS AirPods/Beats to prevent neighbor false triggers.
/// Invariant: RSSI is only a proximity hint. A valid lid packet and paired-device match are still required for a showcase update.
/// Troubleshooting: check scan state, packet type/length, paired address matching, and lid filtering before relaxing RSSI limits.
@MainActor
final class AirPodsProximityMonitor {
    struct ShowcaseUpdate: Sendable, Equatable {
        let packet: AirPodsProximityPacket
        let displayName: String?
        let isPairedToThisMac: Bool
    }

    var onPresentShowcase: ((ShowcaseUpdate) -> Void)?
    var onUpdateShowcase: ((ShowcaseUpdate) -> Void)?
    var onHandoffToConnected: ((ShowcaseUpdate) -> Void)?
    var onDismissShowcase: (() -> Void)?

    private static let candidateTrackingWindow: TimeInterval = 6.0

    private var isRunning = false
    private var generation: UInt64 = 0
    private var isDisplayAsleep = false
    private var stateMachine = AirPodsProximityStateMachine()
    private var scanner: BLEScannerBridge?
    private var scannerAllowsDuplicates = false
    private var openCandidate: (model: AirPodsModel, until: Date)?
    private var lastSuppressedCandidate: (model: AirPodsModel, counter: UInt8, until: Date)?
    private var isPairedRefreshInFlight = false
    private var tickTask: Task<Void, Never>?
    private var sleepObservers: [NSObjectProtocol] = []
    private var pairedModels: Set<AirPodsModel> = []
    private var pairedNameByModel: [AirPodsModel: String] = [:]
    private var lastPairedRefresh: Date = .distantPast

    static var bluetoothAuthorization: CBManagerAuthorization { CBManager.authorization }

    isolated deinit { stop() }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        generation &+= 1
        let gen = generation
        isDisplayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        scannerAllowsDuplicates = false
        openCandidate = nil
        lastSuppressedCandidate = nil
        refreshPairedCatalog(force: true)
        installSleepObservers()

        let bridge = BLEScannerBridge { [weak self] packet, acknowledge in
            Task { @MainActor [weak self] in
                defer { acknowledge() }
                guard let self, self.generation == gen else { return }
                self.handlePacket(packet)
            }
        }
        scanner = bridge
        if !isDisplayAsleep { bridge.resume() }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        isPairedRefreshInFlight = false
        isDisplayAsleep = false
        scannerAllowsDuplicates = false
        openCandidate = nil
        lastSuppressedCandidate = nil
        stopHousekeepingTicker()
        scanner?.stop()
        scanner = nil
        for obs in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
        sleepObservers.removeAll()
        stateMachine.reset()
    }

    /// Notifies the state machine that macOS routed Bluetooth audio to an AirPods device so an active
    /// case-open showcase smoothly hands off to the connected wing card without flashing or overlapping.
    func noteAudioConnected(model: AirPodsModel?) {
        guard isRunning else { return }
        let now = Date()
        let prev = stateMachine.active?.packet
        let action = stateMachine.handleAudioConnected(model: model, at: now)
        apply(action, previousActivePacket: prev, at: now)
    }

    func dismissManually() {
        let now = Date()
        let prev = stateMachine.active?.packet
        let action = stateMachine.dismissManually(at: now)
        apply(action, previousActivePacket: prev, at: now)
    }

    /// Initiates a classic Bluetooth connection to the paired AirPods matching `model`.
    func connectPairedDevice(model: AirPodsModel) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return }
            for device in devices {
                if Self.resolveModel(for: device) == model {
                    if !device.isConnected() {
                        _ = device.openConnection()
                    }
                    break
                }
            }
        }
    }

    private func handlePacket(_ packet: AirPodsProximityPacket) {
        guard isRunning, !isDisplayAsleep else { return }
        let now = Date()
        if pairedModels.isEmpty || !pairedModels.contains(packet.model) {
            refreshPairedCatalog(force: false)
        }
        let prev = stateMachine.active?.packet
        let action = stateMachine.ingest(packet, pairedModels: pairedModels, at: now)
        apply(action, previousActivePacket: prev, at: now)
        if stateMachine.active == nil, shouldTrackOpenCandidate(packet, at: now) {
            openCandidate = (packet.model, now.addingTimeInterval(Self.candidateTrackingWindow))
            startHousekeepingTicker()
        }
        syncScannerDuplicateMode(at: now)
    }

    private func apply(_ action: AirPodsProximityStateMachine.Action, previousActivePacket: AirPodsProximityPacket?, at now: Date) {
        switch action {
        case .none: return
        case .presentShowcase(let packet):
            openCandidate = nil
            syncScannerDuplicateMode(at: now)
            startHousekeepingTicker()
            onPresentShowcase?(makeUpdate(for: packet))
        case .updateShowcase(let packet):
            syncScannerDuplicateMode(at: now)
            onUpdateShowcase?(makeUpdate(for: packet))
        case .handoffToConnected(let packet):
            recordSuppressedCandidate(packet, at: now)
            openCandidate = nil
            stopHousekeepingTicker()
            syncScannerDuplicateMode(at: now)
            onHandoffToConnected?(makeUpdate(for: packet))
        case .dismissShowcase:
            if let prev = previousActivePacket { recordSuppressedCandidate(prev, at: now) }
            openCandidate = nil
            stopHousekeepingTicker()
            syncScannerDuplicateMode(at: now)
            onDismissShowcase?()
        }
    }

    private func shouldTrackOpenCandidate(_ packet: AirPodsProximityPacket, at now: Date) -> Bool {
        guard packet.model.hasChargingCase, packet.isLidOpen, !packet.anyInEar else { return false }
        if let s = lastSuppressedCandidate, s.model == packet.model, s.counter == packet.lidOpenCounter, now < s.until {
            return false
        }
        return pairedModels.isEmpty || pairedModels.contains(packet.model) || isPairedRefreshInFlight
    }

    private func recordSuppressedCandidate(_ packet: AirPodsProximityPacket, at now: Date) {
        lastSuppressedCandidate = (packet.model, packet.lidOpenCounter, now.addingTimeInterval(stateMachine.suppressionCooldown))
    }

    private func syncScannerDuplicateMode(at now: Date = Date()) {
        let hasActiveCandidate = openCandidate.map { now < $0.until } ?? false
        let allow = isRunning && !isDisplayAsleep && (stateMachine.active != nil || hasActiveCandidate)
        guard scannerAllowsDuplicates != allow else { return }
        scannerAllowsDuplicates = allow
        scanner?.setAllowDuplicates(allow)
    }

    private func makeUpdate(for p: AirPodsProximityPacket) -> ShowcaseUpdate {
        ShowcaseUpdate(packet: p, displayName: pairedNameByModel[p.model], isPairedToThisMac: pairedModels.contains(p.model))
    }

    private func startHousekeepingTicker() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRunning else { return }
                let now = Date()
                if let candidate = self.openCandidate, now >= candidate.until { self.openCandidate = nil }
                let prev = self.stateMachine.active?.packet
                let action = self.stateMachine.tick(at: now)
                self.apply(action, previousActivePacket: prev, at: now)
                self.syncScannerDuplicateMode(at: now)
                if self.stateMachine.active == nil, self.openCandidate == nil {
                    self.tickTask = nil
                    return
                }
            }
        }
    }

    private func stopHousekeepingTicker() {
        tickTask?.cancel()
        tickTask = nil
    }

    private func installSleepObservers() {
        guard sleepObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            sleepObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setDisplayAsleep(true) }
            })
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            sleepObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // System wake can be dark. A screen wake is itself the display transition.
                    let darkWake = name == NSWorkspace.didWakeNotification && CGDisplayIsAsleep(CGMainDisplayID()) != 0
                    self?.setDisplayAsleep(darkWake)
                }
            })
        }
    }

    private func setDisplayAsleep(_ asleep: Bool) {
        guard isDisplayAsleep != asleep else { return }
        isDisplayAsleep = asleep
        if asleep {
            openCandidate = nil
            scannerAllowsDuplicates = false
            scanner?.pause()
            if stateMachine.active != nil {
                stateMachine.reset()
                onDismissShowcase?()
            }
            stopHousekeepingTicker()
        } else if isRunning {
            syncScannerDuplicateMode()
            scanner?.resume()
        }
    }

    private func refreshPairedCatalog(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPairedRefresh) >= 30 else { return }
        lastPairedRefresh = now
        isPairedRefreshInFlight = true
        let gen = generation
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var models = Set<AirPodsModel>()
            var names: [AirPodsModel: String] = [:]
            if let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
                for device in devices {
                    guard let model = Self.resolveModel(for: device) else { continue }
                    models.insert(model)
                    if let name = device.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                        names[model] = name
                    }
                }
            }
            let capturedModels = models
            let capturedNames = names
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.generation == gen else { return }
                self.isPairedRefreshInFlight = false
                self.pairedModels = capturedModels
                self.pairedNameByModel = capturedNames
                if let candidate = self.openCandidate, !capturedModels.isEmpty, !capturedModels.contains(candidate.model) {
                    self.openCandidate = nil
                    self.syncScannerDuplicateMode()
                }
            }
        }
    }

    nonisolated private static func resolveModel(for device: IOBluetoothDevice) -> AirPodsModel? {
        if let pid = device.value(forKey: "productID") as? NSNumber,
           let vid = device.value(forKey: "vendorID") as? NSNumber,
           vid.uint16Value == 0x004C,
           let model = AirPodsModel(appleProductID: pid.uint16Value) {
            return model
        }
        return AirPodsModel.infer(from: [device.name])
    }
}

/// Off-main-thread `CBCentralManager` bridge that parses Apple Continuity `0x07` packets on a serial BLE queue.
/// Mutable scanner and delivery state stays on the serial utility queue, enforced by `dispatchPrecondition`.
/// Packet acknowledgements hop back to that queue and must match the delivery generation before advancing it.
private final class BLEScannerBridge: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    private struct CoreState: Equatable {
        let model: AirPodsModel
        let leftPercent: Int?, rightPercent: Int?, casePercent: Int?
        let leftCharging: Bool, rightCharging: Bool, caseCharging: Bool
        let leftInEar: Bool, rightInEar: Bool, leftInCase: Bool, rightInCase: Bool
        let isLidOpen: Bool, lidOpenCounter: UInt8

        init(_ p: AirPodsProximityPacket) {
            model = p.model
            leftPercent = p.leftPercent
            rightPercent = p.rightPercent
            casePercent = p.casePercent
            leftCharging = p.leftCharging
            rightCharging = p.rightCharging
            caseCharging = p.caseCharging
            leftInEar = p.leftInEar
            rightInEar = p.rightInEar
            leftInCase = p.leftInCase
            rightInCase = p.rightInCase
            isLidOpen = p.isLidOpen
            lidOpenCounter = p.lidOpenCounter
        }
    }

    private struct EdgeState: Equatable {
        let model: AirPodsModel, isLidOpen: Bool, lidOpenCounter: UInt8
        let leftInEar: Bool, rightInEar: Bool, leftInCase: Bool, rightInCase: Bool

        init(_ p: AirPodsProximityPacket) {
            model = p.model
            isLidOpen = p.isLidOpen
            lidOpenCounter = p.lidOpenCounter
            leftInEar = p.leftInEar
            rightInEar = p.rightInEar
            leftInCase = p.leftInCase
            rightInCase = p.rightInCase
        }

        init(_ s: CoreState) {
            model = s.model
            isLidOpen = s.isLidOpen
            lidOpenCounter = s.lidOpenCounter
            leftInEar = s.leftInEar
            rightInEar = s.rightInEar
            leftInCase = s.leftInCase
            rightInCase = s.rightInCase
        }
    }

    private static let deliveryInterval: TimeInterval = 0.22
    private static let maxPendingTransitions = 4
    private let queue = DispatchQueue(label: "com.leeinx.saum.airpods-ble", qos: .utility)
    private let onPacket: @Sendable (AirPodsProximityPacket, @escaping @Sendable () -> Void) -> Void
    private var central: CBCentralManager?
    private var wantsScan = false
    private var allowDuplicates = false
    private var activeScanAllowsDuplicates: Bool?
    private var pendingTransitions: [AirPodsProximityPacket] = []
    private var pendingTelemetry: AirPodsProximityPacket?
    private var lastDeliveredState: CoreState?
    private var lastDeliveryTime: DispatchTime?
    private var deliveryInFlight = false
    private var deliveryGeneration = 0
    private var throttleWorkItem: DispatchWorkItem?

    init(onPacket: @escaping @Sendable (AirPodsProximityPacket, @escaping @Sendable () -> Void) -> Void) {
        self.onPacket = onPacket
        super.init()
    }

    func setAllowDuplicates(_ allow: Bool) {
        queue.async { [weak self] in
            guard let self, self.allowDuplicates != allow else { return }
            self.allowDuplicates = allow
            if !allow {
                self.lastDeliveredState = nil
                self.lastDeliveryTime = nil
            }
            self.configureScanning()
        }
    }

    func pause() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsScan = false
            self.allowDuplicates = false
            self.clearPendingDelivery()
            self.stopScanningIfNeeded()
        }
    }

    func resume() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsScan = true
            if self.central == nil {
                self.central = CBCentralManager(delegate: self, queue: self.queue, options: [
                    CBCentralManagerOptionShowPowerAlertKey: false
                ])
            }
            // The delegate uses this same serial queue. A later powered-on callback also retries.
            self.configureScanning()
        }
    }

    func stop() {
        // The monitor releases its bridge immediately after stop. Retain it through teardown.
        queue.async { [self] in
            self.wantsScan = false
            self.allowDuplicates = false
            self.clearPendingDelivery()
            self.stopScanningIfNeeded()
            self.central?.delegate = nil
            self.central = nil
        }
    }

    private func configureScanning() {
        guard wantsScan, let central, central.state == .poweredOn,
              !central.isScanning || activeScanAllowsDuplicates != allowDuplicates else { return }
        central.scanForPeripherals(
            withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: allowDuplicates]
        )
        activeScanAllowsDuplicates = allowDuplicates
    }

    private func stopScanningIfNeeded() {
        activeScanAllowsDuplicates = nil
        if central?.isScanning == true { central?.stopScan() }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        if central.state == .poweredOn, wantsScan {
            configureScanning()
        } else {
            stopScanningIfNeeded()
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        guard self.central === central, wantsScan,
              let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data else { return }
        let rssiValue = RSSI.intValue
        guard (rssiValue < 0 && rssiValue >= -78) || (!allowDuplicates && rssiValue == 127),
              let packet = AirPodsProximityPacket.parse(manufacturerData: data, rssi: rssiValue) else { return }
        enqueueForDelivery(packet)
    }

    private func enqueueForDelivery(_ packet: AirPodsProximityPacket) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard wantsScan else { return }
        let edge = EdgeState(packet)
        let lastQueuedEdge = pendingTransitions.last.map(EdgeState.init)
            ?? pendingTelemetry.map(EdgeState.init)
            ?? lastDeliveredState.map(EdgeState.init)
        if lastQueuedEdge != edge {
            pendingTelemetry = nil
            pendingTransitions.append(packet)
            if pendingTransitions.count > Self.maxPendingTransitions {
                pendingTransitions.removeFirst(pendingTransitions.count - Self.maxPendingTransitions)
            }
        } else if !pendingTransitions.isEmpty {
            pendingTransitions[pendingTransitions.count - 1] = packet
        } else {
            pendingTelemetry = packet
        }
        guard !deliveryInFlight else { return }
        if !pendingTransitions.isEmpty || (pendingTelemetry.map(CoreState.init) != lastDeliveredState) {
            throttleWorkItem?.cancel()
            throttleWorkItem = nil
            deliverPending()
        } else {
            schedulePendingDeliveryIfNeeded()
        }
    }

    private func schedulePendingDeliveryIfNeeded() {
        guard wantsScan, (!pendingTransitions.isEmpty || pendingTelemetry != nil), !deliveryInFlight else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = lastDeliveryTime.map {
            Double(now &- $0.uptimeNanoseconds) / 1_000_000_000
        } ?? Self.deliveryInterval
        let remaining = max(0, Self.deliveryInterval - elapsed)
        guard throttleWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.throttleWorkItem = nil
            self.deliverPending()
        }
        throttleWorkItem = item
        queue.asyncAfter(deadline: .now() + remaining, execute: item)
    }

    private func deliverPending() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard wantsScan, !deliveryInFlight else { return }
        let packet: AirPodsProximityPacket
        if !pendingTransitions.isEmpty {
            packet = pendingTransitions.removeFirst()
        } else if let telemetry = pendingTelemetry {
            pendingTelemetry = nil
            packet = telemetry
        } else {
            return
        }
        deliveryInFlight = true
        deliveryGeneration &+= 1
        let generation = deliveryGeneration
        lastDeliveredState = CoreState(packet)
        lastDeliveryTime = .now()
        onPacket(packet) { [weak self] in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, self.deliveryGeneration == generation else { return }
                self.deliveryInFlight = false
                if !self.pendingTransitions.isEmpty
                    || (self.pendingTelemetry.map(CoreState.init) != self.lastDeliveredState
                        && self.pendingTelemetry != nil) {
                    self.throttleWorkItem?.cancel()
                    self.throttleWorkItem = nil
                    self.deliverPending()
                } else {
                    self.schedulePendingDeliveryIfNeeded()
                }
            }
        }
    }

    private func clearPendingDelivery() {
        dispatchPrecondition(condition: .onQueue(queue))
        deliveryGeneration &+= 1
        deliveryInFlight = false
        pendingTransitions.removeAll()
        pendingTelemetry = nil
        lastDeliveredState = nil
        lastDeliveryTime = nil
        throttleWorkItem?.cancel()
        throttleWorkItem = nil
    }
}
