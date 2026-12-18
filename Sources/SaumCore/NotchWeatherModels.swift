import Foundation

/// How Saum resolves the user's location for daily Notch Island weather greetings.
public enum WeatherLocationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual
    case automatic

    public var id: String { rawValue }
}

/// How frequently Saum shows scheduled Notch Island weather greetings during active daytime hours (`06:00–23:00`).
public enum WeatherGreetingCadence: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Three natural daytime windows: morning (`06:00–11:30`), midday (`11:30–15:00`), evening (`15:00–23:00`).
    case threeTimesDaily
    /// Once per hour on the hour during active daytime hours (`06:00–22:59`) when the user is visibly present.
    case hourly

    public var id: String { rawValue }
}

/// Persisted city coordinates chosen manually by the user (zero location permission required).
public struct SavedWeatherCity: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let admin1: String?
    public let country: String?
    public let latitude: Double
    public let longitude: Double

    public init(
        id: String? = nil,
        name: String,
        admin1: String? = nil,
        country: String? = nil,
        latitude: Double,
        longitude: Double
    ) {
        self.name = name
        self.admin1 = admin1
        self.country = country
        self.latitude = latitude
        self.longitude = longitude
        self.id = id ?? String(format: "%.4f,%.4f", latitude, longitude)
    }

    public var displayLabel: String {
        var parts = [name]
        if let admin1, !admin1.isEmpty, admin1.caseInsensitiveCompare(name) != .orderedSame {
            parts.append(admin1)
        }
        if let country, !country.isEmpty, country.caseInsensitiveCompare(name) != .orderedSame,
           admin1.map({ country.caseInsensitiveCompare($0) != .orderedSame }) ?? true {
            parts.append(country)
        }
        return parts.joined(separator: " · ")
    }
}

/// Three natural daily greeting windows — at most one weather fetch and one greeting per slot per day.
public enum WeatherGreetingSlot: String, Codable, CaseIterable, Sendable {
    case morning
    case midday
    case evening

    /// Returns the active morning (`06:00–11:30`), midday (`11:30–15:00`), or evening (`15:00–23:00`) slot.
    public static func activeSlot(for date: Date, calendar: Calendar = .current) -> WeatherGreetingSlot? {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let mins = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        switch mins {
        case (6 * 60)..<(11 * 60 + 30):
            return .morning
        case (11 * 60 + 30)..<(15 * 60):
            return .midday
        case (15 * 60)..<(23 * 60):
            return .evening
        default:
            return nil
        }
    }

    /// Returns the exact wall-clock start of the next greeting slot after `date` for single-shot scheduling.
    public static func nextSlotStart(after date: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let starts: [(Int, Int)] = [(6, 0), (11, 30), (15, 0)]
        for (hour, minute) in starts {
            if let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: startOfDay),
               candidate > date {
                return candidate
            }
        }
        return nextMorning(after: date, calendar: calendar)
    }

    /// Stable calendar-day + slot deduplication key (e.g. `"2026-11-28:morning"`).
    public static func deliveryKey(for date: Date, slot: WeatherGreetingSlot, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        return String(format: "%04d-%02d-%02d:%@", y, m, d, slot.rawValue)
    }

    /// Stable calendar-day + hour deduplication key for `.hourly` cadence during `06:00..<23:00` (e.g. `"2026-11-28:h14"`).
    public static func hourlyDeliveryKey(for date: Date, calendar: Calendar = .current) -> String? {
        guard activeSlot(for: date, calendar: calendar) != nil else { return nil }
        let comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        let h = comps.hour ?? 0
        return String(format: "%04d-%02d-%02d:h%02d", y, m, d, h)
    }

    /// Returns the next whole-hour check time inside `06:00..<23:00`, rolling cleanly to tomorrow `06:00` after `22:00`.
    public static func nextHourlyBoundary(after date: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let comps = calendar.dateComponents([.hour], from: date)
        let hour = comps.hour ?? 0
        if hour < 6 {
            return calendar.date(bySettingHour: 6, minute: 0, second: 0, of: startOfDay)
                ?? startOfDay.addingTimeInterval(6 * 3600)
        }
        if hour < 22 {
            let nextHour = hour + 1
            if let candidate = calendar.date(bySettingHour: nextHour, minute: 0, second: 0, of: startOfDay),
               candidate > date {
                return candidate
            }
        }
        return nextMorning(after: date, calendar: calendar)
    }

    private static func nextMorning(after date: Date, calendar: Calendar) -> Date {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date.addingTimeInterval(24 * 3600)
        return calendar.date(bySettingHour: 6, minute: 0, second: 0, of: tomorrow)
            ?? tomorrow.addingTimeInterval(6 * 3600)
    }

    /// Returns the next single-shot wake boundary honoring both greeting cadence and optional sudden-change checks.
    public static func nextCheckBoundary(
        after date: Date,
        cadence: WeatherGreetingCadence,
        changeAlertsEnabled: Bool,
        calendar: Calendar = .current
    ) -> Date {
        let slotNext = nextSlotStart(after: date, calendar: calendar)
        switch cadence {
        case .hourly:
            return nextHourlyBoundary(after: date, calendar: calendar)
        case .threeTimesDaily:
            guard changeAlertsEnabled else { return slotNext }
            let hourlyNext = nextHourlyBoundary(after: date, calendar: calendar)
            return min(slotNext, hourlyNext)
        }
    }
}

