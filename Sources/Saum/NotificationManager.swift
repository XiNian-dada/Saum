import Foundation
import SaumCore
import UserNotifications

/// Architecture: Sends opt-in anomaly and process-exit notices through UserNotifications.
/// Performance: Per-anomaly cooldowns are pruned on send. Authorization is requested only by an explicit caller.
/// Troubleshooting: Notifications are unavailable outside an app bundle or without authorization.
@MainActor
final class NotificationManager {
    static let shared = NotificationManager()

    private var lastNotifiedAt: [String: Date] = [:]

    private init() {}

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func isAuthorized() async -> Bool {
        guard isBundledApp else { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    func requestAuthorizationIfNeeded() async throws -> Bool {
        guard isBundledApp else { return false }
        if await isAuthorized() { return true }
        return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func notifyIfNeeded(anomalies: [Anomaly], cooldownSeconds: TimeInterval = 600, now: Date = Date()) {
        pruneExpiredCooldowns(now: now, cooldownSeconds: cooldownSeconds)
        guard isBundledApp, !anomalies.isEmpty else { return }

        for anomaly in anomalies where anomaly.severity >= .warning {
            if let previous = lastNotifiedAt[anomaly.id], now.timeIntervalSince(previous) < cooldownSeconds {
                continue
            }
            lastNotifiedAt[anomaly.id] = now

            send(
                identifier: "saum-\(anomaly.id)",
                title: anomaly.title,
                body: anomaly.detail,
                sound: anomaly.severity == .critical ? .default : nil
            )
        }
    }

    func notifyProcessExited(_ notice: ProcessExitNotice, language: AppLanguage) {
        guard isBundledApp else { return }
        send(
            identifier: "saum-proc-exit-\(notice.id.uuidString)",
            title: L10n.format("notch.process_exit.title_fmt", language: language, notice.name),
            body: L10n.format(
                "feedback.process_finished_fmt",
                language: language,
                notice.name,
                SaumFormat.duration(notice.elapsedSeconds, language: language)
            ),
            sound: .default
        )
    }

    private func send(identifier: String, title: String, body: String, sound: UNNotificationSound?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func pruneExpiredCooldowns(now: Date, cooldownSeconds: TimeInterval) {
        guard !lastNotifiedAt.isEmpty else { return }
        let expiry = max(cooldownSeconds, 60)
        lastNotifiedAt = lastNotifiedAt.filter { _, sentAt in
            now.timeIntervalSince(sentAt) < expiry
        }
    }
}
