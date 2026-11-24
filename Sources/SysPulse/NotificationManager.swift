import Foundation
import SysPulseCore
import UserNotifications

/// Opt-in macOS notification sender with per-anomaly cooldown. Only active when running from a `.app` bundle.
@MainActor
final class NotificationManager {
    static let shared = NotificationManager()

    private var lastNotifiedAt: [String: Date] = [:]
    private var requestedAuthorization = false

    private init() {}

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func requestAuthorizationIfNeeded() {
        guard isBundledApp, !requestedAuthorization else { return }
        requestedAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifyIfNeeded(anomalies: [Anomaly], cooldownSeconds: TimeInterval = 600, now: Date = Date()) {
        pruneExpiredCooldowns(now: now, cooldownSeconds: cooldownSeconds)
        guard isBundledApp, !anomalies.isEmpty else { return }

        for anomaly in anomalies where anomaly.severity >= .warning {
            if let previous = lastNotifiedAt[anomaly.id], now.timeIntervalSince(previous) < cooldownSeconds {
                continue
            }
            lastNotifiedAt[anomaly.id] = now

            let content = UNMutableNotificationContent()
            content.title = anomaly.title
            content.body = anomaly.detail
            if anomaly.severity == .critical {
                content.sound = .default
            }

            let req = UNNotificationRequest(
                identifier: "syspulse-\(anomaly.id)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(req)
        }
    }

    private func pruneExpiredCooldowns(now: Date, cooldownSeconds: TimeInterval) {
        guard !lastNotifiedAt.isEmpty else { return }
        let expiry = max(cooldownSeconds, 60)
        lastNotifiedAt = lastNotifiedAt.filter { _, sentAt in
            now.timeIntervalSince(sentAt) < expiry
        }
    }
}
