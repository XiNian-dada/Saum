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

    /// Returns the active greeting slot for `date`, or `nil` outside the three natural windows.
    /// - Morning: `06:00 ..< 11:30`
    /// - Midday: `11:30 ..< 15:00`
    /// - Afternoon / Evening: `15:00 ..< 23:00`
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
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? date.addingTimeInterval(24 * 3600)
        return calendar.date(bySettingHour: 6, minute: 0, second: 0, of: tomorrow) ?? tomorrow.addingTimeInterval(6 * 3600)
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
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? date.addingTimeInterval(24 * 3600)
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

/// Pure user-presence snapshot preventing unattended weather fetches or slot consumption
/// while the display is asleep, the screen is locked, or nobody is actively using the Mac.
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

/// Standard meteorological buckets mapped from Open-Meteo WMO weather interpretation codes.
public enum WeatherCondition: String, Codable, Sendable, Equatable {
    case clear
    case partlyCloudy
    case cloudy
    case fog
    case drizzle
    case rain
    case snow
    case thunderstorm

    public static func fromWMOCode(_ code: Int) -> WeatherCondition {
        switch code {
        case 0: return .clear
        case 1, 2: return .partlyCloudy
        case 3: return .cloudy
        case 45, 48: return .fog
        case 51, 53, 55, 56, 57: return .drizzle
        case 61, 63, 65, 66, 67, 80, 81, 82: return .rain
        case 71, 73, 75, 77, 85, 86: return .snow
        case 95, 96, 99: return .thunderstorm
        default: return .cloudy
        }
    }

    public func symbolName(isDay: Bool) -> String {
        switch self {
        case .clear: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case .partlyCloudy: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: return "cloud.fill"
        case .fog: return "cloud.fog.fill"
        case .drizzle: return "cloud.drizzle.fill"
        case .rain: return "cloud.rain.fill"
        case .snow: return "cloud.snow.fill"
        case .thunderstorm: return "cloud.bolt.rain.fill"
        }
    }

    public var isWet: Bool {
        self == .drizzle || self == .rain || self == .thunderstorm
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

/// Pure detector comparing a previous baseline observation against the latest forecast snapshot.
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
        let greetingKey: String = switch slot {
        case .morning:
            "notch.weather.greet.morning"
        case .midday:
            "notch.weather.greet.midday"
        case .evening:
            hour < 18 ? "notch.weather.greet.afternoon" : "notch.weather.greet.evening"
        }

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
                switch slot {
                case .morning: return ("notch.weather.tip.pleasant_morning", .pleasant)
                case .midday: return ("notch.weather.tip.pleasant_midday", .pleasant)
                case .evening: return ("notch.weather.tip.pleasant_evening", .pleasant)
                }
            }
            switch slot {
            case .morning: return ("notch.weather.tip.cloudy_morning", .calm)
            case .midday: return ("notch.weather.tip.cloudy_midday", .calm)
            case .evening: return ("notch.weather.tip.cloudy_evening", .calm)
            }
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
        let (headline, advice, tone): (String, String, WeatherGreetingTone) = switch alert {
        case .stormApproaching:
            (
                L10n.string("notch.weather.alert.storm_title", language: language),
                L10n.string("notch.weather.alert.storm_tip", language: language),
                .rain
            )
        case .rainApproaching:
            (
                L10n.string("notch.weather.alert.shift_title", language: language),
                L10n.string("notch.weather.alert.rain_tip", language: language),
                .rain
            )
        case .snowApproaching:
            (
                L10n.string("notch.weather.alert.shift_title", language: language),
                L10n.string("notch.weather.alert.snow_tip", language: language),
                .cold
            )
        case .sharpTempDrop(let degrees):
            (
                L10n.string("notch.weather.alert.drop_title", language: language),
                L10n.format("notch.weather.alert.drop_tip_fmt", language: language, degrees),
                .cold
            )
        case .extremeHeat:
            (
                L10n.string("notch.weather.alert.heat_title", language: language),
                L10n.format("notch.weather.alert.heat_tip_fmt", language: language, snapshot.roundedTemperatureC),
                .hot
            )
        }

        return WeatherGreetingNotice(
            slot: slot,
            snapshot: snapshot,
            greeting: headline,
            advice: advice,
            tone: tone
        )
    }
}

/// City-level privacy shared by automatic location intake and every forecast request.
public enum WeatherCoordinatePrivacy {
    /// Clamps to geographic bounds, rounds to a fixed 0.05° grid (~5.5 km latitude), and normalizes signed zero.
    public static func quantizeToCityGrid(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        func quantize(_ value: Double, limit: Double) -> Double {
            let clamped = min(max(value, -limit), limit)
            let rounded = (clamped * 20).rounded() / 20
            return rounded == 0 ? 0 : rounded
        }
        return (quantize(latitude, limit: 90), quantize(longitude, limit: 180))
    }
}

