import Foundation

/// Shared human-readable formatting helpers used across UI, CLI, and diagnostic reports.
public enum SysPulseFormat {
    public static func bytes(_ count: UInt64) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let val = Double(count)

        if val >= gb {
            return String(format: "%.1f GB", val / gb)
        } else if val >= mb {
            return String(format: "%.0f MB", val / mb)
        } else if val >= kb {
            return String(format: "%.0f KB", val / kb)
        }
        return "\(count) B"
    }

    public static func rate(_ bytesPerSec: Double) -> String {
        let val = max(0, bytesPerSec)
        let kb = 1024.0
        let mb = kb * 1024.0
        if val >= mb {
            return String(format: "%.1f MB/s", val / mb)
        } else if val >= kb {
            return String(format: "%.0f KB/s", val / kb)
        }
        return String(format: "%.0f B/s", val)
    }

    public static func duration(_ seconds: TimeInterval, language: AppLanguage = .system) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60

        if days > 0 {
            return L10n.format("duration.day", language: language, days)
                + (AppLanguage.resolveCode(for: language) == "en" ? " " : "")
                + L10n.format("duration.hour", language: language, hours)
        } else if hours > 0 {
            return L10n.format("duration.hour", language: language, hours)
                + (AppLanguage.resolveCode(for: language) == "en" ? " " : "")
                + L10n.format("duration.minute", language: language, mins)
        } else if mins > 0 {
            return L10n.format("duration.minute", language: language, mins)
                + (AppLanguage.resolveCode(for: language) == "en" ? " " : "")
                + L10n.format("duration.second", language: language, secs)
        }
        return L10n.format("duration.second", language: language, secs)
    }
}
