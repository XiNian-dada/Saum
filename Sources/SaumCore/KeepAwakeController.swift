import Foundation
import IOKit.pwr_mgt

/// Concrete macOS IOKit power assertion types owned by `KeepAwakeAssertionManager`.
public enum PowerAssertionType: Equatable, Sendable {
    case preventIdleSystemSleep
    case preventIdleDisplaySleep
}

/// System power assertion level used for Keep Awake sessions.
public enum KeepAwakeAssertionKind: Equatable, Sendable {
    /// Prevents idle system sleep while allowing the display to sleep, plus optional display lock on `caffeinate -di`.
    case preventDisplayAndSystemSleep
    /// Prevents idle system sleep while allowing the display to dim/sleep (default & process-bound workloads).
    case preventSystemSleepOnly
}

/// Active Keep Awake session mode.
public enum KeepAwakeMode: Equatable, Sendable {
    case timed(duration: TimeInterval, startedAt: Date, endDate: Date)
    case indefinite(startedAt: Date)
    case untilProcessExits(
        pid: Int32,
        name: String,
        startedAt: Date,
        processStartedAt: Date?,
        appBundlePID: Int32?,
        appDisplayName: String?
    )
}

/// Snapshot of an active Keep Awake session shared across Popover, Processes tab, and Notch Island.
public struct KeepAwakeState: Equatable, Sendable {
    public let id: UUID
    public let mode: KeepAwakeMode
    public let preventsDisplaySleep: Bool

    public init(id: UUID = UUID(), mode: KeepAwakeMode, preventsDisplaySleep: Bool = false) {
        self.id = id
        self.mode = mode
        self.preventsDisplaySleep = preventsDisplaySleep
    }

    public var assertionKind: KeepAwakeAssertionKind {
        switch mode {
        case .timed, .indefinite:
            return preventsDisplaySleep ? .preventDisplayAndSystemSleep : .preventSystemSleepOnly
        case .untilProcessExits:
            return .preventSystemSleepOnly
        }
    }

    public func remainingSeconds(at now: Date) -> TimeInterval? {
        guard case .timed(_, _, let endDate) = mode else { return nil }
        return max(0, endDate.timeIntervalSince(now))
    }

    public func remainingFraction(at now: Date) -> Double? {
        guard case .timed(let duration, _, let endDate) = mode else { return nil }
        guard duration > 0 else { return 0 }
        let remaining = max(0, endDate.timeIntervalSince(now))
        return min(max(remaining / duration, 0), 1)
    }

    public func isExpired(at now: Date) -> Bool {
        guard case .timed(_, _, let endDate) = mode else { return false }
        return endDate.timeIntervalSince(now) <= 0.2
    }

    /// Ultra-compact pill readout sized for the expanded Notch footer.
    public func formattedCompactLabel(at now: Date, language: AppLanguage) -> String {
        let isZh = AppLanguage.resolveCode(for: language) == "zh-Hans"
        switch mode {
        case .timed:
            let secs = max(0, Int(ceil(remainingSeconds(at: now) ?? 0)))
            if secs < 60 {
                return "\(secs)\(isZh ? "秒" : "s")"
            }
            if secs < 3600 {
                let mins = Int(ceil(Double(secs) / 60.0))
                return "\(mins)\(isZh ? "分" : "m")"
            }
            let hours = Double(secs) / 3600.0
            let roundedHours = hours.rounded()
            if abs(hours - roundedHours) < 0.08 {
                return "\(Int(roundedHours))\(isZh ? "时" : "h")"
            }
            return String(format: "%.1f%@", hours, isZh ? "时" : "h")
        case .indefinite:
            return "∞"
        case .untilProcessExits(_, let name, _, _, _, _):
            return name
        }
    }

    /// Descriptive status text for tooltips and the Popover Keep Awake header.
    public func formattedStatusSummary(at now: Date, language: AppLanguage) -> String {
        switch mode {
        case .timed:
            let rem = max(0, remainingSeconds(at: now) ?? 0)
            let key = preventsDisplaySleep ? "keep_awake.status.timed_display_fmt" : "keep_awake.status.timed_fmt"
            return L10n.format(key, language: language, SaumFormat.duration(rem, language: language))
        case .indefinite:
            let key = preventsDisplaySleep ? "keep_awake.status.indefinite_display" : "keep_awake.status.indefinite"
            return L10n.string(key, language: language)
        case .untilProcessExits(_, let name, _, _, _, _):
            return L10n.format("keep_awake.status.process_fmt", language: language, name)
        }
    }
}

