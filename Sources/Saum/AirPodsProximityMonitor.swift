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

        let bridge = BLEScannerBridge { [weak self] packet in
            Task { @MainActor [weak self] in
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
    private let queue = DispatchQueue(label: "com.leeinx.saum.airpods-ble", qos: .utility)
    private let onPacket: @Sendable (AirPodsProximityPacket) -> Void
    private var central: CBCentralManager?
    private var wantsScan = false

    init(onPacket: @escaping @Sendable (AirPodsProximityPacket) -> Void) {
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
        onPacket(packet)
    }
}