/// Pure URL builders and strict JSON parsers for Open-Meteo (zero API key, HTTPS-only).
public enum OpenMeteoParser {
    public static func buildForecastURL(latitude: Double, longitude: Double) -> URL? {
        guard latitude.isFinite, longitude.isFinite,
              (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
            return nil
        }
        let coordinates = WeatherCoordinatePrivacy.quantizeToCityGrid(latitude: latitude, longitude: longitude)
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.open-meteo.com"
        components.path = "/v1/forecast"
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), coordinates.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), coordinates.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day"),
            URLQueryItem(name: "hourly", value: "precipitation_probability,weather_code"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1")
        ]
        return components.url
    }

    public static func buildGeocodingURL(query: String, language: AppLanguage) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let langCode = AppLanguage.resolveCode(for: language) == "zh-Hans" ? "zh" : "en"
        var components = URLComponents()
        components.scheme = "https"
        components.host = "geocoding-api.open-meteo.com"
        components.path = "/v1/search"
        components.queryItems = [
            URLQueryItem(name: "name", value: String(trimmed.prefix(80))),
            URLQueryItem(name: "count", value: "6"),
            URLQueryItem(name: "language", value: langCode),
            URLQueryItem(name: "format", value: "json")
        ]
        return components.url
    }

    public static func parseForecast(_ data: Data, cityName: String, fetchedAt: Date = Date()) -> WeatherSnapshot? {
        struct Response: Decodable {
            struct Current: Decodable {
                let time: String?
                let temperature_2m: Double
                let apparent_temperature: Double?
                let weather_code: Int
                let is_day: Int?
            }
            struct Hourly: Decodable {
                let time: [String]?
                let precipitation_probability: [Int?]?
                let weather_code: [Int?]?
            }
            struct Daily: Decodable {
                let temperature_2m_max: [Double]?
                let temperature_2m_min: [Double]?
                let precipitation_probability_max: [Int?]?
                let weather_code: [Int]?
            }
            let current: Current
            let hourly: Hourly?
            let daily: Daily?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            return nil
        }
        let temp = decoded.current.temperature_2m
        guard temp.isFinite, (-90.0...65.0).contains(temp) else { return nil }
        let apparent = decoded.current.apparent_temperature.flatMap { $0.isFinite ? $0 : nil } ?? temp
        let high = decoded.daily?.temperature_2m_max?.first.flatMap { $0.isFinite ? $0 : nil } ?? temp
        let low = decoded.daily?.temperature_2m_min?.first.flatMap { $0.isFinite ? $0 : nil } ?? temp
        let precip = decoded.daily?.precipitation_probability_max?.first.flatMap { $0 } ?? 0
        let currentCond = WeatherCondition.fromWMOCode(decoded.current.weather_code)
        let dailyCond = decoded.daily?.weather_code?.first.map(WeatherCondition.fromWMOCode) ?? currentCond
        let isDay = (decoded.current.is_day ?? 1) != 0

        var upcomingPrecip: Int?
        var upcomingCond: WeatherCondition?
        if let currentTime = decoded.current.time, currentTime.count >= 13,
           let hourlyTimes = decoded.hourly?.time, !hourlyTimes.isEmpty {
            let hourPrefix = String(currentTime.prefix(13))
            if let baseIdx = hourlyTimes.firstIndex(where: { $0.hasPrefix(hourPrefix) }) {
                let nextRange = (baseIdx + 1)..<min(hourlyTimes.count, baseIdx + 3)
                if !nextRange.isEmpty {
                    if let probs = decoded.hourly?.precipitation_probability {
                        var maxProb: Int?
                        for idx in nextRange where idx < probs.count {
                            if let p = probs[idx] {
                                maxProb = max(maxProb ?? p, p)
                            }
                        }
                        upcomingPrecip = maxProb
                    }
                    if let codes = decoded.hourly?.weather_code {
                        var worst: WeatherCondition?
                        for idx in nextRange where idx < codes.count {
                            if let code = codes[idx] {
                                let cond = WeatherCondition.fromWMOCode(code)
                                worst = moreSevereCondition(worst, cond)
                            }
                        }
                        upcomingCond = worst
                    }
                }
            }
        }

        return WeatherSnapshot(
            cityName: cityName.trimmingCharacters(in: .whitespacesAndNewlines),
            temperatureC: temp,
            apparentTemperatureC: apparent,
            dailyHighC: high,
            dailyLowC: low,
            precipitationProbability: precip,
            condition: currentCond,
            dailyCondition: dailyCond,
            isDay: isDay,
            fetchedAt: fetchedAt,
            upcomingPrecipitationProbability: upcomingPrecip,
            upcomingCondition: upcomingCond
        )
    }

    private static func moreSevereCondition(_ lhs: WeatherCondition?, _ rhs: WeatherCondition) -> WeatherCondition {
        guard let lhs else { return rhs }
        func rank(_ c: WeatherCondition) -> Int {
            switch c {
            case .thunderstorm: return 7
            case .snow: return 6
            case .rain: return 5
            case .drizzle: return 4
            case .fog: return 3
            case .cloudy: return 2
            case .partlyCloudy: return 1
            case .clear: return 0
            }
        }
        return rank(rhs) > rank(lhs) ? rhs : lhs
    }

    public static func parseGeocodingResults(_ data: Data) -> [SavedWeatherCity] {
        struct Response: Decodable {
            struct Entry: Decodable {
                let id: Int?
                let name: String
                let admin1: String?
                let country: String?
                let latitude: Double
                let longitude: Double
            }
            let results: [Entry]?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let results = decoded.results else {
            return []
        }

        var seen: Set<String> = []
        var cities: [SavedWeatherCity] = []
        cities.reserveCapacity(results.count)
        for entry in results {
            let cleanName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty,
                  entry.latitude.isFinite, entry.longitude.isFinite,
                  (-90.0...90.0).contains(entry.latitude), (-180.0...180.0).contains(entry.longitude) else {
                continue
            }
            let coordKey = String(format: "%.2f,%.2f", entry.latitude, entry.longitude)
            guard seen.insert(coordKey).inserted else { continue }
            cities.append(
                SavedWeatherCity(
                    id: entry.id.map(String.init) ?? coordKey,
                    name: cleanName,
                    admin1: entry.admin1?.trimmingCharacters(in: .whitespacesAndNewlines),
                    country: entry.country?.trimmingCharacters(in: .whitespacesAndNewlines),
                    latitude: entry.latitude,
                    longitude: entry.longitude
                )
            )
        }
        return cities
    }
}