/// Prevents unattended weather fetches while the display sleeps, the screen locks, or the user is idle.
public struct WeatherPresenceContext: Sendable, Equatable {
    public static let defaultMaxIdleSeconds: TimeInterval = 120

    public let isDisplayAsleep: Bool
    public let isScreenLocked: Bool
    public let isConsoleActive: Bool
    public let userIdleSeconds: TimeInterval

    public init(
        isDisplayAsleep: Bool,
        isScreenLocked: Bool,
        isConsoleActive: Bool,
        userIdleSeconds: TimeInterval
    ) {
        self.isDisplayAsleep = isDisplayAsleep
        self.isScreenLocked = isScreenLocked
        self.isConsoleActive = isConsoleActive
        self.userIdleSeconds = userIdleSeconds
    }

    public var isUserVisiblyPresent: Bool {
        !isDisplayAsleep
            && !isScreenLocked
            && isConsoleActive
            && userIdleSeconds.isFinite
            && userIdleSeconds >= 0
            && userIdleSeconds <= Self.defaultMaxIdleSeconds
    }
}

/// Lightweight weather observation + today's daily bounds fetched from Open-Meteo.
public struct WeatherSnapshot: Codable, Sendable, Equatable {
    public let cityName: String
    public let temperatureC: Double
    public let apparentTemperatureC: Double
    public let dailyHighC: Double
    public let dailyLowC: Double
    public let precipitationProbability: Int
    public let condition: WeatherCondition
    public let dailyCondition: WeatherCondition
    public let isDay: Bool
    public let fetchedAt: Date
    /// Peak precipitation probability in the upcoming 1–2 hours, when hourly forecast data is available.
    public let upcomingPrecipitationProbability: Int?
    /// Most severe weather condition expected in the upcoming 1–2 hours, when hourly forecast data is available.
    public let upcomingCondition: WeatherCondition?

    public init(
        cityName: String,
        temperatureC: Double,
        apparentTemperatureC: Double,
        dailyHighC: Double,
        dailyLowC: Double,
        precipitationProbability: Int,
        condition: WeatherCondition,
        dailyCondition: WeatherCondition? = nil,
        isDay: Bool,
        fetchedAt: Date = Date(),
        upcomingPrecipitationProbability: Int? = nil,
        upcomingCondition: WeatherCondition? = nil
    ) {
        self.cityName = cityName
        self.temperatureC = temperatureC
        self.apparentTemperatureC = apparentTemperatureC
        self.dailyHighC = max(dailyHighC, dailyLowC)
        self.dailyLowC = min(dailyHighC, dailyLowC)
        self.precipitationProbability = min(max(precipitationProbability, 0), 100)
        self.condition = condition
        self.dailyCondition = dailyCondition ?? condition
        self.isDay = isDay
        self.fetchedAt = fetchedAt
        self.upcomingPrecipitationProbability = upcomingPrecipitationProbability.map { min(max($0, 0), 100) }
        self.upcomingCondition = upcomingCondition
    }

    public var roundedTemperatureC: Int { Int(temperatureC.rounded()) }
    public var roundedHighC: Int { Int(dailyHighC.rounded()) }
    public var roundedLowC: Int { Int(dailyLowC.rounded()) }
}

/// High-signal abrupt weather shift worthy of an out-of-slot alert.
public enum WeatherChangeAlert: Sendable, Equatable {
    case stormApproaching
    case rainApproaching
    case snowApproaching
    case sharpTempDrop(degrees: Int)
    case extremeHeat

    /// Stable deduplication bucket key so threshold jitter cannot trigger repeated alerts.
    public var cooldownBucket: String {
        switch self {
        case .stormApproaching: return "storm"
        case .rainApproaching: return "rain"
        case .snowApproaching: return "snow"
        case .sharpTempDrop: return "tempDrop"
        case .extremeHeat: return "heat"
        }
    }
}

