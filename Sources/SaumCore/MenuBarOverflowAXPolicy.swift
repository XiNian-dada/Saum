import Foundation

public enum OverflowAXFallbackDisposition: Equatable, Sendable {
    case openAccessiblePanel
    case revealNativeIcon
    case presentPassiveStatusSummary(header: String, detail: String?)
}

public enum OverflowAXMirrorPolicy {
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
}
