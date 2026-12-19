import Foundation

/// Policy has no access to monitors or windows. Synthetic previews always use
/// the ordinary presentation rules and never change stored preferences.
public struct NotchPresentationPolicy: Sendable, Equatable {
    public let quiet: Bool
    public let redact: Bool
    public let fullScreen: Bool
    public let cleaning: Bool

    public init(preferences: UserPreferences, focus: Bool, fullScreen: Bool, sensors: PrivacySensorSnapshot, cleaning: Bool) {
        self.cleaning = cleaning
        self.fullScreen = fullScreen && preferences.notchQuietFullScreen
        redact = preferences.notchPrivateDuringCapture && preferences.notchShowPrivacyIndicators && sensors.hasAnyActive
        quiet = cleaning || self.fullScreen || (focus && preferences.notchQuietFocus)
    }

    public var hideDownloads: Bool { quiet || redact }

    public func permits(_ kind: NotchSystemEventQueue.Kind) -> Bool {
        guard !cleaning else { return false }
        switch kind {
        case .criticalBattery, .lowBattery, .privacy, .timer: return true
        default: return !quiet
        }
    }

    public enum Surface: Equatable, Sendable {
        case notification, peripheral, countdown, system, weather, download
    }

    /// Candidates are tried in order. Empty or expired queues fall through.
    /// Explicit dismissal never launches an unrelated pending card.
    public func handoff(userInitiated: Bool, previewing: Bool, notificationWaiting: Bool,
                        urgentSystem: Bool, restoreCountdown: Bool) -> [Surface] {
        guard !cleaning, !userInitiated, !previewing else { return [] }
        var order: [Surface] = []
        if notificationWaiting { order.append(.notification) }
        if urgentSystem { order.append(.system) }
        if !quiet {
            order.append(.peripheral)
            if restoreCountdown { order.append(.countdown) }
        }
        if !urgentSystem { order.append(.system) }
        if !quiet { order.append(.weather) }
        if !hideDownloads { order.append(.download) }
        return order
    }
}

extension NotchSystemEventQueue.Kind {
    public var priority: Int {
        switch self {
        case .timer: 120
        case .criticalBattery: 110
        case .lowBattery: 100
        case .processExit: 90
        case .keepAwake: 80
        case .battery: 70
        case .privacy: 60
        case .network: 50
        case .bluetooth: 40
        case .listeningMode: 30
        }
    }
}
