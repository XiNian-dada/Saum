import Dispatch

/// Monotonic uptime-based deadline immune to system wall-clock jumps (NTP/DST/manual adjustments).
public struct MonotonicDeadline: Sendable, Equatable {
    public let uptimeNanoseconds: UInt64

    public init(uptimeNanoseconds: UInt64) {
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    public static func after(seconds: Double) -> MonotonicDeadline {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        guard seconds > 0 else {
            return MonotonicDeadline(uptimeNanoseconds: nowNs)
        }
        let maxSeconds = Double(UInt64.max / 2) / 1_000_000_000.0
        let clampedSeconds = min(seconds, maxSeconds)
        let deltaNs = UInt64(clampedSeconds * 1_000_000_000.0)
        let (sum, overflow) = nowNs.addingReportingOverflow(deltaNs)
        return MonotonicDeadline(uptimeNanoseconds: overflow ? UInt64.max : sum)
    }

    public var dispatchTime: DispatchTime {
        DispatchTime(uptimeNanoseconds: uptimeNanoseconds)
    }

    public func remainingNanoseconds(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> UInt64 {
        uptimeNanoseconds > now ? (uptimeNanoseconds - now) : 0
    }

    public func remainingSeconds(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Double {
        Double(remainingNanoseconds(now: now)) / 1_000_000_000.0
    }

    public func isExpired(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool {
        now >= uptimeNanoseconds
    }
}