/// Detects abrupt weather changes by comparing the previous baseline with the latest forecast.
public enum WeatherChangeDetector {
    /// Returns an actionable sudden-change alert only when a meaningful meteorological shift occurs.
    /// Steady sunny/cloudy weather and minor temperature drift always return `nil`.
    public static func detect(previous: WeatherSnapshot?, current: WeatherSnapshot) -> WeatherChangeAlert? {
        guard let previous else { return nil }

        let prevStorm = previous.condition == .thunderstorm || previous.upcomingCondition == .thunderstorm
        let currStorm = current.condition == .thunderstorm || current.upcomingCondition == .thunderstorm
        if !prevStorm && currStorm {
            return .stormApproaching
        }

        let prevSnow = previous.condition == .snow || previous.upcomingCondition == .snow
        let currSnow = current.condition == .snow || current.upcomingCondition == .snow
        if !prevSnow && currSnow {
            return .snowApproaching
        }

        let prevWet = previous.condition.isWet || (previous.upcomingCondition?.isWet == true)
        let prevPrecip = previous.upcomingPrecipitationProbability ?? previous.precipitationProbability
        let currPrecip = current.upcomingPrecipitationProbability ?? current.precipitationProbability
        let currWet = current.condition.isWet || (current.upcomingCondition?.isWet == true)
        if !prevWet && currWet {
            return .rainApproaching
        }
        if prevPrecip < 45 && currPrecip >= 60 && (currPrecip - prevPrecip) >= 25 {
            return .rainApproaching
        }

        let tempDrop = previous.temperatureC - current.temperatureC
        if tempDrop >= 5.0 || (tempDrop >= 4.0 && current.temperatureC <= 10.0) {
            return .sharpTempDrop(degrees: max(4, Int(tempDrop.rounded())))
        }

        if previous.temperatureC < 31.0 && current.temperatureC >= 34.0 {
            return .extremeHeat
        }

        return nil
    }
}

/// Enforces per-category cooldowns (default 3 hours) so sudden-change alerts never spam on borderline readings.
public struct WeatherChangeAlertTracker: Sendable, Equatable {
    public static let defaultCooldownSeconds: TimeInterval = 3 * 3600
    public private(set) var lastAlertAtByBucket: [String: Date]

    public init(lastAlertAtByBucket: [String: Date] = [:]) {
        self.lastAlertAtByBucket = lastAlertAtByBucket
    }

    public func shouldAlert(
        _ alert: WeatherChangeAlert,
        at now: Date,
        cooldown: TimeInterval = WeatherChangeAlertTracker.defaultCooldownSeconds
    ) -> Bool {
        guard let last = lastAlertAtByBucket[alert.cooldownBucket] else { return true }
        return now.timeIntervalSince(last) >= cooldown
    }

    public mutating func markAlerted(_ alert: WeatherChangeAlert, at now: Date) {
        lastAlertAtByBucket[alert.cooldownBucket] = now
    }
}

/// Semantic visual tone for the Notch Island weather greeting surface.
public enum WeatherGreetingTone: String, Sendable, Equatable {
    case pleasant
    case rain
    case cold
    case hot
    case swing
    case calm
}

/// Ready-to-render greeting payload shown briefly inside the Notch Island.
public struct WeatherGreetingNotice: Sendable, Equatable {
    public let id: UUID
    public let slot: WeatherGreetingSlot
    public let snapshot: WeatherSnapshot
    public let greeting: String
    public let advice: String
    public let tone: WeatherGreetingTone

    public init(
        id: UUID = UUID(),
        slot: WeatherGreetingSlot,
        snapshot: WeatherSnapshot,
        greeting: String,
        advice: String,
        tone: WeatherGreetingTone
    ) {
        self.id = id
        self.slot = slot
        self.snapshot = snapshot
        self.greeting = greeting
        self.advice = advice
        self.tone = tone
    }

    /// Single concise sentence shown below the hardware cutout.
    public var summaryLine: String {
        "\(greeting) · \(advice)"
    }
}

