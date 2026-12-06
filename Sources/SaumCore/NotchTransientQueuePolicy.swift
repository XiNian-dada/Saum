import Foundation

/// Pure eligibility and cleanup-boundary rules for transient Notch queue handoff.
public enum NotchTransientQueuePolicy {
    public enum Queue: Sendable {
        case systemEvent
        case weatherGreeting
    }

    public static let systemEventMaxAge: Duration = .seconds(12)
    public static let timerCompleteMaxAge: Duration = .seconds(60)
    public static let weatherGreetingMaxAge: Duration = .seconds(90)

    /// A pending transient may continue after any automatic transient collapse, but never after an explicit close.
    public static func shouldDeliverPending(from _: Queue, userInitiated: Bool) -> Bool {
        !userInitiated
    }

    public static func isFresh(
        receivedAt: ContinuousClock.Instant,
        now: ContinuousClock.Instant,
        maxAge: Duration
    ) -> Bool {
        receivedAt.duration(to: now) <= maxAge
    }
}
