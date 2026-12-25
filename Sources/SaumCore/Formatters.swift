import Foundation

/// Shared human-readable formatting helpers used across UI, CLI, and diagnostic reports.
public enum SaumFormat {
    /// Formats a network listening endpoint (`address:port`) using ungrouped decimal digits so ports never gain thousands separators.
    public static func endpoint(address: String, port: Int) -> String {
        "\(address):\(port)"
    }

    /// Formats a POSIX process identifier as an ungrouped base-10 string (e.g. `33335`, never `33,335`).
    public static func pid(_ pid: Int32) -> String {
        String(pid)
    }

    public static func bytes(_ count: UInt64) -> String {
        let kb: UInt64 = 1_024
        let mb: UInt64 = 1_048_576
        let gb: UInt64 = 1_073_741_824

        if count >= gb {
            if count < (1 << 53) {
                let scaled = count * 10
                var tenths = scaled >> 30
                let rem = scaled & 0x3FFF_FFFF
                if rem > 0x2000_0000 || (rem == 0x2000_0000 && (tenths & 1) == 1) {
                    tenths &+= 1
                }
                return "\(tenths / 10).\(tenths % 10) GB"
            }
            return String(format: "%.1f GB", Double(count) / 1_073_741_824.0)
        } else if count >= mb {
            var whole = count >> 20
            let rem = count & 0xF_FFFF
            if rem > 0x8_0000 || (rem == 0x8_0000 && (whole & 1) == 1) {
                whole &+= 1
            }
            return "\(whole) MB"
        } else if count >= kb {
            var whole = count >> 10
            let rem = count & 0x3FF
            if rem > 0x200 || (rem == 0x200 && (whole & 1) == 1) {
                whole &+= 1
            }
            return "\(whole) KB"
        }
        return "\(count) B"
    }

    /// Returns a monotonic numeric value quantized to the exact display precision of `bytes(_:)`,
    /// avoiding redundant numeric roll animations when sub-precision bytes jitter without changing text.
    public static func bytesDisplayValue(_ count: UInt64) -> Double {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let val = Double(count)

        if val >= gb {
            return ((val / gb) * 10.0).rounded(.toNearestOrEven) * (gb / 10.0)
        } else if val >= mb {
            return (val / mb).rounded(.toNearestOrEven) * mb
        } else if val >= kb {
            return (val / kb).rounded(.toNearestOrEven) * kb
        }
        return val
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

    /// Ultra-compact fixed-unit throughput readout (`0K`, `24K`, `4.2M`, `148M`, `1.5G`) tailored for
    /// stacked two-row menu bar display with zero horizontal width jitter.
    public static func compactMenuBarRate(_ bytesPerSec: Double) -> String {
        let val = bytesPerSec.isFinite ? max(0, bytesPerSec) : 0
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        if val >= gb {
            return String(format: "%.1fG", val / gb)
        } else if val >= mb {
            let m = val / mb
            return m >= 100 ? String(format: "%.0fM", m) : String(format: "%.1fM", m)
        } else if val >= kb {
            return String(format: "%.0fK", val / kb)
        }
        return "0K"
    }

    /// Returns a monotonic numeric value quantized to the exact display precision of `rate(_:)`.
    public static func rateDisplayValue(_ bytesPerSec: Double) -> Double {
        let val = max(0, bytesPerSec)
        let kb = 1024.0
        let mb = kb * 1024.0
        if val >= mb {
            return ((val / mb) * 10.0).rounded(.toNearestOrEven) * (mb / 10.0)
        } else if val >= kb {
            return (val / kb).rounded(.toNearestOrEven) * kb
        }
        return val.rounded(.toNearestOrEven)
    }

    public static func duration(_ seconds: TimeInterval, language: AppLanguage = .system) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60

        let isEnglish = (L10n.resolvedLanguageCode(for: language) == "en")
        let sep = isEnglish ? " " : ""
        if days > 0 {
            return L10n.format("duration.day", language: language, days)
                + sep
                + L10n.format("duration.hour", language: language, hours)
        } else if hours > 0 {
            return L10n.format("duration.hour", language: language, hours)
                + sep
                + L10n.format("duration.minute", language: language, mins)
        } else if mins > 0 {
            return L10n.format("duration.minute", language: language, mins)
                + sep
                + L10n.format("duration.second", language: language, secs)
        }
        return L10n.format("duration.second", language: language, secs)
    }

    /// Formats a remaining duration with minute granularity (no ticking seconds) for calm schedule displays.
    public static func remainingMinutes(_ seconds: TimeInterval, language: AppLanguage = .system) -> String {
        let totalMinutes = max(1, Int(ceil(max(0, seconds) / 60.0)))
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        let isEnglish = (L10n.resolvedLanguageCode(for: language) == "en")
        let sep = isEnglish ? " " : ""
        if hours > 0 {
            if mins == 0 {
                return L10n.format("duration.hour", language: language, hours)
            }
            return L10n.format("duration.hour", language: language, hours)
                + sep
                + L10n.format("duration.minute", language: language, mins)
        }
        return L10n.format("duration.minute", language: language, totalMinutes)
    }

    /// Ultra-compact hours/minutes label for sub-notch schedule badges & countdown rings (e.g. `42m` / `1h12` / `42分` / `1时12`).
    public static func compactCountdown(minutes totalMinutes: Int, language: AppLanguage = .system) -> String {
        let clamped = max(1, totalMinutes)
        if clamped < 60 {
            return L10n.format("duration.compact_min_fmt", language: language, clamped)
        }
        let hours = clamped / 60
        let mins = clamped % 60
        if mins == 0 {
            return L10n.format("duration.compact_hour_fmt", language: language, hours)
        }
        return L10n.format("duration.compact_hour_min_fmt", language: language, hours, mins)
    }
}
