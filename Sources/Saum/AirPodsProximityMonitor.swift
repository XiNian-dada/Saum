import AppKit
import CoreBluetooth
import Foundation
import IOBluetooth
import SaumCore

/// Opt-in, low-overhead CoreBluetooth listener for nearby AirPods open-case BLE Continuity packets (`0x004C`, type `0x07`).
/// Never instantiates `CBCentralManager` until explicitly started by user preference, pauses while the screen sleeps,
/// filters non-Apple packets off the main actor, and matches against paired macOS AirPods/Beats to prevent neighbor false triggers.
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

    private var isRunning = false
    private var isDisplayAsleep = false
    private var stateMachine = AirPodsProximityStateMachine()
    private var scanner: BLEScannerBridge?
    private var tickTask: Task<Void, Never>?
    private var sleepObservers: [NSObjectProtocol] = []
    private var pairedModels: Set<AirPodsModel> = []
    private var pairedNameByModel: [AirPodsModel: String] = [:]
    private var lastPairedRefresh: Date = .distantPast

    static var bluetoothAuthorization: CBManagerAuthorization {
        CBManager.authorization
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        refreshPairedCatalog(force: true)
        installSleepObservers()

        let bridge = BLEScannerBridge { [weak self] packet, acknowledge in
            Task { @MainActor [weak self] in
                defer { acknowledge() }
                self?.handlePacket(packet)
            }
        }
        scanner = bridge
        if !isDisplayAsleep {
            bridge.start()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        tickTask?.cancel()
        tickTask = nil
        scanner?.stop()
        scanner = nil
        for obs in sleepObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        sleepObservers.removeAll()
        stateMachine.reset()
    }

    /// Notifies the state machine that macOS routed Bluetooth audio to an AirPods device so an active
    /// case-open showcase smoothly hands off to the connected wing card without flashing or overlapping.
    func noteAudioConnected(model: AirPodsModel?) {
        guard isRunning else { return }
        let action = stateMachine.handleAudioConnected(model: model, at: Date())
        apply(action)
    }

    func dismissManually() {
        let action = stateMachine.dismissManually(at: Date())
        apply(action)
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
        if pairedModels.isEmpty || !pairedModels.contains(packet.model) {
            refreshPairedCatalog(force: false)
        }
        let action = stateMachine.ingest(packet, pairedModels: pairedModels, at: Date())
        apply(action)
    }

    private func apply(_ action: AirPodsProximityStateMachine.Action) {
        switch action {
        case .none:
            return
        case .presentShowcase(let packet):
            startHousekeepingTicker()
            onPresentShowcase?(makeUpdate(for: packet))
        case .updateShowcase(let packet):
            onUpdateShowcase?(makeUpdate(for: packet))
        case .handoffToConnected(let packet):
            stopHousekeepingTicker()
            onHandoffToConnected?(makeUpdate(for: packet))
        case .dismissShowcase:
            stopHousekeepingTicker()
            onDismissShowcase?()
        }
    }

    private func makeUpdate(for packet: AirPodsProximityPacket) -> ShowcaseUpdate {
        ShowcaseUpdate(
            packet: packet,
            displayName: pairedNameByModel[packet.model],
            isPairedToThisMac: pairedModels.contains(packet.model)
        )
    }

    private func startHousekeepingTicker() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRunning else { return }
                let action = self.stateMachine.tick(at: Date())
                self.apply(action)
                if self.stateMachine.active == nil {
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
        sleepObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setDisplayAsleep(true) }
            }
        )
        sleepObservers.append(
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setDisplayAsleep(true) }
            }
        )
        sleepObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setDisplayAsleep(false) }
            }
        )
        sleepObservers.append(
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setDisplayAsleep(false) }
            }
        )
    }

    private func setDisplayAsleep(_ asleep: Bool) {
        guard isDisplayAsleep != asleep else { return }
        isDisplayAsleep = asleep
        if asleep {
            scanner?.pause()
            if stateMachine.active != nil {
                stateMachine.reset()
                stopHousekeepingTicker()
                onDismissShowcase?()
            }
        } else if isRunning {
            scanner?.resume()
        }
    }

    private func refreshPairedCatalog(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPairedRefresh) >= 30 else { return }
        lastPairedRefresh = now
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
                self?.pairedModels = capturedModels
                self?.pairedNameByModel = capturedNames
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
private final class BLEScannerBridge: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    private struct CoreState: Equatable {
        let model: AirPodsModel
        let leftPercent: Int?
        let rightPercent: Int?
        let casePercent: Int?
        let leftCharging: Bool
        let rightCharging: Bool
        let caseCharging: Bool
        let leftInEar: Bool
        let rightInEar: Bool
        let leftInCase: Bool
        let rightInCase: Bool
        let isLidOpen: Bool
        let lidOpenCounter: UInt8

