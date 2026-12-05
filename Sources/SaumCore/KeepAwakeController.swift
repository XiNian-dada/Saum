import Foundation
import IOKit.pwr_mgt

/// System power assertion level used for Keep Awake sessions.
public enum KeepAwakeAssertionKind: Equatable, Sendable {
    /// Prevents both display and system idle sleep (timed / indefinite sessions).
    case preventDisplayAndSystemSleep
    /// Prevents idle system sleep while allowing the display to dim/sleep (process-bound workloads).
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

    public init(id: UUID = UUID(), mode: KeepAwakeMode) {
        self.id = id
        self.mode = mode
    }

    public var assertionKind: KeepAwakeAssertionKind {
        switch mode {
        case .timed, .indefinite:
            return .preventDisplayAndSystemSleep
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
            return L10n.format("keep_awake.status.timed_fmt", language: language, SaumFormat.duration(rem, language: language))
        case .indefinite:
            return L10n.string("keep_awake.status.indefinite", language: language)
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
    func acquire(kind: KeepAwakeAssertionKind, reason: String) -> UInt32?
    func release(id: UInt32)
}

/// Live IOKit `IOPMAssertionCreateWithName` / `IOPMAssertionRelease` implementation.
public struct SystemIOPMAssertionBacking: PowerAssertionBacking {
    public init() {}

    public func acquire(kind: KeepAwakeAssertionKind, reason: String) -> UInt32? {
        let assertionType: CFString = switch kind {
        case .preventDisplayAndSystemSleep:
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
        case .preventSystemSleepOnly:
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

/// Thread-safe manager owning at most one active `IOPMAssertionID` and switching modes gaplessly.
public final class KeepAwakeAssertionManager: @unchecked Sendable {
    private let lock = NSLock()
    private let backing: any PowerAssertionBacking
    private var activeAssertionID: UInt32?
    private var activeKind: KeepAwakeAssertionKind?

    public init(backing: any PowerAssertionBacking = SystemIOPMAssertionBacking()) {
        self.backing = backing
    }

    deinit {
        deactivate()
    }

    public var currentAssertionIDForTesting: UInt32? {
        lock.lock()
        defer { lock.unlock() }
        return activeAssertionID
    }

    @discardableResult
    public func activate(kind: KeepAwakeAssertionKind, reason: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if activeAssertionID != nil && activeKind == kind {
            return true
        }
        guard let nextID = backing.acquire(kind: kind, reason: reason) else {
            return false
        }
        if let previousID = activeAssertionID {
            backing.release(id: previousID)
        }
        activeAssertionID = nextID
        activeKind = kind
        return true
    }

    public func deactivate() {
        lock.lock()
        let previousID = activeAssertionID
        activeAssertionID = nil
        activeKind = nil
        lock.unlock()

        if let previousID {
            backing.release(id: previousID)
        }
    }
}
