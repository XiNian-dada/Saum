import Foundation
import SaumCore
import UserNotifications

/// Architecture: Sends opt-in anomaly and process-exit notices through UserNotifications.
/// Performance: Per-anomaly cooldowns are pruned on send. Authorization is requested only by an explicit caller.
/// Troubleshooting: Notifications are unavailable outside an app bundle or without authorization.
@MainActor
final class NotificationManager {
    static let shared = NotificationManager()

    private var delivery = AlertDelivery()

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
        guard isBundledApp else { return }
        for anomaly in delivery.due(anomalies, now: now, cooldown: cooldownSeconds) {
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
}