/// Guarantees at most one greeting per (day, slot/hour) and bounds persisted delivery history.
public struct WeatherGreetingTracker: Sendable, Equatable {
    private static let maxStoredKeys = 24
    public private(set) var deliveredKeys: [String]

    public init(deliveredKeys: [String] = []) {
        self.deliveredKeys = Array(deliveredKeys.suffix(Self.maxStoredKeys))
    }

    public func shouldDeliver(for date: Date, calendar: Calendar = .current) -> WeatherGreetingSlot? {
        guard let slot = WeatherGreetingSlot.activeSlot(for: date, calendar: calendar) else {
            return nil
        }
        let key = WeatherGreetingSlot.deliveryKey(for: date, slot: slot, calendar: calendar)
        return deliveredKeys.contains(key) ? nil : slot
    }

    /// Returns the due `(slot, deduplicationKey)` for the active greeting cadence, or `nil` if already delivered or in quiet hours.
    public func pendingDelivery(
        for date: Date,
        cadence: WeatherGreetingCadence,
        calendar: Calendar = .current
    ) -> (slot: WeatherGreetingSlot, key: String)? {
        guard let slot = WeatherGreetingSlot.activeSlot(for: date, calendar: calendar) else {
            return nil
        }
        let key: String
        switch cadence {
        case .threeTimesDaily:
            key = WeatherGreetingSlot.deliveryKey(for: date, slot: slot, calendar: calendar)
        case .hourly:
            guard let hourlyKey = WeatherGreetingSlot.hourlyDeliveryKey(for: date, calendar: calendar) else {
                return nil
            }
            key = hourlyKey
        }
        return deliveredKeys.contains(key) ? nil : (slot, key)
    }

    @discardableResult
    public mutating func markDelivered(slot: WeatherGreetingSlot, at date: Date, calendar: Calendar = .current) -> String {
        let key = WeatherGreetingSlot.deliveryKey(for: date, slot: slot, calendar: calendar)
        markDelivered(key: key)
        return key
    }

    public mutating func markDelivered(key: String) {
        if !deliveredKeys.contains(key) {
            deliveredKeys.append(key)
            if deliveredKeys.count > Self.maxStoredKeys {
                deliveredKeys.removeFirst(deliveredKeys.count - Self.maxStoredKeys)
            }
        }
    }
}
