import Foundation

/// The telemetry cadence selected from the current display and session state.
public enum TelemetryRunMode: Equatable, Sendable {
    case active
    case hardwareSafetyOnly
    case suspended
}

/// Pure display and session facts used to select the telemetry cadence.
public struct DisplayActivityState: Equatable, Sendable {
    public var systemSleeping: Bool
    public var sessionLocked: Bool
    public var screenSaverActive: Bool
    public var sessionActive: Bool
    public var awakeDisplayIDs: Set<UInt32>
    public var displayEpoch: UInt64

    public init(
        systemSleeping: Bool = false,
        sessionLocked: Bool = false,
        screenSaverActive: Bool = false,
        sessionActive: Bool = true,
        awakeDisplayIDs: Set<UInt32> = [],
        displayEpoch: UInt64 = 0
    ) {
        self.systemSleeping = systemSleeping
        self.sessionLocked = sessionLocked
        self.screenSaverActive = screenSaverActive
        self.sessionActive = sessionActive
        self.awakeDisplayIDs = awakeDisplayIDs
        self.displayEpoch = displayEpoch
    }

    /// True when the system is awake but foreground telemetry has no usable display session.
    public var needsHardwareSafety: Bool {
        !systemSleeping && (sessionLocked || screenSaverActive || !sessionActive || awakeDisplayIDs.isEmpty)
    }
}

public enum DisplayActivityPolicy {
    public static func resolveMode(
        state: DisplayActivityState,
        hasHardwareSafetyConsumer: Bool
    ) -> TelemetryRunMode {
        guard !state.systemSleeping else { return .suspended }
        guard state.needsHardwareSafety else { return .active }
        return hasHardwareSafetyConsumer ? .hardwareSafetyOnly : .suspended
    }
}
