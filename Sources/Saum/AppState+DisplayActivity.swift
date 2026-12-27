import AppKit
import CoreGraphics
import Foundation
import Observation
import SaumCore

@MainActor
private final class DisplayActivityStorage {
    struct ObserverGroup {
        let center: NotificationCenter
        let tokens: [NSObjectProtocol]
    }

    var state = DisplayActivityState()
    var telemetryRunMode: TelemetryRunMode = .suspended
    var telemetryGeneration: UInt64 = 0
    var observerGroups: [ObserverGroup] = []
    var keepAwakeObservationID: UUID?
    var onTelemetryRunModeChanged: ((TelemetryRunMode, UInt64) -> Void)?
    var telemetryRunModeObservers: [UUID: @MainActor (TelemetryRunMode, UInt64) -> Void] = [:]
}

@MainActor
private enum DisplayActivityRegistry {
    static let states = NSMapTable<AppState, DisplayActivityStorage>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

    static func storage(for state: AppState) -> DisplayActivityStorage {
        if let current = states.object(forKey: state) { return current }
        let current = DisplayActivityStorage()
        states.setObject(current, forKey: state)
        return current
    }
}

extension AppState {
    private var displayActivityStorage: DisplayActivityStorage {
        DisplayActivityRegistry.storage(for: self)
    }

    public var displayActivityState: DisplayActivityState { displayActivityStorage.state }
    public var telemetryRunMode: TelemetryRunMode { displayActivityStorage.telemetryRunMode }
    public var telemetryGeneration: UInt64 { displayActivityStorage.telemetryGeneration }

    public var onTelemetryRunModeChanged: ((TelemetryRunMode, UInt64) -> Void)? {
        get { displayActivityStorage.onTelemetryRunModeChanged }
        set { displayActivityStorage.onTelemetryRunModeChanged = newValue }
    }

    @discardableResult
    public func addTelemetryRunModeObserver(_ observer: @escaping @MainActor (TelemetryRunMode, UInt64) -> Void) -> UUID {
        let id = UUID()
        displayActivityStorage.telemetryRunModeObservers[id] = observer
        return id
    }

    public func removeTelemetryRunModeObserver(_ id: UUID) {
        displayActivityStorage.telemetryRunModeObservers.removeValue(forKey: id)
    }

    func startLoops() {
        registerDisplayActivityObservers()
        refreshDisplayActivity()
    }

