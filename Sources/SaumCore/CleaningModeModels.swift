import Foundation

/// Architecture: models the input-driven unlock state machine for keyboard, modifier, and pointer events.
/// Invariants: Escape must be held alone for the configured duration, while the emergency chord unlocks immediately.
/// Troubleshooting: inspect repeated key-down events and modifier changes when holds cancel or the emergency chord fails.
public enum CleaningLockLevel: Equatable, Sendable {
    case fullHardwareLock
    case screenAndLocalLock
}

public struct CleaningUnlockStateMachine: Sendable {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let control = Self(rawValue: 1)
        public static let option = Self(rawValue: 2)
        public static let command = Self(rawValue: 4)
        public static let shift = Self(rawValue: 8)
        public static let emergency: Self = [.control, .option, .command]
    }

    public enum Input: Sendable {
        case keyDown(keyCode: UInt16, isAutoRepeat: Bool, modifiers: Modifiers)
        case keyUp(keyCode: UInt16)
        case modifiersChanged(Modifiers)
        case otherKey
        case pointer
    }

    public enum Result: Equatable, Sendable {
        case locked
        case unlocked
    }

    public let holdDuration: TimeInterval
    public private(set) var blockedEventCount = 0
    public private(set) var holdStartedAt: TimeInterval?
    private var pressedKeys: Set<UInt16> = []
    private var escapeContaminated = false

    public init(holdDuration: TimeInterval = 2.0) {
        self.holdDuration = holdDuration.isFinite && holdDuration > 0 ? holdDuration : 2.0
    }

    public func progress(at time: TimeInterval) -> Double {
        guard let start = holdStartedAt, time.isFinite else { return 0 }
        return min(1, max(0, (time - start) / holdDuration))
    }

    public func tick(at time: TimeInterval) -> Result {
        progress(at: time) >= 1 ? .unlocked : .locked
    }

    @discardableResult
    public mutating func handle(_ input: Input, at time: TimeInterval) -> Result {
        if blockedEventCount < Int.max { blockedEventCount += 1 }
        switch input {
        case let .keyDown(keyCode, isAutoRepeat, modifiers):
            pressedKeys.insert(keyCode)
            if keyCode == 53 && modifiers.isSuperset(of: .emergency) { return .unlocked }
            if keyCode != 53 || !modifiers.isEmpty {
                cancelHold()
            } else if !isAutoRepeat && !escapeContaminated && pressedKeys == [53] && time.isFinite {
                if holdStartedAt == nil { holdStartedAt = time }
            }
        case .keyUp(let keyCode):
            pressedKeys.remove(keyCode)
            if keyCode == 53 {
                holdStartedAt = nil
                escapeContaminated = false
            }
        case .modifiersChanged(let modifiers):
            if pressedKeys.contains(53), modifiers.isSuperset(of: .emergency) { return .unlocked }
            if !modifiers.isEmpty { cancelHold() }
        case .otherKey:
            cancelHold()
        case .pointer:
            break
        }
        return tick(at: time)
    }

    public mutating func reset() {
        blockedEventCount = 0
        holdStartedAt = nil
        pressedKeys.removeAll()
        escapeContaminated = false
    }

    private mutating func cancelHold() {
        holdStartedAt = nil
        if pressedKeys.contains(53) { escapeContaminated = true }
    }
}