        init(_ packet: AirPodsProximityPacket) {
            model = packet.model
            leftPercent = packet.leftPercent
            rightPercent = packet.rightPercent
            casePercent = packet.casePercent
            leftCharging = packet.leftCharging
            rightCharging = packet.rightCharging
            caseCharging = packet.caseCharging
            leftInEar = packet.leftInEar
            rightInEar = packet.rightInEar
            leftInCase = packet.leftInCase
            rightInCase = packet.rightInCase
            isLidOpen = packet.isLidOpen
            lidOpenCounter = packet.lidOpenCounter
        }
    }

    private struct EdgeState: Equatable {
        let model: AirPodsModel
        let isLidOpen: Bool
        let lidOpenCounter: UInt8
        let leftInEar: Bool
        let rightInEar: Bool
        let leftInCase: Bool
        let rightInCase: Bool

        init(_ packet: AirPodsProximityPacket) {
            model = packet.model
            isLidOpen = packet.isLidOpen
            lidOpenCounter = packet.lidOpenCounter
            leftInEar = packet.leftInEar
            rightInEar = packet.rightInEar
            leftInCase = packet.leftInCase
            rightInCase = packet.rightInCase
        }

        init(_ state: CoreState) {
            model = state.model
            isLidOpen = state.isLidOpen
            lidOpenCounter = state.lidOpenCounter
            leftInEar = state.leftInEar
            rightInEar = state.rightInEar
            leftInCase = state.leftInCase
            rightInCase = state.rightInCase
        }
    }

    private static let deliveryInterval: TimeInterval = 0.22
    private static let maxPendingTransitions = 4
    private let queue = DispatchQueue(label: "com.leeinx.saum.airpods-ble", qos: .utility)
    private let onPacket: @Sendable (AirPodsProximityPacket, @escaping @Sendable () -> Void) -> Void
    private var central: CBCentralManager?
    private var wantsScan = false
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

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsScan = true
            if self.central == nil {
                self.central = CBCentralManager(delegate: self, queue: self.queue, options: [
                    CBCentralManagerOptionShowPowerAlertKey: false
                ])
            } else if self.central?.state == .poweredOn {
                self.beginScanning()
            }
        }
    }

    func pause() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsScan = false
            self.clearPendingDelivery()
            if self.central?.isScanning == true {
                self.central?.stopScan()
            }
        }
    }

    func resume() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsScan = true
            if self.central?.state == .poweredOn {
                self.beginScanning()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsScan = false
            self.clearPendingDelivery()
            if self.central?.isScanning == true {
                self.central?.stopScan()
            }
            self.central?.delegate = nil
            self.central = nil
        }
    }

    private func beginScanning() {
        guard wantsScan, let central, central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn, wantsScan {
            beginScanning()
        } else if central.isScanning {
            central.stopScan()
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data else { return }
        let rssiValue = RSSI.intValue
        guard rssiValue < 0, rssiValue >= -78 else { return }
        guard let packet = AirPodsProximityPacket.parse(manufacturerData: data, rssi: rssiValue) else { return }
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