    func registerDisplayActivityObservers() {
        let storage = displayActivityStorage
        guard storage.observerGroups.isEmpty else { return }

        let workspace = NSWorkspace.shared.notificationCenter
        let workspaceNames: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        let workspaceTokens = workspaceNames.map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleDisplayActivityNotification(name) }
            }
        }

        let distributed = DistributedNotificationCenter.default()
        let distributedNames = [
            Notification.Name("com.apple.screenIsLocked"),
            Notification.Name("com.apple.screenIsUnlocked"),
            Notification.Name("com.apple.screensaver.didstart"),
            Notification.Name("com.apple.screensaver.didstop")
        ]
        let distributedTokens = distributedNames.map { name in
            distributed.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleDisplayActivityNotification(name) }
            }
        }

        let screenTokens = [NSApplication.didChangeScreenParametersNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleDisplayActivityNotification(name) }
            }
        }
        storage.observerGroups = [
            .init(center: workspace, tokens: workspaceTokens),
            .init(center: distributed, tokens: distributedTokens),
            .init(center: NotificationCenter.default, tokens: screenTokens)
        ]
        sleepWakeObservers = workspaceTokens
        let observationID = UUID()
        storage.keepAwakeObservationID = observationID
        observeKeepAwakeForDisplayActivity(id: observationID)
    }

    func unregisterDisplayActivityObservers() {
        let storage = displayActivityStorage
        for group in storage.observerGroups {
            for token in group.tokens { group.center.removeObserver(token) }
        }
        storage.observerGroups.removeAll(keepingCapacity: false)
        sleepWakeObservers.removeAll(keepingCapacity: false)
        storage.keepAwakeObservationID = nil
        reconcileTelemetryMode()
    }

    private func observeKeepAwakeForDisplayActivity(id: UUID) {
        withObservationTracking {
            _ = keepAwakeState
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, displayActivityStorage.keepAwakeObservationID == id else { return }
                observeKeepAwakeForDisplayActivity(id: id)
                reconcileTelemetryMode()
            }
        }
    }

    private func refreshDisplayActivity(notification name: Notification.Name? = nil) {
        let storage = displayActivityStorage
        var next = storage.state
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if let onConsole = Self.sessionFlag(session?[kCGSessionOnConsoleKey as String]) {
            next.sessionActive = onConsole
        } else if name == NSWorkspace.sessionDidBecomeActiveNotification {
            next.sessionActive = true
        } else if name == NSWorkspace.sessionDidResignActiveNotification {
            next.sessionActive = false
        }
        if let locked = Self.sessionFlag(session?["CGSSessionScreenIsLocked"]) {
            next.sessionLocked = locked
        } else if name == Notification.Name("com.apple.screenIsLocked") {
            next.sessionLocked = true
        } else if name == Notification.Name("com.apple.screenIsUnlocked"), next.sessionActive {
            next.sessionLocked = false
        }
        if name == Notification.Name("com.apple.screensaver.didstart") {
            next.screenSaverActive = true
        } else if name == Notification.Name("com.apple.screensaver.didstop") {
            next.screenSaverActive = false
        }

        let awakeDisplays = Self.awakeDisplayIDs()
        let displayWoke = !awakeDisplays.isEmpty
            && (name == NSWorkspace.screensDidWakeNotification || next.awakeDisplayIDs.isEmpty)
        if name == NSWorkspace.willSleepNotification {
            next.systemSleeping = true
        } else if name == NSWorkspace.didWakeNotification || displayWoke {
            next.systemSleeping = false
        }
        let displaysChanged = awakeDisplays != next.awakeDisplayIDs
        next.awakeDisplayIDs = awakeDisplays
        if displaysChanged { next.displayEpoch &+= 1 }
        isDisplaySleeping = next.systemSleeping || awakeDisplays.isEmpty

        let stateChanged = next != storage.state
        storage.state = next
        if stateChanged {
            let nextMode = DisplayActivityPolicy.resolveMode(
                state: next, hasHardwareSafetyConsumer: requiresSleepHardwareSafetyCheck
            )
            if nextMode == storage.telemetryRunMode { storage.telemetryGeneration &+= 1 }
        }
        reconcileTelemetryMode()
    }

    func reconcileTelemetryMode() {
        let storage = displayActivityStorage
        let next: TelemetryRunMode = storage.observerGroups.isEmpty ? .suspended : DisplayActivityPolicy.resolveMode(
            state: storage.state, hasHardwareSafetyConsumer: requiresSleepHardwareSafetyCheck
        )
        guard next != storage.telemetryRunMode else { return }
        storage.telemetryRunMode = next
        storage.telemetryGeneration &+= 1
        switch next {
        case .suspended:
            cancelTelemetryLoops()
        case .hardwareSafetyOnly:
            cancelProcessAndAuditLoops()
            rescheduleVitalsLoop(warmUp: false)
        case .active:
            rescheduleVitalsLoop(warmUp: false)
            rescheduleProcessLoop()
            rescheduleAuditLoop()
        }
        let generation = storage.telemetryGeneration
        let observerIDs = Array(storage.telemetryRunModeObservers.keys)
        storage.onTelemetryRunModeChanged?(next, generation)
        for id in observerIDs {
            guard storage.telemetryGeneration == generation else { return }
            storage.telemetryRunModeObservers[id]?(next, generation)
        }
    }

    private func cancelProcessAndAuditLoops() {
        processTask?.cancel()
        processTask = nil
        auditTask?.cancel()
        auditTask = nil
        pendingTabRefreshTask?.cancel()
        pendingTabRefreshTask = nil
        inFlightFullProcessTask?.cancel()
        inFlightFullProcessTask = nil
    }

    private func cancelTelemetryLoops() {
        vitalsTask?.cancel()
        vitalsTask = nil
        cancelProcessAndAuditLoops()
        pendingVitalsRefreshTask?.cancel()
        pendingVitalsRefreshTask = nil
        pendingVitalsRefresh = false
    }

    private func handleDisplayActivityNotification(_ name: Notification.Name) {
        guard !displayActivityStorage.observerGroups.isEmpty else { return }
        refreshDisplayActivity(notification: name)
    }

    private static func sessionFlag(_ value: Any?) -> Bool? {
        switch (value as? NSNumber)?.doubleValue {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }

    private static func awakeDisplayIDs() -> Set<UInt32> {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        let result = displays.withUnsafeMutableBufferPointer { buffer in
            CGGetActiveDisplayList(count, buffer.baseAddress, &count)
        }
        guard result == .success else { return [] }
        return Set(displays.prefix(Int(count)).filter {
            CGDisplayIsActive($0) != 0 && CGDisplayIsAsleep($0) == 0
        })
    }
}