/// Composes natural, restrained, bilingual weather greetings from a `WeatherSnapshot` and time of day.
public enum WeatherGreetingComposer {
    public static func compose(
        snapshot: WeatherSnapshot,
        slot: WeatherGreetingSlot,
        at date: Date = Date(),
        calendar: Calendar = .current,
        language: AppLanguage
    ) -> WeatherGreetingNotice {
        let hour = calendar.component(.hour, from: date)
        let greetingSlot = slot == .evening && hour < 18 ? "afternoon" : slot.rawValue
        let greetingKey = "notch.weather.greet.\(greetingSlot)"

        let effectiveCondition: WeatherCondition = {
            if snapshot.condition == .thunderstorm || snapshot.dailyCondition == .thunderstorm { return .thunderstorm }
            if snapshot.condition == .snow || snapshot.dailyCondition == .snow { return .snow }
            if snapshot.condition.isWet || snapshot.dailyCondition.isWet { return .rain }
            return snapshot.condition
        }()

        let swing = snapshot.dailyHighC - snapshot.dailyLowC
        let isEvening = (slot == .evening)

        let (adviceKey, tone): (String, WeatherGreetingTone) = {
            if effectiveCondition == .thunderstorm {
                return ("notch.weather.tip.storm", .rain)
            }
            if effectiveCondition == .snow {
                return ("notch.weather.tip.snow", .cold)
            }
            if effectiveCondition == .rain || snapshot.precipitationProbability >= 55 {
                return (isEvening ? "notch.weather.tip.rain_evening" : "notch.weather.tip.rain", .rain)
            }
            if snapshot.apparentTemperatureC <= 9 || snapshot.dailyLowC <= 7 {
                return (isEvening ? "notch.weather.tip.cold_evening" : "notch.weather.tip.cold", .cold)
            }
            if snapshot.apparentTemperatureC >= 32 || snapshot.dailyHighC >= 33 {
                return ("notch.weather.tip.hot", .hot)
            }
            if swing >= 10 && !isEvening {
                return ("notch.weather.tip.swing", .swing)
            }
            if snapshot.condition == .fog {
                return ("notch.weather.tip.fog", .calm)
            }
            if snapshot.condition == .clear || snapshot.condition == .partlyCloudy {
                return ("notch.weather.tip.pleasant_\(slot.rawValue)", .pleasant)
            }
            return ("notch.weather.tip.cloudy_\(slot.rawValue)", .calm)
        }()

        return WeatherGreetingNotice(
            slot: slot,
            snapshot: snapshot,
            greeting: L10n.string(greetingKey, language: language),
            advice: L10n.string(adviceKey, language: language),
            tone: tone
        )
    }

    /// Composes a concise hourly check-in card (`HH:00 · <advice>`), or elevates to a sudden-change
    /// alert headline if `changeAlert` was detected on the same check.
    public static func composeHourly(
        snapshot: WeatherSnapshot,
        slot: WeatherGreetingSlot,
        at date: Date = Date(),
        calendar: Calendar = .current,
        changeAlert: WeatherChangeAlert? = nil,
        language: AppLanguage
    ) -> WeatherGreetingNotice {
        if let changeAlert {
            return composeChangeAlert(changeAlert, snapshot: snapshot, slot: slot, language: language)
        }
        let base = compose(snapshot: snapshot, slot: slot, at: date, calendar: calendar, language: language)
        let hour = calendar.component(.hour, from: date)
        let hourLabel = String(format: "%02d:00", hour)
        return WeatherGreetingNotice(
            slot: slot,
            snapshot: snapshot,
            greeting: hourLabel,
            advice: base.advice,
            tone: base.tone
        )
    }

    /// Composes a high-signal sudden weather change card (approaching rain/storm/snow or sharp temperature shift).
    public static func composeChangeAlert(
        _ alert: WeatherChangeAlert,
        snapshot: WeatherSnapshot,
        slot: WeatherGreetingSlot,
        language: AppLanguage
    ) -> WeatherGreetingNotice {
        let (headlineKey, adviceKey, tone, argument): (String, String, WeatherGreetingTone, Int?) = switch alert {
        case .stormApproaching:
            ("notch.weather.alert.storm_title", "notch.weather.alert.storm_tip", .rain, nil)
        case .rainApproaching:
            ("notch.weather.alert.shift_title", "notch.weather.alert.rain_tip", .rain, nil)
        case .snowApproaching:
            ("notch.weather.alert.shift_title", "notch.weather.alert.snow_tip", .cold, nil)
        case .sharpTempDrop(let degrees):
            ("notch.weather.alert.drop_title", "notch.weather.alert.drop_tip_fmt", .cold, degrees)
        case .extremeHeat:
            ("notch.weather.alert.heat_title", "notch.weather.alert.heat_tip_fmt", .hot, snapshot.roundedTemperatureC)
        }

        return WeatherGreetingNotice(
            slot: slot,
            snapshot: snapshot,
            greeting: L10n.string(headlineKey, language: language),
            advice: argument.map { L10n.format(adviceKey, language: language, $0) } ?? L10n.string(adviceKey, language: language),
            tone: tone
        )
    }
}