/// Reason a Keep Awake session ended (used for user feedback and Notch system-event alerts).
public enum KeepAwakeReleaseReason: Equatable, Sendable {
    case manual
    case timedCompleted(duration: TimeInterval)
    case lowBattery(percent: Int)
    case processExited(name: String, elapsedSeconds: TimeInterval, appToActivatePID: Int32?, appDisplayName: String?)
}

/// Payload delivered to Notch Island when Keep Awake releases automatically.
public struct KeepAwakeReleaseNotice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let reason: KeepAwakeReleaseReason

    public init(id: UUID = UUID(), reason: KeepAwakeReleaseReason) {
        self.id = id
        self.reason = reason
    }
}

/// Pure policy decisions for Keep Awake battery safety.
public enum KeepAwakePolicy {
    public static let lowBatteryAutoReleasePercent = 20

    public static func shouldAutoReleaseForLowBattery(telemetry: BatteryTelemetry?, isActive: Bool) -> Bool {
        guard isActive, let telemetry, !telemetry.isExternalConnected else { return false }
        return telemetry.chargePercent <= lowBatteryAutoReleasePercent
    }
}

/// Abstraction over macOS `IOPMAssertion` APIs for unit-testable lifecycle verification.
public protocol PowerAssertionBacking: Sendable {
    func acquire(type: PowerAssertionType, reason: String) -> UInt32?
    func release(id: UInt32)
}

/// Live IOKit `IOPMAssertionCreateWithName` / `IOPMAssertionRelease` implementation.
public struct SystemIOPMAssertionBacking: PowerAssertionBacking {
    public init() {}

    public func acquire(type: PowerAssertionType, reason: String) -> UInt32? {
        let assertionType: CFString = switch type {
        case .preventIdleDisplaySleep:
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
        case .preventIdleSystemSleep:
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
        }
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        guard status == kIOReturnSuccess, assertionID != 0 else { return nil }
        return assertionID
    }

    public func release(id: UInt32) {
        IOPMAssertionRelease(IOPMAssertionID(id))
    }
}

/// Thread-safe manager owning active `IOPMAssertionID` entries and switching modes gaplessly.
public final class KeepAwakeAssertionManager: @unchecked Sendable {
    private let lock = NSLock()
    private let backing: any PowerAssertionBacking
    private var activeAssertionIDs: [UInt32] = []
    private var activeKind: KeepAwakeAssertionKind?

    public init(backing: any PowerAssertionBacking = SystemIOPMAssertionBacking()) {
        self.backing = backing
    }

    deinit {
        deactivate()
    }

    public var currentAssertionIDsForTesting: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return activeAssertionIDs
    }

    public var currentAssertionIDForTesting: UInt32? {
        currentAssertionIDsForTesting.first
    }

    private static func requiredTypes(for kind: KeepAwakeAssertionKind) -> [PowerAssertionType] {
        switch kind {
        case .preventSystemSleepOnly:
            return [.preventIdleSystemSleep]
        case .preventDisplayAndSystemSleep:
            return [.preventIdleSystemSleep, .preventIdleDisplaySleep]
        }
    }

    @discardableResult
    public func activate(kind: KeepAwakeAssertionKind, reason: String) -> Bool {
        lock.lock()
        if !activeAssertionIDs.isEmpty && activeKind == kind {
            lock.unlock()
            return true
        }
        let types = Self.requiredTypes(for: kind)
        var nextIDs: [UInt32] = []
        nextIDs.reserveCapacity(types.count)
        for type in types {
            guard let id = backing.acquire(type: type, reason: reason) else {
                lock.unlock()
                for acquiredID in nextIDs {
                    backing.release(id: acquiredID)
                }
                return false
            }
            nextIDs.append(id)
        }
        let previousIDs = activeAssertionIDs
        activeAssertionIDs = nextIDs
        activeKind = kind
        lock.unlock()

        for previousID in previousIDs {
            backing.release(id: previousID)
        }
        return true
    }

    public func deactivate() {
        lock.lock()
        let previousIDs = activeAssertionIDs
        activeAssertionIDs = []
        activeKind = nil
        lock.unlock()

        for previousID in previousIDs {
            backing.release(id: previousID)
        }
    }
}
