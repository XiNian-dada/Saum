import Foundation
import SaumCore
import UserNotifications

/// Opt-in macOS notification sender with per-anomaly cooldown. Only active when running from a `.app` bundle.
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

            let content = UNMutableNotificationContent()
            content.title = anomaly.title
            content.body = anomaly.detail
            if anomaly.severity == .critical {
                content.sound = .default
            }

            let req = UNNotificationRequest(
                identifier: "saum-\(anomaly.id)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(req)
        }
    }

    func notifyProcessExited(_ notice: ProcessExitNotice, language: AppLanguage) {
        guard isBundledApp else { return }
        let content = UNMutableNotificationContent()
        content.title = L10n.format("notch.process_exit.title_fmt", language: language, notice.name)
        content.body = L10n.format(
            "feedback.process_finished_fmt",
            language: language,
            notice.name,
            SaumFormat.duration(notice.elapsedSeconds, language: language)
        )
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: "saum-proc-exit-\(notice.id.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    private func pruneExpiredCooldowns(now: Date, cooldownSeconds: TimeInterval) {
        guard !lastNotifiedAt.isEmpty else { return }
        let expiry = max(cooldownSeconds, 60)
        lastNotifiedAt = lastNotifiedAt.filter { _, sentAt in
            now.timeIntervalSince(sentAt) < expiry
        }
    }
}
