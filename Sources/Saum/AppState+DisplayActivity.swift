import AppKit
import CoreGraphics
import Foundation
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
    var onTelemetryRunModeChanged: ((TelemetryRunMode, UInt64) -> Void)?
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

    func startLoops() {
        registerDisplayActivityObservers()
        refreshDisplayActivity(reason: "startup")
        reconcileTelemetryMode()
    }

    func registerDisplayActivityObservers() {
        let storage = displayActivityStorage
        if storage.observerGroups.isEmpty == false {
            guard sleepWakeObservers.isEmpty else { return }
            unregisterDisplayActivityObservers()
        }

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
                MainActor.assumeIsolated { self?.refreshDisplayActivity(reason: "screen-parameters") }
            }
        }
        storage.observerGroups = [
            .init(center: workspace, tokens: workspaceTokens),
            .init(center: distributed, tokens: distributedTokens),
            .init(center: NotificationCenter.default, tokens: screenTokens)
        ]
        sleepWakeObservers = workspaceTokens
    }

    func unregisterDisplayActivityObservers() {
        let storage = displayActivityStorage
        for group in storage.observerGroups {
            for token in group.tokens { group.center.removeObserver(token) }
        }
        storage.observerGroups.removeAll(keepingCapacity: false)
        sleepWakeObservers.removeAll(keepingCapacity: false)
    }

    func refreshDisplayActivity(reason: String) {
        updateDisplayActivity(reason: reason) { _ in }
    }

    private func updateDisplayActivity(
        reason: String,
        mutate: (inout DisplayActivityState) -> Void
    ) {
        let storage = displayActivityStorage
        var next = storage.state
        mutate(&next)
        let awakeDisplays = Self.awakeDisplayIDs()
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
        let next = DisplayActivityPolicy.resolveMode(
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
        storage.onTelemetryRunModeChanged?(next, storage.telemetryGeneration)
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
        updateDisplayActivity(reason: name.rawValue) { state in
            switch name {
            case NSWorkspace.willSleepNotification:
                state.systemSleeping = true
            case NSWorkspace.didWakeNotification:
                state.systemSleeping = false
            case NSWorkspace.sessionDidBecomeActiveNotification:
                state.sessionActive = true
            case NSWorkspace.sessionDidResignActiveNotification:
                state.sessionActive = false
            case Notification.Name("com.apple.screenIsLocked"):
                state.sessionLocked = true
            case Notification.Name("com.apple.screenIsUnlocked"):
                state.sessionLocked = false
            case Notification.Name("com.apple.screensaver.didstart"):
                state.screenSaverActive = true
            case Notification.Name("com.apple.screensaver.didstop"):
                state.screenSaverActive = false
            default:
                break
            }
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
