import Foundation

public enum OverflowAXFallbackDisposition: Equatable, Sendable {
    case openAccessiblePanel
    case revealNativeIcon
    case presentPassiveStatusSummary(header: String, detail: String?)
}

public enum OverflowAXMirrorPolicy {
    public static let primaryCaptureBudget: Duration = .milliseconds(450)
    public static let submenuCaptureBudget: Duration = .milliseconds(350)

    public static func fallbackDisposition(
        isControlCenter: Bool,
        hasAXMenuChild: Bool,
        supportsPressAction: Bool,
        title: String?,
        description: String?,
        fallbackHeader: String
    ) -> OverflowAXFallbackDisposition {
        if isControlCenter { return .openAccessiblePanel }
        if hasAXMenuChild { return .revealNativeIcon }
        if !supportsPressAction,
           let status = [title, description].compactMap({ $0 }).first(where: { $0.contains(where: \.isNewline) }) {
            let lines = status.split(whereSeparator: \.isNewline)
            return .presentPassiveStatusSummary(
                header: lines.first.map(String.init) ?? fallbackHeader,
                detail: lines.count > 1 ? lines.dropFirst().joined(separator: " ") : nil
            )
        }
        return .openAccessiblePanel
    }

    public static func shouldRetryMirrorCapture(outcomeIsTransientFailure: Bool, remainingMilliseconds: Double) -> Bool {
        outcomeIsTransientFailure && remainingMilliseconds >= 80
    }

    public static func perCallMessagingTimeoutSeconds(remainingSeconds: Double) -> Float {
        Float(min(0.12, max(0.05, remainingSeconds)))
    }

    /// Interactive AX requests skip calls when less than one millisecond remains.
    public static func boundedMessagingTimeoutSeconds(remainingSeconds: Double) -> Float? {
        guard remainingSeconds.isFinite, remainingSeconds >= 0.001 else { return nil }
        let seconds = min(0.12, remainingSeconds)
        let timeout = Float(seconds)
        return Double(timeout) > seconds ? timeout.nextDown : timeout
    }

    public static func deadline(for budget: Duration, now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant {
        now.advanced(by: budget)
    }

    public static func hasRemainingBudget(until deadline: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Bool {
        now < deadline
    }
}
